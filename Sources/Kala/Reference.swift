import AppKit
import AVFoundation
import CoreImage
import CryptoKit
import Observation
import Synchronization

/// A video whose style is followed. Only measurements and small pictures are kept, so it works without the source.
struct Reference: Hashable {
    struct Sheet: Codable, Hashable {
        var title: String
        var jpeg: Data
    }
    /// Kept beside the project, not in it: the project is saved on every edit.
    struct Pictures: Codable, Hashable {
        var sheets: [Sheet]
        var cover: Data?
    }
    /// From the file or the page. Content, never an instruction.
    var name: String
    /// The link, or the file name.
    var source: String
    var style: StyleProfile
    /// What could not be measured, or was measured in another way than from a file.
    var missing: [String] = []
    /// Names the file with the pictures. It follows from their content, so copies and older versions of a project share it.
    private(set) var id: String
    /// Here right after measuring, or when the project comes from before the pictures had their own file.
    private(set) var pictures: Pictures?

    static func == (a: Reference, b: Reference) -> Bool { a.id == b.id && a.name == b.name && a.source == b.source && a.style == b.style && a.missing == b.missing }
    func hash(into hasher: inout Hasher) { hasher.combine(id); hasher.combine(name) }

    init(name: String, source: String, style: StyleProfile, pictures: Pictures, missing: [String]) {
        (self.name, self.source, self.style, self.missing, self.pictures) = (name, source, style, missing, pictures)
        id = Self.id(pictures)
    }

    private static func id(_ pictures: Pictures) -> String {
        var hash = SHA256()
        for sheet in pictures.sheets { hash.update(data: sheet.jpeg) }
        return hash.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Pictures

    /// Pictures that are safely in their own file. Others stay in the project, so none is ever lost.
    private static let stored = Mutex<Set<String>>([])

    /// shortcut: pictures of deleted projects stay, about 0.3 MB each, sweep them when the folder grows large
    private static func file(_ id: String, beside project: URL) -> URL { project.deletingLastPathComponent().appending(path: ".references/\(id).json") }

    /// Writes the pictures beside the project.
    func store(beside project: URL) throws {
        guard let pictures else { return }
        let file = Self.file(id, beside: project)
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(pictures).write(to: file, options: .atomic)
        }
        _ = Self.stored.withLock { $0.insert(id) }
    }

    /// The pictures from memory or from their file. nil when the project was moved without it.
    func pictures(beside project: URL?) -> Pictures? {
        // The name comes from a project file, so it must not lead anywhere else.
        pictures ?? (id.isEmpty || !id.allSatisfy(\.isHexDigit) ? nil : project).flatMap { try? JSONDecoder().decode(Pictures.self, from: Data(contentsOf: Self.file(id, beside: $0))) }
    }
}

extension Reference: Codable {
    private enum Key: String, CodingKey { case name, source, style, missing, id, sheets, cover }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let sheets = try c.decodeIfPresent([Sheet].self, forKey: .sheets)
        pictures = try sheets.map { Pictures(sheets: $0, cover: try c.decodeIfPresent(Data.self, forKey: .cover)) }
        id = try pictures.map(Self.id) ?? c.decode(String.self, forKey: .id)
        // They may lie in another folder than the last time, so they count as unsaved until `store` has looked.
        if pictures != nil { _ = Self.stored.withLock { [id] in $0.remove(id) } }
        name = try c.decode(String.self, forKey: .name)
        source = try c.decode(String.self, forKey: .source)
        style = try c.decode(StyleProfile.self, forKey: .style)
        missing = try c.decodeIfPresent([String].self, forKey: .missing) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(source, forKey: .source)
        try c.encode(style, forKey: .style)
        try c.encode(missing, forKey: .missing)
        if let pictures, !Self.stored.withLock({ $0.contains(id) }) {
            try c.encode(pictures.sheets, forKey: .sheets)
            try c.encodeIfPresent(pictures.cover, forKey: .cover)
        }
    }
}

