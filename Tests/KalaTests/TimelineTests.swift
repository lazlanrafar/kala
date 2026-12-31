import AppKit
import SwiftUI
import Testing
@testable import Kala

struct TimelineTests {
    let video = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 10, width: 1920, height: 1080, hasAudio: true)
    let song = Media(url: URL(filePath: "/a.m4a"), kind: .audio, seconds: 30, hasAudio: true)

    /// Text on top, then the main track with two clips, then audio.
    var project: Project {
        var p = Project(media: [video, song])
        p.place(Clip(mediaID: video.id, start: 0, duration: 100), on: p.tracks[0].id)
        p.place(Clip(mediaID: video.id, start: 100, duration: 4), on: p.tracks[0].id)
        p.place(Clip(text: TextStyle(), start: 20, duration: 50), on: nil)
        p.place(Clip(mediaID: song.id, start: 0, duration: 200), on: nil)
        return p
    }

    func layout(_ p: Project, zoom: Double = 2, offset: CGPoint = .zero) -> TimelineLayout {
        TimelineLayout(project: p, zoom: zoom, offset: offset, size: CGSize(width: 1000, height: 400))
    }

    @Test func framesAndPointsAgreeWhenScrolledAndZoomed() {
        for zoom in [0.05, 0.7, 2, 40] {
            let l = layout(project, zoom: zoom, offset: CGPoint(x: 333, y: 0))
            for frame in [0, 1, 99, 5000] { #expect(l.frame(l.x(frame)) == frame) }
        }
        #expect(layout(project).frame(-500) == 0)
    }

    @Test func hitTesting() {
        let p = project, l = layout(p)
        let main = l.trackRect(1), long = p.tracks[1].clips[0], short = p.tracks[1].clips[1]
        #expect(l.hit(CGPoint(x: 400, y: 5)) == .ruler)
        #expect(l.hit(CGPoint(x: l.x(50), y: main.midY)) == .clip(long.id, nil))
        #expect(l.hit(CGPoint(x: l.x(0) + 2, y: main.midY)) == .clip(long.id, .leading))
        #expect(l.hit(CGPoint(x: l.x(100) - 2, y: main.midY)) == .clip(long.id, .trailing))
        #expect(l.hit(CGPoint(x: l.x(100) + 1, y: main.midY)) == .clip(short.id, nil), "a clip too narrow for handles can still be moved")
        #expect(l.hit(CGPoint(x: l.x(300), y: main.midY)) == .empty)
        let mute = l.toggleRect(.mute, track: 1), hide = l.toggleRect(.hide, track: 2)
        #expect(l.hit(CGPoint(x: mute.midX, y: mute.midY)) == .toggle(track: 1, .mute))
        #expect(l.hit(CGPoint(x: hide.midX, y: hide.midY)) == .header, "audio tracks have no eye")
        var locked = p
        locked.tracks[1].locked = true
        #expect(layout(locked).hit(CGPoint(x: l.x(0) + 2, y: main.midY)) == .clip(long.id, nil), "no trim handles on a locked track")
    }

    @Test func dropTargets() {
        let p = project, l = layout(p), text = p.tracks[0], main = p.tracks[1], audio = p.tracks[2]
        #expect(l.dropTarget(y: l.trackRect(1).midY, kind: .video).track == main.id)
        #expect(l.dropTarget(y: l.trackRect(1).midY, kind: .audio).track == nil)
        #expect(l.dropTarget(y: l.trackRect(2).midY, kind: .video).track == main.id, "video over audio goes to the main track")
        #expect(l.dropTarget(y: 30, kind: .video).newTrackAt == 0)
        #expect(l.dropTarget(y: 399, kind: .audio).newTrackAt == 3)
        #expect(l.dropTarget(y: l.trackRect(1).midY, kind: .text, moving: text.clips[0].id).track == text.id)
        let up = l.dropTarget(y: 30, kind: .text, moving: text.clips[0].id)
        #expect(up.track == text.id && up.newTrackAt == nil, "a lone clip on the top track stays there")
        #expect(l.dropTarget(y: 399, kind: .audio, moving: audio.clips[0].id).newTrackAt == nil)
    }

    @Test func snapping() {
        let near = TimelineLayout.snap([97, 147], to: [0, 100, 149], zoom: 2)
        #expect(near.shift == 2 && near.line == 149, "the nearer edge wins")
        #expect(TimelineLayout.snap([95], to: [100], zoom: 2).line == nil)
        #expect(TimelineLayout.snap([95], to: [100], zoom: 1).shift == 5)
        #expect(TimelineLayout.snap([100], to: [100], zoom: 40).line == 100)
        #expect(TimelineLayout.snap([100], to: [104], beats: [96], zoom: 2).line == 104, "a cut before a beat at the same distance")
        #expect(TimelineLayout.snap([100], to: [104], beats: [97], zoom: 2).line == 97 && TimelineLayout.snap([100], to: [], beats: [96], zoom: 2).line == 96)
        #expect(TimelineLayout.snap([101], to: [104], beats: [96], zoom: 2, held: (0, 96)).line == 104, "nor does a held beat keep it from a cut")
        #expect(TimelineLayout.snap([101], to: [110], beats: [96], zoom: 2, held: (0, 96)).line == 96)
    }

    @Test func rulerAndFit() {
        #expect(TimelineLayout.label(0, .r30) == "00:00" && TimelineLayout.label(90 * 30, .r30) == "01:30" && TimelineLayout.label(3661 * 30, .r30) == "1:01:01")
        #expect(TimelineLayout.label(40, .r30) == "10f")
        for zoom in [0.003, 0.1, 2, 40] { #expect(Double(TimelineLayout.labelStep(zoom: zoom, rate: .r24)) * zoom >= 90) }
        // Every full second that is a label is met by the small lines, and labels under a second add up to one.
        for rate in FrameRate.allCases {
            for zoom in stride(from: -8.0, through: 5.3, by: 0.1).map({ pow(2, $0) }) {
                let step = TimelineLayout.labelStep(zoom: zoom, rate: rate)
                #expect(step % TimelineLayout.minorStep(step) == 0 && (step % rate.nominal == 0 || rate.nominal % step == 0), "\(rate) \(step)")
            }
        }
        let zoom = TimelineView.zoomToFit(frames: 9000, width: 1000)
        #expect(TimelineLayout(project: project, zoom: zoom, offset: .zero, size: CGSize(width: 1000, height: 300)).x(9000) < 1000)
        #expect(TimelineView.zoomRange.contains(TimelineView.zoomToFit(frames: 0, width: 100)))
    }
}

/// Drives the real view with mouse events.
@MainActor
struct TimelineCanvasTests {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/project.json")
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 400), styleMask: [.titled], backing: .buffered, defer: true)

    func setUp() -> (Editor, TimelineCanvas) {
        let editor = Editor(file: file)
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 10, width: 1920, height: 1080)
        editor.edit { p in
            p.media = [media]
            p.place(Clip(mediaID: media.id, start: 0, duration: 100), on: p.tracks[0].id)
            p.place(Clip(mediaID: media.id, start: 100, duration: 100), on: p.tracks[0].id)
        }
        let view = TimelineCanvas(editor: editor)
        view.frame = CGRect(x: 0, y: 0, width: 1000, height: 400)
        window.contentView = view
        return (editor, view)
    }

    func mouse(_ type: NSEvent.EventType, _ view: NSView, _ p: CGPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: flags, timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test func dragCommitsOnceAndKeepsEditsMadeMeanwhile() throws {
        let (editor, view) = setUp()
        let l = TimelineLayout(project: editor.project, zoom: editor.zoom, offset: .zero, size: view.bounds.size)
        let ids = editor.project.tracks[0].clips.map(\.id), y = l.trackRect(0).midY
        view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: l.x(200) - 2, y: y)))
        view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: l.x(180) - 2, y: y)))
        #expect(editor.project.clip(ids[1])?.duration == 100, "nothing is committed during the drag")
        editor.edit { $0.update(ids[0]) { $0.opacity = 0.5 } }
        view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: l.x(180) - 2, y: y)))
        #expect(editor.project.clip(ids[1])?.duration == 80)
        #expect(editor.project.clip(ids[0])?.opacity == 0.5, "an edit made during the drag survives")
        editor.undo()
        #expect(editor.project.clip(ids[1])?.duration == 100)
    }

    /// The large preview takes the timeline out of the window for a while.
    @Test func keyframesAreDraggedAndClicked() throws {
        let (editor, view) = setUp()
        let id = editor.project.tracks[0].clips[0].id
        editor.snapping = false
        editor.edit { $0.update(id) { $0.keys = [Key(t: 0), Key(t: 1, x: 50)]; $0.colorKeys = [ColorKey(t: 1)] } }
        let l = TimelineLayout(project: editor.project, zoom: editor.zoom, offset: .zero, size: view.bounds.size), clip = editor.project.clip(id)!
        let place = l.keyPoint(clip, track: 0, .place, 30), color = l.keyPoint(clip, track: 0, .color, 30)
        #expect(l.hit(place) == .clip(id, nil), "only on the selected clip")
        #expect(l.hit(place, selected: [id]) == .key(id, .place, 30) && l.hit(color, selected: [id]) == .key(id, .color, 30))
        func drag(_ from: CGPoint, _ frame: Int) {
            view.mouseDown(with: mouse(.leftMouseDown, view, from))
            view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: l.x(frame), y: from.y)))
            view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: l.x(frame), y: from.y)))
        }
        editor.selection = [id]
        drag(place, 60)
        #expect(editor.project.clip(id)!.keyFrames(.place, .r30) == [0, 60] && editor.project.clip(id)!.keyFrames(.color, .r30) == [30])
        #expect(editor.project.clip(id)!.start == 0 && editor.project.clip(id)!.duration == 100)
        drag(color, 10)
        #expect(editor.project.clip(id)!.keyFrames(.color, .r30) == [10])
        editor.undo()
        #expect(editor.project.clip(id)!.keyFrames(.color, .r30) == [30])
        view.mouseDown(with: mouse(.leftMouseDown, view, color))
        view.mouseUp(with: mouse(.leftMouseUp, view, color))
        #expect(editor.preview.frame == 30)
    }

    @Test func theTimelineComesBackWhereItWas() async throws {
        let editor = setUp().0, places = AgentPlaces()
        editor.zoom = 40
        struct Shell: View {
            let editor: Editor, places: AgentPlaces, shown: Bool
            var body: some View { ZStack { if shown { TimelineView(editor: editor, places: places) } } }
        }
        let host = NSHostingView(rootView: Shell(editor: editor, places: places, shown: true))
        window.contentView = host
        try await Task.sleep(for: .milliseconds(200))
        let first = try #require(places.timeline)
        let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -500, wheel3: 0)!
        // It would take over a key that is down on the real keyboard, and Command zooms.
        wheel.flags = []
        first.scrollWheel(with: NSEvent(cgEvent: wheel)!)
        #expect(first.offset.x == 500)
        for shown in [false, true] {
            host.rootView = Shell(editor: editor, places: places, shown: shown)
            try await Task.sleep(for: .milliseconds(200))
            #expect((places.timeline?.window != nil) == shown)
        }
        #expect(places.timeline?.offset.x == 500)
    }

    @Test func aLockedTrackOffersNothingToChange() {
        let (editor, _) = setUp(), ids = editor.project.tracks[0].clips.map(\.id)
        editor.edit { $0.place(Clip(text: TextStyle(), start: 0, duration: 30), on: nil) }
        editor.selectAll()
        #expect(editor.free.count == 3 && editor.pictures.map(\.id) == ids)
        editor.updateTrack(editor.project.tracks[editor.project.mainIndex].id) { $0.locked = true }
        #expect(editor.free.count == 1 && editor.pictures.isEmpty && editor.pictureHint("a filter").hasPrefix("Select"))
        editor.selection = Set(ids)
        #expect(editor.free.isEmpty && editor.pictureHint("a filter").hasPrefix("This track is locked"))
    }

    @Test func escapeAndDeletionCancelADrag() {
        let (editor, view) = setUp()
        let l = TimelineLayout(project: editor.project, zoom: editor.zoom, offset: .zero, size: view.bounds.size)
        let ids = editor.project.tracks[0].clips.map(\.id), y = l.trackRect(0).midY
        let before = editor.project
        view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: l.x(50), y: y)))
        view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: l.x(190), y: y)))
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: l.x(190), y: y)))
        #expect(editor.project == before)
        view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: l.x(50), y: y)))
        view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: l.x(190), y: y)))
        editor.edit { $0.remove([ids[0]]) }
        let after = editor.project
        view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: l.x(190), y: y)))
        #expect(editor.project == after)
    }

    @Test func reorderOnTheMainTrackAndNewTrackAbove() {
        let (editor, view) = setUp()
        let l = TimelineLayout(project: editor.project, zoom: editor.zoom, offset: .zero, size: view.bounds.size)
        let ids = editor.project.tracks[0].clips.map(\.id), y = l.trackRect(0).midY
        func drag(_ from: CGPoint, _ to: CGPoint) {
            view.mouseDown(with: mouse(.leftMouseDown, view, from))
            view.mouseDragged(with: mouse(.leftMouseDragged, view, to))
            view.mouseUp(with: mouse(.leftMouseUp, view, to))
        }
        drag(CGPoint(x: l.x(50), y: y), CGPoint(x: l.x(180), y: y))
        #expect(editor.project.tracks[0].clips.map(\.id) == [ids[1], ids[0]])
        drag(CGPoint(x: l.x(50), y: y), CGPoint(x: l.x(90), y: 40))
        #expect(editor.project.tracks.count == 2 && editor.project.tracks[0].clips.map(\.id) == [ids[1]])
        #expect(editor.project.tracks[0].clips[0].start == 40)
    }

    @Test func missingFilesAreFoundOnOpen() async throws {
        let (editor, view) = setUp()
        for _ in 0..<100 where view.missing.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(view.missing == Set(editor.project.media.map(\.id)))
    }

    @Test func clicksSelectAndToggle() {
        let (editor, view) = setUp()
        let l = TimelineLayout(project: editor.project, zoom: editor.zoom, offset: .zero, size: view.bounds.size)
        let ids = editor.project.tracks[0].clips.map(\.id), y = l.trackRect(0).midY
        func click(_ p: CGPoint, _ flags: NSEvent.ModifierFlags = []) {
            view.mouseDown(with: mouse(.leftMouseDown, view, p, flags))
            view.mouseUp(with: mouse(.leftMouseUp, view, p, flags))
        }
        click(CGPoint(x: l.x(50), y: y))
        click(CGPoint(x: l.x(150), y: y), .shift)
        #expect(editor.selection == Set(ids))
        click(CGPoint(x: l.x(300), y: y))
        #expect(editor.selection.isEmpty && editor.preview.frame == editor.project.duration, "the playhead stops at the end")
        let lock = l.toggleRect(.lock, track: 0)
        click(CGPoint(x: lock.midX, y: lock.midY))
        #expect(editor.project.tracks[0].locked)
        #expect(view.accessibilityChildren()?.count == 5)
    }
}
