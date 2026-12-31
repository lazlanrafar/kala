import AVFoundation
import Observation
import os

/// What is done to the picture of a clip before it is drawn. Each combination makes a file of its own.
struct PictureWork: Hashable, Sendable {
    /// How strongly grain is taken away, 0 to 1. nil is off.
    var noise: Double?
    /// Frames for each one of the source. 1 makes no new ones.
    var frames = 1

    /// Part of the names of the files. Raise a version when its step gives another picture.
    var settings: String { "picture 1" + (noise.map { ", noise 1 \($0)" } ?? "") + (frames > 1 ? ", between 1 \(frames)" : "") }

    /// Noise goes first, or the new frames would carry it along.
    func steps() throws -> [any PictureStep] { (noise.map { [NoiseStep(strength: $0)] } ?? []) + (frames > 1 ? [BetweenStep(frames: frames)] : []) }
}

/// One frame, 10 bit video range with the colour tags of the file, as it is stored: not turned upright.
struct PictureFrame { var image: CVPixelBuffer; var at: CMTime }

/// Takes frames in order and gives worked ones, in order too. It may hold frames back until later ones have come. One thread uses it.
protocol PictureStep: AnyObject {
    func add(_ frame: PictureFrame) throws -> [PictureFrame]
    /// The frames that are still held. Called at the end and at every cut in the file: what comes after has nothing to do with what came before.
    func finish() throws -> [PictureFrame]
}

/// Seconds of a file whose picture some clips want worked on.
struct PicturePart: Hashable, Sendable {
    var url: URL
    var work: PictureWork
    var from, to: Double
}

/// A worked picture without sound. Its time 0 is second `from` of the original, and it keeps the time of every frame.
struct PictureCopy: Hashable, Sendable { var url: URL; var from, to: Double }

extension Project {
    /// What clip `c` of a track needs, with some room, so that small trims find the same copy. nil when its picture is used as it is.
    func picturePart(_ track: Track, _ c: Int, _ media: Media) -> PicturePart? {
        let clip = track.clips[c]
        guard media.kind == .video, !clip.audioOnly else { return nil }
        var work = PictureWork(noise: clip.denoise)
        if clip.smooth, !clip.frozen, let fps = media.fps, fps > 0 { work.frames = min(8, max(1, Int((rate.fps / (fps * clip.speed) - 0.01).rounded(.up)))) }
        guard work != PictureWork() else { return nil }
        let from = Double(clip.sourceIn) - Double(track.blend(into: c, rate)?.before ?? 0) * clip.speed
        let to = Double(clip.sourceIn) + Double(clip.frozen ? 1 : clip.duration + (track.blend(into: c + 1, rate)?.after ?? 0)) * clip.speed
        return PicturePart(url: media.url, work: work, from: max(0, (from / rate.fps - 0.5).rounded(.down)), to: (to / rate.fps + 0.5).rounded(.up))
    }

    func pictureParts(of ids: Set<UUID>? = nil) -> [PicturePart] {
        guard tracks.contains(where: { $0.clips.contains { $0.denoise != nil || $0.smooth } }) else { return [] }
        let byID = Dictionary(media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return tracks.flatMap { track in
            track.clips.indices.compactMap { c in ids?.contains(track.clips[c].id) == false ? nil : track.clips[c].mediaID.flatMap { byID[$0] }.flatMap { picturePart(track, c, $0) } }
        }
    }
}

/// Makes worked pictures in the background, as `VoiceCleaner` does for sound. Until one is ready, the original shows.
@MainActor @Observable
final class PictureMaker {
    enum State: Equatable { case working(Double), failed(String) }
    private struct Kind: Hashable { var url: URL; var work: PictureWork }
    /// Nothing for a part that is done.
    private(set) var states: [PicturePart: State] = [:]
    @ObservationIgnored let copies: Copies
    @ObservationIgnored private var jobs: [PicturePart: Task<Void, Never>] = [:]
    /// Kinds whose copies on disk have been looked for.
    @ObservationIgnored private var searched: Set<Kind> = []
    @ObservationIgnored private var search: Task<Void, Never>?
    private nonisolated static let store = OSAllocatedUnfairLock(initialState: [Kind: [PictureCopy]]())

    init(folder: URL = URL.cachesDirectory.appending(path: "Kala/picture")) { copies = Copies(folder) }

