import Foundation

extension Clip {
    /// The clip as it is at one frame since its start: on its way, and faded.
    func moved(at frame: Int, _ rate: FrameRate) -> Clip {
        var clip = placed(at: frame, rate)
        // Half a frame in, so neither the first nor the last frame is empty.
        if fadeIn > 0 { clip.opacity *= min(1, max(0, (Double(frame) + 0.5) / Double(fadeIn))) }
        if fadeOut > 0 { clip.opacity *= min(1, max(0, (Double(duration - frame) - 0.5) / Double(fadeOut))) }
        return clip
    }

    /// Its place, size, turn and opacity between two keys, or on the way from its own values to those of `motion`.
    func placed(at frame: Int, _ rate: FrameRate) -> Clip {
        var clip = self
        if let first = keys.first, let last = keys.last {
            let t = Double(frame) / rate.fps, next = keys.firstIndex { $0.t > t }
            guard t > first.t, let next else { clip.key = t > first.t ? last : first; return clip }
            let (a, b) = (keys[next - 1], keys[next]), part = a.ease.part((t - a.t) / (b.t - a.t))
            func between(_ path: KeyPath<Key, Double>) -> Double { a[keyPath: path] + (b[keyPath: path] - a[keyPath: path]) * part }
            clip.key = Key(t: t, scale: between(\.scale), x: between(\.x), y: between(\.y), rotation: between(\.rotation), opacity: between(\.opacity))
        } else if let motion {
            let length = motion.seconds > 0 ? motion.seconds * rate.fps : Double(duration - 1)
            let t = length > 0 ? min(max((Double(frame) + (motion.seconds > 0 ? motion.into * rate.fps : 0)) / length, 0), 1) : 1
            let part = motion.ease.part(t)
            func between(_ from: Double, _ to: Double) -> Double { from + (to - from) * part }
            clip.scale = between(scale, motion.scale)
            clip.x = between(x, motion.x)
            clip.y = between(y, motion.y)
            clip.rotation = between(rotation, motion.rotation)
            clip.opacity = between(opacity, motion.opacity)
        }
        return clip
    }

    /// The values a key holds. The time of a key that is read this way is 0.
    private var key: Key {
        get { Key(t: 0, scale: scale, x: x, y: y, rotation: rotation, opacity: opacity) }
        set { (scale, x, y, rotation, opacity) = (newValue.scale, newValue.x, newValue.y, newValue.rotation, newValue.opacity) }
    }

    /// The key at a frame, to half a frame.
    func key(at frame: Int, _ rate: FrameRate) -> Int? { keys.firstIndex { abs($0.t * rate.fps - Double(frame)) < 0.5 } }

    mutating func shiftKeys(_ frames: Int, _ rate: FrameRate) { for k in keys.indices { keys[k].t += Double(frames) / rate.fps } }

    /// Adds a key with the values of that frame. The first one turns a move into its two ends.
    mutating func addKey(at frame: Int, _ rate: FrameRate) {
        guard key(at: frame, rate) == nil else { return }
        var new = placed(at: frame, rate).key
        new.t = Double(frame) / rate.fps
        if keys.isEmpty, let motion {
            let length = motion.seconds > 0 ? motion.seconds : Double(max(duration - 1, 1)) / rate.fps, from = motion.seconds > 0 ? -motion.into : 0
            var start = key
            (start.t, start.ease) = (from, motion.ease)
            keys = [start, Key(t: from + length, scale: motion.scale, x: motion.x, y: motion.y, rotation: motion.rotation, opacity: motion.opacity)]
            self.motion = nil
            guard key(at: frame, rate) == nil else { return }
        }
        let at = keys.firstIndex { $0.t > new.t } ?? keys.count
        if at > 0 { new.ease = keys[at - 1].ease }
        keys.insert(new, at: at)
    }

    /// Without its last key the clip stays where that one had it.
    mutating func removeKey(at frame: Int, _ rate: FrameRate) {
        guard let k = key(at: frame, rate) else { return }
        if keys.count == 1 { key = keys[0] }
        keys.remove(at: k)
    }

    /// Whether a change would write a key.
    func moves(_ change: (inout Clip) -> Void) -> Bool {
        !keys.isEmpty && stops.contains { stop in
            var after = stop
            change(&after)
            return after.key != stop.key
        }
    }

    /// The clip at each of its keys, or as it is.
    var stops: [Clip] {
        keys.isEmpty ? [self] : keys.map { key in
            var clip = self
            clip.key = key
            return clip
        }
    }
    var visible: Bool { stops.contains { $0.opacity > 0 } }

