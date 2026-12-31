import Accelerate
import AVFoundation
import MediaToolbox
import os
import SoundAnalysis

// MARK: Measuring

/// Integrated loudness and true peak as in ITU-R BS.1770, from interleaved 48 kHz samples as they come in.
struct LoudnessMeter {
    private let channels: Int
    /// The two filters of the K weighting. One pair per channel: each keeps its own state.
    private var filters: [vDSP.Biquad<Double>]
    private var tails: [[Float]]
    private var rest: [Double] = [], blocks: [Double] = []
    private var top: Float = 0

    init(channels: Int = 2) {
        self.channels = channels
        filters = (0..<channels).map { _ in
            vDSP.Biquad(coefficients: [1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585,
                                       1, -2, 1, -1.99004745483398, 0.99007225036621], channelCount: 1, sectionCount: 2, ofType: Double.self)!
        }
        tails = Array(repeating: Array(repeating: 0, count: 12), count: channels)
    }

    /// The interpolation filter of BS.1770 Annex 2: four phases of twelve taps.
    static let phases: [[Float]] = {
        let a: [Float] = [0.0017089843750, 0.0109863281250, -0.0196533203125, 0.0332031250000, -0.0594482421875, 0.1373291015625,
                          0.9721679687500, -0.1022949218750, 0.0476074218750, -0.0266113281250, 0.0148925781250, -0.0083007812500]
        let b: [Float] = [-0.0291748046875, 0.0292968750000, -0.0517578125000, 0.0891113281250, -0.1665039062500, 0.4650878906250,
                          0.7797851562500, -0.2003173828125, 0.1015625000000, -0.0582275390625, 0.0330810546875, -0.0189208984375]
        return [a, b, b.reversed(), a.reversed()]
    }()

    static func channel(_ c: Int, of channels: Int, _ samples: [Float]) -> [Float] {
        var own = [Float](repeating: 0, count: samples.count / channels), zero: Float = 0
        samples.withUnsafeBufferPointer { vDSP_vsadd($0.baseAddress! + c, vDSP_Stride(channels), &zero, &own, 1, vDSP_Length(own.count)) }
        return own
    }

    mutating func add(_ samples: [Float]) {
        let n = samples.count / channels
        guard n > 0 else { return }
        var energy = [Double](repeating: 0, count: n)
        for c in 0..<channels {
            let own = Self.channel(c, of: channels, samples), joined = tails[c] + own
            energy = vDSP.add(energy, vDSP.square(filters[c].apply(input: vDSP.floatToDouble(own))))
            for phase in Self.phases { top = max(top, vDSP.maximumMagnitude(vDSP.convolve(joined, withKernel: phase))) }
            top = max(top, vDSP.maximumMagnitude(own))
            tails[c] = Array(joined.suffix(12))
        }
        rest += energy
        var at = 0
        while rest.count - at >= 4800 { blocks.append(vDSP.mean(rest[at..<(at + 4800)])); at += 4800 }
        rest.removeFirst(at)
    }

    /// LUFS over 400 ms blocks every 100 ms, gated at -70 LUFS and at 10 LU under the mean. nil for silence.
    var integrated: Double? {
        guard blocks.count >= 4 else { return nil }
        func lufs(_ v: Double) -> Double { -0.691 + 10 * log10(v) }
        let heard = (0...(blocks.count - 4)).map { vDSP.mean(blocks[$0..<($0 + 4)]) }.filter { $0 > 0 && lufs($0) > -70 }
        guard !heard.isEmpty else { return nil }
        let gate = lufs(vDSP.mean(heard)) - 10
        return lufs(vDSP.mean(heard.filter { lufs($0) > gate }))
    }

    /// dBTP. nil for silence.
    var truePeak: Double? { top > 0 ? 20 * log10(Double(top)) : nil }
}

private let pcm: [String: any Sendable] = [
    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
    AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
]

