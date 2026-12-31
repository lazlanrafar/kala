import AppKit
import Testing
@testable import Goenting

struct OperationTests {
    let talk = Media(url: URL(filePath: "/talk.mov"), kind: .video, seconds: 100, width: 1920, height: 1080, hasAudio: true)
    let roll = Media(url: URL(filePath: "/roll.mov"), kind: .video, seconds: 10, width: 1920, height: 1080)
    let photo = Media(url: URL(filePath: "/p.png"), kind: .image, width: 100, height: 100)
    let song = Media(url: URL(filePath: "/a.m4a"), kind: .audio, seconds: 60, hasAudio: true)

    /// Three talking shots of 100 frames, from source frames 500, 1000 and 1500.
    func project(speed: Double = 1, magnet: Bool = true) -> Project {
        var p = Project(media: [talk, roll, photo, song], magnet: magnet)
        for i in 0..<3 { p.place(Clip(mediaID: talk.id, start: i * 100, duration: 100, sourceIn: 500 + i * 500, speed: speed), on: p.tracks[0].id) }
        return p
    }
    func main(_ p: Project) -> [Clip] { p.tracks[p.mainIndex].clips }
    func sounds(_ p: Project) -> [Clip] { p.tracks.flatMap(\.clips).filter(\.audioOnly).sorted { $0.sourceIn < $1.sourceIn } }
    /// Runs an edit the way `Editor` does.
    func edit(_ p: inout Project, _ change: (inout Project) -> Void) {
        let before = p
        change(&p)
        p.settle(from: before)
    }
    /// Every sound plays the source frame its picture shows, to the frame.
    func inStep(_ p: Project) -> Bool {
        sounds(p).allSatisfy { s in main(p).contains { $0.mediaID == s.mediaID && abs(Double(s.start - $0.start) - Double(s.sourceIn - $0.sourceIn) / $0.speed) <= ($0.speed == 1 ? 0 : 1) && $0.speed == s.speed } }
    }

    // MARK: Detached sound

    @Test func detachAndReattach() {
        for speed in [1.0, 1.7] {
            var p = project(speed: speed)
            let ids = Set(main(p).map(\.id)), before = p
            edit(&p) { $0.detachSound(ids) }
            #expect(sounds(p).count == 3 && main(p).allSatisfy { $0.volume == 0 } && inStep(p))
            #expect(p.tracks.count == 2 && p.tracks[1].kind == .audio, "neighbours share one voice track")
            #expect(zip(sounds(p), main(p)).allSatisfy { ($0.start, $0.duration, $0.sourceIn, $0.volume) == ($1.start, $1.duration, $1.sourceIn, 1) })
            #expect(!p.canDetach(ids) && p.canAttach([ids.first!]))
            edit(&p) { $0.attachSound(ids) }
            #expect(p == before)
        }
        var p = project()
        p.place(Clip(mediaID: song.id, start: 0, duration: 50), on: nil)
        p.place(Clip(mediaID: roll.id, start: 0, duration: 50), on: nil)
        let silent = p.tracks[0].clips[0].id, music = p.tracks.last!.clips[0].id
        #expect(!p.canDetach([silent, music]), "no sound to detach, or nothing but sound")
        edit(&p) { $0.detachSound([main($0)[1].id]) }
        #expect(p.tracks[p.mainIndex + 1].clips.allSatisfy(\.audioOnly) && p.tracks.count == 4, "not between the music")
        p.tracks[p.mainIndex].locked = true
        #expect(!p.canDetach(Set(main(p).map(\.id))))
    }

