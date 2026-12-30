import Foundation
import Testing
@testable import Goenting

@MainActor struct CraftTests {
    let video = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 100, width: 1920, height: 1080, hasAudio: true)
    let sound = Media(url: URL(filePath: "/a.m4a"), kind: .audio, seconds: 60, hasAudio: true)

    /// Three shots of 100 frames, a title over the second, a short sound over the third, and a voice under all.
    func editor() -> (Editor, shots: [UUID], title: UUID, boom: UUID, voice: UUID) {
        let e = Editor()
        let title = Clip(text: TextStyle(), start: 120, duration: 40), boom = Clip(mediaID: sound.id, start: 210, duration: 20), voice = Clip(mediaID: sound.id, start: 105, duration: 180)
        e.edit { p in
            p.media = [video, sound]
            for i in 0..<3 { p.place(Clip(mediaID: video.id, start: i * 100, duration: 100, sourceIn: i * 500), on: p.tracks[p.mainIndex].id) }
            for clip in [title, boom, voice] { p.place(clip, on: nil) }
        }
        return (e, e.project.tracks[e.project.mainIndex].clips.map(\.id), title.id, boom.id, voice.id)
    }
    func start(_ e: Editor, _ id: UUID) -> Int? { e.project.clip(id)?.start }

    @Test func attachedClipsFollowTheMainTrack() {
        let (e, shots, title, boom, voice) = editor()
        e.edit { $0.trim(shots[0], .trailing, by: -30) }
        #expect(start(e, title) == 90 && start(e, boom) == 180, "short sounds and text follow")
        #expect(start(e, voice) == 105, "the voice carries the time")
        e.undo()
        #expect(start(e, title) == 120)
        e.edit { $0.trim(shots[1], .leading, by: 10) }
        #expect(start(e, title) == 110, "still over the same picture")
        e.undo()
        e.edit { $0.split(at: 110, ids: [shots[1]]) }
        #expect(start(e, title) == 120 && start(e, boom) == 210, "a plain split moves nothing")
        e.edit { $0.remove([shots[1]]) }
        #expect(start(e, title) == 110, "it stays with the right part of the split")
        e.edit { $0.move(shots[2], to: $0.tracks[$0.mainIndex].id, start: 0) }
        #expect(start(e, boom) == 10)
    }

    @Test func linkageCanBeOffAndRespectsExplicitMoves() {
        let (e, shots, title, _, _) = editor()
        e.edit { p in
            p.trim(shots[0], .trailing, by: -30)
            p.move(title, to: nil, start: 200)
        }
        #expect(start(e, title) == 200)
        e.edit { $0.linked = false }
        e.edit { $0.trim(shots[0], .trailing, by: -30) }
        #expect(start(e, title) == 200)
    }

    @Test func findsSlipsButNotStyle() {
        let (e, shots, _, _, _) = editor()
        #expect(e.project.findings().isEmpty, "\(e.project.findings())")
        e.edit { p in
            p.linked = false
            p.trim(shots[1], .trailing, by: -98)
        }
        #expect(e.project.findings().contains { $0.level == .stop && $0.clips == [shots[1]] })
        e.undo()
        e.edit { p in
            p.magnet = false
            p.remove([shots[1]])
        }
        #expect(e.project.findings().contains { $0.level == .stop && $0.frame == 100 && $0.text.contains("Empty") })
        e.undo()
        e.edit { p in for i in 0..<6 { p.split(at: 103 + i * 3, ids: [p.tracks[p.mainIndex].clips.first { $0.start < 103 + i * 3 && 103 + i * 3 < $0.end }!.id]) } }
        #expect(!e.project.findings().contains { $0.level == .stop }, "a burst of short shots is meant")
    }

    @Test func captionsStayReadableAndClearOfButtons() {
        for ratio in [Ratio.vertical, .wide] {
            var p = Project(media: [video], ratio: ratio)
            p.place(Clip(mediaID: video.id, duration: 300), on: p.tracks[0].id)
            var clip = CaptionStyle.all[0].clip(["and", "she", "asked", "me", "a", "very", "long", "question"], on: ratio.size)
            clip.duration = 90
            p.place(clip, on: nil)
            #expect(p.findings().allSatisfy { !$0.text.contains("cover") }, "\(ratio) \(p.findings())")
            p.update(clip.id) { $0.y = -0.34 * ratio.size.height; $0.duration = 20 }
            #expect(p.findings().contains { $0.text.contains("cover") } == (ratio == .vertical))
            #expect(p.findings().contains { $0.text.contains("fast") })
        }
    }

    @Test func measuresPaceSpeechAndRepeats() {
        let (e, shots, _, _, voice) = editor()
        #expect(e.project.shots() == [0..<100, 100..<200, 200..<300])
        e.edit { $0.split(at: 150, ids: [shots[1]]) }
        #expect(e.project.shots().count == 3, "a plain split is no cut")
        e.edit { p in let id = p.tracks[p.mainIndex].clips[2].id; p.update(id) { $0.scale = 1.3 } }
        #expect(e.project.shots().count == 4, "a jump in size is")
        // Only the voice was transcribed: source seconds 0 to 6, on the timeline from 3.5 s.
        func known(_ piece: Piece) -> [Word]? {
            piece.url != sound.url ? nil : [Word(text: "a", start: 0.2, end: 1), Word(text: "b", start: 3, end: 4), Word(text: "c", start: 5.5, end: 6.8)].filter { $0.end > piece.from && $0.start < piece.from + piece.length }
        }
        e.edit { p in for i in p.tracks[p.mainIndex].clips.indices { p.tracks[p.mainIndex].clips[i].volume = 0 } }
        let lines = e.project.numbers(known: known)
        #expect(lines.contains { $0.contains("No speech") && $0.contains("0.0-3.7") }, "\(lines)")
        #expect(lines.contains { $0.contains("inside a word at: 7.67, 9.50") }, "\(lines)")
        _ = voice
        e.edit { p in p.place(Clip(mediaID: video.id, start: 9999, duration: 60, sourceIn: 20), on: p.tracks[p.mainIndex].id) }
        #expect(e.project.findings().contains { $0.level == .warn && $0.text.contains("footage") })
    }

    @Test func agentCanCheckAndSetUp() async {
        let (e, _, _, _, _) = editor()
        e.turn = 1
        let tools = AgentTools(editor: e)
        #expect(await tools.call("check_timeline", [:]).text.hasPrefix("Nothing was found.\n10.0 s, 3 shots, average 3.33 s, longest 3.3 s at 0.0, 12.0 cuts per minute"))
        #expect(await !tools.call("set_timeline", ["magnet": false]).failed && !e.project.magnet && e.project.linked)
    }
}