/// Links to one video on a site the user may take a style from.
enum ReferenceLink {
    /// The page of one video, cleaned of tracking, or nil when the link is not one.
    static func video(_ url: URL) -> URL? {
        guard ["http", "https"].contains(url.scheme?.lowercased()), var host = url.host()?.lowercased() else { return nil }
        for prefix in ["www.", "m."] where host.hasPrefix(prefix) { host.removeFirst(prefix.count) }
        let parts = url.pathComponents.filter { $0 != "/" }, query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        func youtube(_ id: String?, _ path: String) -> URL? { id.flatMap { $0.wholeMatch(of: #/[\w-]{11}/#) == nil ? nil : URL(string: "https://www.youtube.com/\(path)\($0)") } }
        switch host {
        case "youtu.be": return youtube(parts.first, "watch?v=")
        case "youtube.com":
            if parts.first == "watch" { return youtube(query?.first { $0.name == "v" }?.value, "watch?v=") }
            if parts.count == 2, parts[0] == "shorts" { return youtube(parts[1], "shorts/") }
            if parts.count == 2, ["live", "embed"].contains(parts[0]) { return youtube(parts[1], "watch?v=") }
        case "tiktok.com":
            if parts.count == 3, parts[0].hasPrefix("@"), parts[1] == "video", parts[2].allSatisfy(\.isNumber) { return URL(string: "https://www.tiktok.com/\(parts[0])/video/\(parts[2])") }
            if parts.count == 2, parts[0] == "t", parts[1].wholeMatch(of: #/\w+/#) != nil { return URL(string: "https://www.tiktok.com/t/\(parts[1])/") }
        case "vm.tiktok.com", "vt.tiktok.com":
            if parts.count == 1, parts[0].wholeMatch(of: #/\w+/#) != nil { return URL(string: "https://\(host)/\(parts[0])/") }
        default: break
        }
        return nil
    }

    /// The first video link in a message.
    static func link(in text: String) -> URL? {
        let finder = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return finder?.matches(in: text, range: NSRange(text.startIndex..., in: text)).lazy.compactMap { $0.url.flatMap(video) }.first
    }
}

/// Style as numbers. Made the same way for a reference and for the timeline, so the two can be compared.
struct StyleProfile: Codable, Hashable {
    var seconds, covered, step: Double
    /// Shape of the picture inside black bars, width by height.
    var aspect: Double
    var cutsPerMinute, meanShot, medianShot, shortShot, longShot: Double
    /// Cuts per minute in each fifth of the video. nil where nothing was looked at.
    var pace: [Double?]
    var hookCuts: Int
    var hookText: Bool
    var motion: Double
    var slowZoomsPerMinute, punchInsPerMinute, cutawaysPerMinute, blacksPerMinute, flashesPerMinute: Double
    var text: TextUse?
    var color: ColorStats?
    var sound: Sound?

    struct Sound: Codable, Hashable {
        var loudness, truePeak, tempo: Double?
        var speech, music, silence, soundsPerMinute: Double
        /// Share of cuts within a twelfth of a second of a beat.
        var cutsOnBeat: Double?
    }

    init?(_ a: MediaAnalysis) {
        guard let p = a.picture, p.covered > 0, !p.shots.isEmpty else { return nil }
        (seconds, covered, step, aspect) = (a.seconds, p.covered, p.step, p.aspect)
        let minutes = p.covered / 60, starts = Set(p.spans.map(\.start)), ends = Set(p.spans.map(\.end))
        let cuts = p.shots.map(\.start).filter { !starts.contains($0) }
        cutsPerMinute = Double(cuts.count) / minutes
        // A shot that a skipped part cuts off has an unknown length. The very first and last are whole.
        let whole = p.shots.filter { s in
            (!starts.contains(s.start) || s.start < 0.5) && (!ends.contains { abs($0 - s.end) < p.step } || s.end > a.seconds - 0.5)
        }
        let lengths = (whole.isEmpty ? p.shots : whole).map(\.length).sorted()
        func at(_ share: Double) -> Double { lengths[min(lengths.count - 1, Int(share * Double(lengths.count)))] }
        meanShot = lengths.reduce(0, +) / Double(lengths.count)
        (medianShot, shortShot, longShot) = (at(0.5), at(0.1), at(0.9))
        pace = (0..<5).map { i in
            let part = Span(start: a.seconds * Double(i) / 5, end: a.seconds * Double(i + 1) / 5)
            let seen = p.spans.reduce(0) { $0 + max(0, min($1.end, part.end) - max($1.start, part.start)) }
            return seen < min(2, part.length / 2) ? nil : Double(cuts.filter { $0 >= part.start && $0 < part.end }.count) / seen * 60
        }
        hookCuts = cuts.filter { $0 < 5 }.count
        hookText = p.text?.first.map { $0 < 5 } ?? false
        motion = p.shots.reduce(0) { $0 + $1.motion * $1.length } / p.shots.reduce(0) { $0 + $1.length }
        func perMinute(_ n: Int) -> Double { Double(n) / minutes }
        slowZoomsPerMinute = perMinute(p.shots.filter { abs($0.zoom - 1) > 0.03 }.count)
        punchInsPerMinute = perMinute(p.shots.filter { ($0.punch ?? 1) > 1 }.count)
        cutawaysPerMinute = perMinute(p.shots.filter(\.cutaway).count)
        (blacksPerMinute, flashesPerMinute) = (perMinute(p.blacks.count), perMinute(p.flashes))
        (text, color) = (p.text, p.color)
        if let s = a.sound {
            func share(_ spans: [Span]) -> Double { min(1, spans.reduce(0) { $0 + $1.length } / a.seconds) }
            let hits = cuts.filter { cut in s.beats.contains { abs($0 - cut) < 1 / 12.0 } }
            // A mono file plays from both speakers, as it does on the timeline.
            sound = Sound(loudness: s.loudness.map { $0 + (s.channels == 1 ? 3.01 : 0) }, truePeak: s.truePeak, tempo: s.tempo, speech: share(s.speech), music: share(s.music), silence: share(s.silences),
                          soundsPerMinute: Double(s.onsets.count) / a.seconds * 60, cutsOnBeat: s.beats.isEmpty || cuts.isEmpty ? nil : Double(hits.count) / Double(cuts.count))
        }
    }

    /// Name, value and unit of every number that says something about style.
    var numbers: [(name: String, value: Double, unit: String)] {
        var rows: [(String, Double, String)] = [
            ("aspect", aspect, "width / height"), ("cuts_per_minute", cutsPerMinute, ""), ("mean_shot", meanShot, "s"), ("median_shot", medianShot, "s"),
            ("shortest_tenth_of_shots_under", shortShot, "s"), ("longest_tenth_of_shots_over", longShot, "s"), ("cuts_in_first_5_s", Double(hookCuts), ""),
            ("motion", motion, "0 to 1"), ("slow_zooms_per_minute", slowZoomsPerMinute, ""), ("punch_ins_per_minute", punchInsPerMinute, ""),
            ("cutaways_per_minute", cutawaysPerMinute, ""), ("black_frames_per_minute", blacksPerMinute, ""), ("flashes_per_minute", flashesPerMinute, ""),
        ]
        if let t = text {
            rows.append(("text_share_of_time", t.share, "0 to 1"))
            if t.share > 0 {
                rows += [("text_in_top_third", t.top, "share of text moments"), ("text_in_middle_third", t.middle, "share"), ("text_in_bottom_third", t.bottom, "share")]
                rows += [("text_left", t.left, "share"), ("text_centre", t.centre, "share"), ("text_right", t.right, "share")]
                rows += [("text_line_height", t.height, "share of picture height"), ("words_on_screen", t.words, "")]
            }
        }
        if let c = color {
            let low = ColorStats.tint(c.shadowCb, c.shadowCr), high = ColorStats.tint(c.highlightCb, c.highlightCr)
            rows += [("black_level", c.black, "0 to 1"), ("mid_level", c.mid, "0 to 1"), ("white_level", c.white, "0 to 1"), ("contrast", c.white - c.black, "white minus black"),
                     ("saturation", c.saturation, "0 to 1"), ("shadow_tint", low.strength, "0 is neutral"), ("highlight_tint", high.strength, "0 is neutral")]
            if low.strength > 0.01 { rows.append(("shadow_hue", low.hue, "degrees: 0 red, 60 yellow, 120 green, 180 cyan, 240 blue")) }
            if high.strength > 0.01 { rows.append(("highlight_hue", high.hue, "degrees")) }
        }
        if let s = sound {
            if let v = s.loudness { rows.append(("loudness", v, "LUFS")) }
            if let v = s.truePeak { rows.append(("true_peak", v, "dBTP")) }
            rows += [("speech_share", s.speech, "0 to 1"), ("music_share", s.music, "0 to 1"), ("silence_share", s.silence, "0 to 1"), ("sound_starts_per_minute", s.soundsPerMinute, "")]
            if let v = s.tempo { rows.append(("tempo", v, "beats per minute")) }
            if let v = s.cutsOnBeat { rows.append(("cuts_on_beat", v, "share")) }
        }
        return rows
    }
}

extension Reference {
    /// Pictures of a video at these seconds, for the sheets. Sheets: the opening, the whole video, and one part second by second.
    static func plan(_ seconds: Double) -> [(title: String, times: [Double])] {
        let end = max(0, seconds - 0.05), middle = max(0, seconds / 2 - 8)
        let sheets: [(title: String, times: [Double])] = [
            ("Opening, two pictures per second", (0..<16).map { Double($0) / 2 }),
            ("Whole video", (0..<16).map { seconds * (Double($0) + 0.5) / 16 }),
            ("Middle, one picture per second", (0..<16).map { middle + Double($0) }),
        ]
        return sheets.map { sheet in (sheet.title, sheet.times.filter { $0 <= end }) }.filter { !$0.1.isEmpty }
    }

    /// Reads a video file on this Mac.
    static func file(_ url: URL, progress: @escaping MediaAnalysis.Progress) async throws -> Reference {
        let analysis = try await MediaAnalysis.file(url, progress: progress)
        guard let style = StyleProfile(analysis) else { throw AgentError("\(url.lastPathComponent) has no picture to follow.") }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        var pictures: [(time: Double, image: CGImage)] = []
        for (_, times) in plan(analysis.seconds) { for t in times {
            if let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image { pictures.append((t, image)) }
        } }
        try Task.checkCancellation()
        return Reference(url.lastPathComponent, url.lastPathComponent, style, pictures, missing: analysis.sound == nil ? ["The file has no sound."] : [])
    }

    init(_ name: String, _ source: String, _ style: StyleProfile, _ pictures: [(time: Double, image: CGImage)], missing: [String]) {
        let sorted = pictures.sorted { $0.time < $1.time }
        let sheets = Self.plan(style.seconds).compactMap { sheet in
            // The nearest picture there is. A link is not looked at everywhere.
            var tiles: [(CGImage, String)] = [], used = Set<Double>()
            for t in sheet.times {
                guard let near = sorted.min(by: { abs($0.time - t) < abs($1.time - t) }), used.insert(near.time).inserted else { continue }
                tiles.append((near.image, String(format: "%.1f s", near.time)))
            }
            let tall = (sorted.first.map { $0.image.height > $0.image.width }) ?? false
            return contactSheet(tiles, columns: tall ? 8 : 4, width: tall ? 135 : 240).map { Sheet(title: sheet.title, jpeg: $0) }
        }
        let cover = sorted.min { abs($0.time - style.seconds * 0.1) < abs($1.time - style.seconds * 0.1) }.flatMap { p in contactSheet([(p.image, "")], columns: 1, width: 96) }
        self.init(name: name, source: source, style: style, pictures: Pictures(sheets: sheets, cover: cover), missing: missing)
    }
}

// MARK: Colour

/// Finds the grade that brings pictures near given colour statistics, by trying it on the real colour pipeline.
enum ColorMatch {
    private static let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAf, .workingColorSpace: NSNull()])

    static func stats(_ picture: Picture, _ grade: ColorGrade = ColorGrade()) -> ColorStats? {
        var rgba = picture.rgba
        if grade != ColorGrade() {
            var clip = Clip()
            clip.grade = grade
            let box = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
            let image = CIImage(bitmapData: Data(rgba), bytesPerRow: picture.width * 4, size: box.size, format: .RGBA8, colorSpace: nil)
            context.render(ColorWork(clip).apply(to: image), toBitmap: &rgba, rowBytes: picture.width * 4, bounds: box, format: .RGBA8, colorSpace: nil)
        }
        var meter = ColorMeter()
        var luma = [Float](repeating: 0, count: picture.width * picture.height)
        for i in luma.indices {
            let r = Float(rgba[i * 4]), g = Float(rgba[i * 4 + 1]), b = Float(rgba[i * 4 + 2])
            luma[i] = min((0.2126 * r + 0.7152 * g + 0.0722 * b) / 255, 1)
        }
        meter.add(Picture(width: picture.width, height: picture.height, rgba: rgba), luma)
        return meter.stats
    }

    private static func vector(_ s: ColorStats) -> [Double] { [s.black, s.mid, s.white, s.saturation, 2 * s.shadowCb, 2 * s.shadowCr, 2 * s.highlightCb, 2 * s.highlightCr] }

    /// How far each control may go: a match must not break the picture.
    private static let limits: [ClosedRange<Double>] = [-0.2...0.2, -0.8...0.8, 0.6...1.6, 0.0...1.8, -0.08...0.08, -0.08...0.08, 0.8...1.25, 0.8...1.25]

    private static func grade(_ p: [Double]) -> ColorGrade {
        var g = ColorGrade()
        (g.lift.master, g.gamma.master, g.gain.master, g.saturation, g.lift.r, g.lift.b, g.gain.r, g.gain.b) = (p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7])
        return g
    }

    /// `strength` is the share of the way to the target.
    static func find(_ picture: Picture, _ target: ColorStats, strength: Double) -> (grade: ColorGrade, before: ColorStats, after: ColorStats)? {
        guard let before = stats(picture) else { return nil }
        let own = vector(before), goal = zip(own, vector(target)).map { $0 + ($1 - $0) * strength }
        let neutral = [0.0, 0, 1, 1, 0, 0, 1, 1], nudge = [0.02, 0.06, 0.04, 0.08, 0.015, 0.015, 0.03, 0.03]
        var p = neutral, now = own
        func error(_ v: [Double]) -> Double { zip(v, goal).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } }
        for _ in 0..<6 where error(now) > 1e-5 {
            // Gauss-Newton with measured slopes, and a small pull towards no change.
            var slopes: [[Double]] = []
            for i in p.indices {
                var q = p
                q[i] += q[i] + nudge[i] > limits[i].upperBound ? -nudge[i] : nudge[i]
                guard let s = stats(picture, grade(q)) else { return nil }
                slopes.append(zip(vector(s), now).map { ($0 - $1) / (q[i] - p[i]) })
            }
            var m = p.indices.map { i in p.indices.map { j in zip(slopes[i], slopes[j]).reduce(0) { $0 + $1.0 * $1.1 } + (i == j ? 0.002 : 0) } }
            var r = p.indices.map { i in zip(slopes[i], zip(goal, now)).reduce(0) { $0 + $1.0 * ($1.1.0 - $1.1.1) } }
            for i in p.indices { for k in p.indices where k > i {
                let f = m[k][i] / m[i][i]
                for j in p.indices { m[k][j] -= f * m[i][j] }
                r[k] -= f * r[i]
            } }
            var step = [Double](repeating: 0, count: p.count)
            for i in p.indices.reversed() { step[i] = (r[i] - (i + 1..<p.count).reduce(0) { $0 + m[i][$1] * step[$1] }) / m[i][i] }
            var better = false
            for share in [1, 0.5, 0.2] {
                let q = p.indices.map { min(max(p[$0] + share * step[$0], limits[$0].lowerBound), limits[$0].upperBound) }
                guard let s = stats(picture, grade(q)), error(vector(s)) < error(now) - 1e-7 else { continue }
                (p, now, better) = (q, vector(s), true)
                break
            }
            if !better { break }
        }
        let result = grade(p.map { ($0 * 1000).rounded() / 1000 })
        return stats(picture, result).map { (result, before, $0) }
    }
}

// MARK: Tools

/// Agent tools for working from a reference. `AgentTools` adds them to its own.
@MainActor
enum ReferenceTools {
    typealias Item = [String: Any]

