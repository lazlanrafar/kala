import CoreMedia
import Foundation

/// The project frame rate. All timeline times are whole frames at this rate, never seconds.
enum FrameRate: String, Codable, CaseIterable {
    case r23976 = "23.976", r24 = "24", r25 = "25", r2997 = "29.97", r30 = "30", r50 = "50", r5994 = "59.94", r60 = "60"

    /// Frames per timecode second.
    var nominal: Int {
        switch self {
        case .r23976, .r24: 24
        case .r25: 25
        case .r2997, .r30: 30
        case .r50: 50
        case .r5994, .r60: 60
        }
    }
    private var ntsc: Bool { self == .r23976 || self == .r2997 || self == .r5994 }
    var fps: Double { ntsc ? Double(nominal) * 1000 / 1001 : Double(nominal) }
    func time(_ frame: Int) -> CMTime {
        ntsc ? CMTime(value: CMTimeValue(frame) * 1001, timescale: CMTimeScale(nominal * 1000))
             : CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(nominal))
    }
    /// The whole frame shown at `seconds`. The margin absorbs rounding in file durations.
    func frame(_ seconds: Double) -> Int { Int((seconds * fps + 0.001).rounded(.down)) }

    static func nearest(_ fps: Double) -> FrameRate? { allCases.first { abs($0.fps - fps) < 0.01 } }
}

enum MediaKind: String, Codable { case video, audio, image }

struct Media: Codable, Identifiable, Hashable {
    var id = UUID()
    var url: URL
    var kind: MediaKind
    /// Images have no length of their own and store 0.
    var seconds = 0.0
    /// Frames per second of the file, when it is video.
    var fps: Double?
    /// How the file's colours are encoded. Set by the user or from the file, never guessed silently.
    var input = ColorInput.rec709
    var width = 0.0
    var height = 0.0
    var hasAudio = false
    /// The part of another file that this one plays backwards.
    var reversed: Reversed?
    var name: String { reversed.map { $0.url.lastPathComponent + " (reversed)" } ?? url.lastPathComponent }
}

struct Reversed: Codable, Hashable {
    var url: URL
    /// Seconds in that file.
    var from, to: Double
}

struct TextStyle: Codable, Hashable {
    var string = "Default text"
    var font = "Helvetica-Bold"
    var size = 90.0
    var color = "#FFFFFF"
    /// Outline width as a share of the font size. 0 draws none.
    var outline = 0.0
    var outlineColor = "#000000"
    /// Colour of the word whose turn it is. nil gives every word the same colour.
    var highlight: String?
}

/// A visual effect on one clip, for the whole clip. Split the clip to use it on a part.
struct Effect: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, CaseIterable { case punchIn, slowZoom, stretch, shrink, shake, pixelate, flash, chromaKey, cutout, scribble }
    var id = UUID()
    var kind: Kind
    /// 0 to 1.
    var amount = 0.5
    /// Centre of the effect on the clip's picture, 0 to 1 from the top left.
    var x = 0.5
    var y = 0.5
    /// Size of the area for `pixelate`, as a share of the picture width. 1 covers all of it.
    var size = 0.3
    /// Colour to remove for `chromaKey`, colour of the strokes for `scribble`.
    var color = "#00FF00"
    /// The face a `scribble` follows. Without it the scribble stays at x and y.
    var track: [FacePoint] = []
    /// A `scribble` drawn before the colour work, so it takes the tint of the scene.
    var underGrade = false
    /// Stands still at this moment. A frozen frame holds the effects it had, and moves with those added later.
    var held: Held?
    struct Held: Codable, Hashable {
        /// Seconds since the start of the clip, and how much of the clip was over, 0 to 1.
        var time, progress: Double
    }
}

/// Where a face is at one moment of the source. Between two points it moves in a straight line.
struct FacePoint: Codable, Hashable {
    /// Source seconds, so trims, speed and the frame rate of the project do not matter.
    var t: Double
    /// Centre of the face, 0 to 1 from the top left of the picture.
    var x, y: Double
    /// Width of the face as a share of the picture width.
    var w: Double
    /// Degrees, clockwise.
    var angle = 0.0
    /// Set by the user.
    var fixed = false
    /// The face was not found from here to the next point.
    var lost = false
}

