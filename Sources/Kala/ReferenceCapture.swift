import Accelerate
import AppKit
import ScreenCaptureKit
import SwiftUI
import Vision

// A reference that plays in the user's own browser. macOS lets the user choose one window. The app sees only that window, and hears the browser it belongs to, all its tabs included.
// Nothing is recorded: pictures and sound are measured as they pass, and only numbers and small contact sheets stay.

/// Finds the moving picture inside a window.
struct PictureFinder {
    private var low: [Float] = [], high: [Float] = [], sum: [Float] = []
    private(set) var width = 0, height = 0, frames = 0

    /// `luma` is the whole window, 0 to 1.
    mutating func add(_ luma: [Float], _ w: Int, _ h: Int) {
        if (w, h) != (width, height) { (low, high, sum, width, height, frames) = (luma, luma, luma, w, h, 1); return }
        (low, high, sum) = (vDSP.minimum(low, luma), vDSP.maximum(high, luma), vDSP.add(sum, luma))
        frames += 1
    }

    /// The largest moving part with straight edges, in shares of the window from the top left.
    var picture: CGRect? {
        guard frames > 3 else { return nil }
        let cell = 8, columns = width / cell, rows = height / cell, moved = vDSP.subtract(high, low)
        // A page draws the same pixels again and again. Even a calm video does not.
        var strength = [Float](repeating: 0, count: columns * rows)
        for y in 0..<rows { for x in 0..<columns {
            for line in 0..<cell { strength[y * columns + x] += vDSP.mean(moved[((y * cell + line) * width + x * cell)..<((y * cell + line) * width + (x + 1) * cell)]) }
            strength[y * columns + x] /= Float(cell)
        } }
        let strong = strength.filter { $0 > 0.008 }.sorted()
        guard !strong.isEmpty else { return nil }
        // A glow around the player moves too, but much less than the picture.
        let least = max(0.008, 0.12 * strong[strong.count / 2])
        var seen = strength.map { $0 <= least }, best: (count: Int, box: (x: Range<Int>, y: Range<Int>)) = (0, (0..<0, 0..<0))
        for start in seen.indices where !seen[start] {
            var queue = [start], count = 0, x0 = columns, x1 = 0, y0 = rows, y1 = 0
            seen[start] = true
            while let c = queue.popLast() {
                let x = c % columns, y = c / columns
                (count, x0, x1, y0, y1) = (count + 1, min(x0, x), max(x1, x), min(y0, y), max(y1, y))
                // Still patches inside a picture, such as a wall, are bridged.
                for ny in max(0, y - 2)...min(rows - 1, y + 2) { for nx in max(0, x - 2)...min(columns - 1, x + 2) where !seen[ny * columns + nx] { seen[ny * columns + nx] = true; queue.append(ny * columns + nx) } }
            }
            if count > best.count { best = (count, (x0..<(x1 + 1), y0..<(y1 + 1))) }
        }
        var box = best.box
        func share(_ xs: Range<Int>, _ ys: Range<Int>) -> Double {
            var n = 0
            for y in ys { for x in xs where strength[y * columns + x] > least { n += 1 } }
            return Double(n) / Double(max(xs.count * ys.count, 1))
        }
        while box.x.count > 4, share(box.x.lowerBound..<(box.x.lowerBound + 1), box.y) < 0.3 { box.x = (box.x.lowerBound + 1)..<box.x.upperBound }
        while box.x.count > 4, share((box.x.upperBound - 1)..<box.x.upperBound, box.y) < 0.3 { box.x = box.x.lowerBound..<(box.x.upperBound - 1) }
        while box.y.count > 4, share(box.x, box.y.lowerBound..<(box.y.lowerBound + 1)) < 0.3 { box.y = (box.y.lowerBound + 1)..<box.y.upperBound }
        while box.y.count > 4, share(box.x, (box.y.upperBound - 1)..<box.y.upperBound) < 0.3 { box.y = box.y.lowerBound..<(box.y.upperBound - 1) }
        guard box.x.count > 10, box.y.count > 8 else { return nil }

        // To the pixel: the line near each side where the picture ends along most of its length.
        let mean = vDSP.divide(sum, Float(frames))
        let xs = (box.x.lowerBound * cell)..<(box.x.upperBound * cell), ys = (box.y.lowerBound * cell)..<(box.y.upperBound * cell)
        func edge(_ at: Int, _ limit: Int, _ other: Range<Int>, vertical: Bool) -> Int {
            var best = (share: 0.55, at: at)
            for i in max(1, at - 14)...min(limit - 1, at + 14) {
                var hits = 0.0, n = 0.0
                for j in stride(from: other.lowerBound, to: other.upperBound, by: 3) {
                    let a = vertical ? j * width + i - 1 : (i - 1) * width + j, b = vertical ? j * width + i : i * width + j
                    n += 1
                    // On one side something moves, on the other nothing does, or the mean picture jumps.
                    if abs(mean[a] - mean[b]) > 0.04 || (moved[a] > least) != (moved[b] > least) { hits += 1 }
                }
                if hits / n > best.share { best = (hits / n, i) }
            }
            return best.at
        }
        let left = edge(xs.lowerBound, width, ys, vertical: true), right = edge(xs.upperBound, width, ys, vertical: true)
        let top = edge(ys.lowerBound, height, xs, vertical: false), bottom = edge(ys.upperBound, height, xs, vertical: false)
        guard right - left > 60, bottom - top > 50 else { return nil }
        return CGRect(x: Double(left) / Double(width), y: Double(top) / Double(height), width: Double(right - left) / Double(width), height: Double(bottom - top) / Double(height))
    }
}