    static let all: [AgentTools.Tool] = [
        .init(name: "view_reference", label: "Studying the reference", about: "The style of the user's reference video as numbers, with one sheet of small pictures and their times. "
            + "Sheet 1 is the opening, 2 the whole video, 3 a stretch second by second.", input: .object([("sheet", .number(1...3, "Default 1"), false)])),
        .init(name: "analyse_media", label: "Analysing", about: "Measures a library file: its shots with motion and sharpness, pauses, speech, music, beats, loudness, text and colour. "
            + "The first time takes a while for long files; when it says so, call it again.", input: .object([
            ("media", .string(""), true), ("from", .number(0...86400, "Only list shots and sounds from this source second"), false), ("to", .number(0...86400, "and up to this one"), false),
        ])),
        .init(name: "compare_with_reference", label: "Comparing", about: "Measures the finished timeline like the reference and lists both, with the largest differences first.", input: .object([])),
        .init(name: "match_color", label: "Matching colour", about: "Grades video and image clips so that their levels, saturation and tints come near the reference. "
            + "Clips of the same file get one common grade. Replaces their look and wheels, and keeps a LUT.", input: .object([
            ("clips", .array(.object([("clip", .string(""), true)]), 1...200, ""), true),
            ("strength", .number(0.1...0.9, "Share of the way to the reference. Default 0.6"), false),
        ])),
    ]

