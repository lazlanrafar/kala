import AppKit
import Testing
@testable import Kala

struct StickyLineTests {
    /// Moves the pointer in small steps and returns where the line was at each of them.
    func drag(_ line: inout StickyLine, _ path: StrideThrough<CGFloat>, speed: CGFloat = 100, _ targets: [CGFloat]) -> [CGFloat: CGFloat] {
        Dictionary(uniqueKeysWithValues: path.map { ($0, line.place($0, speed: speed, targets: targets)) })
    }

    @Test func waitsAtACutAndCatchesUp() {
        for (way, stick, hold) in [(1, Stick.light, 6), (-1, .light, 6), (1, .strong, 10)] as [(CGFloat, Stick, CGFloat)] {
            var line = StickyLine(stick)
            let seen = drag(&line, stride(from: 500 - 60 * way, through: 500 + 60 * way, by: way), [500])
            /// How far the line is past the cut when the pointer is `d` past it.
            func past(_ d: CGFloat) -> CGFloat { (seen[500 + d * way]! - 500) * way }
            #expect(past(-20) == -20, "free before the cut")
            #expect(past(-1) == 0 && past(0) == 0 && past(hold) == 0)
            #expect(past(hold + 1) > 0 && past(hold * 4) == hold * 4, "back at the pointer")
            let path = stride(from: 500 - 60 * way, through: 500 + 60 * way, by: way).map { seen[$0]! * way }
            #expect(zip(path, path.dropFirst()).allSatisfy { $0 <= $1 && $1 - $0 <= hold / 2 + 1 }, "never back, never a leap")
        }
    }

