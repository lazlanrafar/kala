import AVFoundation
import Observation
import SwiftUI
import VideoToolbox

extension Project {
    /// What a clip needs to play the other way round: nothing for a copy that exists, or a new file.
    func reversal(of clip: Clip) -> Reversed? {
        guard let media = media(clip.mediaID), source(clip) != nil else { return nil }
        let from = rate.time(clip.sourceIn).seconds
        return Reversed(url: media.url, from: from, to: min(from + rate.time(clip.sourceLength).seconds, max(media.seconds, from)))
    }

    /// Puts `new`, which plays the part of the clip backwards, or the original again, in place of its file.
    /// `from` and `to` are the seconds of the old file that the clip plays.
    mutating func reverse(_ id: UUID, with new: Media, sourceIn: Int, from: Double, to: Double) {
        if !media.contains(where: { $0.id == new.id }) { media.append(new) }
        let start = rate.time(sourceIn).seconds
        update(id) { clip in
            (clip.mediaID, clip.sourceIn) = (new.id, sourceIn)
            for e in clip.effects.indices { clip.effects[e].track = clip.effects[e].track.reversed(from, to, start: start) }
        }
    }
}

extension [FacePoint] {
    /// The same path the other way round, for a file that plays `from` to `to` backwards from `start`.
    func reversed(_ from: Double, _ to: Double, start: Double) -> [FacePoint] {
        indices.reversed().map { i in
            var point = self[i]
            point.t = start + to - point.t
            // It tells about the way to the next point, which is now the one before.
            point.lost = i > 0 && self[i - 1].lost
            return point
        }
    }
}

/// Makes files that play backwards: macOS cannot play a part of a file in reverse inside a composition.
@MainActor @Observable
final class Reverser {
    static let shared = Reverser()
    /// 0 to 1 while a file is written.
    private(set) var progress: Double?
    /// Also while the agent reverses, which shows no window.
    @ObservationIgnored private(set) var busy = false
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Not in the caches: projects name these files. `ProjectStore.sweep` clears them at launch.
    @ObservationIgnored let copies = Copies(ProjectStore.root.appending(path: "reversed"))

    func start(_ editor: Editor) {
        let clips = editor.free.filter { editor.project.reversal(of: $0) != nil }
        guard task == nil, !clips.isEmpty else { return }
        task = Task {
            do { try await reverse(clips, editor, report: { self.progress = $0 }) { change in editor.edit { change(&$0) } } } catch is CancellationError {} catch { editor.alert = "The clip could not be reversed. \(error.localizedDescription)" }
            (task, progress) = (nil, nil)
        }
    }

    func cancel() { task?.cancel() }

    /// Writes what is missing, then hands one change for all clips to `commit`.
    func reverse(_ clips: [Clip], _ editor: Editor, report: @escaping @MainActor (Double) -> Void = { _ in }, commit: ((inout Project) -> Void) throws -> Void) async throws {
        let file = editor.file
        busy = true
        defer { busy = false }
        var changes: [(clip: Clip, media: Media, sourceIn: Int, part: Reversed)] = []
        for (i, clip) in clips.enumerated() {
            let project = editor.project
            guard let part = project.reversal(of: clip), let media = project.media(clip.mediaID) else { throw EngineError("This clip cannot be reversed.") }
            if let old = media.reversed {
                // Back to the file it came from.
                let known = project.media.first { $0.url == old.url && $0.reversed == nil }
                guard let original = if let known { known } else { await editor.importFiles([old.url]).first } else { throw EngineError("\(old.url.lastPathComponent) cannot be read.") }
                changes.append((clip, original, max(0, project.rate.frame(old.to - part.to)), part))
            } else {
                let name = await Task.detached { try? Copies.key(part.url, part.from, part.to, settings: "reverse 1 \(media.kind.rawValue)") }.value, count = Double(clips.count)
                // Older versions gave files a random name. And a copy still plays while the file it came from is on a drive that is not connected.
                if let known = project.media.first(where: { $0.reversed == part && (name == nil || UUID(uuidString: $0.url.deletingPathExtension().lastPathComponent) != nil) && FileManager.default.fileExists(atPath: $0.url.path) }) {
                    changes.append((clip, known, 0, part))
                    continue
                }
                guard let name else { throw EngineError("\(media.name) cannot be read.") }
                let url = try await copies.make(name + ".mov", report: { report((Double(i) + $0) / count) }) { try await Self.write(part, of: media, to: $0, progress: $1) }
                if let known = (project.media + changes.map(\.media)).first(where: { $0.url.path == url.path && $0.reversed == part }) {
                    changes.append((clip, known, 0, part))
                    continue
                }
                var new = media
                (new.id, new.url, new.seconds, new.reversed) = (UUID(), url, part.to - part.from, part)
                changes.append((clip, new, 0, part))
            }
        }
        try Task.checkCancellation()
        guard editor.file == file else { throw CancellationError() }
        guard changes.allSatisfy({ change in editor.project.media(change.clip.mediaID)?.url == change.part.url && editor.project.clip(change.clip.id).map { ($0.mediaID, $0.sourceIn, $0.sourceLength) == (change.clip.mediaID, change.clip.sourceIn, change.clip.sourceLength) } ?? false }) else {
            throw EngineError("A clip was changed meanwhile. Nothing was reversed.")
        }
        try commit { p in for c in changes { p.reverse(c.clip.id, with: c.media, sourceIn: c.sourceIn, from: c.part.from, to: c.part.to) } }
    }