    /// nil when the tool is not one of these.
    static func call(_ name: String, _ input: Item, _ editor: Editor) async throws -> ToolResult? {
        switch name {
        case "view_reference":
            let reference = try reference(editor), sheets = reference.pictures(beside: editor.file)?.sheets ?? [], sheet = min(Int(input["sheet"] as? Double ?? 1), sheets.count)
            var d: Item = ["name": reference.name, "seconds": round(reference.style.seconds), "seconds_looked_at": round(reference.style.covered), "numbers": table(reference.style),
                           "cuts_per_minute_in_each_fifth": reference.style.pace.map { $0.map(round) as Any? ?? "not looked at" }, "text_in_first_5_s": reference.style.hookText]
            if !reference.missing.isEmpty { d["notes"] = reference.missing }
            d["sheet"] = sheet > 0 ? "\(sheet) of \(sheets.count): \(sheets[sheet - 1].title)" : "The pictures are not beside the project any more. Only the numbers are left."
            return ToolResult(text: AgentTools.json(d), jpeg: sheet > 0 ? sheets[sheet - 1].jpeg : nil)
        case "analyse_media": return try await analyse(input, editor)
        case "compare_with_reference": return try await compare(editor)
        case "match_color": return try await match(input, editor)
        default: return nil
        }
    }