    @Test func soundStaysInStepWithItsPicture() {
        for speed in [1.0, 2] {
            var p = project(speed: speed)
            edit(&p) { $0.detachSound(Set(main($0).map(\.id))) }
            let ids = main(p).map(\.id), sound = sounds(p).map(\.id)
            // J cut: the second voice starts 20 frames before its picture.
            edit(&p) { $0.trim(sound[0], .trailing, by: -20) }
            edit(&p) { $0.trim(sound[1], .leading, by: -20) }
            #expect(p.clip(sound[1])?.start == 80 && p.clip(sound[1])?.duration == 120 && inStep(p))
            #expect(main(p).map(\.start) == [0, 100, 200], "the pictures stay")
            // The picture before it gets shorter. The early voice moves with its own picture, not with the one it plays over.
            edit(&p) { $0.trim(ids[0], .trailing, by: -30) }
            #expect(p.clip(sound[1])?.start == 50 && inStep(p))
            #expect(sounds(p).allSatisfy { $0.duration >= 80 }, "no voice is cut by moving pictures")
            edit(&p) { $0.trim(ids[1], .leading, by: 15) }
            #expect(p.clip(sound[1])?.start == 35 && inStep(p))
            edit(&p) { $0.setSpeed(ids[2], speed * 2) }
            #expect(p.clip(sound[2])?.speed == speed * 2 && inStep(p))
            edit(&p) { $0.move(ids[2], to: $0.tracks[$0.mainIndex].id, start: 0) }
            #expect(p.clip(sound[2])?.start == 0 && inStep(p))
            edit(&p) { p in
                let parts = p.cut(at: p.clip(ids[1])!.start + 10, ids: [ids[1]])
                p.remove([parts[0].left])
            }
            #expect(p.clip(ids[1]) == nil && inStep(p), "the right part of the split still has its voice")
            let place = p.clip(sound[2])
            edit(&p) { $0.remove([ids[2]]) }
            #expect(p.clip(sound[2]) == place, "without a picture the voice stays")
        }
    }

    @Test func soundIsFreeWhenAskedOrUnlinked() {
        var p = project()
        edit(&p) { $0.detachSound(Set(main($0).map(\.id))) }
        let ids = main(p).map(\.id), sound = sounds(p).map(\.id)
        edit(&p) { $0.nudge([sound[2]], by: 1) }
        edit(&p) { $0.update(ids[2]) { $0.opacity = 0.5 } }
        #expect(p.clip(sound[2])?.start == 201, "a wanted shift is not undone by the next edit")
        var q = p
        q.linked = false
        edit(&q) { $0.trim(ids[0], .trailing, by: -30) }
        #expect(q.clip(sound[1])?.start == 100)
        var r = p
        r.tracks[r.locate(sound[1])!.track].locked = true
        edit(&r) { $0.trim(ids[0], .trailing, by: -30) }
        #expect(r.clip(sound[1])?.start == 100)
        // The first picture loses its head, so nothing can play that part any more.
        edit(&p) { $0.trim(ids[0], .leading, by: 25) }
        #expect(p.clip(sound[0]).map { [$0.start, $0.sourceIn, $0.duration] } == [0, 525, 75])
    }

    @Test func soundStaysTiedWhenTheFrameRateChanges() {
        for ahead in 10..<40 {
            for source in 500..<504 {
                var p = Project(media: [talk])
                for i in 0..<2 { p.place(Clip(mediaID: talk.id, start: i * 97, duration: 97, sourceIn: source + i * 500), on: p.tracks[0].id) }
                let ids = main(p).map(\.id)
                edit(&p) { $0.detachSound([ids[1]]) }
                let sound = sounds(p)[0].id
                edit(&p) { $0.trim(sound, .leading, by: -ahead) }
                edit(&p) { $0.setRate(.r24) }
                let gap = p.clip(ids[1])!.start - p.clip(sound)!.start
                edit(&p) { $0.trim(ids[0], .trailing, by: -20) }
                #expect(p.clip(ids[1])!.start - p.clip(sound)!.start == gap && inStep(p))
            }
        }
    }