    @Test func passesWhenFastCrowdedOrOff() {
        var fast = StickyLine(.light), crowded = StickyLine(.light), off = StickyLine(.off)
        for (at, place) in drag(&fast, stride(from: 0, through: 100, by: 5), speed: 900, [50]) { #expect(at == place) }
        for (at, place) in drag(&crowded, stride(from: 0, through: 100, by: 1), Array(stride(from: 0, through: 100, by: 10))) { #expect(at == place) }
        for (at, place) in drag(&off, stride(from: 0, through: 100, by: 1), [50]) { #expect(at == place) }
    }

    @Test func aParkedLineIsNotGlued() {
        var line = StickyLine(.light)
        _ = line.place(50, speed: .infinity, targets: [])
        #expect(line.place(51, speed: 50, targets: [50]) == 51)
    }
}

/// How the timeline answers the hand. Real events on the real view.
@MainActor
struct TimelineFeelTests {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 340), styleMask: [.titled], backing: .buffered, defer: true)

    /// Four clips on the main track from the middle of a long file, and overlays at 20 and 240.
    func setUp(_ rows: Int = 1) -> (Editor, TimelineCanvas, [UUID]) {
        let editor = Editor(file: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json"))
        editor.stick = .light
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 100, width: 1920, height: 1080)
        editor.edit { p in
            p.media = [media]
            p.tracks[0].clips = (0..<4).map { Clip(mediaID: media.id, start: $0 * 100, duration: 100, sourceIn: $0 * 500 + 50) }
            for _ in 0..<rows { p.tracks.insert(Track(kind: .video, clips: [20, 240].map { Clip(mediaID: media.id, start: $0, duration: 80) }), at: 0) }
        }
        window.isReleasedWhenClosed = false
        let view = TimelineCanvas(editor: editor)
        view.frame = CGRect(x: 0, y: 0, width: 1200, height: 340)
        window.contentView = view
        return (editor, view, editor.project.tracks[editor.project.mainIndex].clips.map(\.id))
    }

    func mouse(_ type: NSEvent.EventType, _ view: NSView, _ p: CGPoint, _ flags: NSEvent.ModifierFlags = [], at time: Double = 0) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: flags, timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func drag(_ view: TimelineCanvas, _ a: CGPoint, _ b: CGPoint, _ flags: NSEvent.ModifierFlags = [], during: () -> Void = {}) {
        view.mouseDown(with: mouse(.leftMouseDown, view, a, flags))
        view.mouseDragged(with: mouse(.leftMouseDragged, view, b, flags))
        during()
        view.mouseUp(with: mouse(.leftMouseUp, view, b, flags))
    }
    func layout(_ editor: Editor, _ view: TimelineCanvas) -> TimelineLayout { TimelineLayout(project: editor.project, zoom: editor.zoom, offset: view.offset, size: view.bounds.size) }
    func key(_ type: NSEvent.EventType, _ character: String) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 45)!
    }

    @Test func theMainTrackStaysWhenATrackOpens() {
        let (editor, view, ids) = setUp()
        let l = layout(editor, view), main = editor.project.mainIndex
        drag(view, CGPoint(x: l.x(150), y: l.trackRect(main).midY), CGPoint(x: l.x(150), y: l.tops[0] - 20)) {
            let shown = view.shown
            #expect(shown.tracks.count == 3 && view.slots == [ids[1]])
            #expect(view.top(of: shown.tracks[shown.mainIndex].id) == l.tops[main])
        }
        #expect(editor.project.tracks.count == 3 && view.top(of: editor.project.tracks[editor.project.mainIndex].id) == l.tops[main])
    }

    @Test func manyTracksOpenAtTheMainTrack() {
        let (editor, _, _) = setUp(14)
        let view = TimelineCanvas(editor: editor)
        window.contentView = view
        view.frame = CGRect(x: 0, y: 0, width: 1200, height: 340)
        func main() -> CGFloat { view.top(of: editor.project.tracks[editor.project.mainIndex].id)! }
        #expect(main() > TimelineLayout.ruler + 60 && main() + 74 < 340, "in view, with tracks above it")
        view.scrollWheel(with: scroll(0, 5000, phase: 1))
        #expect(view.top(of: editor.project.tracks[0].id)! == TimelineLayout.ruler + 24, "no empty room above the first track")
        view.scrollWheel(with: scroll(0, -9000, phase: 1))
        #expect(abs(main() + 74 - (340 - 24)) < 0.01, "nor below the last")
        // By numbers, since the size is a setting that all tests share.
        for rows in TrackSize.allCases {
            let l = TimelineLayout(project: editor.project, zoom: 2, offset: CGPoint(x: 0, y: 500), size: view.bounds.size, rows: rows), top = l.tops[14] + 500 - l.home
            #expect(top > TimelineLayout.ruler + 60 && top + l.height(14) < 340)
        }
    }

    @Test func groupsFoldIntoOneRow() {
        let (editor, _, ids) = setUp(4)
        editor.edit { p in for _ in 0..<3 { p.tracks.append(Track(kind: .audio, clips: [Clip(mediaID: p.media[0].id, start: 0, duration: 50, audioOnly: true)])) } }
        // High enough for all of them.
        let size = CGSize(width: 1200, height: 900)
        func layout() -> TimelineLayout { TimelineLayout(project: editor.project, zoom: editor.zoom, offset: .zero, size: size, folded: editor.folded) }
        let open = layout()
        #expect(open.hit(CGPoint(x: open.foldRect(0).midX, y: open.foldRect(0).midY)) == .fold(.video))
        editor.fold(.video)
        let l = layout(), overlay = editor.project.tracks[0].clips[0]
        #expect(Set((0..<4).map { l.tops[$0] }).count == 1 && l.tops[4] == l.tops[0] + TimelineLayout.fold + TimelineLayout.gap, "four tracks in one row, right above the main track")
        #expect(l.contentHeight == open.contentHeight - 4 * 64 + 30)
        let lines = (0..<4).map { l.rect(editor.project.tracks[$0].clips[0], track: $0) }
        #expect(zip(lines, lines.dropFirst()).allSatisfy { $0.maxY <= $1.minY } && lines[3].maxY <= l.tops[0] + TimelineLayout.fold, "each track keeps its own line")
        #expect(l.hit(CGPoint(x: l.x(overlay.start) + 20, y: lines[0].midY)) == .empty, "to look at, not to drag by accident")
        #expect(l.clips(in: CGRect(x: 0, y: 0, width: 5000, height: 5000)).isDisjoint(with: editor.project.tracks[0].clips.map(\.id)) && l.clips(in: CGRect(x: 0, y: 0, width: 5000, height: 5000)).isSuperset(of: ids))
        #expect(l.dropTarget(y: l.trackRect(0).midY, kind: .video).track == editor.project.tracks[0].id)
        editor.foldAll()
        #expect(editor.folded == [.video, .audio])
        editor.foldAll()
        #expect(editor.folded.isEmpty)
        // One track alone has nothing to share.
        editor.edit { $0.tracks.removeSubrange(1..<4) }
        #expect(TimelineLayout(project: editor.project, zoom: 2, offset: .zero, size: size, folded: [.video]).tops[1] - 64 == TimelineLayout(project: editor.project, zoom: 2, offset: .zero, size: size).tops[0])
    }

    @Test func tracksHaveNames() throws {
        let (editor, view, _) = setUp(3)
        #expect((0..<4).map { editor.project.title($0) } == ["Video 3", "Video 2", "Video 1", "Main"])
        let l = layout(editor, view), box = l.nameRect(1), at = CGPoint(x: box.midX, y: box.midY)
        func name(_ text: String, _ key: Selector) throws {
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(at, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)!
            view.mouseDown(with: event)
            let field = try #require(view.subviews.compactMap { $0 as? NSTextField }.first)
            field.stringValue = text
            #expect(view.control(field, textView: NSTextView(), doCommandBy: key))
            #expect(view.subviews.isEmpty)
        }
        try name("Dompet", #selector(NSResponder.insertNewline(_:)))
        #expect(editor.project.title(1) == "Dompet" && editor.undoName == "Rename Track")
        try name("x", #selector(NSResponder.cancelOperation(_:)))
        #expect(editor.project.title(1) == "Dompet")
        let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(editor.project))
        #expect(saved.tracks[1].name == "Dompet")
        try name(" ", #selector(NSResponder.insertNewline(_:)))
        #expect(editor.project.title(1) == "Video 2" && editor.project.tracks[1].name == nil)
    }

    @Test func aPulledEdgeStaysUnderThePointer() {
        let (editor, view, ids) = setUp()
        let l = layout(editor, view), y = l.trackRect(1).midY
        drag(view, CGPoint(x: l.x(100) + 2, y: y), CGPoint(x: l.x(130) + 2, y: y)) {
            #expect(view.shown.clip(ids[1])!.start == 130 && view.shown.clip(ids[1])!.end == 200, "the edge is where the hand is")
            #expect(view.shown.clip(ids[2])!.start == 200, "nothing else moves yet")
            #expect(view.badge?.hasPrefix("-30 f") == true && view.limit == nil)
        }
        #expect(editor.project.clip(ids[1])!.start == 100 && editor.project.clip(ids[1])!.duration == 70 && editor.project.clip(ids[2])!.start == 170)
    }

    @Test func theEndOfTheFileIsShown() {
        let (editor, view, ids) = setUp()
        let l = layout(editor, view), y = l.trackRect(1).midY
        // The first clip starts 50 frames into its file.
        editor.edit { $0.magnet = false }
        drag(view, CGPoint(x: l.x(300) - 2, y: y), CGPoint(x: l.x(300) - 2 - 20, y: y)) { #expect(view.limit == nil) }
        #expect(editor.project.room(editor.project.clip(ids[0])!, .leading) == 50)
        editor.edit { $0.magnet = true }
        drag(view, CGPoint(x: l.x(0) + 2, y: y), CGPoint(x: l.x(0) + 2 - 10, y: y)) { #expect(view.limit == nil) }
        editor.undo()
        editor.edit { p in p.update(ids[1]) { $0.sourceIn = 10 } }
        drag(view, CGPoint(x: l.x(100) + 2, y: y), CGPoint(x: l.x(60) + 2, y: y)) {
            #expect(view.limit?.clip == ids[1] && view.badge?.hasPrefix("End of the file") == true)
        }
        #expect(editor.project.clip(ids[1])!.sourceIn == 0 && editor.project.clip(ids[1])!.duration == 110)
    }

    @Test func theCursorShowsWhereAnEdgeCanGo() {
        let (editor, _, ids) = setUp()
        #expect(editor.project.ways(ids[0], .leading) == .all && editor.project.ways(ids[0], .trailing) == .all)
        editor.edit { p in p.update(ids[0]) { $0.sourceIn = 0 } }
        #expect(editor.project.ways(ids[0], .leading) == .right)
    }

    @Test func aClickShowsTheClip() {
        let (editor, view, ids) = setUp()
        let l = layout(editor, view), y = l.trackRect(1).midY
        func click(_ frame: Int, _ flags: NSEvent.ModifierFlags = []) {
            view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: l.x(frame), y: y), flags))
            #expect(editor.preview.frame != frame || frame == 0, "only when the button is released")
            view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: l.x(frame), y: y), flags))
        }
        click(250)
        #expect(editor.preview.frame == 250 && editor.selection == [ids[2]])
        click(150, .option)
        #expect(editor.preview.frame == 250 && editor.selection == [ids[1]])
        click(350, .shift)
        #expect(editor.preview.frame == 250 && editor.selection == [ids[1], ids[3]])
        // A click on one of several picks it and goes there too.
        click(150)
        #expect(editor.preview.frame == 150 && editor.selection == [ids[1]])
        let before = editor.project
        drag(view, CGPoint(x: l.x(150), y: y), CGPoint(x: l.x(150) + 2, y: y))
        #expect(editor.project == before, "a trembling hand moves nothing")
    }

    @Test func snappingHoldsOnALittleAndNSuspendsIt() {
        let (editor, view, _) = setUp()
        editor.preview.seek(150)
        let l = layout(editor, view), y = l.trackRect(0).midY, id = editor.project.tracks[0].clips[0].id
        view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: l.x(60), y: y)))
        // The clip ends at 100, on a cut of the main track. The playhead is 50 frames, 100 points, further.
        func start(_ points: CGFloat) -> Int {
            view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: l.x(60) + points, y: y)))
            return view.shown.clip(id)!.start
        }
        #expect(start(4) == 22, "what it touched already does not hold it back")
        #expect(start(90) == 65 && start(93) == 70, "caught 8 points away")
        #expect(start(88) == 70 && start(112) == 70 && start(114) == 77, "let go after 12")
        #expect(start(104) == 70)
        view.keyDown(with: key(.keyDown, "n"))
        #expect(view.shown.clip(id)!.start == 72 && view.snapLine == nil && editor.snapping)
        view.keyUp(with: key(.keyUp, "n"))
        #expect(view.shown.clip(id)!.start == 70)
        view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: l.x(60) + 104, y: y)))
        #expect(editor.project.clip(id)!.start == 70 && !view.isDragging)
    }

    /// A song under the main track with a beat every 24 frames, first at 4.
    func addSong(_ editor: Editor, start: Int = 0, times: [Double] = (0..<100).map { (4 + Double($0) * 24) / 30 }) throws -> UUID {
        let url = editor.file!.deletingLastPathComponent().appending(path: "song.wav")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        let song = Media(url: url, kind: .audio, seconds: 80, hasAudio: true)
        editor.beats.states[url] = .found(times)
        editor.edit { $0.media.append(song); $0.place(Clip(mediaID: song.id, start: start, duration: 600), on: nil) }
        let id = editor.project.tracks.last!.clips[0].id
        editor.selection = [id]
        editor.showBeats(true)
        return id
    }

    @Test func edgesSnapToBeats() throws {
        let (editor, view, ids) = setUp(), song = try addSong(editor)
        #expect(editor.undoName == "Change Beats" && editor.showsBeats == true)
        let l = layout(editor, view), over = editor.project.tracks[0].clips[0].id
        // Where the rows really are: they do not move when a track is added below.
        let (y, main, low) = (view.top(of: editor.project.tracks[0].id)! + 30, view.top(of: editor.project.tracks[1].id)! + 37, view.top(of: editor.project.tracks[2].id)! + 23)
        func moved(_ frames: Int) -> (start: Int, line: Int?) {
            view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: l.x(60), y: y)))
            view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: l.x(60 + frames), y: y)))
            let seen = (view.shown.clip(over)!.start, view.snapLine)
            view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
            view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: l.x(60), y: y)))
            return seen
        }
        // From 20 to 100. Beats at 28, 52, 76, 100, 124, 148, 172.
        #expect(moved(30) == (52, 52) && moved(26) == (44, 124), "either edge")
        #expect(moved(38) == (58, nil))
        editor.snapping = false
        #expect(moved(30) == (50, nil), "with the setting of all snapping")
        editor.snapping = true
        editor.selection = [song]
        editor.showBeats(false)
        #expect(moved(30) == (50, nil) && editor.project.clip(song)?.beats != nil)
        editor.undo()
        editor.fold(.audio)
        // One sound track alone does not fold.
        #expect(moved(30) == (52, 52))
        editor.edit { $0.tracks.append(Track(kind: .audio, clips: [Clip(mediaID: $0.clip(song)!.mediaID, start: 900, duration: 10)])) }
        #expect(moved(30) == (50, nil), "a folded track shows no beats")
        editor.fold(.audio)
        // A cut of the main track, and the edge of the song itself.
        drag(view, CGPoint(x: l.x(400) - 2, y: main), CGPoint(x: l.x(390) - 2, y: main)) { #expect(view.snapLine == 388) }
        #expect(editor.project.clip(ids[3])?.end == 388)
        drag(view, CGPoint(x: l.x(0) + 2, y: low), CGPoint(x: l.x(54) + 2, y: low))
        #expect(editor.project.clip(song)?.start == 52)
        // The song takes its beats along, so they do not hold it.
        drag(view, CGPoint(x: l.x(150), y: low), CGPoint(x: l.x(170), y: low)) { #expect(view.snapLine == nil) }
        #expect(editor.project.clip(song)?.start == 72)
    }

    @Test func thePlayheadHoldsAtACut() {
        let (editor, view, _) = setUp()
        let l = layout(editor, view)
        func scrub(_ from: Int, _ to: CGFloat, step: CGFloat, _ flags: NSEvent.ModifierFlags = []) -> Int {
            var x = l.x(from), time = 1.0
            view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: x, y: 10), at: time))
            #expect(editor.preview.frame == from)
            while x < l.x(from) + to {
                (x, time) = (x + step, time + 0.016)
                view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: x, y: 10), flags, at: time))
            }
            let frame = editor.preview.frame
            view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: x, y: 10)))
            return frame
        }
        #expect(scrub(190, 25, step: 1) == 200, "five points past the cut and still on it")
        #expect(scrub(190, 60, step: 1) == 220)
        #expect(scrub(190, 24, step: 12) == 202, "fast")
        editor.stick = .off
        #expect(scrub(190, 24, step: 1) == 202)
        editor.stick = .light
        #expect(scrub(190, 40, step: 1, .command) == 195, "Command is four times finer")
        #expect(view.line.caught == nil)
        // The handle is taken without a jump.
        editor.preview.seek(150)
        view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: l.x(150) + 5, y: 10)))
        #expect(editor.preview.frame == 150)
        view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: l.x(150) + 5, y: 10)))
    }

    @Test func optionMakesACopy() {
        let (editor, view, ids) = setUp()
        let l = layout(editor, view), id = editor.project.tracks[0].clips[1].id, y = l.trackRect(0).midY
        drag(view, CGPoint(x: l.x(280), y: y), CGPoint(x: l.x(440), y: y), .option)
        #expect(editor.project.clip(id)?.start == 240 && editor.project.tracks.flatMap(\.clips).count == 7)
        #expect(editor.selection.count == 1 && editor.selection.isDisjoint(with: ids + [id]))
        editor.undo()
        #expect(editor.project.tracks.flatMap(\.clips).count == 6)
        // With Command it slips.
        let main = l.trackRect(1).midY
        drag(view, CGPoint(x: l.x(250), y: main), CGPoint(x: l.x(260), y: main), [.option, .command])
        #expect(editor.project.clip(ids[2])!.sourceIn == 1040 && editor.project.clip(ids[2])!.start == 200)
    }

    func scroll(_ dx: Double, _ dy: Double, phase: Int64 = 0) -> NSEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        // It would take over a key that is down on the real keyboard.
        event.flags = []
        return NSEvent(cgEvent: event)!
    }

    @Test func aSwipeGoesOneWay() async throws {
        let (editor, view, _) = setUp(6)
        editor.zoom = 8
        try await Task.sleep(for: .milliseconds(100))
        let y = view.offset.y
        view.scrollWheel(with: scroll(-30, -4, phase: 1))
        for _ in 0..<10 { view.scrollWheel(with: scroll(-20, -25, phase: 2)) }
        #expect(view.offset.x > 200 && view.offset.y == y, "it began sideways and stays so")
        let x = view.offset.x
        // It opens at the main track, which is the lowest here, so there is only room to go up.
        view.scrollWheel(with: scroll(-4, 30, phase: 1))
        #expect(view.offset.x == x && view.offset.y != y)
    }

    @Test func theSplitToolCutsWhereItPoints() {
        let (editor, view, ids) = setUp()
        let l = layout(editor, view), y = l.trackRect(1).midY
        editor.preview.seek(40)
        editor.blade = true
        view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: l.x(250), y: y)))
        view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: l.x(250), y: y)))
        #expect(editor.project.tracks[1].clips.map(\.start) == [0, 100, 200, 250, 300] && editor.preview.frame == 40)
        // Near the playhead it cuts at the playhead.
        view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: l.x(42), y: y)))
        #expect(editor.project.clip(ids[0])!.duration == 40)
    }

    @Test func fitGoesThereAndBack() async throws {
        let (editor, view, ids) = setUp()
        editor.zoom = 5
        try await Task.sleep(for: .milliseconds(100))
        view.scrollWheel(with: scroll(-300, 0))
        let place = view.offset.x
        editor.zoomToFit()
        try await Task.sleep(for: .milliseconds(100))
        #expect(view.offset.x == 0 && layout(editor, view).x(400) < 1200)
        editor.zoomToFit()
        try await Task.sleep(for: .milliseconds(100))
        #expect(editor.zoom == 5 && abs(view.offset.x - place) < 1)
        editor.selection = [ids[2]]
        editor.zoomToSelection()
        try await Task.sleep(for: .milliseconds(100))
        let l = layout(editor, view)
        #expect(l.x(200) > TimelineLayout.header && l.x(300) < 1200 && l.x(300) - l.x(200) > 700)
        editor.zoomBack()
        try await Task.sleep(for: .milliseconds(100))
        #expect(editor.zoom == 5 && abs(view.offset.x - place) < 1)
    }

    @Test func edgesAreEasyToTake() {
        let (editor, view, ids) = setUp()
        editor.edit { p in p.magnet = false; p.update(ids[3]) { $0.duration = 7 } }
        let l = layout(editor, view), y = l.trackRect(1).midY, end = l.x(307)
        #expect(l.hit(CGPoint(x: end + 3, y: y)) == .clip(ids[3], .trailing) && l.hit(CGPoint(x: end + 6, y: y)) == .empty)
        // 14 points wide: a third for each edge and one to move it.
        #expect(l.hit(CGPoint(x: l.x(300) + 2, y: y)) == .clip(ids[3], .leading) && l.hit(CGPoint(x: l.x(300) + 7, y: y)) == .clip(ids[3], nil))
        #expect(l.hit(CGPoint(x: l.x(100) + 7, y: y)) == .clip(ids[1], .leading) && l.hit(CGPoint(x: l.x(100) + 9, y: y)) == .clip(ids[1], nil))
    }

    @Test func thePlayerShowsTheEdge() async throws {
        let films = WindowTests()
        defer { try? FileManager.default.removeItem(at: films.folder) }
        let editor = Editor(file: films.folder.appending(path: "p.json"))
        // Dark for five seconds, then bright.
        let url = try films.file("a.mp4", "-f", "lavfi", "-i", "color=c=0x202020:s=320x180:r=30:d=5", "-f", "lavfi", "-i", "color=c=0xD0D0D0:s=320x180:r=30:d=5", "-filter_complex", "concat=n=2", "-pix_fmt", "yuv420p")
        editor.edit { p in
            p.media = [Media(url: url, kind: .video, seconds: 10, fps: 30, width: 320, height: 180)]
            p.tracks[0].clips = [Clip(mediaID: p.media[0].id, start: 0, duration: 100, sourceIn: 20), Clip(mediaID: p.media[0].id, start: 100, duration: 60, sourceIn: 200)]
        }
        let view = TimelineCanvas(editor: editor)
        window.isReleasedWhenClosed = false
        view.frame = CGRect(x: 0, y: 0, width: 1200, height: 340)
        window.contentView = view
        let l = layout(editor, view), y = l.trackRect(0).midY
        /// The frame of the file at the edge that the player shows, once it has settled.
        func edge() async throws -> Int? {
            for _ in 0..<100 where editor.preview.edge == nil { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(200))
            return editor.preview.edge.map { editor.project.rate.frame($0.currentTime().seconds) }
        }
        view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: l.x(100) - 2, y: y)))
        // Longer than it was, into frames that the project does not show yet.
        view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: l.x(150) - 2, y: y)))
        #expect(try await edge() == 20 + 149)
        view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: l.x(60) - 2, y: y)))
        #expect(try await edge() == 20 + 59)
        // With Option, the other side of the cut.
        view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: l.x(61) - 2, y: y), .option))
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await edge() == 200)
        let seen = editor.preview.frame
        view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: l.x(61) - 2, y: y)))
        #expect(editor.preview.edge == nil && editor.preview.frame == seen && editor.project.tracks[0].clips[0].duration == 61)
    }

    @Test func aFileMakesRoomBeforeItLands() async throws {
        let (editor, view, ids) = setUp()
        let l = layout(editor, view), file = editor.project.media[0].url
        let hand = Hand(NSPasteboard(name: .init("kala-test-\(UUID())")), view)
        defer { hand.board.releaseGlobally() }
        hand.board.writeObjects([file as NSURL])
        hand.at = CGPoint(x: l.x(130), y: l.trackRect(1).midY)
        #expect(view.draggingEntered(hand) == .copy)
        let shown = view.shown.tracks[1].clips
        #expect(shown.count == 5 && view.slots == [shown[1].id] && shown[2].id == ids[1] && shown[2].start == 3100, "the others make room")
        #expect(editor.project.tracks[1].clips.count == 4)
        view.draggingExited(hand)
        #expect(view.shown == editor.project && view.slots.isEmpty)
        _ = view.draggingUpdated(hand)
        #expect(view.performDragOperation(hand))
        for _ in 0..<100 where editor.project.tracks[1].clips.count == 4 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(editor.project.tracks[1].clips.map(\.id)[2] == ids[1] && editor.project.tracks[1].clips.count == 5 && !view.isDragging)
    }

    @Test func cardsShowWhereTheyGo() throws {
        let (editor, view, ids) = setUp()
        let l = layout(editor, view), hand = Hand(NSPasteboard(name: .init("kala-test-\(UUID())")), view), y = l.trackRect(1).midY
        defer { hand.board.releaseGlobally() }
        func carry(_ card: LibraryCard, to p: CGPoint) throws -> NSDragOperation {
            hand.board.clearContents()
            hand.board.setData(try JSONEncoder().encode(card), forType: LibraryCard.type)
            hand.at = p
            return view.draggingUpdated(hand)
        }
        #expect(try carry(.transition(.dissolve), to: CGPoint(x: l.x(215), y: y)) == .copy && view.snapLine == 200)
        #expect(view.performDragOperation(hand) && editor.project.clip(ids[2])?.transition?.kind == .dissolve && view.snapLine == nil)
        #expect(try carry(.effect(.shake), to: CGPoint(x: l.x(150), y: y)) == .copy)
        #expect(view.performDragOperation(hand) && editor.project.clip(ids[1])?.effects.map(\.kind) == [.shake] && editor.selection == [ids[1]])
        #expect(try carry(.effect(.shake), to: CGPoint(x: l.x(700), y: y)) == [], "nothing there to take it")
        #expect(try carry(.text(TextStyle(string: "a")), to: CGPoint(x: l.x(203), y: y)) == .copy && view.snapLine == 200)
        #expect(view.performDragOperation(hand) && editor.selected?.text?.string == "a" && editor.selected?.start == 200)
    }

    @Test func theViewGoesAlongWithTheAgent() async throws {
        let (editor, view, _) = setUp(14)
        editor.edit { p in p.tracks[0].clips.append(Clip(mediaID: p.media[0].id, start: 5000, duration: 60)) }
        editor.preview.seek(40)
        func inView(_ clip: Clip) -> Bool { view.bounds.insetBy(dx: TimelineLayout.header, dy: TimelineLayout.ruler).intersects(layout(editor, view).rect(clip, track: editor.project.locate(clip.id)!.track)) }
        func act(_ clip: Clip) async throws {
            editor.agent.status = .working
            editor.agent.touched = ([clip.id], editor.agent.touched.serial + 1)
            try await Task.sleep(for: .milliseconds(80))
        }
        try await Task.sleep(for: .milliseconds(80))
        let far = editor.project.tracks[0].clips.last!, near = editor.project.tracks[0].clips[0]
        #expect(!inView(far) && !inView(near), "the top track is out of view")
        view.userIsBusy = { true }
        let place = view.offset
        try await act(far)
        #expect(view.offset == place, "never while the user is at it")
        view.userIsBusy = { false }
        try await act(far)
        #expect(inView(far) && editor.preview.frame == 40, "the playhead stays")
        try await act(near)
        #expect(inView(near))
        // Before the change, with the cursor.
        editor.agent.pointer = .init(target: .clip(far.id), label: "Trimming")
        try await Task.sleep(for: .milliseconds(80))
        #expect(inView(far))
        editor.followsAgent = false
        defer { editor.followsAgent = true }
        let there = view.offset
        try await act(near)
        #expect(view.offset == there)
    }

    @Test func playbackLeavesTheViewToTheUser() async throws {
        let films = WindowTests()
        defer { try? FileManager.default.removeItem(at: films.folder) }
        let editor = Editor(file: films.folder.appending(path: "p.json"))
        let url = try films.file("a.mp4", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=30:d=30", "-pix_fmt", "yuv420p")
        editor.edit { p in
            p.media = [Media(url: url, kind: .video, seconds: 30, fps: 30, width: 320, height: 180)]
            p.tracks[0].clips = [Clip(mediaID: p.media[0].id, start: 0, duration: 900)]
        }
        let view = TimelineCanvas(editor: editor)
        window.isReleasedWhenClosed = false
        view.frame = CGRect(x: 0, y: 0, width: 1200, height: 340)
        window.contentView = view
        editor.zoom = 12
        for _ in 0..<200 where editor.preview.player.currentItem?.status != .readyToPlay { try await Task.sleep(for: .milliseconds(20)) }
        editor.preview.togglePlay()
        defer { if editor.preview.isPlaying { editor.preview.togglePlay() } }
        for _ in 0..<200 where editor.preview.frame < 5 { try await Task.sleep(for: .milliseconds(20)) }
        view.scrollWheel(with: scroll(-3000, 0))
        let place = view.offset.x, frame = editor.preview.frame
        try await Task.sleep(for: .milliseconds(500))
        #expect(editor.preview.isPlaying && editor.preview.frame > frame && view.offset.x == place, "it stays where the user went")
        // Standing still, or a busy Mac could play past the edge again before the next line.
        editor.preview.togglePlay()
        view.showPlayhead()
        let head = layout(editor, view).x(editor.preview.frame)
        #expect(view.offset.x != place && head > TimelineLayout.header && head < 1200, "back to the playhead")
        editor.preview.togglePlay()
        // Left alone, the view turns the page.
        editor.preview.seek(80)
        for _ in 0..<300 where view.offset.x < 900 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(view.offset.x > 900)
    }

    /// Pictures of the states, to look at. Runs when KALA_SHOTS names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_SHOTS"] != nil)) func pictures() async throws {
        let films = WindowTests(), folder = ProcessInfo.processInfo.environment["KALA_SHOTS"]!
        defer { try? FileManager.default.removeItem(at: films.folder) }
        let editor = Editor(file: films.folder.appending(path: "p.json"))
        editor.stick = .light
        var p = try films.project()
        let main = p.mainIndex
        p.tracks[main].clips = (0..<5).map { Clip(mediaID: p.media[0].id, start: $0 * 90, duration: 90, sourceIn: $0 < 2 ? $0 * 90 : $0 * 90 + 40) }
        editor.edit { $0 = p }
        let view = TimelineCanvas(editor: editor)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        view.frame = CGRect(x: 0, y: 0, width: 1200, height: 340)
        window.contentView = view
        func shot(_ name: String) throws {
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: "\(folder)/\(name).png"))
        }
        try shot("0")
        try await Task.sleep(for: .seconds(2))
        let l = layout(editor, view), y = l.trackRect(main).midY
        try shot("1-rest")
        func hold(_ name: String, _ a: CGPoint, _ b: CGPoint, _ flags: NSEvent.ModifierFlags = []) async throws {
            view.mouseDown(with: mouse(.leftMouseDown, view, a, flags))
            view.mouseDragged(with: mouse(.leftMouseDragged, view, b, flags))
            try await Task.sleep(for: .milliseconds(200))
            view.mouseDragged(with: mouse(.leftMouseDragged, view, b, flags))
            try shot(name)
            view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
            try await Task.sleep(for: .milliseconds(200))
        }
        try await hold("2-reorder", CGPoint(x: l.x(130), y: y), CGPoint(x: l.x(270), y: y + 6))
        try await hold("3-lift", CGPoint(x: l.x(130), y: y), CGPoint(x: l.x(150), y: 40))
        try await hold("4-trim", CGPoint(x: l.x(90) + 2, y: y), CGPoint(x: l.x(125) + 2, y: y))
        try await hold("5-end", CGPoint(x: l.x(0) + 2, y: y), CGPoint(x: l.x(0) - 40, y: y))
        try await hold("6-copy", CGPoint(x: l.x(60), y: l.trackRect(main - 1).midY), CGPoint(x: l.x(230), y: l.trackRect(main - 1).midY), .option)
        editor.selection = [editor.project.tracks[main].clips[2].id]
        editor.trackSize = .large
        try await Task.sleep(for: .milliseconds(300))
        try shot("7-large")
        editor.trackSize = .small
        try await Task.sleep(for: .milliseconds(300))
        try shot("8-small")
        editor.trackSize = .compact
        try await Task.sleep(for: .milliseconds(300))
        try shot("9-compact")
        editor.trackSize = .medium
        // The project that made this necessary, when it is there.
        guard let many = ProcessInfo.processInfo.environment["KALA_MANY"] else { return }
        let copy = films.folder.appending(path: "many.json")
        try FileManager.default.copyItem(at: URL(filePath: many), to: copy)
        for (name, size, folded) in [("many-compact", TrackSize.compact, [] as Set<TrackKind>), ("many-folded", .medium, [.text, .video, .audio]), ("many-both", .compact, [.text])] {
            let e = Editor(file: copy)
            (e.trackSize, e.folded) = (size, folded)
            e.zoomToFit()
            let host = films.window(e, 1470, 863)
            try await Task.sleep(for: .seconds(1))
            e.zoomToFit()
            try await Task.sleep(for: .seconds(2))
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: "\(folder)/\(name).png"))
        }
        editor.trackSize = .medium
    }
}

/// What the system tells a view about something dragged over it.
@MainActor
private final class Hand: NSObject, NSDraggingInfo {
    let board: NSPasteboard
    let view: NSView
    var at = CGPoint.zero
    init(_ board: NSPasteboard, _ view: NSView) { (self.board, self.view) = (board, view) }
    var draggingPasteboard: NSPasteboard { board }
    var draggingLocation: NSPoint { view.convert(at, to: nil) }
    var draggingDestinationWindow: NSWindow? { view.window }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