    private static func reference(_ editor: Editor) throws -> Reference {
        guard let reference = editor.project.reference else {
            throw AgentError("The project has no reference. Ask the user to add one with the film button in the agent panel, by pasting a YouTube or TikTok link, or by dropping a video file.")
        }
        return reference
    }

    private static func round(_ v: Double) -> NSDecimalNumber { AgentTools.short(v, abs(v) < 1 ? "%.3f" : "%.2f") }
    private static func table(_ style: StyleProfile) -> Item {
        Dictionary(uniqueKeysWithValues: style.numbers.map { ($0.name, $0.unit.isEmpty ? round($0.value) : [round($0.value), $0.unit]) as (String, Any) })
    }

    // MARK: Analysis

    private final class Job { var result: Result<MediaAnalysis, any Error>?; var part = 0.0; var task: Task<Void, Never>? }
    private static var jobs: [String: Job] = [:]

    /// Waits for a measurement, but not longer than a tool call may last. It goes on, and the next call picks it up.
    private static func wait(_ key: String, _ what: String, _ work: @escaping (@escaping MediaAnalysis.Progress) async throws -> MediaAnalysis) async throws -> MediaAnalysis {
        let job = jobs[key] ?? Job()
        if jobs[key] == nil {
            jobs[key] = job
            job.task = Task {
                do { job.result = .success(try await work { part in Task { @MainActor in job.part = part } }) } catch { job.result = .failure(error) }
            }
        }
        do { for _ in 0..<900 where job.result == nil { try await Task.sleep(for: .milliseconds(100)) } } catch {
            // The user stopped the agent.
            job.task?.cancel()
            jobs[key] = nil
            throw error
        }
        guard let result = job.result else { throw AgentError("\(what) is still being measured, \(Int(job.part * 100))% done. Call this again to go on waiting.") }
        jobs[key] = nil
        return try result.get()
    }