/// Camera encodings that are converted to the Rec.709 timeline before grading.
enum ColorInput: String, Codable, CaseIterable {
    case rec709, sLog3Cine, sLog3, sLog2, vLog, cLog2, cLog3, logC3, logC4, fLog, fLog2, nLog, dLog, appleLog
    var name: String {
        switch self {
        case .rec709: "Rec.709"
        case .sLog3Cine: "S-Log3 / S-Gamut3.Cine"
        case .sLog3: "S-Log3 / S-Gamut3"
        case .sLog2: "S-Log2 / S-Gamut"
        case .vLog: "V-Log / V-Gamut"
        case .cLog2: "Canon Log 2 / Cinema Gamut"
        case .cLog3: "Canon Log 3 / Cinema Gamut"
        case .logC3: "ARRI LogC3 / AWG3"
        case .logC4: "ARRI LogC4 / AWG4"
        case .fLog: "F-Log / F-Gamut"
        case .fLog2: "F-Log2 / F-Gamut"
        case .nLog: "N-Log / N-Gamut"
        case .dLog: "D-Log / D-Gamut"
        case .appleLog: "Apple Log / Rec.2020"
        }
    }
}

/// One colour wheel: red, green, blue and master.
struct Wheel: Codable, Hashable {
    var r, g, b, master: Double
    init(_ v: Double) { (r, g, b, master) = (v, v, v, v) }
}

/// Primary correction with the controls of DaVinci Resolve. Defaults change nothing.
struct ColorGrade: Codable, Hashable {
    var lift = Wheel(0)
    var gamma = Wheel(0)
    var gain = Wheel(1)
    var offset = Wheel(0)
    var contrast = 1.0
    var pivot = 0.435
    /// 1 is unchanged, 0 is monochrome.
    var saturation = 1.0
    /// Degrees.
    var hue = 0.0
    /// -1 to 1, 0 is unchanged.
    var temperature = 0.0
    var tint = 0.0
    var shadows = 0.0
    var highlights = 0.0
    /// A .cube file, applied last on Rec.709 values.
    var lut: URL?
    var lutAmount = 1.0
}

enum Look: String, Codable, CaseIterable { case none, tealOrange, faded, night, amber, mono }

/// Where a clip ends up. It starts from the clip's own values and moves over its whole length.
struct Motion: Codable, Hashable {
    enum Ease: String, Codable, CaseIterable { case linear, easeOut, easeInOut }
    var scale = 1.0
    var x = 0.0
    var y = 0.0
    var rotation = 0.0
    var opacity = 1.0
    var ease = Ease.easeInOut
    /// How long the move takes from the start of the clip. 0 is the whole clip.
    var seconds = 0.0
    /// Seconds of the move that are already over when the clip starts, after a split.
    var into = 0.0
}

/// Place, size and opacity of a clip at one moment. Between two keys it moves from one to the next.
struct Key: Codable, Hashable {
    /// Seconds since the start of the clip. Below 0 after its beginning was cut off.
    var t: Double
    var scale = 1.0, x = 0.0, y = 0.0, rotation = 0.0, opacity = 1.0
    /// On the way to the next key.
    var ease = Motion.Ease.linear
}

/// The colour of a clip at one moment. Separate from `Key`, so that a grade on a moving clip still counts for all of it.
struct ColorKey: Codable, Hashable {
    var t: Double
    var grade = ColorGrade()
    var ease = Motion.Ease.linear
}

/// How a clip comes in from the one that ends where it starts. It lies half before and half after the cut and moves nothing.
struct Transition: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable { case dissolve, black, white, wipe, slide, push, whip, zoom, blur }
    var kind: Kind
    var seconds = 0.5
    /// The sound of both clips crosses over too, with what lies past the cut in their files. Off, since that can be a word that was cut out.
    var sound = false
}

/// What is cut off a picture, as shares of its width and height.
struct Crop: Codable, Hashable {
    var left = 0.0, top = 0.0, right = 0.0, bottom = 0.0
    /// The part that stays, in the coordinates of a picture with y up.
    func kept(of box: CGRect) -> CGRect {
        CGRect(x: box.minX + left * box.width, y: box.minY + bottom * box.height, width: (1 - left - right) * box.width, height: (1 - top - bottom) * box.height)
    }
}