/// Measures pictures and sound that come from a screen, and turns the clock of the screen into the time of the video.
/// Used from one queue at a time.
final class CaptureMeter {
    struct Status { var seconds = 0.0, cuts = 0, paused = false, heard = false, black = false }
    /// The picture inside the window, in shares from the top left.
    let part: CGRect
    /// How fast the user plays the video.
    let speed: Double
    private let frames = FrameMeter(), sound: SoundMeter
    private var pictures: [(time: Double, jpeg: Data)] = []
    private var start: Double?, now = 0.0
    /// Seconds that do not belong to the video: pauses, loading and what the user leaves out.
    private var out = 0.0
    private(set) var pauses = 0.0, skipped = 0.0, gaps = 0.0
    private var changed = 0.0, heard = 0.0, blackSince: Double?
    private var paused = false, skipping: Double?
    private var last: Picture?, lastFrame = 0.0
    /// Silence waits for the next movement or sound. If none comes, it belongs to a pause.
    private var waiting: [(samples: [Float], at: Double)] = []
    private var position = 0, everHeard = false, roughCuts = 0
    private var nextPicture = 0.0, nextSharp = 0.0

    init(part: CGRect, speed: Double) { (self.part, self.speed, sound) = (part, speed, SoundMeter(channels: 2, speed: speed)) }

    private func time(_ host: Double) -> Double { max(0, host - (start ?? host) - out) * speed }

    var status: Status {
        Status(seconds: time(paused ? max(changed, heard) : skipping ?? now), cuts: roughCuts, paused: paused, heard: everHeard, black: blackSince.map { now - $0 > 6 && now - heard < 1 } ?? false)
    }

    /// Any sign of life of the stream. A long gap means that frames were lost.
    func tick(_ host: Double) {
        // The video starts with its first movement or sound, not when the user presses the button here.
        guard start != nil else { return }
        if host - lastFrame > 0.12, !paused, skipping == nil { gaps += host - lastFrame }
        (now, lastFrame) = (max(now, host), host)
        guard skipping == nil, !paused, host - max(changed, heard) >= 2 else { return }
        (paused, waiting) = (true, [])
    }

    private func resume(_ host: Double) {
        if start == nil { (start, now, changed, heard, lastFrame) = (host, host, host, host, host) }
        guard paused else { return }
        // One frame stays, so that what follows does not fall on the last frame before the pause.
        let length = max(0, host - max(changed, heard) - 1 / 30.0)
        (out, pauses, paused) = (out + length, pauses + length, false)
    }