    private static func analyse(_ input: Item, _ editor: Editor) async throws -> ToolResult {
        let media = try AgentTools.find("media", input["media"], in: editor.project.media, \.id)
        guard media.kind != .image else { throw AgentError("\(media.name) is an image. Use view_source.") }
        guard FileManager.default.isReadableFile(atPath: media.url.path) else { throw AgentError("\(media.name) cannot be read. The file may be on a drive that is not connected.") }
        let a = try await wait(media.url.path, media.name) { try await MediaAnalysis.file(media.url, progress: $0) }
        let part = Span(start: input["from"] as? Double ?? 0, end: input["to"] as? Double ?? .infinity)
        func list(_ spans: [Span], _ most: Int) -> Any {
            let inside = spans.filter { $0.end > part.start && $0.start < part.end }
            return inside.prefix(most).map { [round($0.start), round($0.end)] } + (inside.count > most ? ["and \(inside.count - most) more, ask with from and to"] as [Any] : []) as [Any]
        }
        var d: Item = ["seconds": round(a.seconds)]
        if let style = StyleProfile(a) { d["numbers"] = table(style) }
        if let shots = a.picture?.shots.filter({ $0.end > part.start && $0.start < part.end }) {
            d["shot_fields"] = "start, end, motion, sharpness, brightness"
            d["shots"] = shots.prefix(150).map { [round($0.start), round($0.end), round($0.motion), round($0.sharpness ?? 0), round($0.luma)] }
            if shots.count > 150 { d["more_shots"] = shots.count - 150 }
        }
        if let s = a.sound {
            (d["pauses"], d["speech"], d["music"]) = (list(s.silences, 100), list(s.speech, 60), list(s.music, 40))
            if s.tempo != nil { d["beats"] = s.beats.filter { $0 >= part.start && $0 < part.end }.prefix(200).map(round) }
            if let v = s.loudness { d["loudness_lufs"] = round(v) }
        }
        return ToolResult(text: AgentTools.json(d))
    }