/// Reads 48 kHz stereo samples of some tracks, with a mix or as they are. Blocks, so keep it off Swift's shared threads.
func readSamples(_ asset: AVAsset, _ tracks: [AVAssetTrack], mix: AVAudioMix? = nil, range: CMTimeRange? = nil, stopped: () -> Bool = { false }, _ take: ([Float]) throws -> Void) throws {
    let reader = try AVAssetReader(asset: asset), output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcm)
    (output.audioMix, output.audioTimePitchAlgorithm, output.alwaysCopiesSampleData) = (mix, .spectral, false)
    guard reader.canAdd(output) else { throw EngineError("macOS cannot read this sound.") }
    reader.add(output)
    if let range { reader.timeRange = range }
    guard reader.startReading() else { throw reader.error ?? EngineError("macOS cannot read this sound.") }
    defer { reader.cancelReading() }
    while let sample = output.copyNextSampleBuffer() {
        if stopped() { throw CancellationError() }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        var data = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count * 4, destination: &data)
        try autoreleasepool { try take(data) }
    }
    guard reader.status == .completed else { throw reader.error ?? EngineError("The sound could not be read to the end.") }
}

extension Cut {
    /// Reads the sound of the timeline as the player plays it.
    ///
    /// Unlike the player, a reader loses up to half a second at the end of a slowed clip when nothing follows it directly.
    /// So 250 ms of its own sound follow, where the volume is 0.
    func readSamples(_ mix: AVAudioMix, stopped: () -> Bool = { false }, _ take: ([Float]) throws -> Void) throws {
        let whole = composition.mutableCopy() as! AVMutableComposition, tracks = whole.tracks(withMediaType: .audio)
        for track in tracks {
            var parts: [AVCompositionTrackSegment] = []
            func pad(_ room: CMTime) -> CMTime {
                guard let last = parts.last, !last.isEmpty, let url = last.sourceURL, case let m = last.timeMapping, m.source.duration < m.target.duration else { return .zero }
                let length = min(CMTime(value: 250, timescale: 1000), room, m.source.end)
                parts.append(AVCompositionTrackSegment(url: url, trackID: last.sourceTrackID, sourceTimeRange: CMTimeRange(start: m.source.end - length, duration: length),
                                                       targetTimeRange: CMTimeRange(start: m.target.end, duration: length)))
                return length
            }
            for part in track.segments {
                let range = part.timeMapping.target, used = part.isEmpty ? pad(range.duration) : .zero
                if used == .zero { parts.append(part) } else if used < range.duration { parts.append(AVCompositionTrackSegment(timeRange: CMTimeRange(start: range.start + used, end: range.end))) }
            }
            _ = pad(.positiveInfinity)
            track.segments = parts
        }
        try Kala.readSamples(whole, tracks, mix: mix, stopped: stopped, take)
    }
}

/// Runs blocking media work on a queue of its own and stops it with the task.
func offThreads<T: Sendable>(_ work: @escaping @Sendable (_ stopped: @escaping @Sendable () -> Bool) throws -> T) async throws -> T {
    let stop = OSAllocatedUnfairLock(initialState: false)
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue(label: "sound", qos: .userInitiated).async { done.resume(with: Result { try work { stop.withLock { $0 } } }) }
        }
    } onCancel: { stop.withLock { $0 = true } }
}

// MARK: Mixing

/// The volume of one audio track over time, straight lines between points. Volume ramps of an audio mix are only exact to some
/// milliseconds and never reach 0 in a short dip, so an audio tap applies this sample by sample, in preview and export alike.
struct VolumeCurve: Hashable, Sendable {
    var times: [Double] = []
    var gains: [Float] = []

    init(points: [(Double, Float)]) { (times, gains) = (points.map(\.0), points.map(\.1)) }

    /// Silence between clips that do not play on into each other, so that no cut clicks.
    static let cut = 0.01

    /// Seconds before and after the cut in which the sound of a clip comes in or goes out over its neighbour.
    struct Cross { var into, out: (before: Double, after: Double)? }

