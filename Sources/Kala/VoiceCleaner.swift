import AVFoundation
import Observation
import os

extension Clip {
    /// The strength that Clean Voice starts with. More of it sounds less natural.
    static let cleanStrength = 0.7
}

extension Project {
    /// The files that clips want cleaned.
    var voiced: [Media] {
        let ids = Set(tracks.lazy.flatMap(\.clips).filter { $0.cleanVoice != nil && !$0.frozen }.compactMap(\.mediaID))
        return ids.isEmpty ? [] : media.filter { ids.contains($0.id) && $0.hasAudio }
    }
}

/// The sound of a file in two parts, which together are the original. The strength of the cleaning is how far the second one is turned down.
struct CleanedVoice: Hashable, Sendable { var voice, rest: URL }

/// Takes voices out of files with Apple's voice isolation. Always out of the whole file, so trims and splits need no new copy.
@MainActor @Observable
final class VoiceCleaner {
    enum State: Equatable { case working(Double), failed(String) }
    /// Per original file. Nothing for one that is done.
    private(set) var states: [URL: State] = [:]
    @ObservationIgnored let copies: Copies
    @ObservationIgnored private var jobs: [URL: Task<Void, Never>] = [:]
    /// Copies that were seen on disk since the project was opened.
    @ObservationIgnored private var checked: Set<URL> = []
    private nonisolated static let store = OSAllocatedUnfairLock(initialState: [URL: CleanedVoice]())
    nonisolated static let folder = URL.cachesDirectory.appending(path: "Kala/voice")

    init(folder: URL = VoiceCleaner.folder) { copies = Copies(folder) }

    /// The two parts of a file, once they are made.
    nonisolated static func known(_ url: URL) -> CleanedVoice? { store.withLock { $0[url] } }

    /// Makes the copies of these files that are missing, and stops the work on all others. A file that failed is left alone until it is no longer wanted.
    func want(_ media: [Media], done: @escaping @MainActor () -> Void) {
        let files = Set(media.map(\.url))
        for (url, job) in jobs where !files.contains(url) { job.cancel(); jobs[url] = nil }
        for url in states.keys where !files.contains(url) { states[url] = nil }
        checked.formIntersection(files)
        for m in media where !checked.contains(m.url) && jobs[m.url] == nil && states[m.url] == nil {
            if Self.known(m.url) == nil { states[m.url] = .working(0) }
            jobs[m.url] = Task {
                var state: State?
                // A late report must not bring the bar back.
                do { try await make(m) { if self.jobs[m.url] != nil { self.states[m.url] = .working($0) } } } catch { state = .failed(error.localizedDescription) }
                guard !Task.isCancelled else { return }
                if state == nil { checked.insert(m.url) }
                (jobs[m.url], states[m.url]) = (nil, state)
                // Only now is it known what the project uses.
                if jobs.isEmpty { clean() }
                done()
            }
        }
    }

    /// Lets the next `want` try these files again.
    func forgive(_ files: Set<URL>) { for url in files where jobs[url] == nil { states[url] = nil } }

    func make(_ media: Media, report: @escaping @MainActor (Double) -> Void = { _ in }) async throws {
        let url = media.reversed?.url ?? media.url, name = try await Task.detached { try Copies.key(url, settings: "voice 1") }.value
        let voice = try await copies.make(name + ".m4a", report: { report($0 * 0.8) }) { try await Self.isolate(url, to: $0, progress: $1) }
        let rest = try await copies.make(name + "-rest.m4a", report: { report(0.8 + $0 * 0.2) }) { try await Self.rest(of: url, without: voice, to: $0, progress: $1) }
        var made = CleanedVoice(voice: voice, rest: rest)
        if let part = media.reversed {
            // A voice is only recognised forwards, so the original is cleaned and then reversed.
            let name = try await Task.detached { try Copies.key(url, part.from, part.to, settings: "voice 1 reversed") }.value
            func back(_ whole: URL, _ name: String) async throws -> URL {
                try await copies.make(name, report: { _ in }) { try await Reverser.write(Reversed(url: whole, from: part.from, to: part.to), of: Media(url: whole, kind: .audio), to: $0, progress: $1) }
            }
            made = CleanedVoice(voice: try await back(voice, name + ".mov"), rest: try await back(rest, name + "-rest.mov"))
        }
        Self.store.withLock { [made] in $0[media.url] = made }
    }

    /// Copies that were not played for a month, and more than fit. Anything can be made again, so nothing goes to the Trash.
    func clean() {
        let used = Self.store.withLock { Set($0.values.flatMap { [$0.voice.lastPathComponent, $0.rest.lastPathComponent] }) }
        try? Copies.clean(copies.folder, used: used, by: \.contentAccessDate) { try FileManager.default.removeItem(at: $0) }
    }

