import AppKit
import AVFoundation
import Observation
import os
import SwiftUI
import UserNotifications
import VideoToolbox

/// Runs one export at a time, from a copy of the project, while the user goes on editing.
@MainActor @Observable
final class Exporter {
    enum Outcome {
        case done(ExportResult)
        /// The name of the file, and what went wrong.
        case failed(String, String)
    }
    /// The file that is being written. Unlike `progress` it does not change during an export, so menus and toolbars can read it.
    private(set) var target: URL?
    /// 0 to 1 while exporting, else nil.
    private(set) var progress: Double?
    /// "About 3 min left", once that is known.
    private(set) var left: String?
    /// How the last export ended, until the user closes it.
    var outcome: Outcome?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Where the pictures began. The sound before them says nothing about their speed.
    @ObservationIgnored private var began: (at: Date, progress: Double)?
    @ObservationIgnored var inFront: () -> Bool = { NSApplication.shared.isActive }
    @ObservationIgnored var notify: (_ title: String, _ text: String) -> Void = Exporter.post

    func start(_ editor: Editor) {
        guard task == nil, confirmExport(editor.project), let window = NSApp.keyWindow ?? NSApp.mainWindow, window.attachedSheet == nil else { return }
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: AnyView(EmptyView())))
        sheet.styleMask = [.titled]
        let panel = ExportPanel(editor: editor) { [weak self] choice in
            window.endSheet(sheet)
            if let choice { self?.ask(editor, choice) }
        }
        (sheet.contentViewController as? NSHostingController<AnyView>)?.rootView = AnyView(panel)
        window.beginSheet(sheet)
    }

    private func ask(_ editor: Editor, _ choice: ExportChoice) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [choice.preset == .master ? .quickTimeMovie : .mpeg4Movie]
        panel.nameFieldStringValue = editor.project.name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if Self.inApp { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        export(editor.project, editor.preview, choice, to: url, of: editor.file)
    }

    /// `project` is a value, so later edits, or closing it, change nothing in this export. `file` is where it is saved, for the record of exports.
    func export(_ project: Project, _ preview: Preview, _ choice: ExportChoice, to url: URL, of file: URL? = nil) {
        guard task == nil else { return }
        let start = Date.now
        (target, progress, left, began, outcome) = (url, 0, nil, nil, nil)
        task = Task {
            do {
                let result = try await preview.export(project, to: url, preset: choice.preset, format: choice.format, loudness: choice.loudness) { self.show($0) }
                // The video is there also when it cannot be noted.
                if let file { try? ExportLog.add(project, of: file, to: url, began: start) }
                finish(.done(result))
            } catch where Task.isCancelled {
                finish(nil)
            } catch {
                let reason = (error as NSError).localizedFailureReason.flatMap { error.localizedDescription.contains($0) ? nil : " " + $0 } ?? ""
                finish(.failed(url.lastPathComponent, error.localizedDescription + reason))
            }
        }
    }

    private func show(_ new: Double) {
        if new >= 0.1, began == nil { began = (.now, new) }
        // The report comes five times a second. Only what looks different is worth a redraw.
        if progress.map({ Int($0 * 100) != Int(new * 100) }) ?? true { progress = new }
        let left = began.flatMap { Self.left(from: $0.progress, to: new, after: Date.now.timeIntervalSince($0.at)) }.map(Self.text)
        if left != self.left { self.left = left }
    }

    /// Seconds to go at the speed so far. nil in the first seconds, when that is a wild guess.
    static func left(from start: Double, to now: Double, after seconds: Double) -> Double? {
        seconds >= 3 && now - start >= 0.01 ? max(0, 1 - now) * seconds / (now - start) : nil
    }

    static func text(_ left: Double) -> String {
        left < 10 ? "A few seconds left" : left < 50 ? "About \(Int((left / 10).rounded(.up)) * 10) s left"
            : left < 3570 ? "About \(max(1, Int((left / 60).rounded()))) min left" : "About \((left / 3600).formatted(.number.precision(.fractionLength(0...1)))) h left"
    }

    private func finish(_ outcome: Outcome?) {
        (target, progress, left, task, self.outcome) = (nil, nil, nil, nil, outcome)
        guard let outcome else { return }
        let (title, text) = switch outcome {
        case .done(let result): ("\(result.url.lastPathComponent) is ready", result.summary)
        case .failed(let name, let problem): ("\(name) was not exported", problem)
        }
        if inFront() { AccessibilityNotification.Announcement(title).post() } else { notify(title, text) }
    }

    func cancel() { task?.cancel() }

    // MARK: Outside the window

    /// Without an app bundle, as in tests, macOS stops a program that asks for notifications.
    private static var inApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    private static func post(_ title: String, _ text: String) {
        guard inApp else { return }
        let content = UNMutableNotificationContent()
        (content.title, content.body, content.sound) = (title, text, .default)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "export", content: content, trigger: nil))
    }

    /// Asks before quitting stops an export. True means go on.
    func confirmQuit() -> Bool {
        guard let target else { return true }
        let alert = NSAlert()
        alert.messageText = "\(target.lastPathComponent) is still being exported"
        alert.informativeText = "If you quit now, the export stops and no file is written."
        alert.addButton(withTitle: "Keep Exporting")
        alert.addButton(withTitle: "Stop and Quit")
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Cancels, and waits until the temporary files are gone, but not for a file that never answers.
    func stop() async {
        guard let task else { return }
        task.cancel()
        await withTaskGroup(of: Void.self) { group in
            let (ended, end) = AsyncStream<Never>.makeStream()
            Task { await task.value; end.finish() }
            group.addTask { for await _ in ended {} }
            group.addTask { try? await Task.sleep(for: .seconds(5)) }
            await group.next()
            group.cancelAll()
        }
    }
}

