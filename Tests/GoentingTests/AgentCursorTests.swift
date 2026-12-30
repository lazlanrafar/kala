import AppKit
import Testing
@testable import Goenting

@MainActor
struct AgentCursorTests {
    let canvas = TimelineCanvasTests()

    @Test func targetsBecomePlaces() {
        let (editor, view) = canvas.setUp()
        let ids = editor.project.tracks[0].clips.map(\.id)
        func layout(zoom: Double = 2, x: CGFloat = 0) -> TimelineLayout {
            TimelineLayout(project: editor.project, zoom: zoom, offset: CGPoint(x: x, y: 0), size: view.bounds.size)
        }
        let l = layout(), y = l.trackRect(0).midY
        #expect(l.place(.clip(ids[1]))! == (CGPoint(x: l.x(150), y: y), nil))
        #expect(l.place(.clipTime(ids[0], frame: 40))! == (CGPoint(x: l.x(40), y: y), nil))
        #expect(l.place(.time(40))! == (CGPoint(x: l.x(40), y: TimelineLayout.ruler / 2), nil))
        #expect(l.place(.clip(UUID())) == nil && l.place(.panel("player")) == nil && l.place(.media(UUID())) == nil)

        // Zoomed in, the first clip reaches past the right edge: point at the part in view.
        let near = layout(zoom: 20)
        #expect(near.place(.clip(ids[0]))! == (CGPoint(x: (near.x(0) + 1000) / 2, y: y), nil))
        // Out of view on either side: held at the edge with the frame to show.
        #expect(near.place(.clip(ids[1]))! == (CGPoint(x: 986, y: y), 100))
        #expect(near.place(.clipTime(ids[1], frame: 150))! == (CGPoint(x: 986, y: y), 150))
        #expect(layout(zoom: 20, x: 3000).place(.clip(ids[0]))! == (CGPoint(x: TimelineLayout.header + 4, y: y), 0))
        #expect(layout(zoom: 20, x: 3000).place(.time(0))! == (CGPoint(x: TimelineLayout.header + 4, y: 13), 0))
    }

    @Test func tracksOutOfViewHoldTheCursorInside() {
        let (editor, _) = canvas.setUp()
        editor.edit { p in for i in 0..<12 { p.place(Clip(text: TextStyle(), start: 0, duration: 50 + i), on: nil, newTrackAt: 0) } }
        let id = editor.project.tracks[editor.project.mainIndex].clips[0].id
        let l = TimelineLayout(project: editor.project, zoom: 2, offset: .zero, size: CGSize(width: 1000, height: 200))
        let place = l.place(.clip(id))!
        #expect(place.point.y == 186 && place.off == 0)
    }

    @Test func timing() {
        #expect(AgentCursorView.travel(0) == 0.25 && AgentCursorView.travel(1000) == 0.4 && AgentCursorView.travel(5000) == 0.4)
        #expect(AgentCursorView.travel(200) < AgentCursorView.travel(600))
        #expect(AgentCursorView.sweep(9000) < 1)
    }

    @Test func cursorFollowsPointerScrollAndRemoval() async throws {
        let (editor, view) = canvas.setUp()
        let places = AgentPlaces(), over = AgentCursorView(editor: editor, places: places)
        places.timeline = view
        view.moved = { places.moved() }
        over.frame = view.bounds
        view.addSubview(over)
        let ids = editor.project.tracks[0].clips.map(\.id)
        #expect(over.hitTest(CGPoint(x: 300, y: 200)) == nil)

        editor.agent.pointer = .init(target: .clip(ids[0]), label: "Splitting", end: .clip(ids[1]))
        over.pointerChanged()
        let l = TimelineLayout(project: editor.project, zoom: 2, offset: .zero, size: view.bounds.size)
        #expect(over.shown && over.cursor.position == l.place(.clip(ids[1]))!.point, "a sweep ends on the last target")
        #expect(over.reduceMotion == (over.cursor.animation(forKey: "fly") == nil))

        editor.agent.pointer = .init(target: .time(10), label: "Reading")
        places.moved()
        #expect(over.cursor.position == l.place(.clip(ids[1]))!.point, "a layout pass does not skip the way to the next target")
        editor.agent.pointer = .init(target: .clip(ids[1]), label: "Splitting")
        over.pointerChanged()

        editor.zoom = 20
        try await Task.sleep(for: .milliseconds(100))
        #expect(over.cursor.position == view.place(.clip(ids[1]))!.point, "follows the zoom")
        #expect((over.label.string as? String)?.contains("Splitting") == true)

        let before = over.cursor.position
        editor.edit { $0.remove([ids[0], ids[1]]) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(over.cursor.position == before, "stays when its clip is gone")
        editor.agent.pointer = nil
        over.pointerChanged()
        #expect(!over.shown && over.cursor.opacity == 0)
    }

    @Test func touchedClipsGlow() async throws {
        let (editor, view) = canvas.setUp()
        editor.agent.touched = ([editor.project.tracks[0].clips[1].id], 1)
        try await Task.sleep(for: .milliseconds(100))
        let l = TimelineLayout(project: editor.project, zoom: 2, offset: .zero, size: view.bounds.size)
        #expect(view.glow.path?.boundingBox == l.rect(editor.project.tracks[0].clips[1], track: 0).insetBy(dx: 1, dy: 1))
    }

    @Test func heldEndsWithEveryDrag() async throws {
        let (editor, view) = canvas.setUp()
        let l = TimelineLayout(project: editor.project, zoom: editor.zoom, offset: .zero, size: view.bounds.size)
        let ids = editor.project.tracks[0].clips.map(\.id), y = l.trackRect(0).midY
        func send(_ type: NSEvent.EventType, _ x: CGFloat) {
            let event = canvas.mouse(type, view, CGPoint(x: x, y: y))
            switch type { case .leftMouseDown: view.mouseDown(with: event); case .leftMouseDragged: view.mouseDragged(with: event); default: view.mouseUp(with: event) }
        }
        func grab(_ x: CGFloat) { send(.leftMouseDown, x); send(.leftMouseDragged, x + 20) }

        grab(l.x(50))
        #expect(editor.held == [ids[0]])
        send(.leftMouseUp, l.x(50) + 20)
        #expect(editor.held.isEmpty, "release after a move")
        grab(l.x(200) - 2)
        #expect(editor.held.count == 1)
        send(.leftMouseUp, l.x(200))
        #expect(editor.held.isEmpty, "release after a trim")
        send(.leftMouseDown, l.x(50)); send(.leftMouseUp, l.x(50))
        #expect(editor.held.isEmpty, "a plain click")

        grab(l.x(50))
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        #expect(editor.held.isEmpty, "Escape")
        grab(l.x(50))
        send(.leftMouseDown, l.x(400))
        #expect(editor.held.isEmpty, "a lost mouse up, then a click elsewhere")
        send(.leftMouseUp, l.x(400))

        grab(l.x(50))
        let id = try #require(editor.held.first)
        editor.edit { $0.remove([id]) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(editor.held.isEmpty, "the clip is deleted")
        grab(l.x(20))
        #expect(!editor.held.isEmpty)
        view.removeFromSuperview()
        #expect(editor.held.isEmpty, "the timeline goes away")
    }
}