/// The beats of a sound shown on its clip, with corrections. The beats themselves come from `BeatFinder`.
struct Beats: Codable, Hashable {
    enum Tempo: String, Codable, CaseIterable { case half, normal, double }
    var shown = true
    var tempo = Tempo.normal
    /// Seconds of the file.
    var shift = 0.0
}

struct Marker: Codable, Identifiable, Hashable {
    var id = UUID()
    var frame: Int
    var name = ""
}

struct Clip: Codable, Identifiable, Hashable {
    var id = UUID()
    /// nil for text clips.
    var mediaID: UUID?
    var text: TextStyle?
    var start = 0
    var duration = 1
    /// First source frame used, in project frames.
    var sourceIn = 0
    var speed = 1.0
    var volume = 1.0
    /// How much of the sound is its cleaned copy, 0 to 1. nil is off.
    var cleanVoice: Double?
    /// How strongly grain is taken out of the picture, 0 to 1. nil is off.
    var denoise: Double?
    /// Slow motion gets new frames instead of the same one twice.
    var smooth = false
    var scale = 1.0
    /// Offset from the canvas centre in canvas pixels, y up.
    var x = 0.0
    var y = 0.0
    /// Degrees, clockwise.
    var rotation = 0.0
    var opacity = 1.0
    var mirrored = false
    var look = Look.none
    var grade = ColorGrade()
    /// Applied in order.
    var effects: [Effect] = []
    /// Made by automatic captions, so they can be replaced together.
    var caption = false
    /// Sound and picture fade over this many frames.
    var fadeIn = 0
    var fadeOut = 0
    /// Only the sound of a video file, on an audio track.
    var audioOnly = false
    var beats: Beats?
    var motion: Motion?
    /// In order of time. While there are any, they place the clip instead of its own values and `motion`.
    var keys: [Key] = []
    /// In order of time. While there are any, they grade the clip instead of `grade`.
    var colorKeys: [ColorKey] = []
    /// Words of a text clip appear one by one, evenly over this many seconds. 0 shows all at once.
    /// With `wordTimes` they appear when they are spoken, and any number above 0 turns that on.
    var wordsOver = 0.0
    /// When each word of the text is spoken, in seconds since the start of the clip like `Key.t`, and then the end of the last one.
    /// Below 0 after the beginning was cut off. Empty when nobody speaks it.
    var wordTimes: [Double] = []
    /// Shows the frame at `sourceIn` for its whole length, without sound.
    var frozen = false
    var crop: Crop?
    /// How round the corners of the picture are: 0 square, 1 half its short side, which makes a square a circle.
    var corners = 0.0
    var transition: Transition?
    /// No picture of its own: its colour and effects apply to everything under it.
    var adjustment = false

    var end: Int { start + duration }
    var sourceLength: Int { frozen ? 1 : Int((Double(duration) * speed).rounded()) }
    /// The source frame shown this many frames after the start.
    func source(at into: Int) -> Int { sourceIn + (frozen ? 0 : Int((Double(into) * speed).rounded())) }
}

enum TrackKind: String, Codable, CaseIterable { case video, audio, text }

struct Track: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: TrackKind
    var isMain = false
    /// Given by the user. nil shows its kind and number.
    var name: String?
    var clips: [Clip] = []
    var locked = false
    var hidden = false
    var muted = false

    /// How far the transition into clip `c` reaches before and after the cut. nil when there is none, or nothing to come from.
    /// Never over the middle of a clip, so two of them cannot meet.
    func blend(into c: Int, _ rate: FrameRate) -> (before: Int, after: Int)? {
        guard clips.indices.contains(c), c > 0, let transition = clips[c].transition, clips[c - 1].end == clips[c].start, !clips[c].adjustment, !clips[c - 1].adjustment else { return nil }
        let half = max(1, Int((transition.seconds * rate.fps / 2).rounded()))
        let (before, after) = (min(half, clips[c - 1].duration / 2), min(half, clips[c].duration / 2))
        return before + after > 0 ? (before, after) : nil
    }
}

