import Accelerate
import AppKit
import AVFoundation
import SwiftUI
import Testing
@testable import Kala

@discardableResult private func tool(_ name: String, _ arguments: [String]) throws -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(filePath: name.hasPrefix("/") ? name : "/opt/homebrew/bin/" + name)
    p.arguments = arguments
    (p.standardOutput, p.standardError) = (out, out)
    try p.run()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    try #require(p.terminationStatus == 0, "\(name): \(text.suffix(400))")
    return text
}

/// Loudness and true peak as ffmpeg measures them.
private func ebur128(_ url: URL) throws -> (loudness: Double, peak: Double) {
    let text = try tool("ffmpeg", ["-hide_banner", "-i", url.path, "-map", "0:a", "-af", "ebur128=peak=true", "-f", "null", "-"])
    let summary = text[try #require(text.range(of: "Summary:")).lowerBound...]
    func number(_ after: String) throws -> Double {
        Double(try #require(summary.firstMatch(of: try Regex(after + #"\s*(-?[\d.]+|-inf)"#))?[1].substring))!
    }
    return (try number("I:"), try number("Peak:"))
}

private struct SoundFiles {
    static let shared = Task { @MainActor in try await SoundFiles() }
    let folder = FileManager.default.temporaryDirectory.appending(path: "kala-sound-\(UUID().uuidString)")
    /// 1 kHz at -20 dBFS, 9 kHz at -20 dBFS, a loud mix with peaks, noise that changes level, speech, and noisy pictures.
    let sine, high, loud, noise, voice, film: Media

    @MainActor init() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folder = folder
        func make(_ name: String, _ arguments: [String]) throws -> URL {
            let url = folder.appending(path: name)
            try tool("ffmpeg", ["-v", "error", "-y"] + arguments + [url.path])
            return url
        }
        // aevalsrc has an exact level. ffmpeg's own sine source is at 1/8.
        func tone(_ expression: String, _ seconds: Int) -> [String] { ["-f", "lavfi", "-i", "aevalsrc=\(expression)|\(expression):s=48000:d=\(seconds)", "-c:a", "pcm_s24le"] }
        let spoken = folder.appending(path: "voice.aiff")
        try tool("/usr/bin/say", ["-v", "Samantha", "-o", spoken.path, "Today we are going to talk about the city, the people who live there, and why they stay."])
        let urls = [
            try make("sine.wav", tone("0.1*sin(2*PI*1000*t)", 10)), try make("high.wav", tone("0.1*sin(2*PI*9000*t)", 20)),
            try make("loud.wav", tone("0.08*sin(2*PI*220*t)+0.9*sin(2*PI*3100*t)*gt(sin(2*PI*3*t)\\,0.999)", 10)),
            try make("noise.wav", ["-f", "lavfi", "-i", "anoisesrc=c=pink:r=48000:a=0.4:d=12:seed=3,volume='0.2+0.8*gt(mod(t,4),2)':eval=frame,aformat=channel_layouts=stereo", "-c:a", "pcm_s24le"]),
            try make("voice.m4a", ["-i", spoken.path, "-af", "adelay=4000:all=1,apad=pad_dur=5"]),
            try make("film.mov", ["-f", "lavfi", "-i", "testsrc2=s=1920x1080:r=30:d=4,noise=alls=60:allf=t,format=yuv420p", "-c:v", "h264_videotoolbox", "-b:v", "60M",
                                  "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709"]),
        ]
        let editor = Editor(file: folder.appending(path: "p.json")), media = await editor.importFiles(urls)
        try #require(media.count == urls.count, "\(editor.alert ?? "")")
        (sine, high, loud, noise, voice, film) = (media[0], media[1], media[2], media[3], media[4], media[5])
    }
}

// Off the main actor: this reads and measures a lot of sound, and other tests wait for the main thread.
@Suite(.serialized)
struct SoundTests {
    private let f: SoundFiles
    init() async throws { f = try await SoundFiles.shared.value }

    private func project(_ audio: [Clip]...) -> Project {
        Project(media: [f.sine, f.high, f.loud, f.noise, f.voice, f.film],
                tracks: [Track(kind: .video, isMain: true)] + audio.map { Track(kind: .audio, clips: $0) }, magnet: false)
    }

    /// The left channel of the mix as export reads it.
    private func mix(_ p: Project) async throws -> [Float] {
        let cut = try await Cut(Timing(p), known: [:])
        var all: [Float] = []
        try cut.readSamples(cut.visuals(p).1) { all += LoudnessMeter.channel(0, of: 2, $0) }
        return all
    }
    private func peak(_ s: [Float], _ from: Double, _ to: Double) -> Float { s[Int(from * 48000)..<min(Int(to * 48000), s.count)].map(abs).max() ?? 0 }

    // MARK: Meter

    @Test func meterReadsTheEBUSignal() {
        var meter = LoudnessMeter()
        let level = Float(pow(10, -23.0 / 20))
        for second in 0..<20 {
            meter.add((0..<96000).map { level * sin(2 * .pi * 1000 * Float($0 / 2) / 48000 + Float(second) * 0) })
        }
        #expect(abs(meter.integrated! + 23) < 0.1, "\(meter.integrated!)")
        #expect(abs(meter.truePeak! + 23) < 0.2)
        var silent = LoudnessMeter()
        silent.add([Float](repeating: 0, count: 96000))
        #expect(silent.integrated == nil && silent.truePeak == nil)
    }

    @Test func meterAgreesWithFFmpeg() async throws {
        for media in [f.noise, f.loud, f.voice] {
            let asset = AVURLAsset(url: media.url), track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
            var meter = LoudnessMeter()
            try readSamples(asset, [track]) { meter.add($0) }
            let other = try ebur128(media.url)
            print("TIMING loudness \(media.name): \(meter.integrated!) LUFS, ffmpeg \(other.loudness); peak \(meter.truePeak!) dBTP, ffmpeg \(other.peak)")
            // ffmpeg prints one decimal, and its filter for the true peak is another one.
            #expect(abs(meter.integrated! - other.loudness) < (media == f.voice ? 3.1 : 0.1) && abs(meter.truePeak! - other.peak) < (media == f.voice ? 3.3 : 0.3))
        }
    }

    // MARK: Mix

    @Test func cutsDoNotClickAndSplitsChangeNothing() async throws {
        let whole = Clip(mediaID: f.sine.id, duration: 90)
        let plain = try await mix(project([whole]))
        var split = project([whole])
        for frame in [31, 45, 46] { split.split(at: frame, ids: [split.tracks[1].clips.first { $0.start < frame && frame < $0.end }!.id]) }
        #expect(split.tracks[1].clips.count == 4)
        let parts = try await mix(split)
        #expect(zip(plain, parts).allSatisfy { $0 == $1 } && plain.count == parts.count)

        // A cut in the middle of a wave, to another part of the same tone.
        let cut = try await mix(project([Clip(mediaID: f.sine.id, duration: 45), Clip(mediaID: f.sine.id, start: 45, duration: 45, sourceIn: 101)]))
        #expect(abs(cut[72000]) < 0.001, "silent at the cut")
        let step = zip(cut[71000..<73000], cut[71001..<73001]).map { abs($0 - $1) }.max()!, own = zip(plain[71000..<73000], plain[71001..<73001]).map { abs($0 - $1) }.max()!
        #expect(step <= own * 1.05, "\(step) \(own)")
        #expect(abs(peak(cut, 1.4, 1.489) - 0.1) < 0.001 && abs(peak(cut, 1.511, 1.6) - 0.1) < 0.001, "the dip is 10 ms on each side")
    }

    @Test func aTransitionCanCrossOverTheSound() async throws {
        func video(_ a: Clip, _ b: Clip) -> Project { Project(media: [f.sine, f.high], tracks: [Track(kind: .video, isMain: true, clips: [a, b])]) }
        func rms(_ s: [Float], _ from: Double, _ to: Double) -> Float { vDSP.rootMeanSquare(s[Int(from * 48000)..<Int(to * 48000)]) }
        let a = Clip(mediaID: f.sine.id, duration: 45, sourceIn: 10)
        var b = Clip(mediaID: f.high.id, start: 45, duration: 45, sourceIn: 30)
        let hard = try await mix(video(a, b))
        b.transition = Transition(kind: .dissolve, seconds: 1)
        #expect(try await mix(video(a, b)) == hard, "without the switch the sound is cut as before")
        b.transition?.sound = true
        let soft = try await mix(video(a, b)), before = rms(soft, 0.5, 0.9), after = rms(soft, 2.1, 2.5)
        #expect(soft.count == hard.count && abs(before - rms(hard, 0.5, 0.9)) < 0.001)
        for at in stride(from: 1.0, to: 1.95, by: 0.1) {
            let level = rms(soft, at, at + 0.1)
            #expect(level > min(before, after) * 0.9 && level < max(before, after) * 1.1, "\(at): \(level), \(before), \(after)")
        }
        // A long fade beside it neither clicks nor gets lost.
        var faded = b
        (faded.fadeOut, faded.duration) = (30, 40)
        let p = video(a, faded), curve = VolumeCurve([faded], .r30, [:], [faded.id: .init(into: (0.5, 0.5), out: nil)])
        #expect(curve.times == curve.times.sorted() && curve.gains.max() == 1, "\(curve)")
        #expect(p.tracks[0].crossing(into: 1, .r30) != nil)
        faded.fadeIn = 20
        #expect(VolumeCurve([faded], .r30, [:], [faded.id: .init(into: (0.5, 0.5), out: nil)]) == VolumeCurve([faded], .r30, [:]))
        // On a plain split both sides are the same sound, which plays on.
        var split = video(Clip(mediaID: f.sine.id, duration: 45, sourceIn: 10), Clip(mediaID: f.sine.id, start: 45, duration: 45, sourceIn: 55))
        let whole = try await mix(split)
        split.tracks[0].clips[1].transition = b.transition
        #expect(try await mix(split) == whole)
        // Where a file has no more sound, the fade ends with it instead of clicking.
        let end = Int(f.sine.seconds * 30)
        b.sourceIn = 0
        let short = try await mix(video(Clip(mediaID: f.sine.id, duration: 45, sourceIn: end - 45), b))
        let steps = zip(short[66000..<78000], short[66001..<78001]).map { abs($0 - $1) }.max()!, own = zip(hard, hard.dropFirst()).map { abs($0 - $1) }.max()!
        #expect(steps < own * 1.5, "\(steps) \(own)")
    }

    @Test func volumeAndFades() async throws {
        var loud = Clip(mediaID: f.sine.id, duration: 90), fast = Clip(mediaID: f.sine.id, start: 120, duration: 60, speed: 2)
        (loud.volume, loud.fadeIn, loud.fadeOut, fast.volume) = (4, 30, 15, 0.5)
        let s = try await mix(project([loud, fast]))
        #expect(abs(peak(s, 1.1, 2.4) - 0.4) < 0.002, "volume 4 is 12 dB more")
        #expect(abs(peak(s, 0.49, 0.51) - 0.2) < 0.01 && abs(peak(s, 2.74, 2.76) - 0.2) < 0.02 && peak(s, 0, 0.01) < 0.01)
        #expect(peak(s, 3.05, 3.95) < 0.001)
        #expect(abs(peak(s, 4.2, 5.8) - 0.05) < 0.004)
        var muted = project([loud])
        muted.tracks[1].muted = true
        let silence = try await mix(muted)
        #expect(peak(silence, 0, 3) == 0)
    }

    /// macOS stretches sound to a slightly wrong length, and all that follows on its track moves.
    @Test func soundStaysInSyncAfterManyChangesOfSpeed() async throws {
        let url = f.folder.appending(path: "beeps.wav"), beep = "0.5*sin(2*PI*1000*t)*lt(mod(t\\,1)\\,0.01)"
        try tool("ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", "aevalsrc=\(beep)|\(beep):s=48000:d=10", "-c:a", "pcm_s16le", url.path])
        let media = try #require(await Task { @MainActor in await Editor().importFiles([url]) }.value.first)
        var p = Project(media: [media], magnet: false)
        p.tracks.append(Track(kind: .audio, clips: (0..<24).map { Clip(mediaID: media.id, start: $0 * 40, duration: 40, sourceIn: $0 % 2 == 0 ? 7 : 15, speed: $0 % 2 == 0 ? 1.3 : 1) }))
        let s = try await mix(p)
        for clip in p.tracks[1].clips where clip.speed == 1 {
            let wanted = clip.start * 1600 + 24000, first = s[(wanted - 2400)...].firstIndex { abs($0) > 0.05 } ?? 0
            #expect(abs(first - wanted) < 48, "\(Double(first - wanted) / 48) ms at \(clip.start)")
        }
    }

    /// Fades are smooth, whatever length the tap is told: compare every 10 ms with a straight line.
    @Test func fadesAreSmoothAtOtherSpeeds() async throws {
        for speed in [2.0, 0.5] {
            var clip = Clip(mediaID: f.sine.id, duration: 60, speed: speed)
            clip.fadeIn = 60
            let s = try await mix(project([clip]))
            let off = stride(from: 0.3, to: 1.9, by: 0.01).map { abs(Double(peak(s, $0, $0 + 0.01)) - 0.05 * ($0 + 0.01)) }.max()!
            #expect(off < 0.008, "\(off) of 0.1 at speed \(speed)")
            #expect(peak(s, 1.92, 1.96) > 0.09, "the end of a slow clip is there, \(s.count) samples")
        }
    }

    /// Level of 9 kHz, which speech hardly has.
    private func tone(_ s: [Float], _ from: Double, _ to: Double) -> Double {
        var re = 0.0, im = 0.0
        let range = Int(from * 48000)..<Int(to * 48000)
        for i in range { let a = 2 * Double.pi * 9000 * Double(i) / 48000; re += Double(s[i]) * cos(a); im += Double(s[i]) * sin(a) }
        return 20 * log10(2 * hypot(re, im) / Double(range.count))
    }

    @Test func musicGoesDownUnderSpeech() async throws {
        let heard = try #require(await Hearing.shared.of(f.voice.url)), bed = try #require(await Hearing.shared.of(f.high.url))
        let start = try #require(heard.speech.first?.lowerBound), end = try #require(heard.speech.last?.upperBound)
        print("TIMING speech heard from \(start) to \(end), voice \(heard.loudness!) LUFS, bed \(bed.loudness!) LUFS")
        #expect(heard.isVoice && !bed.isVoice && abs(start - 4) < 0.3)
        let length = Int(f.voice.seconds * 30)
        var p = project([Clip(mediaID: f.voice.id, duration: length)], [Clip(mediaID: f.high.id, duration: length)])
        let s = try await mix(p)
        let wanted = min(0, heard.loudness! - Duck.distance - bed.loudness!), down = tone(s, start + 1, start + 2) - tone(s, 1, 3)
        #expect(abs(down - wanted) < 1, "\(down) dB, wanted \(wanted)")
        #expect(abs(tone(s, end + 1, end + 2) - tone(s, 1, 3)) < 0.2, "and comes back")
        #expect(abs(tone(s, start - 0.5, start - 0.25) - tone(s, 1, 3)) < 0.2)
        // Music that is low already stays as it is.
        p.tracks[2].clips[0].volume = pow(10, (wanted - 1) / 20)
        #expect(p.ducks().values.joined().isEmpty)
        p.ducking = false
        #expect(!p.findings().contains { $0.text.contains("too loud") })
        p.tracks[2].clips[0].volume = 1
        #expect(p.findings().contains { $0.text.contains("too loud") && $0.clips == [p.tracks[2].clips[0].id] } && p.ducks().isEmpty)
        let off = try await mix(p)
        #expect(abs(tone(off, start + 1, start + 2) - tone(off, 1, 3)) < 1)
    }

    @Test func whatWasHeardIsKeptOnDisk() async throws {
        let cache = f.folder.appending(path: "heard"), heard = try await Hearing.file(f.voice.url, cache: cache)
        let stored = try #require(try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil).first)
        #expect(try JSONDecoder().decode(Heard.self, from: Data(contentsOf: stored)) == heard && heard.isVoice)
        try JSONEncoder().encode(Heard(loudness: -1)).write(to: stored)
        #expect(try await Hearing.file(f.voice.url, cache: cache) == Heard(loudness: -1), "it does not listen again")
        try Data("broken".utf8).write(to: stored)
        let again = try await Hearing.file(f.voice.url, cache: cache)
        // Two readings of a file differ by a rounding error.
        #expect(again.speech == heard.speech && again.isVoice && abs(again.loudness! - heard.loudness!) < 0.001)
    }

    @Test func oneLineInALongQuietShotIsAVoice() async throws {
        let long = f.folder.appending(path: "long.wav")
        try tool("ffmpeg", ["-v", "error", "-y", "-i", f.voice.url.path, "-af", "atrim=4:7,adelay=15000:all=1,apad=whole_dur=120", long.path])
        let heard = try #require(await Hearing.shared.of(long))
        #expect(heard.isVoice && !heard.speech.isEmpty && heard.speech.allSatisfy { $0.lowerBound > 14.5 && $0.upperBound < 18.5 }, "\(heard)")
    }

    /// Listening to long files can take a minute. Progress moves and never goes back.
    @MainActor @Test func exportCanBeCancelledWhileItListens() async throws {
        let long = f.folder.appending(path: "hour.wav")
        try tool("ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", "anoisesrc=a=0.1:r=8000:d=3600", long.path])
        let media = try #require(await Editor().importFiles([long]).first)
        var p = project([Clip(mediaID: media.id, duration: 90)], [Clip(mediaID: f.sine.id, duration: 90)])
        p.media.append(media)
        let target = f.folder.appending(path: "listening.mp4"), task = Task { [p] in try await Preview().export(p, to: target) { _ in } }
        try await Task.sleep(for: .milliseconds(500))
        let start = Date.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Hearing.known(long) == nil && Date.now.timeIntervalSince(start) < 1)
        var steps: [Double] = []
        try await Preview().export(project([Clip(mediaID: f.noise.id, duration: 300)]), to: target) { steps.append($0) }
        #expect(steps == steps.sorted() && steps.last == 1 && steps.filter { $0 < 0.1 }.count > 4, "\(steps)")
    }

    @MainActor @Test func thePlayerUsesTheSameMix() async throws {
        let e = Editor()
        e.edit { [f] p in
            p.media = [f.voice, f.high]
            p.tracks += [Track(kind: .audio, clips: [Clip(mediaID: f.voice.id, duration: 240)]), Track(kind: .audio, clips: [Clip(mediaID: f.high.id, duration: 240)])]
        }
        for _ in 0..<500 where e.preview.player.currentItem?.audioMix == nil || Hearing.known(f.voice.url) == nil { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(200))
        let mix = try #require(e.preview.player.currentItem?.audioMix)
        #expect(mix.inputParameters.count == 2 && mix.inputParameters.allSatisfy { $0.audioTapProcessor != nil })
        e.edit { $0.tracks[1].clips[0].grade.contrast = 1.2 }
        #expect(e.preview.player.currentItem?.audioMix === mix, "a change of the picture leaves the sound alone")
        e.edit { $0.tracks[2].clips[0].volume = 0.5 }
        #expect(e.preview.player.currentItem?.audioMix !== mix)
    }

    /// Level of a tone in every 10 ms, 0 to 1 of full scale.
    private func levels(_ s: [Float], _ hertz: Double) -> [Double] {
        stride(from: 0, to: s.count - 479, by: 480).map { at in
            var re = 0.0, im = 0.0
            for i in at..<(at + 480) { let a = 2 * Double.pi * hertz * Double(i) / 48000; re += Double(s[i]) * cos(a); im += Double(s[i]) * sin(a) }
            return 2 * hypot(re, im) / 480
        }
    }

    @Test func detachedSoundMakesJAndLCuts() async throws {
        let urls = try [(1000, "a.mov"), (3000, "b.mov")].map { hertz, name in
            let url = f.folder.appending(path: name)
            try tool("ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", "color=gray:s=320x180:r=30:d=5", "-f", "lavfi",
                                "-i", "aevalsrc=0.1*sin(2*PI*\(hertz)*t)|0.1*sin(2*PI*\(hertz)*t):s=48000:d=5", "-c:v", "libx264", "-c:a", "pcm_s16le", url.path])
            return url
        }
        let media = await Task { @MainActor in await Editor().importFiles(urls) }.value
        // Pictures cut at frame 60. J: b is heard 15 frames early. L: a is heard 15 frames longer, with a fade out.
        for (name, first, second) in [("J", (0, 60, 0, 0), (45, 75, 0, 0)), ("L", (0, 75, 0, 15), (60, 60, 15, 0))] {
            var p = Project(media: media, magnet: false)
            p.tracks = [Track(kind: .video, isMain: true, clips: [Clip(mediaID: media[0].id, duration: 60, volume: 0), Clip(mediaID: media[1].id, start: 60, duration: 60, sourceIn: 15, volume: 0)]),
                        Track(kind: .audio, clips: [Clip(mediaID: media[0].id, start: first.0, duration: first.1, sourceIn: first.2, fadeOut: first.3, audioOnly: true)]),
                        Track(kind: .audio, clips: [Clip(mediaID: media[1].id, start: second.0, duration: second.1, sourceIn: second.2, audioOnly: true)])]
            p.ducking = false
            let result = try await export(p, "\(name).mov", .master)
            var file: [Float] = []
            let asset = AVURLAsset(url: result.url), track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
            try readSamples(asset, [track]) { file += LoudnessMeter.channel(0, of: 2, $0) }
            for (where_, samples) in [("mix", try await mix(p)), ("file", file)] {
                let a = levels(samples, 1000), b = levels(samples, 3000), cutA = (first.0 + first.1) * 10 / 3, startB = second.0 * 10 / 3
                #expect(a[2..<(cutA - (first.3 > 0 ? 51 : 2))].allSatisfy { abs($0 - 0.1) < 0.003 }, "\(name) \(where_)")
                #expect(a[(cutA + 1)..<390].allSatisfy { $0 < 0.001 } && b[0..<(startB - 1)].allSatisfy { $0 < 0.001 }, "\(name) \(where_)")
                #expect(b[(startB + 2)..<397].allSatisfy { abs($0 - 0.1) < 0.003 }, "\(name) \(where_)")
                if first.3 > 0 { #expect(abs(a[cutA - 25] - 0.05) < 0.004, "half way down the fade") }
            }
        }
    }

    // MARK: Export

    @MainActor private func export(_ p: Project, _ name: String, _ preset: ExportPreset = .youtube, loudness: Bool = true) async throws -> ExportResult {
        try await Preview().export(p, to: f.folder.appending(path: name), preset: preset, loudness: loudness) { _ in }
    }

    @Test func exportsAtTheTargetLoudness() async throws {
        for (name, media, preset) in [("quiet", f.sine, ExportPreset.youtube), ("loud", f.loud, .vertical), ("noise", f.noise, .vertical)] {
            var p = project([Clip(mediaID: media.id, duration: 150)])
            if name == "quiet" { p.tracks[1].clips[0].volume = 0.5 }
            let r = try await export(p, name + ".mp4", preset), other = try ebur128(r.url)
            print("TIMING \(name): \(r.loudness!) LUFS \(r.truePeak!) dBTP, ffmpeg \(other), limited \(r.limited) dB")
            #expect((r.limited > 3) == (name == "loud"))
            #expect(abs(other.loudness + 14) <= 0.5 && other.peak <= -1 && abs(r.loudness! - other.loudness) < 0.15, "\(name)")
        }
        let own = try await export(project([Clip(mediaID: f.sine.id, duration: 150)]), "own.mp4", loudness: false)
        #expect(abs(own.loudness! + 20) < 0.2, "switched off, the level stays")
        var silent = project([Clip(mediaID: f.sine.id, duration: 60)])
        silent.tracks[1].muted = true
        let nothing = try await export(silent, "silent.mp4")
        #expect(nothing.loudness == nil)
    }

    private func probe(_ url: URL) throws -> [String: String] {
        let text = try tool("ffprobe", ["-v", "error", "-show_entries",
            "stream=codec_name,profile,width,height,pix_fmt,color_range,color_space,color_transfer,color_primaries,bit_rate,sample_rate,channels,bits_per_raw_sample,nb_frames", "-of", "flat", url.path])
        return Dictionary(text.split(separator: "\n").filter { $0.contains("=") }.map { line in
            let part = line.split(separator: "=", maxSplits: 1)
            return (String(part[0]).replacingOccurrences(of: "streams.stream.", with: ""), part[1].trimmingCharacters(in: ["\""]))
        }, uniquingKeysWith: { a, _ in a })
    }

    @Test func presetsMeetTheirNumbers() async throws {
        // Ten seconds: the encoder needs some to settle on its bitrate.
        var p = project([Clip(mediaID: f.noise.id, duration: 300)])
        p.tracks[0].clips = (0..<3).map { Clip(mediaID: f.film.id, start: $0 * 100, duration: 100) }
        for (preset, size, codec, pixels, mbps) in [(ExportPreset.youtube, "1920x1080", "hevc", "yuv420p10le", 16.0), (.youtube4K, "3840x2160", "hevc", "yuv420p10le", 45),
                                                    (.vertical, "1080x1920", "h264", "yuv420p", 12), (.master, "1920x1080", "prores", "yuv422p10le", 0)] {
            p.ratio = preset == .vertical ? .vertical : .wide
            let time = Date.now, r = try await export(p, "\(preset).\(preset == .master ? "mov" : "mp4")", preset), i = try probe(r.url)
            print("TIMING \(preset): \(Date.now.timeIntervalSince(time)) s for 10 s, video \(Double(i["0.bit_rate"] ?? "")! / 1e6) Mbps, sound \(i["1.bit_rate"] ?? "") bps, \(r.bytes) bytes, expected \(Int(preset.bytes(p)))")
            #expect("\(i["0.width"]!)x\(i["0.height"]!)" == size && i["0.codec_name"] == codec && i["0.pix_fmt"] == pixels && i["0.nb_frames"] == "300", "\(i)")
            #expect([i["0.color_space"], i["0.color_transfer"], i["0.color_primaries"]] == ["bt709", "bt709", "bt709"])
            #expect(i["1.sample_rate"] == "48000" && i["1.channels"] == "2" && i["1.codec_name"] == (preset == .master ? "pcm_s24le" : "aac"))
            let head = try FileHandle(forReadingFrom: r.url).read(upToCount: 4096)!, moov = head.range(of: Data("moov".utf8))
            #expect(moov != nil && head.range(of: Data("mdat".utf8), in: 0..<(moov?.lowerBound ?? 0)) == nil, "the index comes first")
            if preset == .master {
                let whole = try ebur128(f.noise.url).loudness
                #expect(abs(r.loudness! - whole) < 2, "a master keeps its level")
                continue
            }
            #expect(abs(Double(i["0.bit_rate"]!)! / 1e6 / mbps - 1) < 0.15)
            let keys = try tool("ffprobe", ["-v", "error", "-select_streams", "v", "-skip_frame", "nokey", "-show_entries", "frame=pts_time", "-of", "csv=p=0", r.url.path])
                .split(whereSeparator: { $0 == "\n" || $0 == "," }).compactMap { Double($0) }
            #expect(keys.count >= 20 && zip(keys, keys.dropFirst()).allSatisfy { $1 - $0 <= 0.51 }, "\(preset) \(keys)")
        }
    }

    @Test func fourKLooksLikeTheCanvas() async throws {
        var text = Clip(text: TextStyle(string: "Kala", size: 160), duration: 30), small = Clip(mediaID: f.film.id, duration: 30, sourceIn: 10)
        (text.x, text.y, text.rotation) = (300, 200, 10)
        (small.scale, small.x, small.y) = (0.4, -500, -200)
        small.effects = [Effect(kind: .pixelate, size: 0.5)]
        var p = project()
        p.tracks = [Track(kind: .text, clips: [text]), Track(kind: .video, clips: [small]), Track(kind: .video, isMain: true)]
        let cut = try await Cut(Timing(p), known: [:])
        func pixels(_ scale: Double) async throws -> [UInt8] {
            let generator = AVAssetImageGenerator(asset: cut.composition)
            generator.videoComposition = cut.picture(p, scale: scale)
            (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
            let image = try await generator.image(at: CMTime(value: 5, timescale: 30)).image
            #expect(image.width == Int(1920 * scale))
            let context = CGContext(data: nil, width: 480, height: 270, bitsPerComponent: 8, bytesPerRow: 1920, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 480, height: 270))
            return Array(UnsafeRawBufferPointer(start: context.data!, count: 480 * 270 * 4))
        }
        let (hd, uhd) = (try await pixels(1), try await pixels(2)), off = zip(hd, uhd).map { abs(Int($0) - Int($1)) }
        #expect(off.reduce(0, +) < off.count, "mean difference \(Double(off.reduce(0, +)) / Double(off.count)) of 255")
        #expect(hd.reduce(0) { $0 + Int($1) } > 3_000_000 * 11, "there is a picture to compare")
    }

    @Test func warnsAboutPlatformLimits() {
        var p = project([Clip(mediaID: f.sine.id, duration: 30 * 700)])
        #expect(ExportPreset.vertical.warnings(p).count == 4, "\(ExportPreset.vertical.warnings(p))")
        #expect(ExportPreset.youtube.warnings(p).isEmpty)
        p.ratio = .vertical
        p.tracks[1].clips[0].duration = 30 * 60
        #expect(ExportPreset.vertical.warnings(p).isEmpty)
    }

    @MainActor @Test func panelShowsItsNumbers() throws {
        let e = Editor()
        e.edit { [f] p in p.media = [f.sine]; p.tracks.append(Track(kind: .audio, clips: [Clip(mediaID: f.sine.id, duration: 30 * 300)])) }
        let view = NSHostingView(rootView: ExportPanel(editor: e) { _ in }.preferredColorScheme(.dark))
        view.frame = CGRect(origin: .zero, size: view.fittingSize)
        #expect(view.fittingSize.height > 200 && view.fittingSize.height < 600)
        guard let path = ProcessInfo.processInfo.environment["KALA_PNG"] else { return }
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        (window.isReleasedWhenClosed, window.contentView) = (false, view)
        window.orderBack(nil)
        RunLoop.main.run(until: .now + 0.5)
        try tool("/usr/sbin/screencapture", ["-x", "-o", "-l\(window.windowNumber)", path])
        window.close()
    }
}