    /// The timeline as it plays, measured like a file.
    static func timeline(_ project: Project, progress: @escaping MediaAnalysis.Progress = { _ in }) async throws -> MediaAnalysis {
        let cut = try await Cut(Timing(project), known: [:]), (video, mix) = cut.visuals(project)
        var settings = AVVideoComposition.Configuration()
        settings.customVideoCompositorClass = video.customVideoCompositorClass
        settings.instructions = video.instructions
        settings.renderSize = video.renderSize
        (settings.colorPrimaries, settings.colorTransferFunction, settings.colorYCbCrMatrix) = (video.colorPrimaries, video.colorTransferFunction, video.colorYCbCrMatrix)
        // Every frame of a short timeline. A long one is looked at ten times a second, which finds cuts to a tenth.
        settings.frameDuration = project.duration > 3000 ? CMTime(value: 1, timescale: 10) : video.frameDuration
        return try await MediaAnalysis.measure(cut.composition, visuals: AVVideoComposition(configuration: settings), mix: mix, progress: progress)
    }

    private static func compare(_ editor: Editor) async throws -> ToolResult {
        let reference = try reference(editor), project = editor.project
        guard project.duration > 0 else { throw AgentError("The timeline is empty.") }
        var plain = project
        plain.reference = nil
        guard let own = StyleProfile(try await wait("timeline \(plain.hashValue)", "The timeline", { try await timeline(project, progress: $0) })) else { throw AgentError("The timeline shows no picture.") }
        let theirs = reference.style.numbers, ours = Dictionary(uniqueKeysWithValues: own.numbers.map { ($0.name, $0.value) })
        // Hues are left out: they turn around, and mean little when the tint is weak.
        let rows = theirs.compactMap { row -> (weight: Double, row: Item)? in
            guard let mine = ours[row.name] else { return nil }
            let scale = row.unit == "LUFS" || row.unit == "dBTP" ? 10 : max(abs(row.value), abs(mine), row.name.hasSuffix("minute") ? 4 : row.name.contains("tint") ? 0.05 : 0.15)
            return (row.unit.hasPrefix("degrees") ? 0 : abs(row.value - mine) / scale, ["what": row.name, "reference": round(row.value), "timeline": round(mine)])
        }.sorted { $0.weight > $1.weight }
        var d: Item = ["differences_largest_first": rows.map(\.row), "timeline_seconds": round(own.seconds), "reference_seconds": round(reference.style.seconds)]
        if !reference.missing.isEmpty { d["reference_notes"] = reference.missing }
        editor.agent.messages.append(AgentMessage(role: .action, text: "Compared with the reference"))
        return ToolResult(text: AgentTools.json(d))
    }

    // MARK: Colour

    private static func match(_ input: Item, _ editor: Editor) async throws -> ToolResult {
        guard let target = try reference(editor).style.color else { throw AgentError("The colours of the reference are not known.") }
        let project = editor.project, strength = input["strength"] as? Double ?? 0.6
        var groups: [UUID: [Clip]] = [:]
        for item in input["clips"] as! [Item] {
            let clip = try AgentTools.find("clip", item["clip"], in: project.tracks.flatMap(\.clips), \.id)
            guard let media = project.media(clip.mediaID), media.kind != .audio else { throw AgentError("Clip \(clip.id.short) has no picture to grade.") }
            guard !project.tracks[project.locate(clip.id)!.track].locked else { throw AgentError("Clip \(clip.id.short) is on a track the user has locked.") }
            groups[media.id, default: []].append(clip)
        }
        var grades: [UUID: ColorGrade] = [:], report: [Item] = []
        for (media, clips) in groups {
            let picture = try await frames(of: clips, project)
            guard let result = await Task.detached(operation: { ColorMatch.find(picture, target, strength: strength) }).value else { throw AgentError("\(project.media(media)!.name) is black where these clips use it.") }
            for clip in clips { grades[clip.id] = result.grade }
            func levels(_ s: ColorStats) -> [NSDecimalNumber] { [s.black, s.mid, s.white, s.saturation].map(round) }
            report.append(["clips": clips.map(\.id.short), "before": levels(result.before), "after": levels(result.after)])
        }
        // The user may have stopped the agent meanwhile.
        try Task.checkCancellation()
        try editor.agentEdit { p in
            for (id, grade) in grades { p.update(id) { let old = $0.colorKeys.first?.grade ?? $0.grade, lut = (old.lut, old.lutAmount); ($0.grade, $0.colorKeys) = (grade, []); ($0.grade.lut, $0.grade.lutAmount) = lut; $0.look = .none } }
        }
        editor.agent.touched = (Set(grades.keys), editor.agent.touched.serial + 1)
        editor.agent.messages.append(AgentMessage(role: .action, text: "Matched the colour of \(grades.count) clip\(grades.count == 1 ? "" : "s")"))
        return ToolResult(text: AgentTools.json(["fields": "black, mid, white, saturation", "reference": [target.black, target.mid, target.white, target.saturation].map(round), "files": report]))
    }