enum Ratio: String, Codable, CaseIterable {
    case wide = "16:9", vertical = "9:16", square = "1:1", classic = "4:3", scope = "2.35:1", ultra = "2.67:1"
    var size: CGSize {
        switch self {
        case .wide: CGSize(width: 1920, height: 1080)
        case .vertical: CGSize(width: 1080, height: 1920)
        case .square: CGSize(width: 1080, height: 1080)
        case .classic: CGSize(width: 1440, height: 1080)
        case .scope: CGSize(width: 1920, height: 816)
        case .ultra: CGSize(width: 1920, height: 720)
        }
    }
}

enum Edge { case leading, trailing }

/// Whether the agent may see pictures of a project. They go to Anthropic, so nothing is sent before the user says yes.
enum PictureAccess: String, Codable, CaseIterable {
    case unasked, allowed, denied
    var label: String { switch self { case .unasked: "Ask First"; case .allowed: "Allow"; case .denied: "Don’t Allow" } }
}

/// The whole document. Every edit is a pure change to this value, so undo is a stack of copies.
struct Project: Codable, Hashable {
    var name = "Untitled"
    var media: [Media] = []
    /// Top to bottom, as drawn. Audio tracks come after the main track.
    var tracks = [Track(kind: .video, isMain: true)]
    var ratio = Ratio.wide
    var rate = FrameRate.r30
    /// Main track magnet: clips on the main track always sit back to back.
    var magnet = true
    /// The video whose style the agent follows.
    var reference: Reference?
    /// Set by `Editor.setAgentPictures` only, so that it stays out of undo.
    var agentPictures = PictureAccess.unasked
    /// Linkage: text, overlays and short sounds stay with the main track picture they start over.
    var linked = true
    var markers: [Marker] = []
    /// Music and ambience go down while someone speaks.
    var ducking = true

    var duration: Int { tracks.flatMap(\.clips).map(\.end).max() ?? 0 }
    var mainIndex: Int { tracks.firstIndex(where: \.isMain)! }

    func media(_ id: UUID?) -> Media? { media.first { $0.id == id } }
    func frames(_ media: Media) -> Int { rate.frame(media.seconds) }

    /// Changes the frame rate and keeps every clip and marker at the same moment, to the nearest frame.
    mutating func setRate(_ new: FrameRate) {
        let change = new.fps / rate.fps
        func moved(_ frame: Int) -> Int { Int((Double(frame) * change).rounded()) }
        let syncs = syncs
        let pairs = tracks.flatMap(\.clips).filter(\.audioOnly).compactMap { sound in pictures(of: sound, in: syncs).first.map { (sound: sound.id, picture: $0.id) } }
        rate = new
        for i in markers.indices { markers[i].frame = moved(markers[i].frame) }
        for t in tracks.indices {
            for c in tracks[t].clips.indices {
                let clip = tracks[t].clips[c]
                tracks[t].clips[c].start = moved(clip.start)
                tracks[t].clips[c].duration = max(1, moved(clip.end) - moved(clip.start))
                tracks[t].clips[c].sourceIn = moved(clip.sourceIn)
                (tracks[t].clips[c].fadeIn, tracks[t].clips[c].fadeOut) = (moved(clip.fadeIn), moved(clip.fadeOut))
            }
        }
        normalize()
        for pair in pairs { tie(pair.sound, to: pair.picture) }
    }

    func locate(_ id: UUID) -> (track: Int, clip: Int)? {
        for t in tracks.indices {
            // By index: a closure over the clips would copy every one it passes.
            if let c = tracks[t].clips.indices.first(where: { tracks[t].clips[$0].id == id }) { return (t, c) }
        }
        return nil
    }

    func clip(_ id: UUID) -> Clip? { locate(id).map { tracks[$0.track].clips[$0.clip] } }

    func trackKind(for clip: Clip) -> TrackKind {
        if clip.text != nil { return .text }
        return clip.audioOnly || media(clip.mediaID)?.kind == .audio ? .audio : .video
    }

    func packs(_ t: Int) -> Bool { tracks[t].isMain && magnet && !tracks[t].locked }

    private func fits(_ clip: Clip, on t: Int) -> Bool {
        tracks[t].clips.allSatisfy { clip.end <= $0.start || clip.start >= $0.end }
    }

