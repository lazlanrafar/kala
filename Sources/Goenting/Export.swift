import AppKit
import AVFoundation
import Observation
import os
import SwiftUI
import VideoToolbox

@MainActor @Observable
final class Exporter {
    /// 0 to 1 while exporting, else nil.
    private(set) var progress: Double?
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ editor: Editor) {
        guard task == nil, confirmExport(editor.project), let window = NSApp.keyWindow ?? NSApp.mainWindow, window.attachedSheet == nil else { return }
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: AnyView(EmptyView())))
        sheet.styleMask = [.titled]
        let panel = ExportPanel(editor: editor) { [weak self] choice in
            window.endSheet(sheet)
            if let choice { self?.export(editor, choice) }
        }
        (sheet.contentViewController as? NSHostingController<AnyView>)?.rootView = AnyView(panel)
        window.beginSheet(sheet)
    }

    private func export(_ editor: Editor, _ choice: ExportChoice) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [choice.preset == .master ? .quickTimeMovie : .mpeg4Movie]
        panel.nameFieldStringValue = editor.project.name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        progress = 0
        task = Task {
            var result: ExportResult?
            do {
                result = try await editor.preview.export(editor.project, to: url, preset: choice.preset, format: choice.format, loudness: choice.loudness) { self.progress = $0 }
            } catch where Task.isCancelled {
            } catch {
                editor.alert = "Export failed: \(error.localizedDescription)"
            }
            progress = nil
            task = nil
            if let result { report(result) }
        }
    }

    private func report(_ result: ExportResult) {
        let alert = NSAlert()
        alert.messageText = "\(result.url.lastPathComponent) is ready"
        alert.informativeText = result.summary
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "Done")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([result.url]) }
    }

    func cancel() { task?.cancel() }
}

enum ExportFormat: CaseIterable {
    /// 10-bit HEVC. Dark grades do not band.
    case hevc10
    /// 8-bit H.264, for old players.
    case h264
}

/// Numbers from the published limits of the platforms, see research_notes, production_standards.md.
enum ExportPreset: String, CaseIterable, Identifiable {
    case youtube, youtube4K, vertical, master
    var id: String { rawValue }

    var name: String {
        switch self {
        case .youtube: "YouTube 1080p"
        case .youtube4K: "YouTube 4K"
        case .vertical: "TikTok, Reels, Shorts"
        case .master: "Master (ProRes 422 HQ)"
        }
    }
    var format: ExportFormat { self == .vertical ? .h264 : .hevc10 }
    var scale: Double { self == .youtube4K ? 2 : 1 }
    /// Bits per second. ProRes decides for itself: 220 Mbps for 1080p at 29.97 fps.
    func videoBits(_ project: Project) -> Double {
        let fast = project.rate.nominal > 30
        switch self {
        case .youtube: return fast ? 24e6 : 16e6
        case .youtube4K: return fast ? 68e6 : 45e6
        case .vertical: return 12e6
        case .master: return 220e6 * project.ratio.size.width * project.ratio.size.height / 2_073_600 * project.rate.fps / 29.97
        }
    }
    var audioBits: Int {
        switch self {
        // YouTube asks for 384, but Apple's encoder stops at 320 for stereo.
        case .youtube, .youtube4K: 320_000
        case .vertical: 128_000
        case .master: 48000 * 24 * 2
        }
    }
    func bytes(_ project: Project) -> Double { (videoBits(project) + Double(audioBits)) / 8 * project.rate.time(project.duration).seconds }

