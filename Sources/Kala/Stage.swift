import AppKit
import SwiftUI

/// Holds a dragged value at the nearest stop until the hand has clearly left it.
struct Magnet {
    /// `line` is where the guide goes, in canvas pixels from the middle.
    struct Stop { var value: Double, line = 0.0 }
    private(set) var held: Stop?
    /// The last pull caught a stop that was not held before.
    private(set) var caught = false

    mutating func pull(_ value: Double, to stops: [Stop], near: Double, far: Double) -> Double {
        let before = held?.value
        if let best = stops.min(by: { abs($0.value - value) < abs($1.value - value) }), abs(best.value - value) <= near { held = best }
        else if let now = held, abs(now.value - value) > far { held = nil }
        caught = held != nil && held?.value != before
        return held?.value ?? value
    }
}

/// What a drag in the player shows beside the box.
@MainActor @Observable
final class Guides {
    struct Line: Hashable { var upright: Bool, at: Double }
    /// In canvas pixels from the middle, y up.
    var lines: [Line] = []
    var angle: Double?
}

/// The box around a picture, in points from the top left of the canvas in the player.
struct PictureBox {
    let centre: CGPoint, size: CGSize, angle: Double

    init?(_ clip: Clip, _ project: Project, canvas: CGSize) {
        guard let base = baseSize(of: clip, in: project) else { return nil }
        let ratio = canvas.width / project.ratio.size.width
        centre = CGPoint(x: canvas.width / 2 + clip.x * ratio, y: canvas.height / 2 - clip.y * ratio)
        size = CGSize(width: max(base.width * clip.scale * ratio, 12), height: max(base.height * clip.scale * ratio, 12))
        angle = clip.rotation * .pi / 180
    }

    /// A place in the turned box, in points from its middle.
    func point(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: centre.x + x * cos(angle) - y * sin(angle), y: centre.y + x * sin(angle) + y * cos(angle))
    }
    var corners: [CGPoint] { [(-1, -1), (1, -1), (-1, 1), (1, 1)].map { point($0.0 * size.width / 2, $0.1 * size.height / 2) } }

    func contains(_ p: CGPoint) -> Bool {
        let x = p.x - centre.x, y = p.y - centre.y
        return abs(x * cos(angle) + y * sin(angle)) <= size.width / 2 && abs(y * cos(angle) - x * sin(angle)) <= size.height / 2
    }

    /// The handle that turns the picture: outside the box, or inside when that would be off the canvas, as with a picture that fills it.
    func knob(_ canvas: CGSize, below: Bool) -> CGPoint {
        let side = below ? 1.0 : -1, way = (x: -sin(angle) * side, y: cos(angle) * side)
        func room(_ from: Double, _ way: Double, _ length: Double) -> Double { abs(way) < 1e-6 ? .infinity : ((way > 0 ? length - 4 : 4) - from) / way }
        let most = min(room(centre.x, way.x, canvas.width), room(centre.y, way.y, canvas.height)), out = size.height / 2 + 24
        return point(0, side * (out <= most || most < 0 ? out : max(min(size.height / 2, most) - 24, 16)))
    }
}

extension Project {
    /// The topmost picture at a point of the canvas, in canvas pixels with y up. An adjustment layer has no picture of its own.
    func picture(at point: CGPoint, frame: Int) -> UUID? {
        let canvas = CGRect(origin: .zero, size: ratio.size)
        guard canvas.contains(point) else { return nil }
        for track in tracks where track.kind != .audio && !track.hidden {
            guard let clip = track.clips.first(where: { $0.start <= frame && frame < $0.end }), !clip.adjustment else { continue }
            let shown = clip.placed(at: frame - clip.start, rate)
            guard shown.opacity > 0, let size = baseSize(of: shown, in: self), size.width > 0, size.height > 0 else { continue }
            let box = CGRect(origin: .zero, size: size), place = shown.place(of: box, on: canvas, shrink: EffectMoment(clip, frame: frame - clip.start, rate: rate).shrink)
            // CGPath stops the app when a corner is a hair over half of a side.
            let round = clip.text == nil ? min(clip.corners, 1) * min(size.width, size.height) * 0.4999 : 0
            if CGPath(roundedRect: box, cornerWidth: round, cornerHeight: round, transform: nil).contains(point.applying(place.inverted())) { return clip.id }
        }
        return nil
    }
}