    /// Restores the rules: clips sorted, never overlapping, main track packed, no empty extra tracks.
    mutating func normalize() {
        for t in tracks.indices {
            let packed = packs(t)
            if !packed { tracks[t].clips.sort { $0.start < $1.start } }
            var cursor = 0
            for c in tracks[t].clips.indices {
                tracks[t].clips[c].start = packed ? cursor : max(tracks[t].clips[c].start, cursor)
                cursor = tracks[t].clips[c].end
            }
        }
        tracks.removeAll { !$0.isMain && $0.clips.isEmpty }
    }

    /// Puts a clip on `trackID` when it fits there, else on another track of its kind, else on a new one.
    /// `newTrackAt` forces a new track at that index.
    mutating func place(_ clip: Clip, on trackID: UUID?, newTrackAt: Int? = nil) {
        var clip = clip
        clip.start = max(0, clip.start)
        let kind = trackKind(for: clip)
        func usable(_ t: Int) -> Bool { tracks[t].kind == kind && !tracks[t].locked }
        if newTrackAt == nil {
            // There is nothing under the main track to adjust.
            if let t = tracks.firstIndex(where: { $0.id == trackID }), usable(t), !(clip.adjustment && tracks[t].isMain) {
                if packs(t) {
                    let at = tracks[t].clips.filter { $0.start + $0.duration / 2 < clip.start }.count
                    tracks[t].clips.insert(clip, at: at)
                    return normalize()
                }
                if fits(clip, on: t) {
                    tracks[t].clips.append(clip)
                    return normalize()
                }
            }
            if let t = tracks.indices.first(where: { usable($0) && !tracks[$0].isMain && fits(clip, on: $0) }) {
                tracks[t].clips.append(clip)
                return normalize()
            }
        }
        let main = mainIndex
        let at = switch kind {
        case .audio: min(max(newTrackAt ?? tracks.count, main + 1), tracks.count)
        case .video: min(newTrackAt ?? main, main)
        case .text: min(newTrackAt ?? 0, main)
        }
        tracks.insert(Track(kind: kind, clips: [clip]), at: at)
        normalize()
    }

    mutating func move(_ id: UUID, to trackID: UUID?, start: Int, newTrackAt: Int? = nil) {
        guard let at = locate(id), !tracks[at.track].locked else { return }
        var clip = tracks[at.track].clips.remove(at: at.clip)
        clip.start = start
        place(clip, on: trackID, newTrackAt: newTrackAt)
    }

    /// Moves one edge by `delta` frames, limited by the source length and the neighbouring clips.
    mutating func trim(_ id: UUID, _ edge: Edge, by delta: Int) {
        guard let (t, c) = locate(id), !tracks[t].locked else { return }
        var clip = tracks[t].clips[c]
        let clips = tracks[t].clips
        let source = source(clip)
        switch edge {
        case .leading:
            var low = -clip.start
            if packs(t) { low = -.max / 2 } else if c > 0 { low = clips[c - 1].end - clip.start }
            if source != nil { low = max(low, -Int(Double(clip.sourceIn) / clip.speed)) }
            else if packs(t) { low = -rate.nominal * 3600 }
            let d = min(max(delta, low), clip.duration - 1)
            if !packs(t) { clip.start += d }
            clip.duration -= d
            if source != nil { clip.sourceIn = max(0, clip.sourceIn + Int((Double(d) * clip.speed).rounded())) }
            clip.shiftKeys(-d, rate)
        case .trailing:
            var high = Int.max / 2
            if !packs(t), c + 1 < clips.count { high = clips[c + 1].start - clip.end }
            if let source { high = min(high, Int(Double(source - clip.sourceIn) / clip.speed) - clip.duration) }
            clip.duration += max(min(delta, max(high, 0)), 1 - clip.duration)
        }
        tracks[t].clips[c] = clip
        normalize()
    }

    /// Splits at `frame` and returns the ids of the right-hand parts.
    /// Uses the given clips that are under the frame, or the main track clip when none is.
    @discardableResult
    mutating func split(at frame: Int, ids: Set<UUID>) -> [(left: UUID, right: UUID)] {
        func under(_ clip: Clip) -> Bool { clip.start < frame && frame < clip.end }
        var targets = tracks.filter { !$0.locked }.flatMap(\.clips).filter { ids.contains($0.id) && under($0) }
        if targets.isEmpty, !tracks[mainIndex].locked { targets = tracks[mainIndex].clips.filter(under) }
        return targets.map { left in
            let (t, c) = locate(left.id)!
            let offset = frame - left.start
            var right = left
            right.id = UUID()
            right.start = frame
            right.duration = left.duration - offset
            right.sourceIn = left.source(at: offset)
            right.transition = nil
            (tracks[t].clips[c].motion, right.motion) = (left.motion(from: 0, rate), left.motion(from: offset, rate))
            right.shiftKeys(-offset, rate)
            tracks[t].clips[c].duration = offset
            tracks[t].clips.insert(right, at: c + 1)
            return (left.id, right.id)
        }
    }