    /// What a platform will not accept.
    func warnings(_ project: Project) -> [String] {
        guard self == .vertical else { return [] }
        let seconds = project.rate.time(project.duration).seconds
        var result: [String] = []
        if project.ratio != .vertical { result.append("The project is \(project.ratio.rawValue), not 9:16. It will play with bars.") }
        if seconds < 3 { result.append("Reels must be at least 3 seconds long.") }
        if bytes(project) > 300e6 { result.append("Over 300 MB. Instagram Reels only accepts up to about \(Int(300e6 * 8 / (videoBits(project) + Double(audioBits)) / 60)) minutes at this quality.") }
        if seconds > 180 { result.append("Longer than 3 minutes, so YouTube will not treat it as a Short.") }
        if seconds > 600 { result.append("Longer than 10 minutes, the limit of TikTok.") }
        if seconds > 900 { result.append("Longer than 15 minutes, the limit of Reels.") }
        return result
    }
}

struct ExportResult: Sendable {
    var url: URL
    var bytes: Int
    /// Measured on the finished file. nil without sound.
    var loudness, truePeak: Double?
    /// The most the limiter took away, in dB.
    var limited = 0.0

    var summary: String {
        var lines = [Int64(bytes).formatted(.byteCount(style: .file))]
        if let loudness { lines.append(String(format: "Loudness %.1f LUFS", loudness) + (truePeak.map { String(format: ", true peak %.1f dBTP", $0) } ?? "")) }
        else { lines.append(truePeak == nil ? "No sound" : "Too short or too quiet to measure its loudness") }
        if limited > 6 { lines.append(String(format: "The limiter had to take away %.0f dB. Lower the loudest sounds for a cleaner mix.", limited)) }
        return lines.joined(separator: "\n")
    }
}

extension Preview {
    /// Writes the video. The target file is only replaced after the export has succeeded.
    /// `loudness` brings the sound to -14 LUFS with peaks under -1 dBTP. A master is never changed.
    @discardableResult
    func export(_ project: Project, to url: URL, preset: ExportPreset = .youtube, format: ExportFormat? = nil, loudness: Bool = true,
                progress: @escaping @MainActor (Double) -> Void) async throws -> ExportResult {
        // Else the Mac sleeps in the middle of a long export, and naps when another app covers this one.
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Export")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let timing = Timing(project)
        guard timing.duration > 0 else { throw EngineError("The timeline is empty.") }
        func file(_ url: URL) -> (any NSObjectProtocol)? { try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier }
        if let old = file(url), project.media.contains(where: { file($0.url)?.isEqual(old) == true }) {
            throw EngineError("\(url.lastPathComponent) is a source of this project, and the export would replace it. Choose another name.")
        }
        let cut = try await Task.detached { try await Cut(timing, known: [:]) }.value
        guard cut.missing.isEmpty else {
            throw EngineError("Export needs these files, but cannot read them: " + cut.missing.joined(separator: ", "))
        }
        if let problem = project.lutProblems.first { throw EngineError(problem) }
        // Waiting for a stream ends when the export is cancelled, waiting for the listener would not.
        let (listening, listened) = AsyncStream<Never>.makeStream()
        Task { for file in project.soundFiles { _ = await Hearing.shared.of(file) }; listened.finish() }
        for await _ in listening {}
        try Task.checkCancellation()

        let files = FileManager.default, work = files.temporaryDirectory.appending(path: "export-" + UUID().uuidString)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        var master: Master?
        if !cut.composition.tracks(withMediaType: .audio).isEmpty {
            let mix = SendableBox(cut.visuals(project).1), seconds = project.rate.time(project.duration).seconds
            // In whole percent, in order, and all before this function goes on.
            let shown = OSAllocatedUnfairLock(initialState: 0)
            let show: @Sendable (Double) -> Void = { percent in
                let percent = min(Int(percent), 10)
                if shown.withLock({ let new = percent > $0; $0 = max($0, percent); return new }) { DispatchQueue.main.async { MainActor.assumeIsolated { progress(Double(percent) / 100) } } }
            }
            master = try await offThreads { stopped in
                let master = try Master(cut, mix.value, seconds: seconds, folder: work, stopped: stopped) { show($0 * 6) }
                if loudness, preset != .master { try master.normalize(bitRate: preset.audioBits, folder: work, stopped: stopped) { show(6 + $0 * 4) } }
                return master
            }
        }
        progress(0.1)

        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? files.removeItem(at: folder) }
        let temporary = folder.appending(path: preset == .master ? "export.mov" : "export.mp4")
        try await FileExport(cut, project, master, to: temporary, preset, format ?? preset.format).run { progress(0.1 + $0 * 0.89) }
        try Task.checkCancellation()