    init(_ clips: [Clip], _ rate: FrameRate, _ ducked: [UUID: [Duck]], _ cross: [UUID: Cross] = [:]) {
        func joined(_ a: Clip, _ b: Clip) -> Bool {
            a.mediaID == b.mediaID && a.end == b.start && a.speed == 1 && b.speed == 1 && a.sourceIn + a.duration == b.sourceIn && a.fadeOut == 0 && b.fadeIn == 0
        }
        for (i, clip) in clips.enumerated() {
            var start = rate.time(clip.start).seconds, end = rate.time(clip.end).seconds
            let level = Float(clip.volume)
            // A fade that the user set stays, and only a side without one crosses over.
            let into = clip.fadeIn > 0 ? nil : cross[clip.id]?.into, out = clip.fadeOut > 0 ? nil : cross[clip.id]?.out
            let before = i > 0 && joined(clips[i - 1], clip) ? clips[i - 1] : nil, plays = i + 1 < clips.count && joined(clip, clips[i + 1])
            var fadeIn = max(rate.time(clip.fadeIn).seconds, Self.cut), fadeOut = plays ? 0 : max(rate.time(clip.fadeOut).seconds, Self.cut)
            if let into { fadeIn = into.after; if out == nil { fadeOut = min(fadeOut, end - start - fadeIn) } }
            if let out { fadeOut = out.before; if into == nil { fadeIn = min(fadeIn, end - start - fadeOut) } }
            let room = min(1, (end - start) / (fadeIn + fadeOut))
            (fadeIn, fadeOut) = (fadeIn * room, fadeOut * room)
            var rise: [(Double, Float)] = [(start, before.map { Float($0.volume) } ?? 0), (start + fadeIn, level)], fall: [(Double, Float)] = [(end - fadeOut, level), (end, plays ? level : 0)]
            // Quarter waves, so that two different sounds stay as loud together as each is alone.
            func wave(_ part: Int) -> Float { level * Float(sin(Double(part) / 8 * .pi / 2)) }
            if let into { rise = (0...8).map { (start - into.before + (into.before + into.after) * Double($0) / 8, wave($0)) }; start -= into.before }
            if let out { fall = (0...8).map { (end - out.before + (out.before + out.after) * Double($0) / 8, wave(8 - $0)) }; end += out.after }
            let own = VolumeCurve(points: rise + fall)
            guard let ducks = ducked[clip.id], !ducks.isEmpty else {
                times += own.times
                gains += own.gains
                continue
            }
            let duck = VolumeCurve(points: ducks.flatMap { d -> [(Double, Float)] in [(d.start - Duck.attack, 1), (d.start, d.gain), (d.end, d.gain), (d.end + Duck.release, 1)] })
            for t in (own.times + duck.times.filter { $0 > start && $0 < end }).sorted() {
                times.append(t)
                gains.append(own[t] * duck[t])
            }
        }
    }

    subscript(_ t: Double) -> Float {
        var i = index(t)
        return value(t, &i)
    }

    /// The last point at or before `t`, or -1.
    fileprivate func index(_ t: Double) -> Int {
        var low = 0, high = times.count
        while low < high { let mid = (low + high) / 2; if times[mid] <= t { low = mid + 1 } else { high = mid } }
        return low - 1
    }

    fileprivate func value(_ t: Double, _ i: inout Int) -> Float {
        while i + 1 < times.count, times[i + 1] <= t { i += 1 }
        while i >= 0, times[i] > t { i -= 1 }
        guard i >= 0 else { return gains.first ?? 1 }
        guard i + 1 < times.count else { return gains[i] }
        return gains[i] + (gains[i + 1] - gains[i]) * Float((t - times[i]) / (times[i + 1] - times[i]))
    }

    private final class Box {
        let curve: VolumeCurve
        var rate = 48000.0
        var last = (start: 0.0, count: 0)
        init(_ c: VolumeCurve) { curve = c }

        /// Timeline seconds per sample. The length that a tap is told is wrong where a clip or the player runs at another speed, the start is right.
        func step(to start: Double, _ count: Int) -> Double {
            let speed = last.count > 0 ? ((start - last.start) * rate / Double(last.count)).rounded() : 1
            last = (start, count)
            return (speed == 2 || speed == -1 || speed == -2 ? speed : 1) / rate
        }
    }