    mutating func remove(_ ids: Set<UUID>) {
        for t in tracks.indices where !tracks[t].locked { tracks[t].clips.removeAll { ids.contains($0.id) } }
        normalize()
    }

    /// Keeps the same source range and changes how long it plays. Later clips are pushed right if needed.
    mutating func setSpeed(_ id: UUID, _ speed: Double) {
        guard let (t, c) = locate(id), !tracks[t].locked else { return }
        let clip = tracks[t].clips[c]
        guard !clip.frozen else { return }
        // A fast clip is rounded to whole frames and can sit past the end of its file. Slower, that would be many frames.
        let end = media(clip.mediaID).map { $0.kind == .image ? Int.max : max(1, frames($0) - clip.sourceIn) } ?? .max
        let source = min(clip.sourceLength, end)
        tracks[t].clips[c].speed = min(max(speed, 0.1), 10)
        let change = clip.speed / tracks[t].clips[c].speed
        for k in tracks[t].clips[c].keys.indices { tracks[t].clips[c].keys[k].t *= change }
        for k in tracks[t].clips[c].colorKeys.indices { tracks[t].clips[c].colorKeys[k].t *= change }
        for w in tracks[t].clips[c].wordTimes.indices { tracks[t].clips[c].wordTimes[w] *= change }
        tracks[t].clips[c].duration = max(1, Int((Double(source) / tracks[t].clips[c].speed).rounded()))
        normalize()
    }

    mutating func update(_ id: UUID, _ change: (inout Clip) -> Void) {
        guard let (t, c) = locate(id), !tracks[t].locked else { return }
        change(&tracks[t].clips[c])
    }
}

// Older project files lack newer fields. Missing ones take their default, so a saved project always opens.
private extension KeyedDecodingContainer {
    func read<T: Decodable>(_ key: Key, _ fallback: T) throws -> T { try decodeIfPresent(T.self, forKey: key) ?? fallback }
}

extension Media {
    private enum Old: String, CodingKey { case frames }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), url: try c.decode(URL.self, forKey: .url), kind: try c.decode(MediaKind.self, forKey: .kind))
        // Version 0.1 stored the length in frames at 30 fps.
        let frames = try decoder.container(keyedBy: Old.self).decodeIfPresent(Int.self, forKey: .frames)
        seconds = try c.read(.seconds, Double(frames ?? 0) / 30)
        fps = try c.decodeIfPresent(Double.self, forKey: .fps)
        input = try c.read(.input, input)
        width = try c.read(.width, width)
        height = try c.read(.height, height)
        hasAudio = try c.read(.hasAudio, hasAudio)
        reversed = try c.decodeIfPresent(Reversed.self, forKey: .reversed)
    }
}

extension TextStyle {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        string = try c.read(.string, string)
        font = try c.read(.font, font)
        size = try c.read(.size, size)
        color = try c.read(.color, color)
        outline = try c.read(.outline, outline)
        outlineColor = try c.read(.outlineColor, outlineColor)
        highlight = try c.decodeIfPresent(String.self, forKey: .highlight)
    }
}

extension Effect {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try c.decode(Kind.self, forKey: .kind))
        id = try c.read(.id, id)
        amount = try c.read(.amount, amount)
        x = try c.read(.x, x)
        y = try c.read(.y, y)
        size = try c.read(.size, size)
        color = try c.read(.color, color)
        track = try c.read(.track, track)
        underGrade = try c.read(.underGrade, underGrade)
        held = try c.decodeIfPresent(Held.self, forKey: .held)
    }
}

extension Transition {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try c.decode(Kind.self, forKey: .kind))
        seconds = try c.read(.seconds, seconds)
        sound = try c.read(.sound, sound)
    }
}

