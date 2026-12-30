import Foundation
import Testing
@testable import Goenting

@MainActor struct SpeechCutTests {
    let talk = Media(url: URL(filePath: "/talk.mov"), kind: .video, seconds: 60, width: 1920, height: 1080, hasAudio: true)

    /// Sound that is loud exactly in the given ranges, over a little noise.
    private func envelope(_ loud: [ClosedRange<Double>], _ length: Double, noise: Double = 30) -> Envelope {
        Envelope((0..<Int(length * 16000)).map { i in
            let t = Double(i) / 16000
            return Int16((loud.contains { $0.contains(t) } ? 8000 : noise) * sin(t * 2 * .pi * 220))
        })
    }
    private func word(_ text: String, _ a: Double, _ b: Double, _ piece: Int = 0) -> Word { Word(text: text, start: a, end: b, piece: piece) }
    private func piece(_ length: Double, at: Double = 0, id: UUID = UUID()) -> Piece { Piece(clip: id, url: talk.url, from: at, length: length, at: at, start: Int(at * 30), duration: Int(length * 30), speed: 1) }

    @Test func onlyLongPausesShrinkAndNoSoundIsLost() throws {
        // Gaps of 0.2, 0.5 and 2 s. The word times are up to 0.15 s wrong, as real ones are.
        let loud = [1.0...1.5, 1.7...2.2, 2.7...3.2, 5.2...5.7], id = UUID()
        let words = [word("a", 1.12, 1.62), word("b", 1.6, 2.1), word("c", 2.82, 3.33), word("d", 5.08, 5.6)]
        let plan = SpeechPlan(words: words, pieces: [piece(8, id: id)], envelope: envelope(loud, 8), rate: .r30)
        #expect(plan.choices.isEmpty && plan.fillers.isEmpty)
        for pause in [0.13, 0.2, 0.4] {
            let holes = try #require(plan.holes(pause: pause, fillers: true, drop: [])[id])
            // Start, the 0.5 s gap unless little would be left of it, the 2 s gap, and the end.
            #expect(holes.count == (pause < 0.4 ? 4 : 3), "\(pause) \(holes)")
            for hole in holes {
                let cut = Double(hole.lowerBound) / 30...Double(hole.upperBound) / 30
                #expect(!loud.contains { $0.overlaps(cut) }, "\(cut) reaches into sound")
            }
            let long = try #require(holes.first { $0.count > 30 && $0.lowerBound > 60 && $0.upperBound < 200 })
            #expect(abs((2 - Double(long.count) / 30) - pause) < 0.1, "the pause that is left")
        }
    }