    var tap: MTAudioProcessingTap? {
        var calls = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(Box(self)).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { Unmanaged<Box>.fromOpaque(MTAudioProcessingTapGetStorage($0)).release() },
            prepare: { tap, _, format in Unmanaged<Box>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().rate = format.pointee.mSampleRate },
            unprepare: nil,
            process: { tap, frames, _, list, count, flags in
                var range = CMTimeRange.invalid
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flags, &range, count) == noErr, count.pointee > 0 else { return }
                let n = Int(count.pointee), start = range.start.seconds
                // The first block of a playback has no time yet and is silent.
                guard start.isFinite else { return }
                Unmanaged<Box>.fromOpaque(MTAudioProcessingTapGetStorage(tap))._withUnsafeGuaranteedRef { box in
                    let step = box.step(to: start, n)
                    for buffer in UnsafeMutableAudioBufferListPointer(list) {
                        guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                        let channels = max(1, Int(buffer.mNumberChannels))
                        var at = box.curve.index(start)
                        for i in 0..<n {
                            let gain = box.curve.value(start + Double(i) * step, &at)
                            for c in 0..<channels { data[i * channels + c] *= gain }
                        }
                    }
                }
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(nil, &calls, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr else {
            Unmanaged<Box>.fromOpaque(calls.clientInfo!).release()
            return nil
        }
        return tap
    }
}

// MARK: Ducking

/// A stretch of the timeline in which someone speaks, and the volume of music or ambience meanwhile.
struct Duck: Hashable, Sendable {
    static let attack = 0.2, release = 0.75
    /// How far music stays under the voice, in LU. At least 10 is the rule of thumb, 12 leaves some room.
    static let distance = 12.0
    var start, end: Double
    var gain: Float
}

extension Project {
    private var audible: [(clip: Clip, media: Media, track: Track)] {
        tracks.filter { !$0.muted }.flatMap { track in
            track.clips.compactMap { clip in media(clip.mediaID).flatMap { $0.hasAudio && clip.volume > 0 && !clip.frozen ? (clip, $0, track) : nil } }
        }
    }

    /// The files to listen to before `ducks` can answer. None when only one track has sound.
    var soundFiles: [URL] {
        let heard = audible
        return Set(heard.map(\.track.id)).count > 1 ? Set(heard.map(\.media.url) + heard.compactMap { $0.clip.cleanVoice == nil ? nil : VoiceCleaner.known($0.media.url)?.voice }).sorted { $0.path < $1.path } : []
    }

    /// Where music and ambience go down, per clip.
    ///
    /// A file counts as voice when it surely speaks for longer than it surely plays music. All other sound goes down while a voice is heard on another
    /// clip, except short sounds (files under 5 seconds on an audio track): those are effects. It only goes down as far as
    /// needed, so music that was already set low stays as it is.
    func ducks() -> [UUID: [Duck]] { ducking ? lowered(by: Duck.distance) : [:] }

    /// Music and ambience that are less than 10 LU under a voice, with ducking switched off.
    var loudBeds: [Clip] {
        let beds = ducking ? [:] : lowered(by: 10)
        return tracks.flatMap(\.clips).filter { beds[$0.id]?.isEmpty == false }
    }

    /// The file as this clip plays it, so also with a cleaned voice.
    private func heard(_ clip: Clip, _ url: URL) -> Heard? {
        guard let original = Hearing.known(url), let share = clip.cleanVoice, share > 0, let voice = (VoiceCleaner.known(url)?.voice).flatMap(Hearing.known) else { return Hearing.known(url) }
        // The voice stays, and what was around it is heard at the rest of the level.
        func power(_ level: Double?) -> Double { level.map { pow(10, $0 / 10) } ?? 0 }
        let sum = power(voice.loudness) + max(0, power(original.loudness) - power(voice.loudness)) * pow(1 - share, 2)
        return Heard(speech: voice.speech, isVoice: voice.isVoice, loudness: sum > 0 ? 10 * log10(sum) : nil)
    }