    @Test func thousandsOfClipsStayQuick() {
        var p = Project(media: [talk])
        p.tracks[0].clips = (0..<3000).map { Clip(mediaID: talk.id, start: $0 * 45, duration: 45, sourceIn: $0 % 2000) }
        p.tracks.insert(Track(kind: .text, clips: (0..<3000).map { Clip(text: TextStyle(), start: $0 * 45 + 3, duration: 30) }), at: 0)
        p.tracks.append(Track(kind: .audio, clips: main(p).prefix(500).map { Clip(mediaID: talk.id, start: $0.start, duration: 45, sourceIn: $0.sourceIn, audioOnly: true) }))
        let first = main(p)[0].id, before = p
        // A drag asks for this on every step.
        let time = ContinuousClock().measure { edit(&p) { $0.trim(first, .trailing, by: -5) } }
        #expect(p.tracks[0].clips[1].start == 43 && sounds(p)[1].start == 40)
        var changed = 0
        let agent = ContinuousClock().measure { changed = before.changes(to: p).count }
        #expect(changed == 3000 + 499)
        print("TIMING 6500 clips: trim \(time), list of changes \(agent)")
        #expect(time < .seconds(2) && agent < .seconds(2))
    }

    // MARK: Roll and slip

    @Test func rollMovesOnlyTheCut() {
        for magnet in [true, false] {
            for speed in [1.0, 1.5] {
                var p = project(speed: speed, magnet: magnet)
                let ids = main(p).map(\.id), title = Clip(text: TextStyle(), start: 220, duration: 20)
                p.place(title, on: nil)
                edit(&p) { $0.roll(ids[0], by: 30) }
                #expect(main(p).map(\.start) == [0, 130, 200] && main(p).map(\.duration) == [130, 70, 100])
                #expect(main(p)[1].sourceIn == 1000 + Int(30 * speed) && p.clip(title.id)?.start == 220 && p.duration == 300)
                edit(&p) { $0.roll(ids[0], by: -30) }
                #expect(main(p).map(\.duration) == [100, 100, 100] && main(p)[1].sourceIn == 1000)
                edit(&p) { $0.roll(ids[0], by: 9999) }
                #expect(main(p).map(\.duration) == [199, 1, 100])
                edit(&p) { $0.roll(ids[2], by: 10) }
                #expect(p.duration == 300, "there is no cut after the last clip")
            }
        }
    }

    @Test func rollStopsAtBothSources() {
        var p = Project(media: [talk, roll, photo])
        for clip in [Clip(mediaID: roll.id, duration: 100, sourceIn: 190), Clip(mediaID: talk.id, start: 100, duration: 100, sourceIn: 7), Clip(mediaID: photo.id, start: 200, duration: 50)] {
            p.place(clip, on: p.tracks[0].id)
        }
        let ids = main(p).map(\.id)
        edit(&p) { $0.roll(ids[0], by: 50) }
        #expect(main(p)[0].duration == 110, "the first file ends")
        edit(&p) { $0.roll(ids[0], by: -50) }
        #expect(main(p)[0].duration == 93 && main(p)[1].sourceIn == 0, "the second file begins")
        edit(&p) { $0.roll(ids[1], by: -60) }
        #expect(main(p)[2].duration == 110 && main(p)[2].sourceIn == 0, "a picture has no limit")
        let before = p
        p.tracks[0].locked = true
        p.roll(ids[0], by: 5)
        #expect(main(p) == main(before))
        p.tracks[0].locked = false
        p.magnet = false
        p.trim(ids[1], .leading, by: 5)
        let gap = p
        p.roll(ids[0], by: 5)
        #expect(p == gap, "a gap is not a cut")
    }

    @Test func slipKeepsThePlace() {
        var p = project(speed: 2)
        let ids = main(p).map(\.id), title = Clip(text: TextStyle(), start: 120, duration: 20)
        p.place(title, on: nil)
        edit(&p) { $0.detachSound([ids[1]]) }
        let sound = sounds(p)[0].id, places = main(p).map { [$0.start, $0.duration] }
        edit(&p) { $0.slip(ids[1], by: -10) }
        #expect(p.clip(ids[1])?.sourceIn == 1020 && p.clip(sound)?.sourceIn == 1020, "picture and voice slip together")
        #expect(main(p).map { [$0.start, $0.duration] } == places && p.clip(title.id)?.start == 120 && p.clip(sound)?.start == 100)
        edit(&p) { $0.slip(ids[1], by: 99999) }
        #expect(p.clip(ids[1])?.sourceIn == 0)
        edit(&p) { $0.slip(ids[1], by: -99999) }
        #expect(p.clip(ids[1])?.sourceIn == 2800)
        edit(&p) { $0.slip(sound, by: 5) }
        #expect(p.clip(sound)?.sourceIn == 2790 && p.clip(ids[1])?.sourceIn == 2800, "the voice alone can be slipped too")
        let before = p
        edit(&p) { $0.slip(title.id, by: 5) }
        #expect(p == before)
    }

