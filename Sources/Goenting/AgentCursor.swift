import AppKit
import SwiftUI

/// Where things are in the editor window, so an `AgentTarget` can be shown. Coordinates are those of the "editor" space.
@MainActor
final class AgentPlaces {
    /// Kept while the large preview hides it, with its scroll position, thumbnails and waveforms.
    var timeline: TimelineCanvas?
    var panels: [String: CGRect] = [:] { didSet { if panels != oldValue { moved() } } }
    /// Called when a place may have changed without a new pointer: scroll, zoom, resize or an edit.
    var moved: () -> Void = {}

    /// nil when the target no longer exists. `off` is the frame of a moment that is scrolled out of view.
    func find(_ target: AgentTarget, in view: NSView) -> (point: CGPoint, off: Int?)? {
        func centre(_ names: String...) -> (point: CGPoint, off: Int?)? {
            names.lazy.compactMap { self.panels[$0] }.first.map { (CGPoint(x: $0.midX, y: $0.midY), nil) }
        }
        switch target {
        case .panel(let name): return centre(name, "player")
        // shortcut: points at the whole library, report card frames from LibraryPanel to point at the file
        case .media: return centre("library", "player")
        case .clip, .clipTime, .time:
            guard let timeline, timeline.window != nil else { return centre("timeline", "player") }
            return timeline.place(target).map { (view.convert($0.point, from: timeline), $0.off) }
        }
    }
}

extension View {
    /// Reports this view's frame as the panel `name`.
    func agentPanel(_ name: String, _ places: AgentPlaces) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named("editor")) } action: { places.panels[name] = $0 }
            .onDisappear { places.panels[name] = nil }
    }
}

struct AgentCursor: NSViewRepresentable {
    let editor: Editor
    let places: AgentPlaces
    func makeNSView(context: Context) -> AgentCursorView { AgentCursorView(editor: editor, places: places) }
    func updateNSView(_ view: AgentCursorView, context: Context) {}
}

/// The agent's pointer above the whole window. Core Animation moves it, so it keeps going while the main thread is busy.
final class AgentCursorView: NSView {
    static let color = NSColor(srgbRed: 1, green: 0.48, blue: 0.27, alpha: 1)

    /// Seconds to a new target `distance` points away.
    static func travel(_ distance: CGFloat) -> Double { 0.25 + 0.15 * min(1, Double(distance) / 1000) }
    /// Seconds for a sweep over several targets. Slower, because the way itself is the message.
    static func sweep(_ distance: CGFloat) -> Double { 0.3 + 0.6 * min(1, Double(distance) / 1000) }

    private struct Flight {
        var from: CGPoint
        var start, travel, sweep: Double
        var end: Double { start + travel + sweep }
    }

    private let editor: Editor
    private let places: AgentPlaces
    /// The pointer on screen. SwiftUI lays this view out as soon as the agent moves on, before the flight there has begun.
    private var current: AgentState.Pointer?
    private var flight: Flight?
    private(set) var shown = false
    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    let cursor = CALayer()
    private let ring = CAShapeLayer(), badge = CALayer()
    let label = CATextLayer()

