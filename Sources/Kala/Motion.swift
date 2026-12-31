import Foundation

/// A value at one moment of a clip.
protocol Keyframe {
    /// Seconds since the start of the clip.
    var t: Double { get set }
    /// On the way to the next one.
    var ease: Motion.Ease { get }
    /// The value `part` of the way to the next one.
    func mixed(_ next: Self, _ part: Double) -> Self
}

enum KeyRow: CaseIterable { case place, color }

extension Array where Element: Keyframe {
    /// The value at `t`: held before the first and after the last. nil when there are none.
    func value(at t: Double) -> Element? {
        guard let first, t > first.t, let next = firstIndex(where: { $0.t > t }) else { return first.map { t > $0.t ? self[count - 1] : $0 } }
        let (a, b) = (self[next - 1], self[next])
        return a.mixed(b, a.ease.part((t - a.t) / (b.t - a.t)))
    }

    /// The one on a frame. A change of speed or frame rate leaves some between two frames, and those count as the one they are drawn on.
    func index(at frame: Int, _ rate: FrameRate) -> Int? { firstIndex { Int(($0.t * rate.fps).rounded()) == frame } }

    /// Puts `new` in the place of the one on a frame, exactly on that frame: from beside it, every step of a slider would mix it with its neighbour again.
    mutating func write(_ new: Element, at frame: Int, _ rate: FrameRate) {
        guard let k = index(at: frame, rate) else { return }
        self[k] = new
        self[k].t = Double(frame) / rate.fps
        while k + 1 < count, self[k + 1].t <= self[k].t { remove(at: k + 1) }
    }

    mutating func shift(_ frames: Int, _ rate: FrameRate) { for k in indices { self[k].t += Double(frames) / rate.fps } }

    /// Moves the one at `from` to another frame of the clip. It stops a frame before its neighbours, so their order never changes.
    mutating func move(from: Int, to: Int, _ duration: Int, _ rate: FrameRate) {
        guard let k = index(at: from, rate) else { return }
        func frame(_ i: Int) -> Int { Int((self[i].t * rate.fps).rounded()) }
        let low = Swift.max(0, k > 0 ? frame(k - 1) + 1 : 0), high = Swift.min(duration - 1, k + 1 < count ? frame(k + 1) - 1 : duration - 1)
        if low <= high { self[k].t = Double(Swift.min(Swift.max(to, low), high)) / rate.fps }
    }
}

private func between(_ a: Double, _ b: Double, _ part: Double) -> Double { a + (b - a) * part }

extension Key: Keyframe {
    func mixed(_ b: Key, _ part: Double) -> Key {
        Key(t: between(t, b.t, part), scale: between(scale, b.scale, part), x: between(x, b.x, part), y: between(y, b.y, part), rotation: between(rotation, b.rotation, part), opacity: between(opacity, b.opacity, part))
    }
}

