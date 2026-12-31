import AppKit
import SwiftUI
import Testing
@testable import Kala

@MainActor
struct PlayerTests {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/project.json")
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 960, height: 640), styleMask: [.borderless], backing: .buffered, defer: true)
    let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 10, width: 1920, height: 1080)

    /// A full picture on the main track, and one of a quarter of the canvas on the track above, right of the middle.
    func setUp() -> (Editor, StageView, Guides, main: UUID, small: UUID) {
        let editor = Editor(file: file), guides = Guides(), view = StageView(editor, guides)
        editor.edit { p in
            p.media = [media]
            p.place(Clip(mediaID: media.id, duration: 100), on: p.tracks[0].id)
            p.place(Clip(mediaID: media.id, duration: 50, scale: 0.25, x: 400), on: nil)
        }
        // Half a point for each pixel of the canvas, with a margin of 50 above and below.
        (view.canvas, view.frame) = (CGSize(width: 960, height: 540), CGRect(x: 0, y: 0, width: 960, height: 640))
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.tap = {}
        return (editor, view, guides, editor.project.tracks[1].clips[0].id, editor.project.tracks[0].clips[0].id)
    }

    /// `x` and `y` are canvas pixels from the middle, y up.
    func mouse(_ type: NSEvent.EventType, _ view: StageView, _ x: Double, _ y: Double, _ flags: NSEvent.ModifierFlags = []) {
        let p = CGPoint(x: 480 + x / 2, y: 50 + 270 - y / 2)
        let event = NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        default: view.mouseUp(with: event)
        }
    }
    func click(_ view: StageView, _ x: Double, _ y: Double) { mouse(.leftMouseDown, view, x, y); mouse(.leftMouseUp, view, x, y) }

    @Test func aClickSelectsTheTopmostPicture() {
        let (editor, view, _, main, small) = setUp()
        click(view, 400, 0)
        #expect(editor.selection == [small])
        click(view, -400, 0)
        #expect(editor.selection == [main])
        click(view, 400, 0)
        #expect(editor.selection == [small], "also through the box of the selected clip")
        click(view, 0, 580)
        #expect(editor.selection.isEmpty, "beside the canvas")
        func hit(_ x: Double, _ y: Double) -> UUID? { editor.project.picture(at: CGPoint(x: 960 + x, y: 540 + y), frame: 10) }
        #expect(hit(400 + 230, 0) == small && hit(400 + 250, 0) == main && hit(400, 130) == small && hit(400, 140) == main)
        editor.edit { $0.update(small) { $0.rotation = 90 } }
        #expect(hit(400 + 230, 0) == main && hit(400, 230) == small)
        editor.edit { $0.update(small) { $0.rotation = 0; $0.crop = Crop(left: 0.5) } }
        #expect(hit(400 + 110, 0) == small && hit(400 + 130, 0) == main && hit(400, 130) == small, "what is left of a crop is fitted again")
        editor.edit { $0.update(small) { $0.crop = nil; $0.corners = 1 } }
        #expect(hit(400, 0) == small && hit(400 + 235, 130) == main, "beside a round corner")
        editor.edit { p in p.update(small) { $0.corners = 0 }; p.tracks[0].hidden = true }
        #expect(hit(400, 0) == main)
        #expect(editor.project.picture(at: CGPoint(x: 960, y: 540), frame: 100) == nil, "after the last clip")
        editor.edit { p in p.tracks[0].hidden = false; p.adjust(from: 0, for: 100) }
        #expect(editor.project.tracks.flatMap(\.clips).contains(where: \.adjustment) && hit(400, 0) == small)
        editor.edit { $0.update(main) { $0.scale = 0.5 } }
        #expect(hit(-600, 0) == nil)
    }

    @Test func thePointerShowsWhatADragDoes() {
        let (editor, view, _, _, small) = setUp(), middle = CGPoint(x: 680, y: 270), corner = CGPoint(x: 560, y: 202.5)
        #expect(view.cursor(at: middle) == .arrow, "nothing is selected")
        editor.selection = [small]
        #expect(view.cursor(at: middle) == .openHand && view.cursor(at: CGPoint(x: 100, y: 270)) == .arrow)
        #expect(![.arrow, .openHand].contains(view.cursor(at: corner)))
        editor.edit { $0.tracks[0].locked = true }
        #expect(view.cursor(at: middle) == .arrow && view.cursor(at: corner) == .arrow, "a locked track")
    }

    @Test func aMoveHoldsAtTheMiddleAndTheEdges() {
        let (editor, view, guides, _, small) = setUp()
        var taps = 0
        view.tap = { taps += 1 }
        editor.haptics = true
        editor.selection = [small]
        var clip: Clip { editor.project.clip(small)! }
        mouse(.leftMouseDown, view, 400, 0)
        mouse(.leftMouseDragged, view, 402, 0)
        #expect(clip.x == 400, "a click may tremble")
        mouse(.leftMouseDragged, view, 360, 100)
        #expect(clip.x == 360 && clip.y == 100 && guides.lines.isEmpty && taps == 0)
        // 8 points are 16 pixels here.
        mouse(.leftMouseDragged, view, 14, 100)
        #expect(clip.x == 0 && guides.lines == [.init(upright: true, at: 0)] && taps == 1)
        mouse(.leftMouseDragged, view, -22, 100)
        #expect(clip.x == 0 && taps == 1, "held until 12 points")
        mouse(.leftMouseDragged, view, -26, 100)
        #expect(clip.x == -26 && guides.lines.isEmpty)
        mouse(.leftMouseDragged, view, -26, 400)
        #expect(clip.y == 405 && guides.lines == [.init(upright: false, at: 540)] && taps == 2, "its top on the top of the canvas")
        mouse(.leftMouseDragged, view, 5, 400, .command)
        #expect(clip.x == 5 && clip.y == 400 && guides.lines.isEmpty && taps == 2)
        editor.haptics = false
        mouse(.leftMouseDragged, view, 5, 400)
        #expect(clip.x == 0 && taps == 2)
        mouse(.leftMouseUp, view, 5, 400)
        #expect(guides.lines.isEmpty && editor.selection == [small])
        editor.haptics = true
        // It starts in the middle: held at once, but nothing new was caught.
        mouse(.leftMouseDown, view, 0, 400)
        mouse(.leftMouseDragged, view, 2, 300)
        #expect(clip.x == 0 && taps == 2)
        mouse(.leftMouseUp, view, 2, 300)
        editor.updateTrack(editor.project.tracks[0].id) { $0.locked = true }
        mouse(.leftMouseDown, view, 0, 300)
        mouse(.leftMouseDragged, view, 200, 300)
        mouse(.leftMouseUp, view, 200, 300)
        #expect(clip.x == 0, "a locked track")
        UserDefaults.standard.removeObject(forKey: "haptics")
    }

    @Test func scalingHoldsAtTheSizeOfTheCanvas() {
        let (editor, view, guides, _, small) = setUp()
        editor.selection = [small]
        editor.edit { $0.update(small) { $0.x = 0; $0.scale = 0.5 } }
        var clip: Clip { editor.project.clip(small)! }
        mouse(.leftMouseDown, view, 480, 270)
        mouse(.leftMouseDragged, view, 720, 405)
        #expect(abs(clip.scale - 0.75) < 0.001 && guides.lines.isEmpty)
        mouse(.leftMouseDragged, view, 950, 534)
        #expect(clip.scale == 1 && guides.lines.count == 4)
        mouse(.leftMouseDragged, view, 950, 534, .command)
        #expect(clip.scale < 0.995 && guides.lines.isEmpty)
        mouse(.leftMouseUp, view, 950, 534)
        // A tall picture meets the height first.
        editor.edit { $0.update(small) { $0.scale = 0.5; $0.rotation = 90 } }
        mouse(.leftMouseDown, view, 270, 480)
        mouse(.leftMouseDragged, view, 302, 538)
        #expect(abs(clip.scale - 0.5625) < 1e-9 && Set(guides.lines) == [.init(upright: false, at: 540), .init(upright: false, at: -540)])
        mouse(.leftMouseUp, view, 302, 538)
    }

    @Test func theKnobTurnsAndHoldsEvery45Degrees() {
        let (editor, view, guides, main, small) = setUp()
        editor.selection = [small]
        editor.edit { $0.update(small) { $0.x = 0 } }
        var clip: Clip { editor.project.clip(small)! }
        func at(_ degrees: Double, _ flags: NSEvent.ModifierFlags = []) { mouse(.leftMouseDragged, view, 183 * sin(degrees * .pi / 180), 183 * cos(degrees * .pi / 180), flags) }
        // 24 points above the box, which is 135 pixels high from its middle.
        mouse(.leftMouseDown, view, 0, 183)
        at(20)
        #expect(abs(clip.rotation - 20) < 0.1 && guides.angle == clip.rotation && clip.x == 0 && clip.scale == 0.25)
        at(43)
        #expect(clip.rotation == 45)
        at(43, .command)
        #expect(abs(clip.rotation - 43) < 0.1)
        at(-90)
        #expect(clip.rotation == -90)
        mouse(.leftMouseUp, view, -183, 0)
        #expect(guides.angle == nil && editor.selection == [small])
        // A picture that fills the canvas has its knob inside, and the end of a move has its own at the bottom.
        editor.selection = [main]
        editor.edit { $0.update(main) { $0.motion = Motion(scale: 1) } }
        mouse(.leftMouseDown, view, 0, -492)
        mouse(.leftMouseDragged, view, 492, 0)
        #expect(editor.project.clip(main)!.motion!.rotation == -90 && editor.project.clip(main)!.rotation == 0)
        mouse(.leftMouseUp, view, 492, 0)
    }

    @Test func handlesStayInReach() {
        let p = Project(media: [media]), canvas = CGSize(width: 960, height: 540)
        for scale in [0.1, 0.9, 1, 3] {
            for turn in stride(from: 0.0, to: 360, by: 15) {
                for below in [false, true] {
                    let box = PictureBox(Clip(mediaID: media.id, scale: scale, rotation: turn), p, canvas: canvas)!, knob = box.knob(canvas, below: below)
                    #expect(CGRect(origin: .zero, size: canvas).contains(knob) && box.corners.allSatisfy { hypot($0.x - knob.x, $0.y - knob.y) > 15 }, "\(scale) \(turn)")
                }
            }
        }
    }

    @Test func typedTimes() {
        let rate = FrameRate.r30
        for (text, frame) in [("1:23", 83 * 30), ("00:01:23:10", 83 * 30 + 10), ("83", 83 * 30), (" 1:02:03 ", 3723 * 30), ("+10", 110), ("-10", 90), ("0", 0)] { #expect(rate.frame(typed: text, from: 100) == frame, "\(text)") }
        for text in ["", ":", "1:", "a", "1:2:3:4:5", "+", "++1", "+1:00", "1.5", "99999999999999999999", "-", "1:-2", "١"] { #expect(rate.frame(typed: text, from: 100) == nil, "\(text)") }
    }

    @Test func theMarkOfTheFirstAndLastFrame() {
        let (editor, _, _, _, small) = setUp()
        func mark(_ frame: Int) -> Kala.Edge? { editor.preview.seek(frame); return editor.edgeFrame }
        #expect(mark(0) == .leading && mark(99) == .trailing && mark(49) == nil && mark(98) == nil && mark(100) == nil)
        editor.selection = [small]
        #expect(mark(49) == .trailing && mark(99) == .trailing)
    }

    /// The window is on screen, but cannot be seen.
    func show(_ view: some View, _ size: CGSize) async throws -> NSView {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        return host
    }

    @Test func theViewSizeChangesNothingInTheProject() async throws {
        let (editor, _, _, main, _) = setUp()
        defer { window.close() }
        editor.edit { $0.update(main) { $0.effects = [Effect(kind: .scribble)] } }
        editor.selection = [main]
        let before = editor.project
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? { view as? T ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first }
        for (zoom, width) in [(nil, 484.0), (1, 1920 / window.backingScaleFactor), (2, 3840 / window.backingScaleFactor)] as [(Double?, Double)] {
            let host = try await show(PlayerPanel(editor: editor, full: .constant(false), zoom: zoom).id(zoom), CGSize(width: 500, height: 500)), stage = try #require(find(StageView.self, in: host)), scroll = try #require(find(NSScrollView.self, in: host))
            #expect(abs(stage.canvas.width - width) < 1, "\(String(describing: zoom))")
            #expect((scroll.documentView!.frame.width > scroll.contentSize.width + 1) == (width > 500))
            #expect(abs(scroll.documentVisibleRect.midX - scroll.documentView!.frame.midX) < 1, "in the middle")
            // The mouse reaches the stage, and the ring of a scribble over it.
            let centre = CGPoint(x: stage.bounds.midX, y: stage.bounds.midY)
            func hit(_ dx: Double) -> NSView? { host.hitTest(host.superview!.convert(stage.convert(CGPoint(x: centre.x + dx, y: centre.y), to: nil), from: nil)) }
            #expect(hit(100) === stage)
            #expect(hit(0) != nil && hit(0) !== stage)
        }
        #expect(editor.project == before)
    }
}