    func frame(_ buffer: CVPixelBuffer, at host: Double) {
        tick(host)
        guard skipping == nil else { return }
        let w = Double(CVPixelBufferGetWidth(buffer)), h = Double(CVPixelBufferGetHeight(buffer))
        let box = CGRect(x: part.minX * w, y: part.minY * h, width: part.width * w, height: part.height * h).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard box.width > 32, box.height > 32, var small = MediaAnalysis.small(buffer, 0, part: box) else { return }
        Self.decode(&small)
        let first = last == nil, change = last.map { Self.change($0, small) } ?? 1
        if small.rgba.max()! > 14 { blackSince = nil } else if blackSince == nil { blackSince = host }
        if first { last = small }
        if start == nil, first || change <= 0.0015 { return }
        // A spinner over a still picture is less than this, so loading counts as a pause.
        if change > 0.0015 {
            resume(host)
            (changed, last) = (host, small)
            flush()
        }
        guard !paused else { return }
        if change > 0.06, !first { roughCuts += 1 }
        let t = time(host)
        // A picture that stands still is counted by what comes after it.
        if change > 0.0015 { frames.add(small, at: t) }
        if t >= nextSharp { nextSharp = t + 0.2; frames.add(sharpness: MediaAnalysis.sharpness(buffer, part: box), at: t) }
        if t >= nextPicture, let image = Self.image(buffer, box) {
            nextPicture = t + (t < 8 ? 0.5 : 1)
            frames.add(words: FrameMeter.words(VNImageRequestHandler(cgImage: image), at: t))
            // As JPEG, since a long video has many of them.
            if let sheet = contactSheet([(image, "")], columns: 1, width: image.width > image.height ? 320 : 180) { pictures.append((t, sheet)) }
        }
    }

    func sound(_ samples: [Float], at host: Double) {
        tick(host)
        guard skipping == nil else { return }
        // Sound can come first, for example under a still title.
        let loud = vDSP.maximumMagnitude(samples) > 0.0003
        if loud {
            resume(host)
            (heard, everHeard) = (max(heard, host), true)
            flush()
        }
        if paused || start == nil { return }
        if !loud { return waiting.append((samples, host)) }
        flush()
        write(samples, host)
    }

    private func flush() {
        let held = waiting
        waiting = []
        for (samples, host) in held { write(samples, host) }
    }

    /// Puts sound where it belongs in time. Late starts and small gaps become silence.
    private func write(_ samples: [Float], _ host: Double) {
        let wanted = Int(time(host) / speed * 48000), count = samples.count / 2
        if wanted - position > 480 { sound.add([Float](repeating: 0, count: (wanted - position) * 2)); position = wanted }
        let late = max(0, position - wanted - 480)
        guard late < count else { return }
        sound.add(Array(samples[(late * 2)...]))
        position += count - late
    }

    /// The user leaves something out, for example an ad.
    func skip(_ on: Bool, at host: Double) {
        if on, skipping == nil {
            resume(host)
            (skipping, waiting) = (host, [])
        } else if !on, let from = skipping {
            (out, skipped, skipping) = (out + host - from, skipped + host - from, nil)
            (changed, heard, lastFrame, last) = (host, host, host, nil)
            frames.jump()
        }
    }

    /// The window changed, so the next picture does not follow the last one.
    func jump() { frames.jump(); last = nil }

    func finish(at host: Double) -> (analysis: MediaAnalysis, pictures: [(time: Double, image: CGImage)])? {
        skip(false, at: host)
        flush()
        let seconds = status.seconds
        guard seconds >= 3, let picture = frames.profile(until: seconds) else { return nil }
        let images = pictures.compactMap { p in
            CGImageSourceCreateWithData(p.jpeg as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.map { (time: p.time, image: $0) }
        }
        return (MediaAnalysis(seconds: seconds, aspect: picture.aspect, picture: picture, sound: everHeard ? sound.profile() : nil), images)
    }

    /// Browsers and players convert Rec.709 video to the screen with the 1.96 gamma macOS uses, and the capture is sRGB.
    /// This turns it back into code values, as read from files.
    static let code: [UInt8] = (0...255).map { i in
        let v = Double(i) / 255, light = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        return UInt8((pow(light, 1 / 1.961) * 255).rounded())
    }

    /// The table for all three channels. The unused fourth becomes 0.
    private static func decode(_ p: inout Picture) {
        let zero = [UInt8](repeating: 0, count: 256)
        p.rgba.withUnsafeMutableBytes { bytes in
            var image = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(p.height), width: vImagePixelCount(p.width), rowBytes: p.width * 4)
            _ = vImageTableLookUp_ARGB8888(&image, &image, code, code, code, zero, vImage_Flags(kvImageNoFlags))
        }
    }