    /// Runs a change of a clip as the user sees it at `frame`. When that moved a clip with keys, the new place goes into the key there.
    mutating func change(at frame: Int, _ rate: FrameRate, _ change: (inout Clip) -> Void) {
        guard !keys.isEmpty else { return change(&self) }
        let frame = min(max(frame, 0), duration - 1), own = key, before = placed(at: frame, rate)
        var after = before
        change(&after)
        let place = after.key
        self = after
        // The change took the keys away, so its place counts for the whole clip.
        guard !keys.isEmpty else { return }
        key = own
        guard place != before.key, keys == before.keys else { return }
        addKey(at: frame, rate)
        let k = key(at: frame, rate)!, old = keys[k]
        keys[k] = place
        (keys[k].t, keys[k].ease) = (old.t, old.ease)
    }

    /// The move as a part of this clip shows it, `frames` after its start. Each part keeps its share, so nothing jumps at a cut.
    func motion(from frames: Int, _ rate: FrameRate) -> Motion? {
        motion.map {
            var part = $0
            if part.seconds == 0 { part.seconds = Double(max(duration - 1, 1)) / rate.fps }
            part.into += Double(frames) / rate.fps
            return part
        }
    }

    /// The source second shown at one frame since the start.
    func seconds(at frame: Int, _ rate: FrameRate) -> Double { (Double(sourceIn) + (frozen ? 0 : Double(frame) * speed)) / rate.fps }

    /// How many words of the text are visible at one frame since the start. nil when all are.
    func words(at frame: Int, _ rate: FrameRate) -> Int? {
        guard wordsOver > 0, let count = text?.string.split(whereSeparator: \.isWhitespace).count, count > 1 else { return nil }
        let shown = 1 + Int(Double(frame) / rate.fps / wordsOver * Double(count) + 0.001)
        return shown < count ? shown : nil
    }
}

extension Motion.Ease {
    /// How far along the way is at `t`, both 0 to 1.
    func part(_ t: Double) -> Double {
        switch self {
        case .linear: t
        case .easeOut: 1 - pow(1 - t, 3)
        case .easeInOut: t * t * (3 - 2 * t)
        }
    }
}

/// The moves of the Animation tab.
enum MotionPreset: String, CaseIterable {
    case none = "None", driftIn = "Drift In", driftOut = "Drift Out", pan = "Pan", popIn = "Pop In", slideIn = "Slide In", fade = "Fade In and Out"

    /// `size` is the clip's size on the canvas at 100%.
    func apply(to clip: inout Clip, size: CGSize, canvas: CGSize, rate: FrameRate) {
        // A pop or slide ends at the place the user chose, a drift starts there.
        if let old = clip.motion, old.seconds > 0, old.ease != .linear {
            (clip.scale, clip.x, clip.y, clip.rotation, clip.opacity) = (old.scale, old.x, old.y, old.rotation, old.opacity)
        } else if let old = clip.motion {
            // Drift Out and Pan enlarged the clip. Take that back first, or it grows with every click.
            if abs(clip.scale / old.scale - 1.12) < 0.001 { clip.scale = old.scale }
            else if Self.of(clip) == .pan, abs((clip.x - old.x) / (size.width * clip.scale / 1.1) - 0.1) < 0.001 { (clip.scale, clip.x) = (clip.scale / 1.1, (clip.x + old.x) / 2) }
        }
        (clip.motion, clip.fadeIn, clip.fadeOut, clip.keys) = (nil, 0, 0, [])
        let rest = Motion(scale: clip.scale, x: clip.x, y: clip.y, rotation: clip.rotation, opacity: clip.opacity)
        var end = rest
        switch self {
        case .none: return
        case .fade:
            let half = min(rate.nominal / 2, clip.duration / 2)
            (clip.fadeIn, clip.fadeOut) = (half, half)
            return
        case .driftIn: end.scale *= 1.12
        case .driftOut: clip.scale *= 1.12
        case .pan:
            // Wide enough that the edge of a full picture never shows.
            clip.scale *= 1.1
            end.scale = clip.scale
            clip.x = rest.x + size.width * rest.scale * 0.05
            end.x = rest.x - size.width * rest.scale * 0.05
        case .popIn:
            clip.scale = 0.01
            (end.ease, end.seconds) = (.easeOut, 0.25)
        case .slideIn:
            clip.x = -(canvas.width + size.width * rest.scale) / 2
            (end.ease, end.seconds) = (.easeOut, 0.4)
        }
        if self == .driftIn || self == .driftOut || self == .pan { end.ease = .linear }
        clip.motion = end
    }

    /// The preset a clip looks like, to mark its card. nil for own settings.
    static func of(_ clip: Clip) -> MotionPreset? {
        guard clip.keys.isEmpty else { return nil }
        guard let motion = clip.motion else { return clip.fadeIn + clip.fadeOut > 0 ? .fade : MotionPreset.none }
        guard motion.rotation == clip.rotation, motion.opacity == clip.opacity else { return nil }
        if motion.seconds > 0, motion.ease != .linear { return clip.scale < motion.scale / 10 ? .popIn : clip.x != motion.x ? .slideIn : nil }
        if motion.x != clip.x { return motion.scale == clip.scale ? .pan : nil }
        return motion.scale > clip.scale ? .driftIn : motion.scale < clip.scale ? .driftOut : nil
    }
}