extension Motion {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        scale = try c.read(.scale, scale)
        x = try c.read(.x, x)
        y = try c.read(.y, y)
        rotation = try c.read(.rotation, rotation)
        opacity = try c.read(.opacity, opacity)
        ease = try c.read(.ease, ease)
        seconds = try c.read(.seconds, seconds)
        into = try c.read(.into, into)
    }
}

extension ColorGrade {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        lift = try c.read(.lift, lift)
        gamma = try c.read(.gamma, gamma)
        gain = try c.read(.gain, gain)
        offset = try c.read(.offset, offset)
        contrast = try c.read(.contrast, contrast)
        pivot = try c.read(.pivot, pivot)
        saturation = try c.read(.saturation, saturation)
        hue = try c.read(.hue, hue)
        temperature = try c.read(.temperature, temperature)
        tint = try c.read(.tint, tint)
        shadows = try c.read(.shadows, shadows)
        highlights = try c.read(.highlights, highlights)
        lut = try c.decodeIfPresent(URL.self, forKey: .lut)
        lutAmount = try c.read(.lutAmount, lutAmount)
    }
}

extension Clip {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), start: try c.decode(Int.self, forKey: .start), duration: try c.decode(Int.self, forKey: .duration))
        mediaID = try c.decodeIfPresent(UUID.self, forKey: .mediaID)
        text = try c.decodeIfPresent(TextStyle.self, forKey: .text)
        sourceIn = try c.read(.sourceIn, sourceIn)
        speed = try c.read(.speed, speed)
        volume = try c.read(.volume, volume)
        cleanVoice = try c.decodeIfPresent(Double.self, forKey: .cleanVoice)
        denoise = try c.decodeIfPresent(Double.self, forKey: .denoise)
        smooth = try c.read(.smooth, smooth)
        scale = try c.read(.scale, scale)
        x = try c.read(.x, x)
        y = try c.read(.y, y)
        rotation = try c.read(.rotation, rotation)
        opacity = try c.read(.opacity, opacity)
        mirrored = try c.read(.mirrored, mirrored)
        look = try c.read(.look, look)
        grade = try c.read(.grade, grade)
        effects = try c.read(.effects, effects)
        caption = try c.read(.caption, caption)
        fadeIn = try c.read(.fadeIn, fadeIn)
        fadeOut = try c.read(.fadeOut, fadeOut)
        audioOnly = try c.read(.audioOnly, audioOnly)
        beats = try c.decodeIfPresent(Beats.self, forKey: .beats)
        motion = try c.decodeIfPresent(Motion.self, forKey: .motion)
        keys = try c.read(.keys, keys)
        colorKeys = try c.read(.colorKeys, colorKeys)
        wordsOver = try c.read(.wordsOver, wordsOver)
        wordTimes = try c.read(.wordTimes, wordTimes)
        frozen = try c.read(.frozen, frozen)
        crop = try c.decodeIfPresent(Crop.self, forKey: .crop)
        corners = try c.read(.corners, corners)
        transition = try c.decodeIfPresent(Transition.self, forKey: .transition)
        adjustment = try c.read(.adjustment, adjustment)
    }
}

extension Project {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        name = try c.read(.name, name)
        media = try c.read(.media, media)
        tracks = try c.read(.tracks, tracks)
        // Everything counts on a main track, so a damaged file without one gets an empty one.
        if !tracks.contains(where: \.isMain) { tracks.insert(Track(kind: .video, isMain: true), at: tracks.firstIndex { $0.kind == .audio } ?? tracks.count) }
        ratio = try c.read(.ratio, ratio)
        rate = try c.read(.rate, rate)
        magnet = try c.read(.magnet, magnet)
        reference = try c.decodeIfPresent(Reference.self, forKey: .reference)
        agentPictures = try c.read(.agentPictures, agentPictures)
        linked = try c.read(.linked, linked)
        markers = try c.read(.markers, markers)
        ducking = try c.read(.ducking, ducking)
    }
}

/// 00:00:00:00, hours to frames, as in the player. Non-drop frame.
func timecode(_ frame: Int, _ rate: FrameRate) -> String {
    let fps = rate.nominal, s = frame / fps
    return String(format: "%02d:%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60, frame % fps)
}