    private static func change(_ a: Picture, _ b: Picture) -> Float {
        guard a.rgba.count == b.rgba.count else { return 1 }
        return vDSP.meanMagnitude(vDSP.subtract(vDSP.integerToFloatingPoint(a.rgba, floatingPointType: Float.self), vDSP.integerToFloatingPoint(b.rgba, floatingPointType: Float.self))) / 255 * 4 / 3
    }

    /// A copy of part of a window picture.
    static func image(_ buffer: CVPixelBuffer, _ box: CGRect? = nil) -> CGImage? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let box = box ?? CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)), row = CVPixelBufferGetBytesPerRow(buffer)
        return CGContext(data: CVPixelBufferGetBaseAddress(buffer)! + Int(box.minY) * row + Int(box.minX) * 4, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: row,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
    }
}

/// The stream of one window. Pictures and sound arrive on one queue, so nothing is measured twice at a time.
private final class WindowStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "reference.window", qos: .userInitiated)
    // Used on `queue` only.
    var finder: PictureFinder? = PictureFinder()
    var meter: CaptureMeter?
    var latest: CVPixelBuffer?
    var size = CGSize.zero, resized = false, looked = 0.0, begun = 0.0, loud = 0.0
    var onStop: (@Sendable () -> Void)?
    private var stream: SCStream?

    func start(_ filter: SCContentFilter, ownSound: Bool) async throws {
        let settings = SCStreamConfiguration(), scale = min(1600 / max(filter.contentRect.width, 1), Double(filter.pointPixelScale))
        (settings.width, settings.height) = (Int(filter.contentRect.width * scale), Int(filter.contentRect.height * scale))
        settings.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        settings.queueDepth = 8
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.captureDynamicRange = .SDR
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        settings.capturesAudio = true
        settings.excludesCurrentProcessAudio = !ownSound
        (settings.sampleRate, settings.channelCount) = (48000, 2)
        let stream = SCStream(filter: filter, configuration: settings, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() { stream?.stopCapture { _ in }; stream = nil }
    func stream(_ stream: SCStream, didStopWithError error: any Error) { onStop?() }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let host = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        if type == .audio { return hear(sample, host) }
        guard type == .screen, let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = (info[.status] as? Int).flatMap(SCFrameStatus.init) else { return }
        guard status == .complete || status == .started, let buffer = CMSampleBufferGetImageBuffer(sample) else { meter?.tick(host); return }
        if let rect = (info[.contentRect] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) {
            if size != .zero, abs(rect.width - size.width) > 1 || abs(rect.height - size.height) > 1 { resized = true }
            size = rect.size
        }
        latest = buffer
        if begun == 0 { begun = host }
        if resized { meter?.jump(); return }
        meter?.frame(buffer, at: host)
        if finder != nil, host - looked > 0.09 {
            looked = host
            let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
            finder!.add(Self.green(buffer), w / 2, h / 2)
        }
    }

    /// Half-size green channel, which stands for brightness well enough to find edges.
    private static func green(_ buffer: CVPixelBuffer) -> [Float] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let w = CVPixelBufferGetWidth(buffer) / 2, h = CVPixelBufferGetHeight(buffer) / 2, row = CVPixelBufferGetBytesPerRow(buffer)
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        var result = [Float](repeating: 0, count: w * h)
        result.withUnsafeMutableBufferPointer { out in for y in 0..<h { vDSP_vfltu8(base + y * 2 * row + 1, 8, out.baseAddress! + y * w, 1, vDSP_Length(w)) } }
        return vDSP.divide(result, 255)
    }

    private func hear(_ sample: CMSampleBuffer, _ host: Double) {
        try? sample.withAudioBufferList { list, _ in
            let parts = list.compactMap { b in b.mData.map { UnsafeBufferPointer(start: $0.assumingMemoryBound(to: Float.self), count: Int(b.mDataByteSize) / 4) } }
            guard let left = parts.first else { return }
            // Two separate channels, or one buffer that already holds both.
            var both = [Float](repeating: 0, count: parts.count > 1 ? left.count * 2 : left.count)
            if parts.count > 1 { for i in left.indices { both[i * 2] = left[i]; both[i * 2 + 1] = parts[1][i] } } else { both = Array(left) }
            if vDSP.maximumMagnitude(both) > 0.0003 { loud = host }
            meter?.sound(both, at: host)
        }
    }
}

