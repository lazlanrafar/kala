import AppKit
import SwiftUI
import Testing
@testable import Kala

/// Keys, menus, undo and the playhead, through the editor.
@MainActor
struct KeysTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let video = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 100, width: 1920, height: 1080, hasAudio: true)

    /// Three shots of 100 frames on the main track, from source frames 500, 1000 and 1500.
    func setUp() -> (Editor, [UUID]) {
        let e = Editor(file: folder.appending(path: "p.json"))
        e.edit { p in
            p.media = [video]
            for i in 0..<3 { p.place(Clip(mediaID: video.id, start: i * 100, duration: 100, sourceIn: 500 + i * 500), on: p.tracks[0].id) }
        }
        return (e, e.project.tracks[0].clips.map(\.id))
    }
    func main(_ e: Editor) -> [Clip] { e.project.tracks[e.project.mainIndex].clips }

    @discardableResult
    func press(_ e: Editor, _ key: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = [], again: Bool = false, in window: NSWindow? = nil) -> Bool {
        AppDelegate.handle(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: key,
                                            charactersIgnoringModifiers: key, isARepeat: again, keyCode: code)!, e, in: window)
    }

    // MARK: Keys

    @Test func singleKeys() {
        let (e, ids) = setUp()
        press(e, "n"); press(e, "p"); press(e, "`"); press(e, "s"); press(e, "b")
        #expect(!e.snapping && !e.project.magnet && !e.project.linked && e.skimming && e.blade)
        press(e, "n", again: true)
        #expect(!e.snapping, "holding the key does not flicker")
        press(e, "n"); press(e, "p"); press(e, "`"); press(e, "s"); press(e, "a")
        #expect(e.snapping && e.project.magnet && e.project.linked && !e.skimming && !e.blade)
        #expect(!press(e, "v"), "nothing yet")

        e.preview.seek(200)
        press(e, "[")
        #expect(e.selection == [ids[0], ids[1]])
        e.selection = [ids[1]]
        press(e, "[")
        #expect(e.selection == [ids[0], ids[1]])
        e.selection = []
        press(e, "]")
        #expect(e.selection == [ids[2]])

        press(e, "\u{f703}", code: 124, .shift)
        #expect(e.preview.frame == 205)
        press(e, "\u{f702}", code: 123)
        #expect(e.preview.frame == 204)

        let zoom = e.zoom
        press(e, "=", .command)
        #expect(e.zoom > zoom)
        #expect(!press(e, "z", .command), "that is for the menu")
    }

    @Test func keysNeverActWhileTyping() {
        let (e, _) = setUp(), before = e.project
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true), field = NSTextField(frame: CGRect(x: 0, y: 0, width: 100, height: 24))
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(field)
        #expect(window.makeFirstResponder(field) && window.firstResponder is NSText)
        for key in "npsabzxcqwmjkl[]`,. ".map(String.init) { #expect(!press(e, key, in: window), "\(key)") }
        #expect(e.project == before && e.snapping && !e.skimming && !e.blade)
    }

    @Test func snappingBelongsToTheTimelineDuringADrag() {
        let (e, _) = setUp(), view = TimelineCanvas(editor: e), window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view.frame = CGRect(x: 0, y: 0, width: 1000, height: 400)
        window.contentView = view
        e.canvas = view
        let l = TimelineLayout(project: e.project, zoom: e.zoom, offset: .zero, size: view.bounds.size), y = l.trackRect(0).midY
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: mouse(.leftMouseDown, l.x(50)))
        view.mouseDragged(with: mouse(.leftMouseDragged, l.x(80)))
        #expect(!press(e, "n") && e.snapping, "the event goes on to the timeline")
        view.mouseUp(with: mouse(.leftMouseUp, l.x(80)))
        #expect(press(e, "n") && !e.snapping)
    }

    @Test func nudgeSwapsOnThePackedTrack() {
        let (e, ids) = setUp()
        e.selection = [ids[0]]
        press(e, ".", code: 47)
        press(e, ".", code: 47, again: true)
        #expect(main(e).map(\.id) == [ids[1], ids[0], ids[2]] && main(e).map(\.start) == [0, 100, 200])
        press(e, ">", code: 47, .shift)
        press(e, ".", code: 47)
        #expect(main(e).map(\.id) == [ids[1], ids[2], ids[0]], "it stops at the end")
        e.undo()
        #expect(main(e).map(\.id) == [ids[1], ids[0], ids[2]], "one step for each press")
        e.selection = [ids[1], ids[0]]
        press(e, ".", code: 47)
        #expect(main(e).map(\.id) == [ids[2], ids[1], ids[0]], "two go together")
        press(e, ",", code: 43)
        #expect(main(e).map(\.id) == [ids[1], ids[0], ids[2]])

        e.toggleMagnet()
        e.selection = [ids[2]]
        press(e, ".", code: 47); press(e, ">", code: 47, .shift)
        #expect(e.project.clip(ids[2])?.start == 206)
        e.undo()
        #expect(e.project.clip(ids[2])?.start == 200)
    }

    // MARK: Menus

    @Test func menusShowStateAndRegisterNoLetters() throws {
        let (e, _) = setUp()
        e.blade = true
        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
        var all: [NSMenuItem] = []
        for menu in [NSHostingMenu(rootView: ViewMenu(editor: e)), NSHostingMenu(rootView: PlaybackMenu(editor: e)), NSHostingMenu(rootView: TimelineMenu(editor: e))] as [NSMenu] {
            menu.update()
            for sub in menu.items.compactMap(\.submenu) { sub.update() }
            all += items(menu)
        }
        func item(_ title: String) throws -> NSMenuItem { try #require(all.first { $0.title == title }, "\(title) in \(all.map(\.title))") }
        for title in ["Zoom In", "Zoom to Selection", "Track Height", "Playhead Stickiness", "Agent Panel", "Play", "Next Marker", "Go to End"] { _ = try item(title) }
        #expect(try item("Snapping").state == .on && item("Preview Axis").state == .off && item("Split Tool").state == .on && item("Select Tool").state == .off)
        #expect(try item(e.trackSize.rawValue).state == .on)
        #expect(all.allSatisfy { $0.keyEquivalent.isEmpty || $0.keyEquivalentModifierMask.contains(.command) })
        #expect(Set(all.map(\.keyEquivalent)) == ["", "+", "-"])
    }

    @Test func theThemeCanBeChosenWithoutAProject() throws {
        let menu = NSHostingMenu(rootView: ViewMenu(editor: Editor()))
        menu.update()
        let themes = try #require(menu.items.first { $0.title == "Theme" }?.submenu)
        themes.update()
        #expect(themes.items.map(\.title) == Appearance.allCases.map(\.rawValue) && themes.items.allSatisfy(\.isEnabled))
        #expect(themes.items.filter { $0.state == .on }.map(\.title) == [Appearance.chosen.rawValue])
        #expect(try !#require(menu.items.first { $0.title == "Zoom In" }).isEnabled)
    }

    /// Draws the toolbar and the list of keys when KALA_RENDER names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func render() async throws {
        let (e, ids) = setUp(), draw = WindowTests()
        e.selection = [ids[1]]
        for (name, view, width, height) in [("toolbar", AnyView(Toolbar(editor: e)), 1112, 38), ("keys", AnyView(ShortcutList()), 740, 530)] as [(String, AnyView, Double, Double)] {
            e.blade = name == "toolbar"
            let host = NSHostingView(rootView: view.frame(width: width, height: height).background(Theme.panel).foregroundStyle(Theme.text).font(.system(size: 12)))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.contentView = host
            try await Task.sleep(for: .milliseconds(500))
            print("SIZE \(name) \(NSHostingView(rootView: view).fittingSize)")
            try draw.save(host, name)
        }
    }

    // MARK: Undo

    @Test func namesOfSteps() throws {
        let (e, ids) = setUp()
        var named: [String] = []
        func step(_ name: String, _ work: () -> Void) {
            work()
            #expect(e.undoName == name)
            named.append(name)
        }
        let text = Clip(text: TextStyle(), start: 20, duration: 50), main = e.project.tracks[0].id
        step("Add Text") { e.edit { $0.place(text, on: nil) } }
        step("Trim") { e.edit { $0.trim(ids[0], .trailing, by: -10) } }
        step("Slip") { e.edit { $0.slip(ids[0], by: 10) } }
        step("Roll") { e.edit { $0.roll(ids[0], by: 5) } }
        step("Move") { e.edit { $0.move(ids[2], to: main, start: 0) } }
        step("Change Speed") { e.edit { $0.setSpeed(ids[0], 2) } }
        step("Split") { e.preview.seek(50); e.selection = []; e.split() }
        step("Join Clips") { e.selection = [ids[2]]; #expect(e.canJoin); e.join() }
        step("Delete Left") { e.preview.seek(50); e.selection = []; e.splitAndDelete(.leading) }
        step("Freeze Frame") { e.preview.seek(20); e.freeze() }
        step("Detach Audio") { e.selection = [ids[1]]; e.detachSound() }
        step("Reattach Audio") { e.attachSound() }
        e.selection = [ids[1]]
        step("Change Color") { e.updateSelection("a") { $0.look = .mono } }
        step("Change Volume") { e.updateSelection("b") { $0.volume = 0.5 } }
        step("Transform") { e.updateSelection("c") { ($0.x, $0.scale) = (4, 2) } }
        step("Change Clip") { e.updateSelection("d") { ($0.volume, $0.scale) = (1, 1) } }
        step("Add Clip") { e.duplicate() }
        step("Delete Clip") { e.deleteSelection() }
        step("Turn Off Magnet") { e.toggleMagnet() }
        step("Add Marker") { e.mark() }
        step("Mute Track") { e.updateTrack(main) { $0.muted = true } }
        step("Change Ratio") { e.edit { $0.ratio = .square } }
        step("Rename Project") { e.edit { $0.name = "Bali" } }
        step("Import") { e.edit { $0.media.append(Media(url: URL(filePath: "/x.png"), kind: .image)) } }
        step("Delete 3 Clips") { e.selection = Set(self.main(e).prefix(3).map(\.id)); e.deleteSelection() }
        // Undo and redo carry the same names.
        for name in named.reversed() {
            #expect(e.undoName == name)
            e.undo()
            #expect(e.redoName == name)
        }
        #expect(self.main(e).map(\.id) == ids)
    }

    @Test func undoSelectsWhatCameBack() {
        let (e, ids) = setUp()
        let title = Clip(text: TextStyle(), start: 220, duration: 20)
        e.edit { $0.place(title, on: nil) }
        e.selection = [ids[1]]
        e.deleteSelection()
        #expect(e.selection.isEmpty && e.project.clip(title.id)?.start == 120)
        e.undo()
        #expect(e.selection == [ids[1]], "not the title that followed")
        e.selection = []
        e.edit { $0.trim(ids[0], .trailing, by: -10) }
        e.undo()
        #expect(e.selection == [ids[0]])
        e.selection = [ids[2]]
        e.redo()
        #expect(e.selection == [ids[0]])
        e.selection = [ids[2]]
        e.edit { $0.markers = [Marker(frame: 3)] }
        e.undo()
        #expect(e.selection == [ids[2]], "a marker is no clip")
    }

    @Test func aFinishedTurnIsOneUndo() throws {
        let (e, ids) = setUp(), start = e.project
        func agent(_ change: (inout Project) -> Void) throws { try e.agentEdit(change) }
        e.turn = 1
        e.agent.status = .working
        try agent { $0.split(at: 50, ids: [ids[0]]) }
        try agent { $0.update(ids[1]) { $0.scale = 2 } }
        #expect(e.undoName == "Agent: Change Size")
        e.undo()
        #expect(e.project.clip(ids[1])?.scale == 1 && main(e).count == 4, "one step while it works")
        e.redo()
        try agent { $0.remove([ids[2]]) }
        e.agent.status = .idle
        let done = e.project
        #expect(e.undoName == "Agent: 3 Changes")

        // The user's own later edit goes first.
        e.edit { $0.name = "mine" }
        let later = e.project
        e.undo()
        #expect(e.project == done && e.canUndoTurn)
        e.undo()
        #expect(e.project == start && !e.canUndoTurn && e.redoName == "Agent: 3 Changes")
        e.redo()
        #expect(e.project == done && e.canUndoTurn && e.undoName == "Agent: 3 Changes")
        e.redo()
        #expect(e.project == later && !e.canRedo)
        e.undo(); e.undo()
        #expect(e.project == start)
    }

    /// The user worked along with the agent.
    @Test func undoOfATurnKeepsWhatTheUserDidDuringIt() throws {
        let (e, ids) = setUp(), start = e.project
        e.turn = 1
        try e.agentEdit { $0.update(ids[0]) { $0.scale = 2 } }
        e.edit { $0.update(ids[1]) { $0.volume = 0.5 } }
        try e.agentEdit { $0.remove([ids[2]]) }
        let done = e.project
        e.undo()
        #expect(main(e).map(\.id) == ids && main(e)[0].scale == 1 && main(e)[1].volume == 0.5)
        #expect(e.undoName == "Change Volume")
        e.redo()
        #expect(e.project == done)
        e.undo(); e.undo()
        #expect(e.project == start)
        e.redo(); e.redo()
        #expect(e.project == done && !e.canRedo)

        // All of it changed by the user since: only the latest step can go.
        e.turn = 2
        try e.agentEdit { $0.update(ids[0]) { $0.x = 1 } }
        e.edit { $0.update(ids[0]) { $0.x = 2 } }
        try e.agentEdit { $0.update(ids[0]) { $0.x = 3 } }
        e.edit { $0.name = "x" }
        e.undo(); e.undo()
        #expect(e.project.clip(ids[0])!.x < 3)
    }

    @Test func oneMousePressIsOneStep() async throws {
        let (e, ids) = setUp()
        var down = true
        e.pressed = { down }
        e.selection = [ids[0]]
        func slide(_ x: Double) { e.updateSelection("x") { $0.x = x } }
        func x() -> Double { e.project.clip(ids[0])!.x }
        e.press += 1
        slide(1)
        try await Task.sleep(for: .milliseconds(1100))
        slide(2)
        down = false
        slide(3) // a slider's last value comes after the release
        e.press += 1
        down = true
        slide(4)
        down = false
        e.undo()
        #expect(x() == 3, "a new press is a new step, however soon")
        e.undo()
        #expect(x() == 0, "a slow drag is one step")

        // Without the mouse, a second counts.
        slide(1); slide(2)
        try await Task.sleep(for: .milliseconds(1100))
        slide(3)
        e.undo()
        #expect(x() == 2)
        e.undo()
        #expect(x() == 0)
    }

    // MARK: Playhead

    @Test func thePlayheadStaysOnItsPicture() {
        /// Runs an edit with the playhead at `frame`, and returns where it is then, after undo and after redo.
        func run(_ frame: Int, _ change: @escaping (Editor, [UUID]) -> Void) -> [Int] {
            let (e, ids) = setUp()
            e.preview.seek(frame)
            change(e, ids)
            var frames = [e.preview.frame]
            e.undo()
            frames.append(e.preview.frame)
            e.redo()
            return frames + [e.preview.frame]
        }
        func edit(_ change: @escaping (inout Project, [UUID]) -> Void) -> (Editor, [UUID]) -> Void { { e, ids in e.edit { change(&$0, ids) } } }
        #expect(run(150, edit { $0.remove([$1[0]]) }) == [50, 150, 50])
        #expect(run(150, edit { $0.trim($1[0], .trailing, by: -30) }) == [120, 150, 120])
        #expect(run(150, edit { $0.trim($1[1], .leading, by: 20) }) == [130, 150, 130])
        #expect(run(150, edit { p, _ in p.place(Clip(mediaID: self.video.id, start: 0, duration: 40, sourceIn: 2000), on: p.tracks[0].id) }) == [190, 150, 190])
        #expect(run(150, edit { p, ids in p.move(ids[1], to: p.tracks[0].id, start: 0) }) == [50, 150, 50])
        #expect(run(150, edit { $0.setSpeed($1[1], 2) }) == [125, 150, 125])
        #expect(run(150, edit { $0.remove([$1[2]]) }) == [150, 150, 150], "a later edit moves nothing")
        #expect(run(150, edit { $0.trim($1[1], .trailing, by: -80) })[0] == 150, "that moment is gone, so the frame stays")
        #expect(run(150, edit { $0.slip($1[1], by: 10) }) == [150, 150, 150], "a slip shows the new part")
        #expect(run(90, edit { $0.roll($1[0], by: -30) })[0] == 90)

        // At the playhead itself.
        #expect(run(150) { e, _ in e.split() } == [150, 150, 150])
        #expect(run(150) { e, _ in e.splitAndDelete(.leading) } == [100, 150, 100], "at the new cut, on the same picture")
        #expect(run(150) { e, _ in e.splitAndDelete(.trailing) } == [150, 150, 150], "at the new cut")
        #expect(run(150) { e, _ in e.freeze() } == [150, 150, 150], "on the held frame")
        #expect(run(100) { e, ids in e.selection = [ids[2]]; e.copySelection(); e.paste() } == [100, 100, 100], "on what was pasted")
        #expect(run(150) { e, ids in e.selection = [ids[1]]; e.deleteSelection() }[0] == 150)
        #expect(run(150) { e, ids in e.selection = [ids[0]]; e.nudge(1) } == [50, 150, 50])
    }

    @Test func thePlayheadRunsOnWhilePlaying() {
        let (e, ids) = setUp()
        e.preview.seek(150)
        e.preview.togglePlay()
        e.edit { $0.remove([ids[0]]) }
        #expect(e.preview.frame >= 150)
        e.preview.togglePlay()
    }

    @Test func aProjectOpensWhereItWasLeft() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let before = UserDefaults.standard.array(forKey: "places")
        defer { UserDefaults.standard.set(before, forKey: "places") }
        let (e, _) = setUp(), file = e.file!, other = folder.appending(path: "q.json")
        e.preview.seek(123)
        e.zoom = 7
        e.open(other)
        #expect(e.preview.frame == 0)
        e.zoom = 1
        let data = try Data(contentsOf: file)
        e.open(file)
        #expect(e.preview.frame == 123 && e.zoom == 7)
        e.close()
        #expect(try Data(contentsOf: file) == data, "looking at a project does not change its file")
        for i in 0..<120 { e.open(folder.appending(path: "\(i).json")) }
        e.close()
        #expect(UserDefaults.standard.array(forKey: "places")?.count == 100)
    }
}