extension Editor {
    /// What the player draws a box around: the selected clip as it is at the playhead, and where its move ends.
    var boxed: [(clip: Clip, end: Bool)] {
        guard !preview.isPlaying, let clip = selected.map(atPlayhead), !clip.audioOnly, clip.start <= preview.frame, preview.frame < clip.end else { return [] }
        guard clip.keys.isEmpty, let motion = clip.motion else { return [(clip, false)] }
        var end = clip
        (end.scale, end.x, end.y, end.rotation) = (motion.scale, motion.x, motion.y, motion.rotation)
        return [(clip, false), (end, true)]
    }
}

/// Takes the mouse in the player: a click selects a picture, a drag moves, scales or turns the selected one.
struct Stage: NSViewRepresentable {
    let editor: Editor
    let guides: Guides
    /// Size of the canvas on screen. It lies in the middle of this view.
    let canvas: CGSize
    func makeNSView(context: Context) -> StageView { StageView(editor, guides) }
    func updateNSView(_ view: StageView, context: Context) { view.canvas = canvas }
}

final class StageView: NSView {
    private enum Part { case inside, corner, knob }
    private struct Grab {
        var part: Part, end: Bool, from: Clip, box: PictureBox
        var across = Magnet(), up = Magnet()
    }
    private let editor: Editor, guides: Guides
    var canvas = CGSize.zero
    var tap = { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    private var start = CGPoint.zero, moving = false, grab: Grab?

    init(_ editor: Editor, _ guides: Guides) {
        (self.editor, self.guides) = (editor, guides)
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x - (bounds.width - canvas.width) / 2, y: p.y - (bounds.height - canvas.height) / 2)
    }

    private func grab(at p: CGPoint) -> Grab? {
        // Nothing to hold on a locked track.
        guard !editor.free.isEmpty else { return nil }
        let boxes = editor.boxed.compactMap { shown in PictureBox(shown.clip, editor.project, canvas: canvas).map { Grab(part: .inside, end: shown.end, from: shown.clip, box: $0) } }
        func near(_ q: CGPoint) -> Bool { hypot(p.x - q.x, p.y - q.y) <= 11 }
        // Handles of both boxes first: the smaller box can lie inside the other.
        for var grab in boxes {
            if grab.box.corners.contains(where: near) { grab.part = .corner } else if near(grab.box.knob(canvas, below: grab.end)) { grab.part = .knob } else { continue }
            return grab
        }
        return boxes.first { $0.box.contains(p) }
    }