/// Takes the user from choosing a window to a finished reference.
@MainActor @Observable
final class ReferenceCapture: NSObject, SCContentSharingPickerObserver {
    enum Phase { case choosing, finding, ready, measuring }
    private(set) var phase = Phase.choosing
    /// The window as it looks now, for the user to check the frame.
    private(set) var image: CGImage?
    var part = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
    private(set) var found = false
    var speed = 1.0
    private(set) var status = CaptureMeter.Status()
    private(set) var skipping = false
    /// What is in the way, in words for the user.
    private(set) var note: String?
    /// Why it ended before the user pressed Done.
    @ObservationIgnored private var early: String?

    @ObservationIgnored private let source: URL?
    @ObservationIgnored private let stream = WindowStream()
    @ObservationIgnored private var chosen: CheckedContinuation<SCContentFilter, any Error>?
    @ObservationIgnored private var done: CheckedContinuation<Void, any Error>?
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var title = ""

    init(source: URL?) { self.source = source }

    /// `window` is for tests, which look at a window of their own.
    func run(window: SCContentFilter? = nil, automatic: Double? = nil) async throws -> Reference {
        defer { close() }
        let filter: SCContentFilter
        if let window { filter = window } else {
            filter = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { chosen = $0; pick() }
            } onCancel: { Task { @MainActor in self.choose(.failure(CancellationError())) } }
        }
        title = filter.includedWindows.first?.title ?? ""
        stream.onStop = { [weak self] in Task { @MainActor in self?.ended() } }
        do { try await stream.start(filter, ownSound: window != nil) } catch { throw AgentError("macOS did not let the window be read: \(error.localizedDescription)") }
        phase = .finding
        if window == nil { show() }
        let watch = Task { [weak self] in while !Task.isCancelled, let self { self.look(automatic); try? await Task.sleep(for: .milliseconds(200)) } }
        defer { watch.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done = $0; if cancelled { finish(CancellationError()) } }
        } onCancel: { Task { @MainActor in self.finish(CancellationError()) } }

        let stream = stream, speed = speed
        let result = await withCheckedContinuation { back in
            stream.queue.async {
                let meter = stream.meter, r = meter?.finish(at: CMClockGetTime(CMClockGetHostTimeClock()).seconds)
                stream.meter = nil
                nonisolated(unsafe) let all = (r?.analysis, r?.pictures ?? [], [meter?.pauses ?? 0, meter?.skipped ?? 0, meter?.gaps ?? 0])
                back.resume(returning: all)
            }
        }
        guard let analysis = result.0, let style = StyleProfile(analysis) else { throw AgentError("Too little of the video was seen. Let it play for a few seconds at least.") }
        var notes = ["Measured from the screen while it played, so cut times are exact to about \(speed > 1 ? "a tenth" : "a twentieth") of a second, less when the Mac is busy, and colours to about 2%."]
        if analysis.sound == nil { notes.append("No sound was heard, so loudness, speech, music and tempo are not known.") }
        else { notes.append("Loudness is as the page played it. Its volume control and the site's own levelling change it, so do not match the timeline to it.") }
        if let early { notes.append(early) }
        if speed != 1 { notes.append("It played at \(speed.formatted())x. Times and tempo are converted. Speech and music are recognised less well at that speed.") }
        if result.2[0] > 1 { notes.append("\(Int(result.2[0].rounded())) s without movement and sound were taken as pauses or loading and left out.") }
        if result.2[1] > 0.5 { notes.append("The user left out \(Int(result.2[1].rounded())) s.") }
        if result.2[2] > max(1, analysis.seconds * 0.02) { notes.append("The Mac was too busy for \(result.2[2].formatted(.number.precision(.fractionLength(1)))) s, so some cuts may be missing.") }
        if NSScreen.screens.contains(where: { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.5 }) { notes.append("If the video was HDR, its colours were measured in the SDR version of the screen.") }
        let name = title.isEmpty ? source?.host() ?? "Browser window" : String(title.prefix(100))
        return Reference(name, source?.absoluteString ?? name, style, result.1, missing: notes)
    }

    // MARK: Choosing

    private func pick() {
        let picker = SCContentSharingPicker.shared
        var settings = SCContentSharingPickerConfiguration()
        settings.allowedPickerModes = .singleWindow
        settings.allowsChangingSelectedContent = false
        settings.excludedBundleIDs = [Bundle.main.bundleIdentifier].compactMap(\.self)
        picker.defaultConfiguration = settings
        picker.add(self)
        picker.isActive = true
        picker.present(using: .window)
    }

    private func choose(_ result: Result<SCContentFilter, any Error>) {
        SCContentSharingPicker.shared.remove(self)
        chosen?.resume(with: result)
        chosen = nil
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        nonisolated(unsafe) let filter = filter
        Task { @MainActor in self.choose(.success(filter)) }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) { Task { @MainActor in self.choose(.failure(CancellationError())) } }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        let text = error.localizedDescription
        Task { @MainActor in self.choose(.failure(AgentError("The window picker of macOS could not be opened: \(text)"))) }
    }

    // MARK: Watching

    private func look(_ automatic: Double?) {
        let stream = stream, measuring = phase == .measuring
        let now: (image: CGImage?, box: CGRect?, status: CaptureMeter.Status?, resized: Bool, waited: Double, loud: Bool) = stream.queue.sync {
            let clock = CMClockGetTime(CMClockGetHostTimeClock()).seconds
            stream.meter?.tick(clock)
            return (measuring ? nil : stream.latest.flatMap { CaptureMeter.image($0) }, measuring ? nil : stream.finder?.picture, stream.meter?.status, stream.resized,
                    stream.begun == 0 ? 0 : clock - stream.begun, clock - stream.loud < 1)
        }
        if let image = now.image { self.image = image }
        if measuring {
            guard let status = now.status else { return }
            self.status = status
            if status.black { return finish(AgentError("The picture of this window is black while its sound plays. It is probably protected, so it cannot be measured. Use another video or a file.")) }
            if now.resized {
                early = "The window changed its size after \(Int(status.seconds)) s, which ended the measuring."
                return finish(nil)
            }
            note = skipping ? "Left out until you continue." : status.paused ? "Paused or loading. Press play in the browser, and keep the window visible." : nil
            if let automatic, status.seconds >= automatic { finish(nil) }
            return
        }
        // Three seconds of movement show the edges well. A frame the user has moved is left alone.
        if !found, now.waited > 3, let box = now.box {
            (part, found, phase) = (box, true, .ready)
            if automatic != nil { begin() }
        }
        note = found ? nil : now.waited > 7 ? (now.loud ? "Sound plays, but no moving picture is seen. The video may be protected, or the window is covered. You can also draw the frame yourself."
            : "No moving picture yet. Play the video, or draw the frame yourself.") : "Play the video. Looking for its picture."
    }

    /// The user has put the frame somewhere.
    func place(_ box: CGRect) { (part, found) = (box, true); if phase == .finding { phase = .ready } }

    func begin() {
        guard phase == .ready || found else { return }
        let stream = stream, part = part, speed = speed
        stream.queue.sync { (stream.meter, stream.finder, stream.resized) = (stream.meter ?? CaptureMeter(part: part, speed: speed), nil, false) }
        (phase, note) = (.measuring, nil)
        panel?.setContentSize(CGSize(width: 330, height: 120))
    }

    func skip(_ on: Bool) {
        skipping = on
        let stream = stream
        stream.queue.sync { stream.meter?.skip(on, at: CMClockGetTime(CMClockGetHostTimeClock()).seconds) }
    }

    func end() { finish(nil) }
    func cancel() { cancelled = true; choose(.failure(CancellationError())); finish(CancellationError()) }

    /// The window was closed, or the user stopped sharing in the menu bar.
    private func ended() {
        early = "The window was closed after \(Int(status.seconds)) s."
        finish(phase == .measuring ? nil : AgentError("The window was closed before anything was measured."))
    }

    private func finish(_ error: (any Error)?) {
        guard let done else { return }
        self.done = nil
        if let error { done.resume(throwing: error) } else { done.resume() }
    }

    private func close() {
        stream.stop()
        SCContentSharingPicker.shared.isActive = false
        panel?.close()
        panel = nil
    }

    /// Floats over the browser. The capture sees only the chosen window, so this panel is never in it.
    private func show() {
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 640, height: 500), styleMask: [.titled, .utilityWindow, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "Reference"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: CaptureView(capture: self).preferredColorScheme(.dark))
        if let area = NSScreen.main?.visibleFrame { panel.setFrameTopLeftPoint(CGPoint(x: area.maxX - 660, y: area.maxY - 20)) }
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