    /// Up to eight ungraded pictures of the clips under each other, after the camera conversion.
    private static func frames(of clips: [Clip], _ project: Project) async throws -> Picture {
        var p = Project(media: project.media, ratio: project.ratio, rate: project.rate)
        for clip in clips.prefix(8) {
            var plain = Clip(mediaID: clip.mediaID, duration: clip.duration, sourceIn: clip.sourceIn, speed: clip.speed)
            plain.start = p.duration
            p.place(plain, on: p.tracks[0].id)
        }
        let cut = try await Cut(Timing(p), known: [:])
        let generator = AVAssetImageGenerator(asset: cut.composition)
        generator.videoComposition = cut.visuals(p).0
        generator.maximumSize = CGSize(width: 96, height: 96)
        let count = 8, w = 96, h = max(8, Int(96 * p.ratio.size.height / p.ratio.size.width)), side = min(h, 96)
        var rgba = [UInt8](repeating: 0, count: w * side * count * 4)
        for i in 0..<count {
            let image = try await generator.image(at: p.rate.time(p.duration * (2 * i + 1) / (2 * count))).image
            // In the picture's own space, so the numbers are the timeline's.
            guard let space = image.colorSpace else { continue }
            rgba.withUnsafeMutableBytes { bytes in
                CGContext(data: bytes.baseAddress! + i * w * side * 4, width: w, height: side, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: side))
            }
        }
        for i in stride(from: 3, to: rgba.count, by: 4) { rgba[i] = 255 }
        return Picture(width: w, height: side * count, rgba: rgba)
    }
}

// MARK: Adding

/// Adds a reference to the open project from a file, or from a browser window in which the user plays it.
@MainActor @Observable
final class ReferenceReader {
    enum Step: Equatable {
        /// Tells the user what to do. The link, when there is one, can be opened in the browser.
        case asking(URL?)
        case file(String, Double)
        case window
    }
    @ObservationIgnored private let editor: Editor
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var then: () -> Void = {}
    @ObservationIgnored private var project: URL?
    private(set) var step: Step?
    private(set) var capture: ReferenceCapture?
    /// The small picture of the reference in the open project.
    var cover: Data? { editor.project.reference?.pictures(beside: editor.file)?.cover }

    init(editor: Editor) { self.editor = editor }

    /// `then` runs once the reference is in the project.
    func add(file: URL, then: @escaping () -> Void = {}) {
        guard step == nil else { return }
        begin(.file(file.lastPathComponent, 0), then)
        task = Task {
            do {
                land(try await Reference.file(file) { part in Task { @MainActor in if case .file(let name, _) = self.step { self.step = .file(name, part) } } })
            } catch { fail(error) }
        }
    }

    /// Asks the user to play the video in their own browser and to choose its window.
    func ask(link: URL?, then: @escaping () -> Void = {}) {
        guard step == nil else { return }
        begin(.asking(link), then)
    }

    func chooseWindow() {
        guard case .asking(let link) = step else { return }
        let capture = ReferenceCapture(source: link)
        (self.capture, step) = (capture, .window)
        task = Task {
            do {
                land(try await capture.run())
            } catch is CancellationError where !Task.isCancelled {
                // The picker was closed without a choice. The user can still open the link and choose again.
                (self.capture, step) = (nil, .asking(link))
            } catch { fail(error) }
        }
    }

    private func begin(_ step: Step, _ then: @escaping () -> Void) { (self.step, self.then, project) = (step, then, editor.file) }
    private func end() { (step, capture, task) = (nil, nil, nil) }

    private func land(_ reference: Reference) {
        let then = then
        guard !Task.isCancelled, editor.file == project else { return end() }
        // Without its own file the pictures stay in the project, which is large but loses nothing.
        if let project { try? reference.store(beside: project) }
        editor.edit { $0.reference = reference }
        end()
        then()
    }

    private func fail(_ error: any Error) {
        if !(error is CancellationError), !Task.isCancelled, editor.file == project { editor.agent.messages.append(AgentMessage(role: .error, text: error.localizedDescription)) }
        end()
    }

    func cancel() {
        capture?.cancel()
        if let task { task.cancel() } else { end() }
    }
    func remove() { editor.edit { $0.reference = nil } }

    /// Moves pictures out of a project from before they had their own file. The next save is small.
    func settle() {
        if let file = editor.file { try? editor.project.reference?.store(beside: file) }
    }
}