    // MARK: Several clips

    @Test func groupsKeepTheirDistance() {
        var p = project()
        let title = Clip(text: TextStyle(), start: 20, duration: 30), late = Clip(text: TextStyle(), start: 60, duration: 30), tune = Clip(mediaID: song.id, start: 40, duration: 30)
        for clip in [title, late, tune] { p.place(clip, on: nil) }
        let text = p.tracks[0].id, count = p.tracks.flatMap(\.clips).count
        func starts(_ p: Project) -> [Int?] { [title, late, tune].map { p.clip($0.id)?.start } }
        let ids: Set<UUID> = [title.id, late.id, tune.id]
        edit(&p) { $0.move(ids, lead: late.id, to: text, start: 160) }
        #expect(starts(p) == [120, 160, 140] && p.tracks[0].id == text)
        edit(&p) { $0.move(ids, lead: late.id, to: text, start: 0) }
        #expect(starts(p) == [0, 40, 20], "the first one stops at zero and the others keep their distance")
        edit(&p) { $0.move(ids, lead: title.id, to: nil, start: 50, newTrackAt: 0) }
        #expect(starts(p) == [50, 90, 70] && p.tracks.filter { $0.kind == .text }.count == 1)
        // With clips of the packed main track in the selection only the free ones move.
        edit(&p) { $0.move(ids.union([main($0)[0].id]), lead: title.id, to: $0.tracks[0].id, start: 60) }
        #expect(starts(p) == [60, 100, 80] && main(p).map(\.start) == [0, 100, 200])
        p.tracks[p.locate(tune.id)!.track].locked = true
        edit(&p) { $0.move(ids, lead: title.id, to: $0.tracks[0].id, start: 70) }
        #expect(starts(p) == [70, 110, 80])
        #expect(p.tracks.flatMap(\.clips).count == count)
    }

    @Test func groupsReorderTheMainTrack() {
        var p = project()
        p.place(Clip(mediaID: photo.id, start: 300, duration: 50), on: p.tracks[0].id)
        let ids = main(p).map(\.id), title = Clip(text: TextStyle(), start: 10, duration: 20)
        p.place(title, on: nil)
        edit(&p) { $0.move([ids[0], ids[2], title.id], lead: ids[2], to: $0.tracks[$0.mainIndex].id, start: 340) }
        #expect(main(p).map(\.id) == [ids[1], ids[3], ids[0], ids[2]] && main(p).map(\.start) == [0, 100, 150, 250])
        #expect(p.clip(title.id)?.start == 160, "the title goes along with the first shot")
        edit(&p) { $0.move([ids[0], ids[2]], lead: ids[0], to: nil, start: 30, newTrackAt: 0) }
        #expect(p.clip(ids[0])?.start == 30 && p.clip(ids[2])?.start == 130 && p.locate(ids[0])?.track == p.locate(ids[2])?.track)
        #expect(main(p).map(\.id) == [ids[1], ids[3]])
        edit(&p) { $0.move([ids[0], ids[2]], lead: ids[0], to: $0.tracks[$0.mainIndex].id, start: 0) }
        #expect(main(p).map(\.id) == [ids[0], ids[2], ids[1], ids[3]] && main(p).map(\.start) == [0, 100, 200, 300])
    }