/// Checks the frame, then shows the measuring.
struct CaptureView: View {
    let capture: ReferenceCapture
    @State private var origin: CGRect?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if capture.phase == .measuring { measuring } else { checking }
        }
        .padding(14).padding(.top, 14)
        .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.panel).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent)
    }

    @ViewBuilder private var checking: some View {
        Text(capture.found ? "Is the frame around the video? Drag it or its corners if not." : capture.note ?? "Looking for the video.").fixedSize(horizontal: false, vertical: true)
        ZStack {
            Color.black
            if let image = capture.image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().overlay { GeometryReader { area in frame(area.size) } }
            }
        }
        .frame(maxHeight: .infinity)
        Text("Go to the start of the video and pause it there, press Start, then play. Keep the window visible and the pointer off the picture. Set the player to full volume and stop sound in other tabs. Press Done when the video ends.").foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        HStack {
            Picker("Playing at", selection: Binding(get: { capture.speed }, set: { capture.speed = $0 })) {
                ForEach([1, 1.25, 1.5, 1.75, 2], id: \.self) { Text("\($0.formatted())x").tag($0) }
            }
            .fixedSize()
            Spacer()
            Button("Cancel") { capture.cancel() }
            Button("Start") { capture.begin() }.buttonStyle(.borderedProminent).disabled(!capture.found)
        }
    }

    private func frame(_ size: CGSize) -> some View {
        let part = capture.part, box = CGRect(x: part.minX * size.width, y: part.minY * size.height, width: part.width * size.width, height: part.height * size.height)
        func drag(_ change: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
            DragGesture(coordinateSpace: .global).onChanged { d in
                let from = origin ?? part
                if origin == nil { origin = from }
                var new = change(from, CGSize(width: d.translation.width / size.width, height: d.translation.height / size.height))
                new.size = CGSize(width: min(max(new.width, 0.08), 1), height: min(max(new.height, 0.08), 1))
                new.origin = CGPoint(x: min(max(new.minX, 0), 1 - new.width), y: min(max(new.minY, 0), 1 - new.height))
                capture.place(new)
            }
            .onEnded { _ in origin = nil }
        }
        return ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(Theme.accent, lineWidth: 2).contentShape(.rect).frame(width: box.width, height: box.height)
                .pointerStyle(origin == nil ? .grabIdle : .grabActive).offset(x: box.minX, y: box.minY)
                .gesture(drag { $0.offsetBy(dx: $1.width, dy: $1.height) })
            ForEach(0..<4, id: \.self) { corner in
                let right = corner % 2 == 1, low = corner > 1
                Circle().fill(.white).frame(width: 12, height: 12).padding(6).contentShape(.circle)
                    .pointerStyle(.frameResize(position: low ? right ? .bottomTrailing : .bottomLeading : right ? .topTrailing : .topLeading))
                    .offset(x: (right ? box.maxX : box.minX) - 12, y: (low ? box.maxY : box.minY) - 12)
                    .gesture(drag { r, d in
                        CGRect(x: r.minX + (right ? 0 : d.width), y: r.minY + (low ? 0 : d.height), width: r.width + (right ? d.width : -d.width), height: r.height + (low ? d.height : -d.height))
                    })
            }
        }
        .accessibilityElement().accessibilityLabel("Frame around the video")
    }

    @ViewBuilder private var measuring: some View {
        CaptureStatus(capture: capture)
        HStack {
            Toggle("Leave this out (ad)", isOn: Binding(get: { capture.skipping }, set: { capture.skip($0) })).toggleStyle(.button)
            Spacer()
            Button("Done") { capture.end() }.buttonStyle(.borderedProminent)
        }
    }
}

struct CaptureStatus: View {
    let capture: ReferenceCapture
    var body: some View {
        let s = capture.status, time = Int(s.seconds)
        VStack(alignment: .leading, spacing: 3) {
            Text(String(format: "%d:%02d of the video measured", time / 60, time % 60)).monospacedDigit().fontWeight(.semibold)
            Text(capture.note ?? "About \(s.cuts) cuts, \(s.heard ? "sound heard" : "no sound yet")").foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
