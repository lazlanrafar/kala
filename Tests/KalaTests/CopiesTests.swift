import Accelerate
import AVFoundation
import SwiftUI
import Testing
@testable import Kala

/// Processed copies of files, and the first two kinds: reversed clips and cleaned voices.
@Suite(.serialized) @MainActor
final class CopiesTests {
    /// False on a Mac without Apple's voice isolation.
    nonisolated static let cleans: Bool = {
        var wanted = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        return AudioComponentFindNext(nil, &wanted) != nil
    }()
    let folder = FileManager.default.temporaryDirectory.appending(path: "kala-copies-\(UUID().uuidString)")
    let editor: Editor
    private var files: FileManager { .default }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        editor = Editor(file: folder.appending(path: "project.json"))
        editor.preview.voice.copies.folder = folder.appending(path: "voice")
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    @discardableResult private func tool(_ path: String, _ arguments: [String]) throws -> Int32 {
        let p = Process()
        (p.executableURL, p.arguments, p.standardOutput, p.standardError) = (URL(filePath: path), arguments, FileHandle.nullDevice, FileHandle.nullDevice)
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0, "\(path) \(arguments)")
        return p.terminationStatus
    }

    /// Three seconds of noise, a voice in it from second 1 on, and then noise again. `clean` is the same without the noise.
    private func voice(_ name: String = "a.wav", rate: Int = 48000, channels: Int = 1, noise: Double = 0.02, more: [String] = []) throws -> (noisy: URL, clean: URL) {
        let spoken = folder.appending(path: "say.aiff"), clean = folder.appending(path: "clean-" + name + ".wav"), noisy = folder.appending(path: name)
        if !files.fileExists(atPath: spoken.path) { try tool("/usr/bin/say", ["-v", "Samantha", "-o", spoken.path, "Today we are going to talk about the city, the people who live there, and why they stay."]) }
        try tool("/opt/homebrew/bin/ffmpeg", ["-v", "error", "-y", "-i", spoken.path, "-af", "adelay=1000:all=1,apad=pad_dur=2", "-ar", "\(rate)", "-ac", "\(channels)", "-c:a", "pcm_f32le", clean.path])
        try tool("/opt/homebrew/bin/ffmpeg", ["-v", "error", "-y", "-i", clean.path, "-f", "lavfi", "-i", "anoisesrc=c=pink:r=\(rate):a=\(noise * 5):seed=7", "-filter_complex", "[0][1]amix=duration=first:normalize=0", "-ac", "\(channels)", "-ar", "\(rate)"] + more + [noisy.path])
        return (noisy, clean)
    }

    private func samples(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url), tracks = try await asset.loadTracks(withMediaType: .audio)
        var all: [Float] = []
        try readSamples(asset, tracks) { all += LoudnessMeter.channel(0, of: 2, $0) }
        return all
    }

    private func mix(_ p: Project) async throws -> [Float] {
        let cut = try await Cut(Timing(p), known: [:])
        #expect(cut.missing.isEmpty)
        var all: [Float] = []
        try cut.readSamples(cut.visuals(p).1) { all += LoudnessMeter.channel(0, of: 2, $0) }
        return all
    }

    private func db(_ s: [Float], _ from: Double, _ to: Double) -> Double { 10 * log10(Double(vDSP.meanSquare(s[Int(from * 48000)..<min(Int(to * 48000), s.count)])) + 1e-14) }

    /// How many samples `b` is later than `a`, in tenths, with the size of `a` in it and how alike they are.
    private func offset(_ a: [Float], _ b: [Float], _ from: Double = 1.5, _ to: Double = 4) -> (samples: Double, gain: Double, alike: Double) {
        let range = Int(from * 48000)..<Int(to * 48000), own = Array(a[range])
        func match(_ d: Int) -> Double { Double(vDSP.dot(own, b[(range.lowerBound + d)..<(range.upperBound + d)])) }
        let tried = (-600...600).map(match), best = tried.indices.dropFirst().dropLast().max { tried[$0] < tried[$1] }!
        let (l, m, r) = (tried[best - 1], tried[best], tried[best + 1]), power = Double(vDSP.sumOfSquares(own)), d = best - 600
        return (Double(d) + (l - r) / (2 * (l - 2 * m + r)), m / power, m / (power * Double(vDSP.sumOfSquares(b[(range.lowerBound + d)..<(range.upperBound + d)]))).squareRoot())
    }

    // MARK: Copies

    @Test func theNameChangesWithEverythingThatMatters() throws {
        let a = folder.appending(path: "a.bin"), b = folder.appending(path: "b.bin")
        try Data("one".utf8).write(to: a)
        try files.copyItem(at: a, to: b)
        let key = try Copies.key(a, 1, 2, settings: "x 1")
        #expect(try Copies.key(b, 1, 2, settings: "x 1") == key, "a moved file is the same file")
        #expect(try Set([key, Copies.key(a, 1, 3, settings: "x 1"), Copies.key(a, 0, 2, settings: "x 1"), Copies.key(a, 1, 2, settings: "x 2"), Copies.key(a, settings: "x 1")]).count == 5)
        try Data("two".utf8).write(to: a)
        #expect(try Copies.key(a, 1, 2, settings: "x 1") != key)
    }

    @Test func workWaitsItsTurnAndLeavesNothingHalf() async throws {
        let copies = Copies(folder.appending(path: "made")), sound = try voice().clean
        final class Log: @unchecked Sendable { var lines: [String] = [] }
        let log = Log(), slow = Task {
            try await copies.make("slow.wav", report: { _ in }) { url, _ in
                log.lines.append("slow")
                try Data("half".utf8).write(to: url)
                try await Task.sleep(for: .seconds(30))
            }
        }
        while log.lines.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try files.contentsOfDirectory(atPath: copies.folder.path).count == 1)
        let waiting = Task { try await copies.make("never.wav", report: { _ in }) { _, _ in log.lines.append("never") } }
        let next = Task { try await copies.make("next.wav", report: { _ in }) { url, _ in log.lines.append("next"); try FileManager.default.copyItem(at: sound, to: url) } }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(log.lines == ["slow"], "one at a time, and a cancel does not wait for its turn")
        slow.cancel()
        await #expect(throws: CancellationError.self) { try await slow.value }
        let made = try await next.value
        #expect(log.lines == ["slow", "next"])
        #expect(try files.contentsOfDirectory(atPath: copies.folder.path) == ["next.wav"])
        // It is found again, unless it is damaged or gone.
        func again() async throws { _ = try await copies.make("next.wav", report: { _ in }) { url, _ in log.lines.append("again"); try FileManager.default.copyItem(at: sound, to: url) } }
        try await again()
        #expect(log.lines.count == 2)
        try Data("broken".utf8).write(to: made)
        try await again()
        #expect(log.lines.count == 3 && files.contentsEqual(atPath: made.path, andPath: sound.path))
        try files.removeItem(at: made)
        try await again()
        #expect(log.lines.count == 4)
        await #expect(throws: EngineError.self) { _ = try await copies.make("bad.wav", report: { _ in }) { url, _ in try Data("half".utf8).write(to: url); throw EngineError("no") } }
        #expect(try files.contentsOfDirectory(atPath: copies.folder.path) == ["next.wav"])
    }

    @Test func theOldestUnusedFilesMakeRoom() throws {
        for (i, name) in ["old", "used", "second", "third", ".half"].enumerated() {
            let file = folder.appending(path: name)
            try Data(count: 100).write(to: file)
            try files.setAttributes([.modificationDate: Date.now - 1000 + Double(i)], ofItemAtPath: file.path)
        }
        var gone: [String] = []
        func clean(_ limit: Int) throws { try Copies.clean(folder, used: ["used"], limit: limit) { gone.append($0.lastPathComponent); try FileManager.default.removeItem(at: $0) } }
        try clean(500)
        #expect(gone.isEmpty)
        try clean(350)
        #expect(gone == ["old", "second"])
        try clean(0)
        #expect(gone == ["old", "second", "third"], "never one in use or in the making")
    }

    @Test func reversedCopiesAreFoundAgain() async throws {
        let sound = try #require(await editor.importFiles([try voice().noisy]).first)
        // Its own, since other tests reverse at the same time.
        let reverser = Reverser()
        reverser.copies.folder = folder.appending(path: "reversed")
        func reverse(_ editor: Editor, _ p: Project) async throws -> Media {
            editor.edit { $0 = p }
            try await reverser.reverse(p.tracks[1].clips, editor) { change in editor.edit { change(&$0) } }
            return try #require(editor.project.media(editor.project.tracks[1].clips[0].mediaID))
        }
        let p = Project(media: [sound], tracks: [Track(kind: .video, isMain: true), Track(kind: .audio, clips: [Clip(mediaID: sound.id, duration: 60)])])
        let made = try await reverse(editor, p), date = try files.attributesOfItem(atPath: made.url.path)[.modificationDate] as? Date
        // Another project gets the same file.
        let other = try await reverse(Editor(file: folder.appending(path: "other.json")), p)
        #expect(other.url == made.url && other.id != made.id)
        #expect(try files.attributesOfItem(atPath: made.url.path)[.modificationDate] as? Date == date)
        // A file that an older version made stays in use, and so does any while the original is away.
        var old = made
        old.url = folder.appending(path: "reversed/\(UUID().uuidString).mov")
        try files.copyItem(at: made.url, to: old.url)
        var q = p
        q.media.append(old)
        #expect(try await reverse(editor, q).id == old.id)
        q.media[1] = made
        try files.moveItem(at: sound.url, to: folder.appending(path: "away.wav"))
        #expect(try await reverse(editor, q).id == made.id)
        await #expect(throws: EngineError.self) { _ = try await reverse(editor, p) }
    }

    // MARK: Clean Voice

    @Test(.enabled(if: cleans), arguments: [(48000, 1), (48000, 2), (44100, 1), (44100, 2)]) func cleanedSoundIsInStep(_ rate: Int, _ channels: Int) async throws {
        let (noisy, clean) = try voice(rate: rate, channels: channels), out = folder.appending(path: "out.m4a")
        try await VoiceCleaner.isolate(noisy, to: out) { _ in }
        let a = try await samples(clean), b = try await samples(out), n = try await samples(noisy)
        let found = offset(a, b)
        print("TIMING clean voice \(rate) Hz \(channels) ch: \(found), pause \(db(n, 0.2, 0.9)) to \(db(b, 0.2, 0.9)) dB, \(a.count) and \(b.count) samples")
        #expect(abs(found.samples) < 5 && abs(20 * log10(found.gain)) < 1 && found.alike > 0.97)
        #expect(db(b, 0.2, 0.9) < db(n, 0.2, 0.9) - 25, "the noise is gone")
        #expect(abs(a.count - b.count) < 100)
        // A plain copy without anything to clean, from start to end.
        #expect(abs(offset(a, b, 3, 4.5).samples - offset(a, b, 1.2, 2.5).samples) < 2, "and it stays in step")
    }

    @Test(.enabled(if: cleans)) func soundThatBeginsLateStaysLate() async throws {
        let clean = try voice().clean, film = folder.appending(path: "late.mov"), out = folder.appending(path: "out.m4a")
        try tool("/opt/homebrew/bin/ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", "color=gray:s=320x180:r=30:d=8", "-itsoffset", "0.5", "-i", clean.path, "-map", "0:v", "-map", "1:a", "-c:v", "h264_videotoolbox", "-c:a", "aac", film.path])
        let media = try #require(await editor.importFiles([film]).first)
        var p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [Clip(mediaID: media.id, duration: 200, cleanVoice: 1)])])
        try await editor.preview.voice.make(media)
        try await VoiceCleaner.isolate(film, to: out) { _ in }
        let cleaned = try await mix(p)
        p.tracks[0].clips[0].cleanVoice = nil
        let found = offset(try await mix(p), cleaned, 2, 4.5)
        #expect(abs(found.samples) < 5 && found.alike > 0.97, "\(found)")
        #expect(abs(offset(try await samples(clean), cleaned.dropFirst(24000).map { $0 }, 2, 4).samples) < 48)
    }

    private func project(_ media: Media, _ clips: [Clip]) -> Project {
        Project(media: [media], tracks: [Track(kind: .video, isMain: true), Track(kind: .audio, clips: clips)], magnet: false)
    }

    @Test(.enabled(if: cleans)) func strengthMixesBothSounds() async throws {
        let (noisy, clean) = try voice(rate: 44100), media = try #require(await editor.importFiles([noisy]).first), a = try await samples(clean)
        let clip = Clip(mediaID: media.id, duration: 180)
        let original = try await mix(project(media, [clip]))
        try await editor.preview.voice.make(media)
        func heard(_ strength: Double, _ change: (inout Clip) -> Void = { _ in }) async throws -> [Float] {
            var c = clip
            c.cleanVoice = strength
            change(&c)
            return try await mix(project(media, [c]))
        }
        let none = try await heard(0)
        #expect(abs(none.count - original.count) < 100 && zip(none, original).allSatisfy { abs($0 - $1) < 1e-6 }, "0% is the original")
        for (strength, less) in [(0.5, 6.0), (0.7, 10.5), (1, 30)] {
            let s = try await heard(strength), found = offset(a, s), down = db(original, 0.2, 0.9) - db(s, 0.2, 0.9)
            print("TIMING strength \(strength): noise down \(down) dB, voice \(found)")
            #expect(strength == 1 ? down > less : abs(down - less) < 0.7)
            // No echo: both sounds are one.
            #expect(abs(20 * log10(found.gain)) < 0.7 && found.alike > 0.97 && abs(found.samples) < 3)
        }
        // Volume, fades and trims work on the cleaned sound too.
        let whole = try await heard(1), quiet = try await heard(1) { $0.volume = 0.5 }
        #expect(abs(db(whole, 1.5, 4) - db(quiet, 1.5, 4) - 6.02) < 0.1)
        #expect(try await db(heard(1) { ($0.volume, $0.fadeIn) = (1, 90) }, 1.2, 1.4) < db(whole, 1.2, 1.4) - 3)
        let trimmed = try await heard(1) { ($0.sourceIn, $0.duration) = (30, 120) }
        #expect(abs(offset(Array(whole.dropFirst(48000)), trimmed, 0.5, 3).samples) < 1)
    }

    @Test(.enabled(if: cleans)) func aSplitIsNotHeard() async throws {
        let noisy = try voice().noisy, media = try #require(await editor.importFiles([noisy]).first)
        try await editor.preview.voice.make(media)
        var p = project(media, [Clip(mediaID: media.id, duration: 180, cleanVoice: 0.7)])
        let whole = try await mix(p), id = p.tracks[1].clips[0].id
        let timing = Timing(p)
        let right = try #require(p.split(at: 70, ids: [id]).first?.right)
        #expect(Timing(p) == timing)
        #expect(zip(try await mix(p), whole).allSatisfy { abs($0 - $1) < 1e-4 })
        // Off for the second half: it plays on, and only the noise comes back.
        p.update(right) { $0.cleanVoice = nil }
        #expect(Timing(p) == timing, "nothing is built again")
        let half = try await mix(p)
        #expect(zip(half.prefix(110_000), whole).allSatisfy { abs($0 - $1) < 1e-4 })
        #expect(abs(db(half, 2.32, 2.35) - db(whole, 2.32, 2.35)) < 3)
        #expect(db(half, 7 / 6 * 5, 6) > db(whole, 7 / 6 * 5, 6) + 8 || half.count < 288_000)
    }

    @Test(.enabled(if: cleans), arguments: [0.5, 1.5]) func otherSpeedsHaveNoEcho(_ speed: Double) async throws {
        let (noisy, _) = try voice(noise: 0.001), media = try #require(await editor.importFiles([noisy]).first)
        var clip = Clip(mediaID: media.id, duration: Int(180 / speed), speed: speed)
        let plain = try await mix(project(media, [clip]))
        try await editor.preview.voice.make(media)
        clip.cleanVoice = 0.5
        let mixed = try await mix(project(media, [clip])), from = 1.5 / speed, to = 4 / speed
        // A stretched wave has another phase each time, so only how loud it is can be compared: the level in every ms, from 5 ms.
        func shape(_ s: [Float]) -> [Float] {
            let all = stride(from: 0, to: s.count - 240, by: 48).map { vDSP.rootMeanSquare(s[$0..<($0 + 240)]) }, mean = vDSP.mean(all)
            return all.map { $0 - mean }
        }
        let a = shape(plain), b = shape(mixed), range = Int(from * 1000)..<Int(to * 1000)
        func match(_ d: Int) -> Float { vDSP.dot(a[range], b[(range.lowerBound + d)..<(range.upperBound + d)]) / vDSP.sumOfSquares(a[range]) }
        let late = (-50...50).max { match($0) < match($1) }!, level = db(mixed, from, to) - db(plain, from, to)
        print("TIMING speed \(speed): \(late) ms late, alike \(match(late)), level \(level) dB")
        // The stretching itself is up to a few ms off, with any sound.
        #expect(abs(late) <= 3 && match(late) > 0.9 && abs(level) < 0.5)
    }

    @Test(.enabled(if: cleans)) func aReversedVoiceIsCleanedToo() async throws {
        let (noisy, clean) = try voice(), sound = try #require(await editor.importFiles([noisy]).first), url = folder.appending(path: "back.mov")
        try await Reverser.write(Reversed(url: noisy, from: 0, to: 5), of: sound, to: url) { _ in }
        let media = Media(url: url, kind: .audio, seconds: 5, hasAudio: true, reversed: Reversed(url: noisy, from: 0, to: 5))
        try await editor.preview.voice.make(media)
        let s = try await mix(project(media, [Clip(mediaID: media.id, duration: 150, cleanVoice: 1)])), back = Array(try await samples(clean).prefix(240_000).reversed())
        let found = offset(back, s, 1, 3.5)
        #expect(abs(found.samples) < 5 && found.alike > 0.97, "\(found)")
        #expect(db(s, 4.2, 4.8) < -70)
    }

    @Test(.enabled(if: cleans)) func theEditorCleansInTheBackgroundAndExportWaits() async throws {
        let noisy = try voice().noisy, media = try #require(await editor.importFiles([noisy]).first), preview = editor.preview
        func until(_ done: () -> Bool) async throws { for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(10)) } }
        editor.edit { $0 = self.project(media, [Clip(mediaID: media.id, duration: 170)]) }
        try await until { preview.player.currentItem != nil }
        let before = preview.player.currentItem
        let id = editor.project.tracks[1].clips[0].id
        editor.selection = [id]
        editor.updateSelection("clean voice") { $0.cleanVoice = Clip.cleanStrength }
        #expect(preview.voice.states[media.url] == .working(0) && preview.player.currentItem === before && editor.undoName == "Clean Voice")
        // Turned off at once, nothing is made.
        editor.undo()
        #expect(preview.voice.states.isEmpty && editor.project.clip(id)?.cleanVoice == nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect((try? files.contentsOfDirectory(atPath: folder.appending(path: "voice").path))?.isEmpty != false && VoiceCleaner.known(media.url) == nil)
        editor.redo()
        // The export gets the cleaned sound, also when it is asked for before that is ready.
        let out = folder.appending(path: "out.mov")
        try await preview.export(editor.project, to: out, preset: .master) { _ in }
        try await until { preview.voice.states.isEmpty && preview.player.currentItem !== before }
        let cut = try await Cut(Timing(editor.project), known: [:]), item = try #require(preview.player.currentItem)
        #expect(item.asset.tracks(withMediaType: .audio).count == 3 && cut.composition.tracks(withMediaType: .audio).count == 3)
        let shown = try await mix(editor.project), written = try await samples(out)
        #expect(zip(shown, written).allSatisfy { abs($0 - $1) < 1e-4 })
        #expect(db(written, 0.2, 0.9) < db(try await samples(noisy), 0.2, 0.9) - 9)
        // The strength is only a volume: the same item goes on.
        editor.updateSelection("clean voice") { $0.cleanVoice = 0.3 }
        #expect(preview.player.currentItem === item && preview.voice.states.isEmpty)
        #expect(try files.contentsOfDirectory(atPath: folder.appending(path: "voice").path).count == 2)
        // A copy that was thrown away is made again for the next export.
        let copy = try #require(VoiceCleaner.known(media.url))
        try files.removeItem(at: copy.voice)
        try Data("broken".utf8).write(to: copy.rest)
        try await preview.export(editor.project, to: out, preset: .master) { _ in }
        #expect(try await samples(copy.voice).count == samples(copy.rest).count)
    }

    @Test func aFailureIsToldAndTheOriginalStays() async throws {
        let noisy = try voice().noisy, media = try #require(await editor.importFiles([noisy]).first), preview = editor.preview
        // The folder cannot be made where a file is.
        try Data().write(to: folder.appending(path: "voice"))
        editor.edit { $0 = self.project(media, [Clip(mediaID: media.id, duration: 170, cleanVoice: 0.7)]) }
        for _ in 0..<500 where preview.problem == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(preview.problem == "The voice could not be cleaned in: a.wav" && preview.player.currentItem != nil)
        guard case .failed = preview.voice.states[media.url] else { Issue.record("no reason"); return }
        await #expect(throws: EngineError.self) { try await preview.export(self.editor.project, to: self.folder.appending(path: "out.mov"), preset: .master) { _ in } }
        #expect(!files.fileExists(atPath: folder.appending(path: "out.mov").path))
        guard Self.cleans else { return }
        try files.removeItem(at: folder.appending(path: "voice"))
        preview.cleanAgain([media.url])
        for _ in 0..<1000 where VoiceCleaner.known(media.url) == nil { try await Task.sleep(for: .milliseconds(10)) }
        for _ in 0..<100 where preview.problem != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(preview.problem == nil && preview.voice.states.isEmpty)
    }

    @Test(.enabled(if: cleans)) func loudnessIsMeasuredOnWhatIsHeard() async throws {
        // Loud noise, so that the voice alone is clearly quieter.
        let noisy = try voice(noise: 0.2).noisy, high = folder.appending(path: "high.wav")
        try tool("/opt/homebrew/bin/ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", "aevalsrc=0.5*sin(2*PI*9000*t):s=48000:d=8", high.path])
        let media = await editor.importFiles([noisy, high])
        try #require(media.count == 2)
        try await editor.preview.voice.make(media[0])
        var p = project(media[0], [Clip(mediaID: media[0].id, duration: 170, cleanVoice: 0)])
        p.media = media
        p.tracks.append(Track(kind: .audio, clips: [Clip(mediaID: media[1].id, duration: 170)]))
        let copy = try #require(VoiceCleaner.known(noisy)).voice
        #expect(Set(p.soundFiles) == [noisy, copy, high])
        for file in p.soundFiles { _ = await Hearing.shared.of(file) }
        let original = try #require(Hearing.known(noisy)?.loudness), voice = try #require(Hearing.known(copy)?.loudness)
        #expect(voice < original - 1)
        for strength in [0.4, 0.7, 1] {
            p.tracks[1].clips[0].cleanVoice = strength
            let gain = try #require(p.ducks()[p.tracks[2].clips[0].id]?.first?.gain)
            var alone = p, meter = LoudnessMeter()
            alone.tracks.removeLast()
            let cut = try await Cut(Timing(alone), known: [:])
            try cut.readSamples(cut.visuals(alone).1) { meter.add($0) }
            let bed = try #require(Hearing.known(high)?.loudness), wanted = meter.integrated! - Duck.distance - bed
            print("TIMING strength \(strength): duck \(20 * log10(Double(gain))) dB, measured \(wanted) dB")
            #expect(abs(20 * log10(Double(gain)) - max(-24, wanted)) < 1)
        }
    }

    /// Pictures of the inspector to look at: off, at work, done and failed.
    @Test(.enabled(if: cleans && ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func render() async throws {
        let long = folder.appending(path: "long.wav")
        try tool("/opt/homebrew/bin/ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", "anoisesrc=a=0.1:r=48000:d=900", long.path])
        let media = await editor.importFiles([try voice().noisy, long])
        editor.edit { $0 = Project(media: media, tracks: [Track(kind: .video, isMain: true), Track(kind: .audio, clips: [Clip(mediaID: media[0].id, duration: 170)]), Track(kind: .audio, clips: [Clip(mediaID: media[1].id, duration: 170)])]) }
        func shot(_ track: Int, _ name: String) async throws {
            editor.selection = [editor.project.tracks[track].clips[0].id]
            let view = Inspector(editor: editor, tab: "Audio").modifier(PanelStyle()).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).environment(\.colorScheme, .dark)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 460), styleMask: [.borderless], backing: .buffered, defer: true)
            (window.appearance, window.isReleasedWhenClosed, window.contentView) = (NSAppearance(named: .darkAqua), false, NSHostingView(rootView: view))
            try await Task.sleep(for: .milliseconds(1500))
            try WindowTests().save(window.contentView!, "voice-" + name)
            window.close()
        }
        try await shot(1, "off")
        editor.updateSelection("clean voice") { $0.cleanVoice = 0.7 }
        try await shot(1, "done")
        editor.selection = [editor.project.tracks[2].clips[0].id]
        editor.updateSelection("clean voice") { $0.cleanVoice = 0.7 }
        try await shot(2, "working")
        editor.undo()
        editor.preview.voice.copies.folder = editor.file!
        editor.saveNow()
        editor.redo()
        try await shot(2, "failed")
    }

    @Test func theSettingIsSavedAndFollowsTheSound() throws {
        let old = #"{"id":"\#(UUID().uuidString)","start":0,"duration":5}"#
        #expect(try JSONDecoder().decode(Clip.self, from: Data(old.utf8)).cleanVoice == nil)
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 10, hasAudio: true), clip = Clip(mediaID: media.id, duration: 100, cleanVoice: 0.4)
        #expect(try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip)) == clip)
        var p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [clip, Clip(mediaID: media.id, start: 100, duration: 50)])])
        p.paste(.sound, of: clip, to: [p.tracks[0].clips[1].id])
        #expect(p.tracks[0].clips[1].cleanVoice == 0.4)
        let sounds = p.detachSound([clip.id])
        #expect(p.clip(clip.id)?.cleanVoice == nil && p.clip(sounds.first!)?.cleanVoice == 0.4)
        p.attachSound(sounds)
        #expect(p.clip(clip.id)?.cleanVoice == 0.4)
        p.tracks[0].clips[0].frozen = true
        #expect(p.voiced == [media])
        p.tracks[0].clips[1].cleanVoice = nil
        #expect(p.voiced.isEmpty)
    }
}