    /// HEVC in 10 bits with the colour tags of the source, so a log file stays one. The sound is not compressed.
    nonisolated static func write(_ part: Reversed, of media: Media, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let source = await Source(media), let asset = source.asset else { throw EngineError("\(media.name) cannot be read.") }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let from = CMTime(seconds: part.from, preferredTimescale: 90000), end = CMTime(seconds: part.to, preferredTimescale: 90000)
        guard end > from else { throw EngineError("There is nothing to reverse.") }
        var picture: (AVAssetTrack, AVAssetWriterInput)?, sound: (AVAssetTrack, AVAssetWriterInput)?
        if let track = source.video {
            picture = (track, try await pictureInput(track, writer))
        }
        if let track = source.audio {
            sound = (track, AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ]))
        }
        for input in [picture?.1, sound?.1].compactMap({ $0 }) {
            guard writer.canAdd(input) else { throw EngineError("macOS cannot write this file.") }
            writer.add(input)
        }
        guard writer.startWriting() else { throw writer.error ?? EngineError("The file could not be written.") }
        writer.startSession(atSourceTime: .zero)
        // Each waits for its own input, which the writer opens as long as the other one keeps up.
        let work = Lines(writer: writer, asset: asset, picture: picture, sound: sound, from: from, end: end)
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                if work.picture != nil { group.addTask { try await offThreads { try work.pictures($0, progress) } } }
                if work.sound != nil { group.addTask { try await offThreads { try work.sounds($0, work.picture == nil ? progress : { _ in }) } } }
                try await group.waitForAll()
            }
        } catch {
            writer.cancelWriting()
            throw error
        }
        writer.endSession(atSourceTime: end - from)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? EngineError("The file could not be written.") }
    }

    /// Writes the picture of `track` again in the same size, colours and orientation.
    nonisolated static func pictureInput(_ track: AVAssetTrack, _ writer: AVAssetWriter) async throws -> AVAssetWriterInput {
        let (size, transform, formats) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(size.width.rounded()), AVVideoHeightKey: Int(size.height.rounded()),
            AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String, AVVideoQualityKey: 0.85, AVVideoAllowFrameReorderingKey: false] as [String: Any],
        ]
        func tag(_ key: CFString) -> String? { formats.first.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) as? String } }
        // Untagged files stay so: the compositor decides what they are.
        if let primaries = tag(kCMFormatDescriptionExtension_ColorPrimaries), let transfer = tag(kCMFormatDescriptionExtension_TransferFunction), let matrix = tag(kCMFormatDescriptionExtension_YCbCrMatrix) {
            settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer, AVVideoYCbCrMatrixKey: matrix]
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw EngineError("macOS cannot write this picture format.") }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.transform = transform
        return input
    }

    private struct Lines: @unchecked Sendable {
        let writer: AVAssetWriter, asset: AVAsset
        let picture, sound: (AVAssetTrack, AVAssetWriterInput)?
        let from, end: CMTime

        private func append(_ sample: CMSampleBuffer, to input: AVAssetWriterInput, _ stopped: () -> Bool) throws {
            while !input.isReadyForMoreMediaData {
                if stopped() { throw CancellationError() }
                guard writer.status == .writing else { throw writer.error ?? EngineError("The file could not be written.") }
                usleep(2000)
            }
            guard input.append(sample) else { throw writer.error ?? EngineError("The file could not be written.") }
        }

        /// Reads short parts from the last to the first and writes their frames in the opposite order.
        func pictures(_ stopped: @escaping () -> Bool, _ progress: (Double) -> Void) throws {
            let (track, input) = picture!, size = track.naturalSize, rate = max(Double(track.nominalFrameRate), 1)
            // About 400 MB of decoded frames at a time.
            let step = CMTime(seconds: max(4, 400e6 / max(Double(size.width * size.height) * 3, 1)).rounded() / rate, preferredTimescale: 90000)
            var stop = end, next = end
            while stop > from {
                let start = max(from, stop - step)
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
                output.alwaysCopiesSampleData = false
                guard reader.canAdd(output) else { throw EngineError("macOS cannot read this video.") }
                reader.add(output)
                reader.timeRange = CMTimeRange(start: start, end: stop)
                guard reader.startReading() else { throw reader.error ?? EngineError("macOS cannot read this video.") }
                defer { reader.cancelReading() }
                var frames: [(at: CMTime, image: CVPixelBuffer)] = []
                while let sample = output.copyNextSampleBuffer() {
                    if stopped() { throw CancellationError() }
                    guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
                    let at = CMSampleBufferGetPresentationTimeStamp(sample)
                    // The frame that is already showing at the start belongs to the part before, unless there is none.
                    if at < stop, at >= start || start == from { frames.append((max(at, from), image)) }
                }
                guard reader.status == .completed else { throw reader.error ?? EngineError("The video could not be read to the end.") }
                for frame in frames.reversed() where frame.at < next {
                    var format: CMFormatDescription?, sample: CMSampleBuffer?
                    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: frame.image, formatDescriptionOut: &format)
                    guard let format else { throw EngineError("The video could not be read to the end.") }
                    var timing = CMSampleTimingInfo(duration: next - frame.at, presentationTimeStamp: end - next, decodeTimeStamp: .invalid)
                    CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame.image, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
                    guard let sample else { throw EngineError("The file could not be written.") }
                    try append(sample, to: input, stopped)
                    next = frame.at
                }
                stop = start
                progress((end - stop).seconds / (end - from).seconds)
            }
            input.markAsFinished()
        }

        func sounds(_ stopped: @escaping () -> Bool, _ progress: (Double) -> Void) throws {
            let (track, input) = sound!
            func at(_ t: CMTime) -> Int { Int((t.seconds * 48000).rounded()) }
            let first = at(from), last = at(end)
            var stop = last
            while stop > first {
                let start = max(first, stop - 48000 * 5)
                var data: [Float] = []
                let range = CMTimeRange(start: CMTime(value: CMTimeValue(start), timescale: 48000), end: CMTime(value: CMTimeValue(stop), timescale: 48000))
                // The sound can be shorter than the picture.
                if track.timeRange.intersection(range).duration > .zero {
                    // A little more on both sides: other sample rates are converted, and that needs the neighbours, or each seam clicks.
                    let more = CMTime(value: 4800, timescale: 48000), wide = CMTimeRange(start: range.start - more, end: range.end + more).intersection(track.timeRange)
                    try readSamples(asset, [track], range: wide, stopped: stopped) { data += $0 }
                    let early = start - at(wide.start)
                    data = early >= 0 ? Array(data.dropFirst(early * 2)) : [Float](repeating: 0, count: -early * 2) + data
                }
                let count = (stop - start) * 2
                data = Array(data.prefix(count)) + [Float](repeating: 0, count: max(0, count - data.count))
                var back = [Float](repeating: 0, count: count)
                for i in 0..<(count / 2) { (back[2 * i], back[2 * i + 1]) = (data[count - 2 - 2 * i], data[count - 1 - 2 * i]) }
                guard let sample = stereoSample(back, at: last - stop) else { throw EngineError("The file could not be written.") }
                try append(sample, to: input, stopped)
                stop = start
                progress(Double(last - stop) / Double(last - first))
            }
            input.markAsFinished()
        }
    }
}