    /// What the pointer looks like over a place of the canvas.
    func cursor(at p: CGPoint) -> NSCursor {
        guard let grab = grab(at: p) else { return .arrow }
        guard grab.part == .corner else { return .openHand }
        let left = p.x < grab.box.centre.x, top = p.y < grab.box.centre.y
        return .frameResize(position: top ? left ? .topLeft : .topRight : left ? .bottomLeft : .bottomRight, directions: .all)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
    }
    override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        // The ring of a scribble lies on top and has its own.
        guard let content = window?.contentView, content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) === self else { return }
        cursor(at: point(event)).set()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        (start, moving) = (point(event), false)
        grab = grab(at: start)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        guard var now = grab, editor.selection == [now.from.id] else { return }
        if !moving {
            guard hypot(p.x - start.x, p.y - start.y) >= 3 else { return }
            moving = true
            if now.part != .corner { NSCursor.closedHand.set() }
            // What already sits on a stop is held from the start, and does not count as caught.
            _ = apply(&now, start, loose: false, write: false)
        }
        if apply(&now, p, loose: event.modifierFlags.contains(.command)), editor.haptics { tap() }
        grab = now
    }

    override func mouseUp(with event: NSEvent) {
        defer { (grab, guides.lines, guides.angle) = (nil, [], nil); cursor(at: point(event)).set() }
        guard !moving, grab == nil || grab?.part == .inside else { return }
        let ratio = canvas.width / editor.project.ratio.size.width
        if let hit = editor.project.picture(at: CGPoint(x: start.x / ratio, y: (canvas.height - start.y) / ratio), frame: editor.preview.frame) { editor.selection = [hit] }
        else if grab == nil { editor.selection = [] }
    }

    /// Moves what is held to `p`. `loose` switches the stops off. Returns whether it caught a new one.
    private func apply(_ now: inout Grab, _ p: CGPoint, loose: Bool, write: Bool = true) -> Bool {
        let size = editor.project.ratio.size, ratio = canvas.width / size.width, from = now.from
        // Before the first move only a stop that is met exactly counts.
        func pull(_ magnet: inout Magnet, _ value: Double, _ stops: [Magnet.Stop], _ near: Double, _ far: Double) -> Double {
            magnet.pull(value, to: loose ? [] : stops, near: write ? near : 0.001, far: loose ? 0 : far)
        }
        var lines: [Guides.Line] = [], change: (inout Clip) -> Void
        let end = now.end, key: String
        switch now.part {
        case .inside:
            let shown = shownSize(of: from, in: editor.project) ?? .zero
            func stops(_ canvas: Double, _ picture: Double) -> [Magnet.Stop] {
                [0, -canvas / 2, canvas / 2].flatMap { line in [0, -picture / 2, picture / 2].map { Magnet.Stop(value: line - $0, line: line) } }
            }
            let x = pull(&now.across, write ? (from.x + (p.x - start.x) / ratio).rounded() : from.x, stops(size.width, shown.width), 8 / ratio, 12 / ratio)
            let y = pull(&now.up, write ? (from.y - (p.y - start.y) / ratio).rounded() : from.y, stops(size.height, shown.height), 8 / ratio, 12 / ratio)
            if let held = now.across.held { lines.append(.init(upright: true, at: held.line)) }
            if let held = now.up.held { lines.append(.init(upright: false, at: held.line)) }
            key = "position"
            change = { if end { $0.motion?.x = x; $0.motion?.y = y } else { ($0.x, $0.y) = (x, y) } }
        case .corner:
            var whole = from
            whole.scale = 1
            let shown = shownSize(of: whole, in: editor.project) ?? size, across = size.width / shown.width, up = size.height / shown.height
            func distance(_ p: CGPoint) -> Double { hypot(p.x - now.box.centre.x, p.y - now.box.centre.y) }
            let reach = max(distance(start), 1), scale = min(max(from.scale * distance(p) / reach, 0.01), 10), point = from.scale / reach
            let new = pull(&now.across, scale, [across, up].map { .init(value: $0) }, 8 * point, 12 * point)
            if now.across.held != nil {
                if abs(new - across) < 0.001 { lines += [-1, 1].map { .init(upright: true, at: $0 * size.width / 2) } }
                if abs(new - up) < 0.001 { lines += [-1, 1].map { .init(upright: false, at: $0 * size.height / 2) } }
            }
            key = "scale"
            change = { if end { $0.motion?.scale = new } else { $0.scale = new } }
        case .knob:
            func turn(_ p: CGPoint) -> Double { atan2(p.x - now.box.centre.x, now.box.centre.y - p.y) * 180 / .pi }
            let raw = (from.rotation + turn(p) - turn(start)).remainder(dividingBy: 360)
            let new = pull(&now.across, (raw * 10).rounded() / 10, [.init(value: (raw / 45).rounded() * 45)], 3, 3)
            guides.angle = new
            key = "rotation"
            change = { if end { $0.motion?.rotation = new } else { $0.rotation = new } }
        }
        guard write else { return false }
        if guides.lines != lines { guides.lines = lines }
        editor.updateSelection(key, change)
        return now.across.caught || now.up.caught
    }
}