extension ColorKey: Keyframe {
    /// A LUT file cannot be mixed, so the one of the key before stays until the next.
    func mixed(_ b: ColorKey, _ part: Double) -> ColorKey {
        var g = grade
        for path in [\ColorGrade.contrast, \.pivot, \.saturation, \.hue, \.temperature, \.tint, \.shadows, \.highlights, \.lutAmount] { g[keyPath: path] = between(g[keyPath: path], b.grade[keyPath: path], part) }
        for path in [\ColorGrade.lift, \.gamma, \.gain, \.offset] {
            for one in [\Wheel.r, \.g, \.b, \.master] { g[keyPath: path][keyPath: one] = between(g[keyPath: path][keyPath: one], b.grade[keyPath: path][keyPath: one], part) }
        }
        return ColorKey(t: between(t, b.t, part), grade: g)
    }
}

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
        if let key = keys.value(at: Double(frame) / rate.fps) {
            clip.key = key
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

    /// Its grade at one frame since the start.
    func graded(at frame: Int, _ rate: FrameRate) -> ColorGrade { colorKeys.value(at: Double(frame) / rate.fps)?.grade ?? grade }

    func key(at frame: Int, _ rate: FrameRate) -> Int? { keys.index(at: frame, rate) }

    mutating func shiftKeys(_ frames: Int, _ rate: FrameRate) {
        keys.shift(frames, rate)
        colorKeys.shift(frames, rate)
        for w in wordTimes.indices { wordTimes[w] += Double(frames) / rate.fps }
    }

    mutating func moveKey(_ row: KeyRow, from: Int, to: Int, _ rate: FrameRate) {
        switch row {
        case .place: keys.move(from: from, to: to, duration, rate)
        case .color: colorKeys.move(from: from, to: to, duration, rate)
        }
    }

    /// The frames of the keyframes inside the clip.
    func keyFrames(_ row: KeyRow, _ rate: FrameRate) -> [Int] {
        (row == .place ? keys.map(\.t) : colorKeys.map(\.t)).map { Int(($0 * rate.fps).rounded()) }.filter { (0..<duration).contains($0) }
    }

    /// Adds a colour keyframe with the grade of that frame.
    mutating func addColorKey(at frame: Int, _ rate: FrameRate) {
        guard colorKeys.index(at: frame, rate) == nil else { return }
        let t = Double(frame) / rate.fps, at = colorKeys.firstIndex { $0.t > t } ?? colorKeys.count
        colorKeys.insert(ColorKey(t: t, grade: graded(at: frame, rate), ease: at > 0 ? colorKeys[at - 1].ease : .linear), at: at)
    }

    mutating func setColorKey(_ grade: ColorGrade, at frame: Int, _ rate: FrameRate) {
        addColorKey(at: frame, rate)
        var key = colorKeys[colorKeys.index(at: frame, rate)!]
        key.grade = grade
        colorKeys.write(key, at: frame, rate)
    }

    /// Without its last one the clip keeps the grade that one had.
    mutating func removeColorKey(at frame: Int, _ rate: FrameRate) {
        guard let k = colorKeys.index(at: frame, rate) else { return }
        if colorKeys.count == 1 { grade = colorKeys[0].grade }
        colorKeys.remove(at: k)
    }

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
        } || colorKeys.contains { key in
            var after = self
            after.grade = key.grade
            change(&after)
            return after.grade != key.grade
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
        guard !keys.isEmpty || !colorKeys.isEmpty else { return change(&self) }
        let outside = !(0..<duration).contains(frame), frame = min(max(frame, 0), duration - 1), own = (key, grade), before = shown(at: frame, rate)
        var after = before
        change(&after)
        let place = after.key, shade = after.grade
        self = after
        // A change that took the keys away counts for the whole clip.
        if !keys.isEmpty {
            key = own.0
            if place != before.key, keys == before.keys {
                addKey(at: frame, rate)
                var new = place
                new.ease = keys[key(at: frame, rate)!].ease
                keys.write(new, at: frame, rate)
            }
        }
        if !colorKeys.isEmpty {
            grade = own.1
            if shade != before.grade, colorKeys == before.colorKeys {
                if outside {
                    // Nobody sees this clip now, so the change counts for all of it and not for a new key at its edge.
                    for k in colorKeys.indices {
                        var stop = self
                        stop.grade = colorKeys[k].grade
                        change(&stop)
                        colorKeys[k].grade = stop.grade
                    }
                } else { setColorKey(shade, at: frame, rate) }
            }
        }
    }

    /// The clip with the place and grade its keyframes give it at one frame. A move without keyframes stays a move.
    func shown(at frame: Int, _ rate: FrameRate) -> Clip {
        var clip = keys.isEmpty ? self : placed(at: frame, rate)
        clip.grade = graded(at: frame, rate)
        return clip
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
        guard wordsOver > 0, let text else { return nil }
        let count = text.words.count, shown = begun(count, at: frame, rate)
        return shown < count ? shown : nil
    }

    /// The word to highlight at one frame since the start. It keeps the colour until the next one begins, so short breaths do not flicker.
    func spoken(at frame: Int, _ rate: FrameRate) -> Int? {
        guard let text, text.highlight != nil else { return nil }
        let begun = begun(text.words.count, at: frame, rate)
        return begun > 0 ? begun - 1 : nil
    }

    /// How many of its `count` words have begun: by their own times, else evenly over `wordsOver`, or over the whole clip without that.
    private func begun(_ count: Int, at frame: Int, _ rate: FrameRate) -> Int {
        // Half a frame, because the start of a clip is a word time rounded to the nearest frame.
        if wordTimes.count == count + 1 { return wordTimes.dropLast().count { $0 * rate.fps < Double(frame) + 0.5 } }
        return min(count, 1 + Int(Double(frame) / rate.fps / (wordsOver > 0 ? wordsOver : Double(duration) / rate.fps) * Double(count) + 0.001))
    }

    /// Keeps the times of the words that are still there after the text has changed. New ones share the time between their neighbours.
    mutating func retime(from old: String) {
        guard let text else { return }
        let old = TextStyle(string: old).words, new = text.words, times = wordTimes
        // An emptied text keeps the whole span for what is typed next.
        guard times.count == max(old.count, 1) + 1 else { return wordTimes = [] }
        guard !new.isEmpty else { return wordTimes = [times[0], times[times.count - 1]] }
        var gone: Set<Int> = [], added: Set<Int> = []
        for change in new.difference(from: old) {
            switch change {
            case .remove(let at, _, _): gone.insert(at)
            case .insert(let at, _, _): added.insert(at)
            }
        }
        var kept = Array(zip(old.indices.filter { !gone.contains($0) }, new.indices.filter { !added.contains($0) }))
        // Nothing comes before the first word, so new words there take a share of its time.
        if let first = kept.first, first.0 == 0, first.1 > 0 { kept.removeFirst() }
        var last = (-1, -1)
        wordTimes = []
        for next in kept + [(times.count - 1, new.count)] {
            // New words take the place of those that went, or else the last part of the word before.
            let free = next.0 - last.0 > 1, from = times[max(free ? last.0 + 1 : last.0, 0)], fresh = next.1 - last.1 - 1
            for k in 0..<fresh { wordTimes.append(from + (times[next.0] - from) * Double(free ? k : k + 1) / Double(free ? fresh : fresh + 1)) }
            wordTimes.append(times[next.0])
            last = next
        }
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
