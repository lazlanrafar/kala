import Foundation

/// The dragged playhead stops for a moment at a cut and then catches up with the pointer. It is never pulled from afar,
/// so places beside a cut stay reachable. All distances are points along the timeline.
struct StickyLine {
    /// How far the pointer goes on while the line waits.
    private let hold: CGFloat
    /// Above this many points a second the line passes every cut.
    private let fast: CGFloat
    private var held: (at: CGFloat, way: CGFloat, reach: CGFloat)?
    private var last: CGFloat?
    /// The cut the line rests on right now.
    private(set) var caught: CGFloat?

    init(_ stick: Stick) {
        (hold, fast) = switch stick { case .off: (0, 0); case .light: (6, 300); case .strong: (10, 600) }
    }

    /// Where the line goes when the pointer is at `x`. `targets` are in order.
    mutating func place(_ x: CGFloat, speed: CGFloat, targets: [CGFloat]) -> CGFloat {
        let from = last
        last = x
        caught = nil
        guard hold > 0 else { return x }
        if let held {
            let d = (x - held.at) * held.way
            if d >= -held.reach / 2, d <= held.reach { caught = held.at; return held.at }
            // The line makes up for the wait over three times that distance, so it never jumps.
            if d > 0, d < held.reach * 4 { return held.at + held.way * (d - held.reach) * 4 / 3 }
            self.held = nil
            return x
        }
        guard speed <= fast, let from, x != from else { return x }
        let way: CGFloat = x > from ? 1 : -1
        // The first one the pointer has reached since the last event.
        let reached = targets.indices.filter { (targets[$0] - from) * way > 0 && (targets[$0] - x) * way <= hold / 2 }
        guard let i = way > 0 ? reached.first : reached.last else { return x }
        let room = min(i > 0 ? targets[i] - targets[i - 1] : .infinity, i + 1 < targets.count ? targets[i + 1] - targets[i] : .infinity)
        // Cuts close together hold less, and very close ones not at all, or a busy timeline could not be scrubbed.
        guard room >= hold * 3 else { return x }
        held = (targets[i], way, hold * min(1, room / (hold * 6)))
        caught = targets[i]
        return targets[i]
    }

    /// The pointer went somewhere without a drag.
    mutating func forget() { (held, last, caught) = (nil, nil, nil) }
}