        var result = ExportResult(url: url, bytes: 0, limited: master?.limited ?? 0)
        let asset = AVURLAsset(url: temporary)
        if let track = try await asset.loadTracks(withMediaType: .audio).first {
            let meter = try await offThreads { stopped in
                var meter = LoudnessMeter()
                try readSamples(asset, [track], stopped: stopped) { meter.add($0) }
                return SendableBox(meter)
            }.value
            (result.loudness, result.truePeak) = (meter.integrated, meter.truePeak)
        }
        result.bytes = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        _ = try files.replaceItemAt(url, withItemAt: temporary)
        progress(1)
        return result
    }
}

private struct SendableBox<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }

/// One export with a reader and a writer. An export session cannot write 10-bit Rec.709, nor set bitrates.
///
/// Reader, writer and their outputs are only used, cancelled and let go on `queue`. Cancelling a reader while another thread
/// waits for its next frame crashes inside AVFoundation now and then.
private final class FileExport: @unchecked Sendable {
    private var reader: AVAssetReader!
    private var writer: AVAssetWriter!
    private var pumps: [(input: AVAssetWriterInput, next: () -> CMSampleBuffer?, open: Bool)] = []
    private let end: CMTime
    private let queue = DispatchQueue(label: "export")
    private let written = OSAllocatedUnfairLock(initialState: CMTime.zero)
    private let cancelled = OSAllocatedUnfairLock(initialState: false), stuck = OSAllocatedUnfairLock(initialState: false)
    private let done = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)

    init(_ cut: Cut, _ project: Project, _ master: Master?, to url: URL, _ preset: ExportPreset, _ format: ExportFormat) throws {
        end = project.rate.time(project.duration)
        reader = try AVAssetReader(asset: cut.composition)
        writer = try AVAssetWriter(outputURL: url, fileType: preset == .master ? .mov : .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: cut.composition.tracks(withMediaType: .video),
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
        output.videoComposition = cut.picture(project, scale: preset.scale)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw EngineError("macOS cannot export this timeline.") }
        reader.add(output)
        var video: [String: Any] = [
            AVVideoCodecKey: preset == .master ? AVVideoCodecType.proRes422HQ : format == .hevc10 ? .hevc : .h264,
            AVVideoWidthKey: Int(project.ratio.size.width * preset.scale), AVVideoHeightKey: Int(project.ratio.size.height * preset.scale),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        if preset != .master {
            let options: [String: Any] = [
                AVVideoProfileLevelKey: format == .hevc10 ? kVTProfileLevel_HEVC_Main10_AutoLevel : AVVideoProfileLevelH264HighAutoLevel as Any,
                AVVideoAverageBitRateKey: Int(preset.videoBits(project)), AVVideoExpectedSourceFrameRateKey: project.rate.nominal,
                // YouTube asks for closed groups of half a second.
                AVVideoMaxKeyFrameIntervalKey: project.rate.nominal / 2, AVVideoMaxKeyFrameIntervalDurationKey: 0.5, kVTCompressionPropertyKey_AllowOpenGOP as String: false,
            ]
            video[AVVideoCompressionPropertiesKey] = options
        }
        try add(.video, video) { [written] in
            let sample = output.copyNextSampleBuffer()
            if let sample { let time = CMSampleBufferGetPresentationTimeStamp(sample); written.withLock { $0 = time } }
            return sample
        }
        if let master {
            let chunks = Master.Chunks(master)
            try add(.audio, preset == .master
                ? [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24,
                   AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
                : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: preset.audioBits]) {
                let at = chunks.frame
                return chunks.next().flatMap { stereoSample($0, at: at) }
            }
        }
    }

    private func add(_ type: AVMediaType, _ settings: [String: Any], _ next: @escaping () -> CMSampleBuffer?) throws {
        guard writer.canApply(outputSettings: settings, forMediaType: type) else { throw EngineError("This Mac cannot encode this format.") }
        let input = AVAssetWriterInput(mediaType: type, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw EngineError("macOS cannot export this timeline.") }
        writer.add(input)
        pumps.append((input, next, true))
    }

    func run(_ progress: @escaping @MainActor (Double) -> Void) async throws {
        let watch = Task { [self] in
            var last = CMTime.zero, still = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                let now = written.withLock { $0 }
                await progress(min(now.seconds / end.seconds, 1))
                (last, still) = (now, now == last ? still + 1 : 0)
                // A stuck decoder never answers and holds the queue. Two minutes without a frame ends the wait for it.
                if still > 600 { stuck.withLock { $0 = true }; return finish() }
                // A failed writer never asks for data again.
                if still > 5 { queue.async { [self] in if writer?.status == .failed { finish() } } }
            }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { next in
                done.withLock { $0 = next }
                queue.async { [self] in
                    guard writer.startWriting(), reader.startReading() else { return finish() }
                    writer.startSession(atSourceTime: .zero)
                    for i in pumps.indices { pumps[i].input.requestMediaDataWhenReady(on: queue) { [self] in pump(i) } }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            queue.async { [self] in finish() }
        }
        watch.cancel()
        await watch.value
        if stuck.withLock({ $0 }) {
            // The queue is still held. Everything is closed when it is free again.
            queue.async { [self] in abandon() }
            throw EngineError("The export stopped because a file could not be read any further.")
        }
        try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                let stopped = cancelled.withLock { $0 }
                guard !stopped, reader.status == .completed, writer.status == .writing, !pumps.contains(where: \.open) else {
                    let error = writer.error ?? reader.error ?? EngineError("The export stopped before the end.")
                    abandon()
                    return next.resume(throwing: stopped ? CancellationError() : error)
                }
                writer.endSession(atSourceTime: end)
                writer.finishWriting { [self] in
                    queue.async { [self] in
                        let error = writer.status == .completed ? nil : writer.error ?? EngineError("The export could not be saved.")
                        close()
                        if let error { next.resume(throwing: error) } else { next.resume() }
                    }
                }
            }
        }
    }

    private func pump(_ i: Int) {
        while pumps.indices.contains(i), pumps[i].open, pumps[i].input.isReadyForMoreMediaData {
            if !cancelled.withLock({ $0 }), let sample = autoreleasepool(invoking: pumps[i].next), pumps[i].input.append(sample) { continue }
            pumps[i].open = false
            pumps[i].input.markAsFinished()
            if !pumps.contains(where: \.open) { finish() }
        }
    }

    private func abandon() {
        if reader.status == .reading { reader.cancelReading() }
        if writer.status == .writing { writer.cancelWriting() }
        close()
    }

    private func close() { (pumps, reader, writer) = ([], nil, nil) }

    private func finish() { done.withLock { let next = $0; $0 = nil; return next }?.resume() }
}

private let stereo = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: true)!

/// 48 kHz stereo floats for a writer, `frame` samples into the file.
func stereoSample(_ data: [Float], at frame: Int) -> CMSampleBuffer? {
    var block: CMBlockBuffer?, sample: CMSampleBuffer?
    let bytes = data.count * 4
    guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                             offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
          CMBlockBufferReplaceDataBytes(with: data, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) == noErr else { return nil }
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: stereo.formatDescription, sampleCount: data.count / 2,
                                                         presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: 48000), packetDescriptions: nil, sampleBufferOut: &sample)
    return sample
}