    @Test func fillersAndTakesGoOnlyAsAsked() throws {
        let loud = [0.0...0.4, 0.5...0.9, 1.0...1.4, 1.5...1.9, 2.4...2.8, 2.9...3.3, 3.4...3.8, 3.9...4.3, 4.4...4.8, 5.2...5.5, 5.9...6.3, 7.2...7.7, 8.6...9.0], id = UUID()
        let text = ["kita", "pergi", "ke", "pasar", "Kita", "pergi", "ke", "pasar", "baru", "eee,", "lalu", nil, "pulang"]
        let words = zip(text, loud).compactMap { t, r in t.map { word($0, r.lowerBound, r.upperBound) } }
        let plan = SpeechPlan(words: words, pieces: [piece(9, id: id)], envelope: envelope(loud, 9), rate: .r30)
        #expect(plan.fillers == ["eee"])
        #expect(plan.choices.map(\.id) == ["r1", "s1"] && plan.choices[0].text == "kita pergi ke pasar" && plan.choices[0].next.hasPrefix("Kita pergi ke pasar baru"))
        func gone(_ t: Double, _ fillers: Bool, _ drop: Set<String>) -> Bool { plan.holes(pause: 0.2, fillers: fillers, drop: drop)[id]?.contains { $0.contains(Int(t * 30)) } ?? false }
        #expect(!gone(5.35, false, []) && gone(5.35, true, []), "the filler")
        #expect(!gone(1, true, []) && gone(0.2, true, ["r1"]) && gone(1.7, true, ["r1"]) && !gone(2.6, true, ["r1"]), "the first take")
        #expect(!gone(7.4, true, []) && gone(7.4, true, ["s1"]), "a sound without words stays until someone decides")
        for hole in plan.holes(pause: 0.2, fillers: true, drop: ["r1", "s1"])[id]! {
            for (i, r) in loud.enumerated() where ![0, 1, 2, 3, 9, 11].contains(i) { #expect(!r.overlaps(Double(hole.lowerBound) / 30...Double(hole.upperBound) / 30)) }
        }
        #expect(SpeechPlan.retakes("bukan karena uang bukan karena cinta tapi karena kamu".split(separator: " ").map(String.init), Array(repeating: 0, count: 9)).isEmpty)
        #expect(SpeechPlan.retakes("a b c a b c a b c d".split(separator: " ").map(String.init), Array(repeating: 0, count: 10)) == [0..<3, 3..<6], "three takes")
    }

    @Test func loudMusicAndSilentClipsAreLeftAlone() {
        let id = UUID(), other = UUID(), words = [word("a", 1, 1.5), word("b", 1.9, 2.4), word("c", 5, 5.5)]
        let plan = SpeechPlan(words: words, pieces: [piece(8, id: id), piece(4, at: 8, id: other)], envelope: envelope([1...1.5, 1.9...2.4, 5...5.5], 12, noise: 5000), rate: .r30)
        let holes = plan.holes(pause: 0.2, fillers: true, drop: [])
        #expect(holes[other] == nil, "a clip without speech is a picture")
        // Only word times are left, so every cut keeps a distance from them.
        for hole in holes[id] ?? [] { for w in words { #expect(!(w.start - 0.1...w.end + 0.1).overlaps(Double(hole.lowerBound) / 30...Double(hole.upperBound) / 30)) } }
    }

    @Test func partsOfASourceGetSafeEdges() {
        let loud = [1.0...1.5, 1.8...2.3, 3.0...3.5], words = [word("a", 1.1, 1.6), word("b", 1.7, 2.2), word("c", 3.1, 3.6)]
        var near = piece(4)
        near.from = 10
        let plan = SpeechPlan(words: words, pieces: [near], envelope: envelope(loud, 4), rate: .r30)
        let b = plan.snug(11.7, 12.2)
        #expect(b.from > 11.5 && b.from <= 11.8 && b.to >= 12.3 && b.to < 13, "\(b)")
        #expect(plan.snug(10.1, 10.6) == (10.1, 10.6), "no speech there")
    }

    @Test func cuttingClosesGapsAndKeepsLinkedText() {
        let e = Editor(), a = Clip(mediaID: talk.id, duration: 300, sourceIn: 30, speed: 2, fadeIn: 5, fadeOut: 6), b = Clip(mediaID: talk.id, start: 300, duration: 100, sourceIn: 900)
        let title = Clip(text: TextStyle(), start: 310, duration: 30), voice = Clip(mediaID: talk.id, start: 0, duration: 200, audioOnly: true), later = Clip(mediaID: talk.id, start: 250, duration: 50, audioOnly: true)
        e.edit { p in
            p.media = [talk]
            for clip in [a, b] { p.place(clip, on: p.tracks[p.mainIndex].id) }
            for clip in [title, voice, later] { p.place(clip, on: nil) }
        }
        let before = e.project
        e.edit { $0.cutOut([a.id: [0..<10, 100..<150]]) }
        let main = e.project.tracks[e.project.mainIndex].clips
        #expect(main.map(\.duration) == [90, 150, 100] && main.map(\.start) == [0, 90, 240] && main.map(\.sourceIn) == [50, 330, 900])
        #expect(main[0].id == a.id && main[0].fadeIn == 5 && main[0].fadeOut == 0 && main[1].fadeOut == 6)
        #expect(e.project.clip(title.id)?.start == 250 && e.project.clip(voice.id)?.start == 0)
        let next = e.project.clip(later.id)!.start
        e.edit { $0.cutOut([voice.id: [50..<90]]) }
        #expect(e.project.clip(later.id)?.start == next - 40 && e.project.tracks[e.project.mainIndex].clips == main, "a voice track closes its own gaps only")
        e.edit { $0.cutOut([b.id: [0..<100]]) }
        #expect(e.project.clip(b.id) == nil)
        for _ in 0..<3 { e.undo() }
        #expect(e.project == before)
    }

    @Test func detachedSoundIsHeardOnceAndStaysInStep() throws {
        let e = Editor(), a = Clip(mediaID: talk.id, duration: 200, sourceIn: 100), b = Clip(mediaID: talk.id, start: 200, duration: 200, sourceIn: 900)
        e.edit { p in
            p.media = [talk]
            for clip in [a, b] { p.place(clip, on: p.tracks[p.mainIndex].id) }
        }
        #expect(Captioner.sources(e, selected: false).map(\.id) == [a.id, b.id])
        var made: Set<UUID> = []
        e.edit { made = $0.detachSound([a.id]) }
        let sound = try #require(made.first)
        #expect(Set(Captioner.sources(e, selected: false).map(\.id)) == [sound, b.id], "the sound of a, and b itself")
        e.selection = [a.id]
        #expect(Captioner.sources(e, selected: true).map(\.id) == [sound], "a silent picture stands for its sound")
        e.selection = [a.id, sound]
        #expect(Captioner.sources(e, selected: true).map(\.id) == [sound])
        e.edit { $0.update(a.id) { $0.volume = 1 } }
        #expect(Captioner.sources(e, selected: false).map(\.id) == [a.id, b.id], "both can be heard, but the words count once")
        e.edit { $0.update(a.id) { $0.volume = 0 } }
        // An L cut: the sound runs 40 frames into the next picture.
        e.edit { $0.trim(sound, .trailing, by: 40) }
        e.edit { $0.cutOut([sound: [20..<50, 100..<130, 210..<220]]) }
        let p = e.project, main = p.tracks[p.mainIndex].clips, sounds = p.tracks.filter { $0.kind == .audio }.flatMap(\.clips)
        #expect(main.map(\.duration) == [20, 50, 70, 200] && sounds.map(\.sourceIn) == [100, 150, 230, 320])
        for part in sounds.dropLast() { #expect(main.contains { $0.inStep(part) && $0.volume == 0 }, "\(part.start) \(part.sourceIn)") }
        #expect(main.last?.id == b.id && main.last?.start == 140)
    }

    @Test func aFailedToolSaysSoPlainly() async throws {
        let out = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: out) }
        for (script, words) in [("echo loading; echo bad model >&2; exit 3", "code 3: bad model"), ("kill -9 $$", "stopped before it was done")] {
            await #expect { _ = try await Captioner.run(URL(filePath: "/bin/sh"), ["-c", script], output: out) { _ in } } throws: {
                $0.localizedDescription.contains(words) && $0.localizedDescription.contains("Nothing was changed")
            }
        }
    }
}

@MainActor struct RelinkTests {
    @Test func findsMovedFilesAndRefusesOthers() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["a", "b", "c/deep", "wrong"] { try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true) }
        func picture(_ url: URL, _ size: String) throws {
            let p = try Process.run(URL(filePath: "/opt/homebrew/bin/ffmpeg"), arguments: ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc=s=\(size)", "-frames:v", "1", url.path])
            p.waitUntilExit()
        }
        let one = folder.appending(path: "a/one.png"), two = folder.appending(path: "a/two.png")
        try picture(one, "64x48")
        try picture(two, "80x60")
        let e = Editor(), media = await e.importFiles([one, two]), relinker = Relinker(file: folder.appending(path: "notes.json"))
        relinker.note(e.project.media)
        #expect(await relinker.find(media).found.isEmpty, "nothing is missing yet")
        try FileManager.default.moveItem(at: one, to: folder.appending(path: "b/renamed.png"))
        try FileManager.default.moveItem(at: two, to: folder.appending(path: "c/deep/two.png"))
        #expect(media.allSatisfy(Relinker.missing))
        let marked = await relinker.find(media).found
        #expect(marked[media[0].id]?.lastPathComponent == "renamed.png" && marked[media[1].id]?.lastPathComponent == "two.png", "bookmarks follow a move and a new name")
        // Without notes, as on another Mac: by name, and only when it is the same picture.
        // On another drive the Trash is called .Trashes.
        let trash = folder.appending(path: ".Trashes/501"), kept = try #require(marked[media[0].id])
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: kept, to: trash.appending(path: "x.wav"))
        #expect(await relinker.find([media[0]]).found.isEmpty)
        try FileManager.default.moveItem(at: trash.appending(path: "x.wav"), to: kept)
        let blind = Relinker(file: folder.appending(path: "none.json"))
        try picture(folder.appending(path: "wrong/one.png"), "32x32")
        let found = await blind.find(media, in: folder)
        #expect(found.found[media[1].id]?.path.hasSuffix("c/deep/two.png") == true && found.found[media[0].id] == nil && found.other == ["one.png"])
    }
}