    @Test func nudgeStopsAtNeighbours() {
        var p = Project(media: [song])
        for start in [0, 50, 105] { p.place(Clip(mediaID: song.id, start: start, duration: 50), on: p.tracks.last { $0.kind == .audio }?.id) }
        let ids = p.tracks[1].clips.map(\.id)
        p.nudge([ids[1]], by: 5)
        #expect(p.clip(ids[1])?.start == 55)
        p.nudge([ids[1]], by: 1)
        p.nudge([ids[0]], by: -1)
        #expect(p.tracks[1].clips.map(\.start) == [0, 55, 105])
        p.nudge([ids[1], ids[2]], by: 10)
        #expect(p.tracks[1].clips.map(\.start) == [0, 65, 115])
        var q = project()
        let before = q
        q.nudge([main(q)[1].id], by: 1)
        #expect(q == before, "the magnet holds it")
    }

    // MARK: Copy and paste

    @Test func pasteKeepsDistanceAndMakesNewIds() throws {
        var p = project()
        let title = Clip(text: TextStyle(), start: 130, duration: 20)
        p.place(title, on: nil)
        let copy = try #require(p.copy([main(p)[1].id, title.id]))
        var new: Set<UUID> = []
        edit(&p) { new = $0.paste(copy, at: 300) }
        let shot = try #require(main(p).last), text = try #require(p.tracks[0].clips.last)
        #expect(shot.start == 300 && shot.sourceIn == 1000 && text.start == 330 && new == [shot.id, text.id])
        #expect(Set(p.tracks.flatMap(\.clips).map(\.id)).count == 6)
        edit(&p) { new = $0.paste(copy, at: 0) }
        #expect(main(p)[0].sourceIn == 1000 && p.tracks[0].clips.map(\.start) == [30, 230, 430], "titles stay on their shots when a shot comes in before them")
        // Over a clip that is in the way it goes to another track.
        let one = try #require(p.copy([title.id]))
        edit(&p) { $0.paste(one, at: 240) }
        #expect(p.tracks.filter { $0.kind == .text }.count == 2)
        #expect(p.copy([UUID()]) == nil)
    }

    @Test func pasteIntoAnotherProject() throws {
        var p = project()
        p.place(Clip(mediaID: song.id, start: 60, duration: 60), on: nil)
        let copy = try #require(p.copy(Set(p.tracks.flatMap(\.clips).map(\.id))))
        // It knows one of the files under another id, and runs at 24 fps.
        let same = Media(url: talk.url, kind: .video, seconds: 100, width: 1920, height: 1080, hasAudio: true)
        var q = Project(media: [same], rate: .r24)
        edit(&q) { $0.paste(copy, at: 0) }
        #expect(q.media.count == 2 && main(q).allSatisfy { $0.mediaID == same.id })
        #expect(main(q).map(\.start) == [0, 80, 160] && main(q)[0].sourceIn == 400)
        #expect(q.tracks.last?.clips.map { [$0.start, $0.duration] } == [[48, 48]])
    }

    @Test func pastedVoiceStaysInStep() throws {
        var p = project()
        let picture = main(p)[1].id
        edit(&p) { $0.detachSound([picture]) }
        let sound = sounds(p)[0].id
        edit(&p) { $0.trim(sound, .leading, by: -23) }
        let copy = try #require(p.copy([picture, sound]))
        // There is no room before the first frame, so the voice loses the part that ran ahead.
        var q = p
        edit(&q) { $0.paste(copy, at: 0) }
        #expect(sounds(q).count == 2 && inStep(q) && sounds(q).contains { $0.start == 0 && $0.sourceIn == 1000 })
        q = p
        edit(&q) { $0.move([picture, sound], lead: picture, to: $0.tracks[$0.mainIndex].id, start: 0) }
        #expect(q.clip(sound)?.start == 0 && inStep(q))
        for source in 1000..<1004 {
            var other = Project(media: [talk], rate: .r24), old = copy
            other.place(Clip(mediaID: talk.id, duration: 200), on: other.tracks[0].id)
            for i in old.clips.indices { old.clips[i].sourceIn += source - 1000 }
            edit(&other) { $0.paste(old, at: 200) }
            #expect(sounds(other)[0].start < 200 && inStep(other), "into a project with another frame rate")
        }
    }