    init(editor: Editor, places: AgentPlaces) {
        (self.editor, self.places) = (editor, places)
        super.init(frame: .zero)
        wantsLayer = true
        cursor.opacity = 0
        // The text layer redraws later, outside our transaction, and would cross-fade two labels.
        label.actions = ["contents": NSNull()]

        let arrow = CAShapeLayer(), path = CGMutablePath()
        path.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 5.5, y: 17), CGPoint(x: 8.5, y: 9.5), CGPoint(x: 16, y: 6.5)])
        path.closeSubpath()
        arrow.path = path
        arrow.fillColor = Self.color.cgColor
        arrow.strokeColor = .white
        arrow.lineWidth = 1.5
        arrow.lineJoin = .round
        arrow.shadowOpacity = 0.5
        arrow.shadowRadius = 2
        arrow.shadowOffset = CGSize(width: 0, height: 1)

        ring.path = CGPath(ellipseIn: CGRect(x: -16, y: -16, width: 32, height: 32), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = Self.color.cgColor
        ring.lineWidth = 2.5
        ring.opacity = 0

        badge.backgroundColor = Self.color.cgColor
        badge.cornerRadius = 4
        label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        label.fontSize = 11
        label.foregroundColor = .black
        badge.addSublayer(label)
        [ring, arrow, badge].forEach(cursor.addSublayer)
        layer?.addSublayer(cursor)

        setAccessibilityElement(false) // the agent panel tells the same story in words
        places.moved = { [weak self] in self?.place() }
        observe()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        label.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        place()
    }

    private func observe() {
        withObservationTracking {
            _ = editor.agent.pointer
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observe()
                self?.pointerChanged()
            }
        }
    }

    func pointerChanged() {
        current = editor.agent.pointer
        guard let pointer = current else { return fade(to: 0) }
        guard let first = places.find(pointer.target, in: self)?.point ?? pointer.end.flatMap({ places.find($0, in: self)?.point }) else { return place() }
        let last = pointer.end.flatMap { places.find($0, in: self)?.point } ?? first
        let agent = places.panels["agent"] ?? bounds
        let from = shown ? cursor.presentation()?.position ?? cursor.position : CGPoint(x: agent.midX, y: agent.midY)
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        flight = reduceMotion ? nil : Flight(from: from, start: CACurrentMediaTime(), travel: Self.travel(distance(from, first)),
                                             sweep: pointer.end == nil ? 0 : Self.sweep(distance(first, last)))
        place()
        if reduceMotion { cursor.opacity = 0 }
        fade(to: 1)
        if let flight { pulse(at: flight.end) }
    }

    /// Puts the cursor where its target is now. A flight under way keeps its clock and only bends to the new place.
    private func place() {
        guard let pointer = current else { return }
        let stops = [pointer.target, pointer.end].compactMap { $0 }.compactMap { places.find($0, in: self) }
        // The target can be gone, for example a clip the agent just deleted. The cursor then stays where it was.
        guard let last = stops.last else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        cursor.position = last.point
        write("Claude  " + pointer.label + (last.off.map { "  " + timecode($0, editor.project.rate) } ?? ""), at: last.point)
        cursor.removeAnimation(forKey: "fly")
        guard let flight, CACurrentMediaTime() < flight.end else { return }
        let fly = CAKeyframeAnimation(keyPath: "position")
        fly.values = ([flight.from] + stops.map(\.point)).map { NSValue(point: $0) }
        fly.keyTimes = stops.count == 1 ? [0, 1] : [0, NSNumber(value: flight.travel / (flight.travel + flight.sweep)), 1]
        fly.timingFunctions = stops.map { _ in CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1) }
        fly.beginTime = flight.start
        fly.duration = flight.end - flight.start
        cursor.add(fly, forKey: "fly")
    }

    /// The tag sits right below the pointer, or on the other side near an edge of the window.
    private func write(_ text: String, at p: CGPoint) {
        label.string = text
        let size = label.preferredFrameSize(), width = ceil(size.width) + 14
        label.frame = CGRect(x: 7, y: 3, width: ceil(size.width), height: ceil(size.height))
        badge.frame = CGRect(x: p.x + 16 + width > bounds.width ? -width - 4 : 16, y: p.y + 40 > bounds.height ? -24 : 16, width: width, height: ceil(size.height) + 6)
    }

    private func fade(to opacity: Float) {
        shown = opacity > 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = cursor.presentation()?.opacity ?? cursor.opacity
        fade.duration = shown ? 0.15 : 0.4
        cursor.opacity = opacity
        cursor.add(fade, forKey: "opacity")
    }

    private func pulse(at time: Double) {
        let grow = CABasicAnimation(keyPath: "transform.scale"), fade = CABasicAnimation(keyPath: "opacity"), pulse = CAAnimationGroup()
        (grow.fromValue, grow.toValue, fade.fromValue, fade.toValue) = (0.3, 1.2, 1, 0)
        pulse.animations = [grow, fade]
        pulse.beginTime = time
        pulse.duration = 0.45
        ring.add(pulse, forKey: "pulse")
    }
}