/// The running export: how far it is, how long it takes, and Cancel. Nothing while none runs.
struct ExportStatus: View {
    let exporter: Exporter

    var body: some View {
        if let target = exporter.target {
            let progress = exporter.progress ?? 0
            HStack(spacing: 6) {
                Circle().stroke(Theme.text.opacity(0.2), lineWidth: 3)
                    .overlay { Circle().trim(from: 0, to: progress).stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90)) }
                    .frame(width: 14, height: 14)
                Text("\(Int(progress * 100))%").monospacedDigit().frame(minWidth: 28, alignment: .trailing)
                if let left = exporter.left { Text(left).foregroundStyle(Theme.dim).lineLimit(1).fixedSize() }
                Button { exporter.cancel() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 22, height: 24).contentShape(.rect) }
                    .buttonStyle(.pointing).help("Cancel export").accessibilityLabel("Cancel export")
            }
            .padding(.leading, 8).frame(height: 24)
            .background(Theme.header, in: .rect(cornerRadius: 4))
            .help("Exporting \(target.lastPathComponent)")
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Exporting \(target.lastPathComponent)")
        }
    }
}

/// How the export ended. A success goes away by itself once it had time to be read, a failure stays.
struct ExportOutcome: View {
    let exporter: Exporter
    @Environment(\.appearsActive) private var active
    @State private var hovering = false

    var body: some View {
        if let outcome = exporter.outcome {
            HStack(alignment: .top, spacing: 10) {
                switch outcome {
                case .done(let result):
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 16)).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 6) {
                        title("\(result.url.lastPathComponent) is ready")
                        Text(result.summary).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result.url]); exporter.outcome = nil }.buttonStyle(.small).padding(.top, 2)
                    }
                    .task(id: active && !hovering) {
                        guard active, !hovering else { return }
                        do { try await Task.sleep(for: .seconds(15)); exporter.outcome = nil } catch {}
                    }
                case .failed(let name, let problem):
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 16)).foregroundStyle(Theme.warn)
                    VStack(alignment: .leading, spacing: 6) {
                        title("\(name) was not exported")
                        Text(problem).foregroundStyle(Theme.dim).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Button { exporter.outcome = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 22, height: 22).contentShape(.rect) }
                    .buttonStyle(.pointing).help("Close").accessibilityLabel("Close")
            }
            .padding(12).frame(width: 320)
            .background { RoundedRectangle(cornerRadius: 8).fill(Theme.header).shadow(color: Theme.shadow, radius: 12, y: 4) }
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.text.opacity(0.13)) }
            .onHover { hovering = $0 }
            .font(.system(size: 12)).foregroundStyle(Theme.text)
        }
    }

    private func title(_ text: String) -> some View { Text(text).fontWeight(.semibold).lineLimit(2).truncationMode(.middle) }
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
        for media in project.voiced {
            do { try await voice.make(media) } catch where !Task.isCancelled { throw EngineError("The voice in \(media.name) could not be cleaned. \(error.localizedDescription)") }
        }
        try await pictures.finish(project.pictureParts())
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