    private func lowered(by distance: Double) -> [UUID: [Duck]] {
        guard !soundFiles.isEmpty else { return [:] }
        func level(_ heard: Heard, _ clip: Clip) -> Double? { heard.loudness.map { $0 + 20 * log10(clip.volume) } }
        var voices: [(start: Double, end: Double, level: Double)] = [], beds: [(clip: Clip, level: Double)] = []
        for (clip, media, track) in audible {
            guard let heard = heard(clip, media.url), let level = level(heard, clip) else { continue }
            let start = rate.time(clip.start).seconds, end = rate.time(clip.end).seconds, from = rate.time(clip.sourceIn).seconds
            if heard.isVoice {
                for span in heard.speech {
                    let a = start + (span.lowerBound - from) / clip.speed, b = start + (span.upperBound - from) / clip.speed
                    if b > start, a < end { voices.append((max(a, start), min(b, end), level)) }
                }
            } else if track.kind != .audio || media.seconds >= 5 { beds.append((clip, level)) }
        }
        voices.sort { $0.start < $1.start }
        return Dictionary(uniqueKeysWithValues: beds.map { clip, level in
            let start = rate.time(clip.start).seconds, end = rate.time(clip.end).seconds
            var ducks: [Duck] = []
            for voice in voices where voice.end + Duck.release > start && voice.start - Duck.attack < end {
                let gain = Float(pow(10, min(0, max(-24, voice.level - distance - level)) / 20))
                guard gain < 0.98 else { continue }
                // Pauses between sentences are too short to come back up.
                if let last = ducks.last, voice.start - last.end < Duck.attack + Duck.release {
                    ducks[ducks.count - 1] = Duck(start: last.start, end: max(last.end, voice.end), gain: min(last.gain, gain))
                } else { ducks.append(Duck(start: voice.start, end: voice.end, gain: gain)) }
            }
            return (clip.id, ducks)
        })
    }
}

/// What a file sounds like: where it speaks, and how loud it is.
struct Heard: Codable, Equatable, Sendable {
    /// Source seconds.
    var speech: [ClosedRange<Double>] = []
    var isVoice = false
    var loudness: Double?
}

/// Listens to files once with Apple's sound classifier, and keeps the result on disk.
actor Hearing {
    static let shared = Hearing()
    private static let store = OSAllocatedUnfairLock(initialState: [URL: Heard]())
    private var running: [URL: Task<Heard?, Never>] = [:]

    static func known(_ url: URL) -> Heard? { store.withLock { $0[url] } }

    /// nil when the file cannot be read.
    func of(_ url: URL) async -> Heard? {
        if let known = Self.known(url) { return known }
        // A damaged file counts as silent, so that not every edit listens to it again. A missing one can come back.
        let task = running[url] ?? Task { do { return try await Self.file(url) } catch { return FileManager.default.isReadableFile(atPath: url.path) ? Heard() : nil } }
        running[url] = task
        let heard = await task.value
        running[url] = nil
        if let heard { Self.store.withLock { $0[url] = heard } }
        return heard
    }

    /// The stored result while the file has not changed, or a new one.
    static func file(_ url: URL, cache: URL = URL.cachesDirectory.appending(path: "Kala/heard-1")) async throws -> Heard {
        let place = cache.appending(path: try MediaAnalysis.key(url) + ".json")
        if let known = (try? Data(contentsOf: place)).flatMap({ try? JSONDecoder().decode(Heard.self, from: $0) }) { return known }
        let heard = try await listen(url)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try? JSONEncoder().encode(heard).write(to: place, options: .atomic)
        return heard
    }

    private final class Classes: NSObject, SNResultsObserving {
        var windows: [(start: Double, end: Double, speech: Double, music: Double)] = []
        func request(_ request: any SNRequest, didProduce result: any SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            func sure(_ name: String) -> Double { result.classification(forIdentifier: name)?.confidence ?? 0 }
            windows.append((result.timeRange.start.seconds, result.timeRange.end.seconds, sure("speech"), sure("music")))
        }
    }

    private static func listen(_ url: URL) async throws -> Heard {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return Heard() }
        return try await offThreads { stopped in
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, analyzer = SNAudioStreamAnalyzer(format: format), classes = Classes()
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.windowDuration = CMTime(seconds: 1, preferredTimescale: 48000)
            request.overlapFactor = 0.5
            try analyzer.add(request, withObserver: classes)
            var meter = LoudnessMeter(), levels: [Float] = [], rest: [Float] = [], position: AVAudioFramePosition = 0
            try readSamples(asset, [track], stopped: stopped) { samples in
                meter.add(samples)
                let mono = vDSP.multiply(0.5, vDSP.add(LoudnessMeter.channel(0, of: 2, samples), LoudnessMeter.channel(1, of: 2, samples)))
                rest += mono
                var at = 0
                while rest.count - at >= 960 { levels.append(vDSP.meanSquare(rest[at..<(at + 960)])); at += 960 }
                rest.removeFirst(at)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(mono.count)) else { return }
                buffer.frameLength = buffer.frameCapacity
                mono.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: mono.count) }
                analyzer.analyze(buffer, atAudioFramePosition: position)
                position += AVAudioFramePosition(mono.count)
            }
            analyzer.completeAnalysis()
            // Only sure windows count: silence scores 0.34 as music, so a sum calls a voice with long pauses music. Two windows are a second.
            let speech = classes.windows.filter { $0.speech > 0.5 }.count, music = classes.windows.filter { $0.music > 0.5 }.count
            var heard = Heard(isVoice: speech > music && speech > 1, loudness: meter.integrated)
            guard heard.isVoice, let loudness = heard.loudness else { return heard }
            // The classifier says that someone speaks, the level of every 20 ms says exactly when.
            var talk = [Bool](repeating: false, count: levels.count)
            for w in classes.windows where w.speech > 0.5 { for i in Int(w.start * 50)..<min(max(Int(w.end * 50), Int(w.start * 50)), talk.count) { talk[i] = true } }
            for (i, v) in levels.enumerated() where talk[i] && v > 0 && 10 * log10(Double(v)) > loudness - 20 {
                let t = Double(i) / 50
                if let last = heard.speech.last, t - last.upperBound < 0.3 { heard.speech[heard.speech.count - 1] = last.lowerBound...(t + 0.02) }
                else { heard.speech.append(t...(t + 0.02)) }
            }
            return heard
        }
    }
}