    /// A copy that holds all of a part.
    nonisolated static func known(_ part: PicturePart) -> PictureCopy? {
        store.withLock { $0[Kind(url: part.url, work: part.work)] }?.first { $0.from <= part.from && $0.to >= part.to }
    }

    /// What is still to be made. Parts that touch become one.
    private static func missing(_ parts: [PicturePart]) -> [PicturePart] {
        Dictionary(grouping: parts.filter { known($0) == nil }) { Kind(url: $0.url, work: $0.work) }.values.flatMap { parts in
            parts.sorted { $0.from < $1.from }.reduce(into: [PicturePart]()) { result, next in
                if let last = result.last, next.from <= last.to { result[result.count - 1].to = max(last.to, next.to) } else { result.append(next) }
            }
        }
    }

    /// Makes what is missing, and stops all other work. A part that failed is left alone until it is no longer wanted.
    func want(_ parts: [PicturePart], done: @escaping @MainActor () -> Void) {
        let kinds = Set(parts.map { Kind(url: $0.url, work: $0.work) }).subtracting(searched)
        guard kinds.isEmpty else {
            // One search at a time. The next `want` comes from `done`.
            if search == nil { search = Task { await find(kinds); search = nil; done() } }
            return
        }
        let wanted = Set(Self.missing(parts))
        for (part, job) in jobs where !wanted.contains(part) { job.cancel(); jobs[part] = nil }
        for part in states.keys where !wanted.contains(part) { states[part] = nil }
        for part in wanted where jobs[part] == nil && states[part] == nil {
            states[part] = .working(0)
            jobs[part] = Task {
                var state: State?
                do {
                    // An edge or a slider may still be moving.
                    try await Task.sleep(for: .milliseconds(500))
                    try await make(part) { if self.jobs[part] != nil { self.states[part] = .working($0) } }
                } catch { state = .failed(error.localizedDescription) }
                guard !Task.isCancelled else { return }
                (jobs[part], states[part]) = (nil, state)
                done()
                if jobs.isEmpty { clean() }
            }
        }
    }

    /// For export: makes everything that is missing, and waits for it.
    func finish(_ parts: [PicturePart]) async throws {
        await find(Set(parts.map { Kind(url: $0.url, work: $0.work) }))
        for part in Self.missing(parts) {
            do { try await make(part) } catch where !Task.isCancelled { throw EngineError("The picture of \(part.url.lastPathComponent) could not be prepared. \(error.localizedDescription)") }
        }
    }

    /// The worst news about these clips: a failure, else the least progress.
    func state(of parts: [PicturePart]) -> State? {
        let found = states.filter { part, _ in parts.contains { $0.url == part.url && $0.work == part.work && $0.from < part.to && $0.to > part.from } }.values
        return found.first { if case .failed = $0 { true } else { false } } ?? found.compactMap { if case .working(let share) = $0 { share } else { nil } }.min().map { .working($0) }
    }

    /// Lets the next `want` try again.
    func forgive() { for (part, state) in states { if case .failed = state { states[part] = nil } } }

    private func make(_ part: PicturePart, report: @escaping @MainActor (Double) -> Void = { _ in }) async throws {
        let key = try await Task.detached { try Copies.key(part.url, settings: part.work.settings) }.value
        let url = try await copies.make("\(key)-\(Int(part.from))-\(Int(part.to)).mov", report: report) { try await Self.write(part, to: $0, progress: $1) }
        Self.store.withLock { store in
            let copy = PictureCopy(url: url, from: part.from, to: part.to), kind = Kind(url: part.url, work: part.work)
            if store[kind]?.contains(copy) != true { store[kind, default: []].append(copy) }
        }
    }