/// Joining and copying, on the project alone.
struct JoinTests {
    let video = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 1000, width: 1920, height: 1080, hasAudio: true)

    func project(_ clip: Clip) -> Project {
        var p = Project(media: [video]), clip = clip
        clip.mediaID = video.id
        p.tracks[0].clips = [clip]
        return p
    }

    @Test func aSplitCanBeJoinedAgain() {
        let clips = [
            Clip(duration: 200, sourceIn: 40, fadeIn: 5, fadeOut: 9), Clip(duration: 200, speed: 1.7, volume: 0.4), Clip(duration: 200, frozen: true),
            Clip(duration: 200, grade: ColorGrade(contrast: 1.3), effects: [Effect(kind: .pixelate)], keys: [Key(t: 0), Key(t: 5, x: 90)], colorKeys: [ColorKey(t: 1)]),
            Clip(duration: 200, motion: Motion(scale: 2, seconds: 3)),
        ]
        for clip in clips {
            var p = project(clip)
            let before = p, id = p.tracks[0].clips[0].id
            _ = p.cut(at: 70, ids: [id])
            let right = p.tracks[0].clips[1].id
            _ = p.cut(at: 130, ids: [right])
            #expect(p.joinable == [id, right])
            p.join(right)
            p.join(id)
            #expect(p == before)
        }
    }

    @Test func aCutThatShowsStays() {
        func joinable(_ change: (inout [Clip]) -> Void) -> Bool {
            var p = project(Clip(duration: 200))
            p.split(at: 70, ids: [])
            change(&p.tracks[0].clips)
            p.normalize()
            let id = p.tracks[0].clips[0].id
            #expect(p.joinable.contains(id) == p.joins(id))
            return p.joins(id)
        }
        #expect(joinable { _ in })
        #expect(!joinable { $0[1].sourceIn += 1 })
        #expect(!joinable { $0[1].speed = 1.1 })
        #expect(!joinable { $0[1].scale = 1.2 })
        #expect(!joinable { $0[0].volume = 0 })
        #expect(!joinable { $0[0].fadeOut = 4 })
        #expect(!joinable { $0[1].fadeIn = 4 })
        #expect(!joinable { $0[1].transition = Transition(kind: .dissolve) })
        #expect(!joinable { $0[1].keys = [Key(t: 1)] })
        #expect(!joinable { $0[0].mediaID = nil })
        #expect(!joinable { clips in for c in clips.indices { clips[c].effects = [Effect(kind: .slowZoom)] } }, "it begins again at the cut")
        #expect(joinable { clips in for c in clips.indices { clips[c].effects = [Effect(kind: .cutout)] } }, "the ids of the effects may differ")
        var p = project(Clip(duration: 200))
        p.split(at: 70, ids: [])
        p.tracks[0].locked = true
        #expect(p.joinable.isEmpty)
    }

    /// Worst case: every one of 2000 cuts can go, so each is compared in full.
    @Test func joinableIsFast() {
        var p = project(Clip(duration: 45))
        p.tracks[0].clips = (0..<2000).map { Clip(mediaID: video.id, start: $0 * 45, duration: 45, sourceIn: $0 * 45) }
        #expect(p.joinable.count == 1999)
        let time = (0..<5).map { _ in ContinuousClock().measure { _ = p.joinable } }.min()!
        print("TIMING joinable, 2000 clips that all join: \(time)")
        #expect(time < .milliseconds(100), "far less in a release build")
    }

    @Test func duplicatesGoWhereAMoveWould() {
        var p = project(Clip(duration: 100))
        for i in 1..<3 { p.place(Clip(mediaID: video.id, start: i * 100, duration: 100, sourceIn: i * 500), on: p.tracks[0].id) }
        let ids = p.tracks[0].clips.map(\.id)
        p.tracks[0].clips[1].transition = Transition(kind: .dissolve)
        let main = p.tracks[0].id, before = p.tracks[0].clips

        var q = p
        let one = q.duplicate([], lead: ids[1], to: main, start: 0)
        #expect(one.count == 1 && one.isDisjoint(with: ids) && q.tracks[0].clips.map(\.sourceIn) == [500, 0, 500, 1000] && one.contains(q.tracks[0].clips[0].id))
        #expect(q.tracks[0].clips[0].transition == nil && q.clip(ids[1])?.transition != nil, "a copy comes in without the clip before it")

        // Onto a new track above.
        q = p
        let up = q.duplicate([ids[0], ids[1]], lead: ids[0], to: nil, start: 30, newTrackAt: 0)
        #expect(up.count == 2 && q.tracks.count == 2 && q.tracks[0].clips.map(\.start) == [30, 130] && q.tracks[1].clips == before)
        #expect(Set(q.tracks[0].clips.map(\.id)) == up && q.tracks[0].clips[1].transition != nil)

        // On a free track, a copy that does not fit beside the original gets a track of its own.
        q.magnet = false
        let over = q.tracks[0].clips[0].id, near = q.duplicate([over], lead: over, to: q.tracks[0].id, start: 60)
        #expect(q.clip(over)?.start == 30 && q.clip(near.first!)?.start == 60 && q.tracks.count == 3)
        #expect(q.duplicate([over], lead: over, to: q.locate(over).map { q.tracks[$0.track].id }, start: 500).count == 1 && q.tracks.count == 3)
    }
}