// MARK: Mastering

/// The finished mix on disk, and the gain and limiter that bring it to the loudness of the platforms.
final class Master: @unchecked Sendable {
    static let target = -14.0, ceiling = -1.0
    private let samples: Data
    private(set) var frames: Int
    private var gain = 1.0, limit = 1.0
    /// True when gain or limiter change the sound at all.
    private(set) var active = false
    /// The most the limiter takes away, in dB.
    private(set) var limited = 0.0

    /// Reads the whole mix once. `folder` holds it until the export is done.
    init(_ cut: Cut, _ mix: AVAudioMix, seconds: Double, folder: URL, stopped: () -> Bool, progress: (Double) -> Void) throws {
        let url = folder.appending(path: "mix.raw")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw EngineError("There is no room for temporary files.") }
        let file = try FileHandle(forWritingTo: url)
        var written = 0
        try cut.readSamples(mix, stopped: stopped) { data in
            try data.withUnsafeBytes { try file.write(contentsOf: $0) }
            written += data.count / 2
            progress(Double(written) / 48000 / seconds)
        }
        try file.close()
        samples = try Data(contentsOf: url, options: .alwaysMapped)
        frames = min(samples.count / 8, Int((seconds * 48000).rounded()))
    }

    /// Finds gain and ceiling by trying: the sound is encoded and measured as the finished file will be, because
    /// encoding adds peaks and limiting takes loudness away.
    func normalize(bitRate: Int, folder: URL, stopped: () -> Bool, progress: (Double) -> Void) throws {
        var meter = LoudnessMeter()
        try render(stopped) { meter.add($0) }
        guard let loudness = meter.integrated else { return }
        // Near silence stays quiet instead of turning into loud noise.
        var db = min(Self.target - loudness, 20), top = Self.ceiling - 0.5
        active = true
        var last: (db: Double, loudness: Double)?
        for round in 0..<7 {
            progress(Double(round) / 7)
            (gain, limit) = (pow(10, db / 20), pow(10, top / 20))
            let trial = try encoded(bitRate, folder, stopped)
            guard let now = trial.integrated, let peak = trial.truePeak else { return }
            if abs(now - Self.target) <= 0.2 || db >= 20, peak <= Self.ceiling { return }
            if peak > Self.ceiling { top -= peak - Self.ceiling + 0.1 }
            // Once the limiter works, more gain adds less and less loudness. The last two tries show how much.
            let slope = last.map { abs(db - $0.db) < 0.01 ? 1 : min(max((now - $0.loudness) / (db - $0.db), 0.1), 1) } ?? 1
            last = (db, now)
            db = min(db + (Self.target - now) / slope, 20)
        }
    }

    private func encoded(_ bitRate: Int, _ folder: URL, _ stopped: () -> Bool) throws -> LoudnessMeter {
        let url = folder.appending(path: "trial.m4a")
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
                                                                   AVEncoderBitRateKey: bitRate], commonFormat: .pcmFormatFloat32, interleaved: true)
            try render(stopped) { data in
                let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(data.count / 2))!
                buffer.frameLength = buffer.frameCapacity
                data.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: data.count) }
                try file.write(from: buffer)
            }
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
        var meter = LoudnessMeter()
        while file.framePosition < file.length {
            if stopped() { throw CancellationError() }
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48000)!
            try file.read(into: buffer)
            meter.add(Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength) * 2)))
        }
        return meter
    }

    private func render(_ stopped: () -> Bool, _ take: ([Float]) throws -> Void) throws {
        limited = 0
        let chunks = Chunks(self)
        while let chunk = chunks.next() {
            if stopped() { throw CancellationError() }
            try autoreleasepool { try take(chunk) }
        }
    }

    /// The mastered samples from the start, a second at a time.
    final class Chunks {
        private let master: Master, limiter: Limiter
        private(set) var frame = 0

        init(_ master: Master) { (self.master, limiter) = (master, Limiter(master)) }

        func next() -> [Float]? {
            guard frame < master.frames else { return nil }
            let count = min(48000, master.frames - frame)
            var data = master.raw(frame, count)
            frame += count
            guard master.active else { return data }
            let gains = limiter.next(count), gain = Float(master.gain)
            master.limited = max(master.limited, -20 * log10(Double(gains.min()!)))
            for i in 0..<count { data[2 * i] *= gains[i] * gain; data[2 * i + 1] *= gains[i] * gain }
            return data
        }
    }

    /// Samples of the mix, silent outside of it.
    private func raw(_ start: Int, _ count: Int) -> [Float] {
        var data = [Float](repeating: 0, count: count * 2)
        let from = max(start, 0), to = min(start + count, frames)
        guard to > from else { return data }
        data.withUnsafeMutableBytes { target in
            _ = samples.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: target[((from - start) * 8)..<((to - start) * 8)]), from: (from * 8)..<(to * 8))
        }
        return data
    }

    /// Looks 5 ms ahead, so the gain is down before a peak arrives, and comes back over about 200 ms.
    private final class Limiter {
        private static let ahead = 240, release: Float = 1 - exp(-1 / (0.2 * 48000))
        private let master: Master
        private var read = 0, follow: Float = 1
        /// Gains the peaks ask for, starting `ahead` samples before the next output sample.
        private var wanted = [Float](repeating: 1, count: 240)

        init(_ master: Master) { self.master = master }

        func next(_ count: Int) -> [Float] {
            let need = count + 3 * Self.ahead
            while wanted.count < need { load() }
            // The lowest gain of the next 5 ms, then the mean over the last 5 ms: never above what a peak needs, and smooth.
            let low = Self.lowest(Array(wanted[0..<need]), Self.ahead + 1)
            var result = [Float](repeating: 1, count: count), sum = low[0...Self.ahead].reduce(0) { $0 + Double($1) }
            for i in 0..<count {
                result[i] = Float(sum / Double(Self.ahead + 1))
                sum += Double(low[i + Self.ahead + 1]) - Double(low[i])
            }
            wanted.removeFirst(count)
            return result
        }

        private func load() {
            let count = 48000, gain = Float(master.gain), limit = Float(master.limit)
            // The filter of twelve taps is centred between samples 5 and 6. vDSP leaves out the last window.
            let data = master.raw(read - 6, count + 12)
            var peak = [Float](repeating: 0, count: count)
            for c in 0..<2 {
                let own = LoudnessMeter.channel(c, of: 2, data)
                peak = vDSP.maximum(peak, vDSP.absolute(own[6..<(6 + count)]))
                for phase in LoudnessMeter.phases { peak = vDSP.maximum(peak, vDSP.absolute(vDSP.convolve(own, withKernel: phase))) }
            }
            for p in peak {
                follow = min(p * gain > limit ? limit / (p * gain) : 1, follow + (1 - follow) * Self.release)
                wanted.append(follow)
            }
            read += count
        }

        /// The minimum of every window of `size`, starting at each index.
        private static func lowest(_ v: [Float], _ size: Int) -> [Float] {
            var result = [Float](repeating: 1, count: v.count - size + 1), queue: [Int] = [], head = 0
            for i in v.indices {
                while queue.count > head, v[queue[queue.count - 1]] >= v[i] { queue.removeLast() }
                queue.append(i)
                if queue[head] <= i - size { head += 1 }
                if i >= size - 1 { result[i - size + 1] = v[queue[head]] }
            }
            return result
        }
    }
}