    @Test func pasteAttributesTakesOnlyWhatFits() {
        var p = project()
        let ids = main(p).map(\.id)
        var a = TextStyle(string: "one"), style = Clip(text: TextStyle(string: "two"), start: 200, duration: 10)
        a.color = "#FF0000"
        style.start = 100
        let words = Clip(text: a, start: 0, duration: 10)
        for clip in [words, style, Clip(mediaID: song.id, start: 0, duration: 40)] { p.place(clip, on: nil) }
        let tune = p.tracks.last!.clips[0].id
        p.update(ids[0]) { c in
            (c.scale, c.look, c.volume, c.speed, c.fadeOut) = (2, .mono, 0.5, 2, 60)
            c.effects = [Effect(kind: .shake)]
        }
        let model = p.clip(ids[0])!
        p.paste(.color, of: model, to: [ids[1], tune])
        #expect(p.clip(ids[1])?.look == .mono && p.clip(ids[1])?.scale == 1 && p.clip(tune)?.look == Look.none)
        p.paste(.all, of: model, to: [ids[1], tune, words.id])
        #expect(p.clip(ids[1])?.scale == 2 && p.clip(ids[1])?.speed == 2 && p.clip(ids[1])?.duration == 50 && p.clip(ids[1])?.effects.count == 1)
        #expect(p.clip(ids[1])?.effects[0].id != model.effects[0].id && p.clip(tune)?.volume == 0.5 && p.clip(tune)?.duration == 20 && p.clip(tune)?.fadeOut == 20)
        #expect(p.clip(words.id)?.text == a)
        p.paste(.text, of: p.clip(words.id)!, to: [style.id, ids[2]])
        #expect(p.clip(style.id)?.text?.color == "#FF0000" && p.clip(style.id)?.text?.string == "two" && p.clip(ids[2])?.text == nil)
    }

    // MARK: Fades, cuts and markers

    @Test func fadesNeverOverlap() {
        var p = project()
        let id = main(p)[0].id
        p.setFade(id, .leading, 70)
        p.setFade(id, .trailing, 70)
        #expect(p.clip(id).map { [$0.fadeIn, $0.fadeOut] } == [70, 30])
        edit(&p) { $0.trim(id, .trailing, by: -50) }
        #expect(p.clip(id).map { [$0.fadeIn, $0.fadeOut] } == [50, 0])
        edit(&p) { $0.setFade(id, .trailing, 0); $0.setFade(id, .leading, 10); $0.setFade(id, .trailing, 10) }
        let parts = p.cut(at: 25, ids: [id])
        #expect(p.clip(parts[0].left).map { [$0.fadeIn, $0.fadeOut] } == [10, 0] && p.clip(parts[0].right).map { [$0.fadeIn, $0.fadeOut] } == [0, 10])
    }

    @Test func markersKeepTheirMoment() {
        var p = project()
        let marker = p.mark(90)
        #expect(p.mark(90) == marker && p.markers.count == 1)
        p.mark(30)
        #expect(p.markers.map(\.frame) == [30, 90] && p.cuts == [0, 100, 200, 300])
        edit(&p) { $0.setRate(.r24) }
        #expect(p.markers.map(\.frame) == [24, 72])
        #expect(p.clips(from: 80) == Set(main(p).dropFirst().map(\.id)))
    }
}