    /// Copies of an earlier time have their part in the name.
    private func find(_ kinds: Set<Kind>) async {
        let folder = copies.folder
        await Task.detached {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for kind in kinds {
                let key = try? Copies.key(kind.url, settings: kind.work.settings)
                let found = names.compactMap { name -> PictureCopy? in
                    guard let key, name.hasPrefix(key), let match = name.wholeMatch(of: #/\w+-(\d+)-(\d+)\.mov/#), let from = Double(match.1), let to = Double(match.2) else { return nil }
                    return PictureCopy(url: folder.appending(path: name), from: from, to: to)
                }
                Self.store.withLock { $0[kind] = found }
            }
        }.value
        searched.formUnion(kinds)
    }

    /// Copies that were not shown for a month, and more than fit. Anything can be made again, so nothing goes to the Trash.
    func clean() {
        let used = Self.store.withLock { Set($0.values.joined().map(\.url.lastPathComponent)) }
        try? Copies.clean(copies.folder, used: used, by: \.contentAccessDate) { try FileManager.default.removeItem(at: $0) }
    }

    // MARK: Writing

    nonisolated static func write(_ part: PicturePart, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: part.url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw EngineError("\(part.url.lastPathComponent) has no picture.") }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov), input = try await Reverser.pictureInput(track, writer), whole = try await track.load(.timeRange)
        input.mediaTimeScale = 90000
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
        writer.add(input)
        let from = CMTime(seconds: part.from, preferredTimescale: 90000), end = min(CMTime(seconds: part.to, preferredTimescale: 90000), whole.end)
        guard end > from else { throw EngineError("There is no picture in this part.") }
        guard writer.startWriting() else { throw writer.error ?? EngineError("The file could not be written.") }
        writer.startSession(atSourceTime: .zero)
        struct Tools: @unchecked Sendable { let writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor, asset: AVAsset, track: AVAssetTrack }
        let tools = Tools(writer: writer, input: input, adaptor: adaptor, asset: asset, track: track)
        do {
            try await offThreads { stopped in
                let steps = try part.work.steps()
                func put(_ frame: PictureFrame) throws {
                    while !tools.input.isReadyForMoreMediaData {
                        if stopped() { throw CancellationError() }
                        guard tools.writer.status == .writing else { break }
                        usleep(2000)
                    }
                    guard frame.at < end, tools.adaptor.append(frame.image, withPresentationTime: frame.at - from) else {
                        if frame.at >= end { return }
                        throw tools.writer.error ?? EngineError("The file could not be written.")
                    }
                    progress((frame.at - from).seconds / (end - from).seconds)
                }
                func pass(_ frames: [PictureFrame], to step: Int) throws {
                    for frame in frames { if step < steps.count { try pass(steps[step].add(frame), to: step + 1) } else { try put(frame) } }
                }
                func finish() throws { for step in steps.indices { try pass(steps[step].finish(), to: step + 1) } }

                let reader = try AVAssetReader(asset: tools.asset)
                let output = AVAssetReaderTrackOutput(track: tools.track, outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                ])
                output.alwaysCopiesSampleData = false
                guard reader.canAdd(output) else { throw EngineError("macOS cannot read this video.") }
                reader.add(output)
                reader.timeRange = CMTimeRange(start: from, end: end)
                guard reader.startReading() else { throw reader.error ?? EngineError("macOS cannot read this video.") }
                defer { reader.cancelReading() }
                var last: [UInt8]?
                while let sample = output.copyNextSampleBuffer() {
                    if stopped() { throw CancellationError() }
                    guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
                    let look = Self.look(of: image)
                    if let last, Self.isCut(last, look) { try finish() }
                    last = look
                    // The first one can have begun before this part.
                    try pass([PictureFrame(image: image, at: max(CMSampleBufferGetPresentationTimeStamp(sample), from))], to: 0)
                }
                guard reader.status == .completed else { throw reader.error ?? EngineError("The video could not be read to the end.") }
                try finish()
                tools.input.markAsFinished()
            }
        } catch {
            writer.cancelWriting()
            throw error
        }
        writer.endSession(atSourceTime: end - from)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? EngineError("The file could not be written.") }
    }
    /// Brightness of 32 by 18 points.
    private nonisolated static func look(of image: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return [] }
        let (width, height, row) = (CVPixelBufferGetWidthOfPlane(image, 0), CVPixelBufferGetHeightOfPlane(image, 0), CVPixelBufferGetBytesPerRowOfPlane(image, 0))
        // The high byte of 10 bits in 16.
        return (0..<18).flatMap { y in (0..<32).map { x in base.load(fromByteOffset: (y * 2 + 1) * height / 36 * row + (x * 2 + 1) * width / 64 * 2 + 1, as: UInt8.self) } }
    }

    /// shortcut: a flash counts as a cut too, and a cut between two shots of the same brightness does not, compare colours if that shows
    nonisolated static func isCut(_ a: [UInt8], _ b: [UInt8]) -> Bool { a.count == b.count && zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } > a.count * 24 }
}