    private nonisolated static let lossless: [String: any Sendable] = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 24]

    /// What is left of `source` when the voice is taken out of it.
    nonisolated static func rest(of source: URL, without voice: URL, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw EngineError("\(source.lastPathComponent) has no sound.") }
        let whole = try await track.load(.timeRange), range = CMTimeRange(start: max(.zero, whole.start), end: whole.end)
        try await offThreads { stopped in
            let voice = try AVAudioFile(forReading: voice, commonFormat: .pcmFormatFloat32, interleaved: true), file = try AVAudioFile(forWriting: url, settings: lossless, commonFormat: .pcmFormatFloat32, interleaved: true)
            func take(_ samples: [Float]) throws {
                let count = min(AVAudioFramePosition(samples.count / 2), voice.length - voice.framePosition)
                guard count > 0 else { return }
                let buffer = AVAudioPCMBuffer(pcmFormat: voice.processingFormat, frameCapacity: AVAudioFrameCount(count))!
                try voice.read(into: buffer, frameCount: AVAudioFrameCount(count))
                let data = buffer.floatChannelData![0]
                for i in 0..<Int(buffer.frameLength) * 2 { data[i] = samples[i] - data[i] }
                try file.write(from: buffer)
                progress(Double(voice.framePosition) / Double(voice.length))
            }
            try take([Float](repeating: 0, count: Int((range.start.seconds * 48000).rounded()) * 2))
            try readSamples(asset, [track], range: range, stopped: stopped, take)
            file.close()
        }
    }

    /// 48 kHz stereo without loss, with every sample at the time it has in `source`.
    nonisolated static func isolate(_ source: URL, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw EngineError("\(source.lastPathComponent) has no sound.") }
        let whole = try await track.load(.timeRange), range = CMTimeRange(start: max(.zero, whole.start), end: whole.end)
        try await offThreads { stopped in
            let unit = try AUAudioUnit(componentDescription: AudioComponentDescription(
                componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!, block = 4096
            try unit.inputBusses[0].setFormat(format)
            try unit.outputBusses[0].setFormat(format)
            (unit.inputBusses[0].isEnabled, unit.maximumFramesToRender, unit.isRenderingOffline) = (true, AUAudioFrameCount(block), true)
            unit.parameterTree?.parameter(withAddress: AUParameterAddress(kAUSoundIsolationParam_WetDryMixPercent))?.value = 100
            unit.parameterTree?.parameter(withAddress: AUParameterAddress(kAUSoundIsolationParam_SoundToIsolate))?.value = AUValue(kAUSoundIsolationSoundType_HighQualityVoice)
            try unit.allocateRenderResources()
            defer { unit.deallocateRenderResources() }
            let render = unit.renderBlock
            let file = try AVAudioFile(forWriting: url, settings: lossless, commonFormat: .pcmFormatFloat32, interleaved: false)
            let into = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AUAudioFrameCount(block))!, out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AUAudioFrameCount(block))!
            into.frameLength = into.frameCapacity
            let end = Int((range.end.seconds * 48000).rounded())
            // What comes out first belongs to a time before the file: the unit looks ahead.
            var late = Int((unit.latency * 48000).rounded()), fed = 0, written = 0
            // Sound can begin later than its file.
            var waiting = [Float](repeating: 0, count: Int((range.start.seconds * 48000).rounded()) * 2)

            func run() throws {
                var at = 0
                while waiting.count - at >= block * 2, written < end {
                    if stopped() { throw CancellationError() }
                    for i in 0..<block { for c in 0..<2 { into.floatChannelData![c][i] = waiting[at + 2 * i + c] } }
                    at += block * 2
                    out.frameLength = out.frameCapacity
                    var flags = AudioUnitRenderActionFlags(), time = AudioTimeStamp()
                    (time.mSampleTime, time.mFlags) = (Double(fed), .sampleTimeValid)
                    let result = render(&flags, &time, AUAudioFrameCount(block), 0, out.mutableAudioBufferList) { _, _, count, _, list in
                        for (from, to) in zip(UnsafeMutableAudioBufferListPointer(into.mutableAudioBufferList), UnsafeMutableAudioBufferListPointer(list)) { memcpy(to.mData!, from.mData!, Int(count) * 4) }
                        return noErr
                    }
                    guard result == noErr else { throw EngineError("Voice isolation stopped with error \(result).") }
                    fed += block
                    let skip = min(late, block), count = min(block - skip, end - written)
                    late -= skip
                    guard count > 0 else { continue }
                    if skip > 0 { for c in 0..<2 { memmove(out.floatChannelData![c], out.floatChannelData![c] + skip, count * 4) } }
                    out.frameLength = AUAudioFrameCount(count)
                    try file.write(from: out)
                    written += count
                    progress(Double(written) / Double(end))
                }
                waiting.removeFirst(at)
            }
            try readSamples(asset, [track], range: range, stopped: stopped) { waiting += $0; try run() }
            while written < end { waiting += [Float](repeating: 0, count: block * 2); try run() }
            file.close()
        }
    }
}