/// The same through the editor and the real view.
@MainActor
struct OperationCanvasTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 400), styleMask: [.titled], backing: .buffered, defer: true)

    func setUp() -> (Editor, TimelineCanvas, TimelineLayout, [UUID]) {
        let editor = Editor(file: folder.appending(path: "p.json"))
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 100, width: 1920, height: 1080, hasAudio: true)
        editor.edit { p in
            p.media = [media]
            for i in 0..<3 { p.place(Clip(mediaID: media.id, start: i * 100, duration: 100, sourceIn: 500), on: p.tracks[0].id) }
        }
        let view = TimelineCanvas(editor: editor)
        view.frame = CGRect(x: 0, y: 0, width: 1000, height: 400)
        window.contentView = view
        return (editor, view, TimelineLayout(project: editor.project, zoom: editor.zoom, offset: .zero, size: view.bounds.size), editor.project.tracks[0].clips.map(\.id))
    }

    func drag(_ view: TimelineCanvas, _ from: CGPoint, _ to: CGPoint, _ flags: NSEvent.ModifierFlags = [], release: Bool = true) {
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: event(.leftMouseDown, from))
        if from != to { view.mouseDragged(with: event(.leftMouseDragged, to)) }
        if release { view.mouseUp(with: event(.leftMouseUp, to)) }
    }

    @Test func rollSlipAndFadeWithTheMouse() {
        let (editor, view, l, ids) = setUp()
        editor.snapping = false
        let y = l.trackRect(0).midY, before = editor.project
        drag(view, CGPoint(x: l.x(100) - 2, y: y), CGPoint(x: l.x(120) - 2, y: y), .command, release: false)
        #expect(editor.held == [ids[0], ids[1]] && editor.project == before)
        view.mouseUp(with: NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        #expect(editor.project.tracks[0].clips.map(\.duration) == [120, 80, 100] && editor.held.isEmpty)
        editor.undo()
        drag(view, CGPoint(x: l.x(100) + 2, y: y), CGPoint(x: l.x(90) + 2, y: y), .command)
        #expect(editor.project.tracks[0].clips.map(\.duration) == [90, 110, 100], "from the other side of the cut")
        editor.undo()
        editor.selection = []
        drag(view, CGPoint(x: l.x(100) - 2, y: y), CGPoint(x: l.x(100) - 2, y: y), .command)
        #expect(editor.selection == [ids[0]] && editor.project == before, "a click with command still selects")
        drag(view, CGPoint(x: l.x(150), y: y), CGPoint(x: l.x(140), y: y), [.option, .command])
        #expect(editor.project.clip(ids[1])?.sourceIn == 510 && editor.project.clip(ids[1])?.start == 100)
        editor.undo()
        let dot = l.fadeHandle(editor.project.clip(ids[1])!, track: 0, .leading)!
        drag(view, dot, CGPoint(x: l.x(130), y: dot.y))
        #expect(editor.project.clip(ids[1])?.fadeIn == 30)
        editor.undo()
        #expect(editor.project == before)
    }

    @Test func marqueeAndGroupDrag() {
        let (editor, view, l, ids) = setUp()
        let y = l.trackRect(0).midY
        drag(view, CGPoint(x: l.x(310), y: l.trackRect(0).maxY + 30), CGPoint(x: l.x(150), y: y))
        #expect(editor.selection == [ids[1], ids[2]])
        drag(view, CGPoint(x: l.x(150), y: y), CGPoint(x: l.x(150), y: 40))
        #expect(editor.project.tracks.count == 2 && editor.project.tracks[0].clips.map(\.id) == [ids[1], ids[2]], "both go to the new track")
        #expect(editor.project.tracks[0].clips.map(\.start) == [100, 200] && editor.held.isEmpty)
        editor.undo()
        #expect(editor.project.tracks.count == 1, "one undo step")
        editor.selection = [ids[1], ids[2]]
        drag(view, CGPoint(x: l.x(150), y: y), CGPoint(x: l.x(150), y: y))
        #expect(editor.selection == [ids[1]], "a click picks one of them")
    }

    @Test func dragsScrollAtTheEdge() async throws {
        let (editor, view, l, ids) = setUp()
        let y = l.trackRect(0).midY
        editor.edit { $0.magnet = false }
        drag(view, CGPoint(x: l.x(280), y: y), CGPoint(x: 995, y: y), release: false)
        for _ in 0..<200 where view.offset.x <= 60 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(view.offset.x > 60)
        let held = editor.held
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        let stopped = view.offset.x
        try await Task.sleep(for: .milliseconds(100))
        #expect(held == [ids[2]] && view.offset.x == stopped && editor.project.clip(ids[2])?.start == 200)
    }

    @Test func editorCommands() {
        let (editor, _, _, ids) = setUp()
        editor.selection = [ids[0]]
        editor.duplicate()
        #expect(editor.project.tracks[0].clips.count == 4 && editor.project.tracks[0].clips[1].id == editor.selection.first)
        editor.cutSelection()
        #expect(editor.project.tracks[0].clips.map(\.id) == ids)
        editor.preview.seek(300)
        editor.paste()
        #expect(editor.project.tracks[0].clips.count == 4)
        editor.undo()
        editor.selection = [ids[1]]
        editor.selectToTheRight()
        #expect(editor.selection == [ids[1], ids[2]])
        editor.detachSound()
        #expect(editor.selection.count == 2 && editor.selection.allSatisfy { editor.project.clip($0)?.audioOnly == true })
        editor.attachSound()
        #expect(editor.project.tracks.count == 1)
        editor.preview.seek(150)
        #expect(editor.mark()?.new == true && editor.mark()?.new == false)
        editor.name(editor.project.markers[0].id, "Act 2")
        editor.jump(.cut, forward: true)
        #expect(editor.preview.frame == 200)
        editor.jump(.marker, forward: false)
        #expect(editor.preview.frame == 150 && editor.project.markers[0].name == "Act 2")
        // The clipboard goes along to another project.
        editor.open(folder.appending(path: "q.json"))
        editor.paste()
        #expect(editor.project.media.count == 1 && editor.project.tracks[0].clips.count == 1)
    }

    /// Draws the new parts when GOENTING_RENDER names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GOENTING_RENDER"] != nil)) func render() throws {
        let out = URL(filePath: ProcessInfo.processInfo.environment["GOENTING_RENDER"]!)
        let (editor, view, _, ids) = setUp()
        editor.edit { p in
            p.detachSound([ids[1]])
            p.place(Clip(text: TextStyle(string: "why do I still"), start: 40, duration: 60, fadeIn: 15), on: nil)
            p.setFade(ids[0], .leading, 25)
            p.setFade(ids[2], .trailing, 40)
            p.markers = [Marker(frame: 0, name: "Hook"), Marker(frame: 130, name: "Act 1, the city"), Marker(frame: 260)]
        }
        editor.edit { p in let s = p.tracks.flatMap(\.clips).first(where: \.audioOnly)!.id; p.trim(s, .leading, by: -20) }
        editor.selection = [ids[0], ids[2]]
        let l = TimelineLayout(project: editor.project, zoom: editor.zoom, offset: .zero, size: view.bounds.size), y = l.trackRect(1).midY
        func shot(_ name: String) throws {
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: out.appending(path: name + ".png"))
        }
        try shot("1-still")
        drag(view, CGPoint(x: l.x(100) - 2, y: y), CGPoint(x: l.x(122) - 2, y: y), .command, release: false)
        try shot("2-roll")
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        drag(view, CGPoint(x: l.x(330), y: l.trackRect(2).maxY + 20), CGPoint(x: l.x(150), y: y), release: false)
        try shot("3-marquee")
    }

    @MainActor @Test func changingTheSelectionSkipsLockedTracks() {
        let e = Editor()
        e.addText(TextStyle(string: "a"))
        e.edit { $0.place(Clip(text: TextStyle(string: "b"), duration: 90), on: nil) }
        let ids = e.project.tracks.filter { $0.kind == .text }.flatMap(\.clips).map(\.id)
        #expect(ids.count == 2)
        e.updateTrack(e.project.tracks[0].id) { $0.locked = true }
        e.selection = Set(ids)
        e.updateSelection("x") { $0.x = 5 }
        #expect(e.project.tracks[0].clips[0].x == 0 && e.project.tracks[1].clips[0].x == 5 && e.canEditSelection)
        e.selection = [e.project.tracks[0].clips[0].id]
        #expect(!e.canEditSelection)
    }
}
