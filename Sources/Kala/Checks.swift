import AppKit
import SwiftUI

/// Something in the timeline that is probably a mistake.
struct Finding: Identifiable, Hashable {
    enum Level { case stop, warn }
    var level: Level
    var text: String
    /// Where the first one is.
    var frame: Int
    var clips: [UUID] = []
    var id: String { text }
}

/// What makes a caption hard to read. For the check of the timeline and for the list of captions.
enum CaptionProblem: CaseIterable {
    case fast, stays, long

    func found(in clip: Clip, _ rate: FrameRate) -> Bool {
        let text = clip.text?.string ?? "", lines = text.split(separator: "\n")
        return switch self {
        case .fast: Double(text.count) / rate.time(clip.duration).seconds > 20
        case .stays: clip.duration > Int((7 * rate.fps).rounded())
        case .long: lines.count > 2 || lines.contains { $0.count > 42 }
        }
    }
    var one: String {
        switch self {
        case .fast: "A caption is too fast to read"
        case .stays: "A caption stays longer than 7 seconds"
        case .long: "A caption is too long for two lines"
        }
    }
    var many: String {
        switch self {
        case .fast: "captions are too fast to read (over 20 characters per second)"
        case .stays: "captions stay longer than 7 seconds"
        case .long: "captions are too long for two lines"
        }
    }
    var hint: String {
        switch self {
        case .fast: "Too fast to read: over 20 characters per second. Shorten the text or show it longer."
        case .stays: "Stays longer than 7 seconds. Split it into two captions."
        case .long: "Too long for two lines of 42 characters. Shorten the text or split it."
        }
    }
}

extension Project {
    /// Technical slips only. Matters of taste, such as pace, are not listed.
    func findings() -> [Finding] {
        var result: [Finding] = []
        func seconds(_ s: Double) -> Int { Int((s * rate.fps).rounded()) }
        /// One line per kind of problem, however many clips have it.
        func add(_ level: Finding.Level, _ clips: [Clip], _ one: String, _ many: String) {
            guard let first = clips.min(by: { $0.start < $1.start }) else { return }
            result.append(Finding(level: level, text: clips.count == 1 ? one : "\(clips.count) " + many, frame: first.start, clips: clips.map(\.id)))
        }
        let pictures = tracks.filter { $0.kind == .video && !$0.hidden }.map { var t = $0; t.clips.removeAll(where: \.adjustment); return t }, texts = tracks.filter { $0.kind == .text && !$0.hidden }.flatMap(\.clips)

        // Empty picture.
        var end = 0, bare: [Range<Int>] = []
        for clip in pictures.flatMap(\.clips).filter(\.visible).sorted(by: { $0.start < $1.start }) {
            if clip.start > end { bare.append(end..<clip.start) }
            end = max(end, clip.end)
        }
        if end < duration { bare.append(end..<duration) }
        for (level, holes) in [(Finding.Level.stop, bare.filter { h in !texts.contains { $0.start <= h.lowerBound && $0.end >= h.upperBound } }),
                               (.warn, bare.filter { h in texts.contains { $0.start <= h.lowerBound && $0.end >= h.upperBound } })] {
            guard let first = holes.first else { continue }
            let what = level == .stop ? "Empty picture" : "Text on black"
            result.append(Finding(level: level, text: holes.count == 1 ? "\(what) for \(String(format: "%.1f", rate.time(first.count).seconds)) s" : "\(what) in \(holes.count) places", frame: first.lowerBound))
        }

        // Shots too short to see. Several in a row are a burst, and meant.
        var flashes: [Clip] = [], blinks: [Clip] = []
        for track in pictures {
            for (i, clip) in track.clips.enumerated() where clip.duration < 10 {
                let near = [i - 1, i + 1].filter(track.clips.indices.contains).map { track.clips[$0] }.filter { $0.end == clip.start || $0.start == clip.end }
                if near.contains(where: { $0.duration < 10 }) { continue }
                if clip.duration <= 3 { flashes.append(clip) }
                else if track.isMain, near.count == 2, near.allSatisfy({ $0.duration >= rate.nominal }) { blinks.append(clip) }
            }
        }
        add(.stop, flashes, "A shot of 3 frames or less, probably left over", "shots of 3 frames or less, probably left over")
        add(.warn, blinks, "A very short shot between long ones", "very short shots between long ones")

        // Captions.
        let captions = texts.filter(\.caption)
        for problem in CaptionProblem.allCases { add(.warn, captions.filter { problem.found(in: $0, rate) }, problem.one, problem.many) }
        if ratio == .vertical {
            // Buttons and descriptions of the apps cover these parts.
            let size = ratio.size, height = size.height
            add(.warn, texts.filter { $0.stops.contains { clip in
                let box = clip.text?.extent ?? .zero, half = box.height * clip.scale / 2, middle = height / 2 - clip.y
                return middle + half > height * 0.65 + 2 || middle - half < height * 0.14 - 2 || abs(clip.x) + box.width * clip.scale / 2 > size.width * 0.44
            } }, "A text sits where TikTok or Reels may cover it", "texts sit where TikTok or Reels may cover them")
        }

        // Repeated footage.
        let files = Dictionary(media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), least = seconds(0.3)
        // Only the numbers of the earlier shots per file: this runs on every edit, and looks at every pair.
        var seen: [UUID: [(end: Int, from: Int, to: Int)]] = [:]
        add(.warn, pictures.flatMap(\.clips).sorted { $0.start < $1.start }.filter { clip in
            guard let id = clip.mediaID, files[id]?.kind == .video else { return false }
            let from = clip.sourceIn, to = from + clip.sourceLength
            defer { seen[id, default: []].append((clip.end, from, to)) }
            return seen[id]?.contains { $0.end <= clip.start && min($0.to, to) - max($0.from, from) > least } ?? false
        }, "The same footage is used twice", "shots repeat footage that was shown before")

        // Loudness and true peak are set at export.
        add(.warn, loudBeds, "Music or ambience is too loud under the voice", "music or ambience clips are too loud under the voice")

        // Left behind.
        for track in tracks where !track.clips.isEmpty && (track.hidden || track.muted) {
            let state = track.hidden ? "hidden" : "muted"
            result.append(Finding(level: .warn, text: "A \(track.kind.rawValue) track with \(track.clips.count) clip\(track.clips.count == 1 ? "" : "s") is \(state)", frame: track.clips[0].start))
        }
        add(.warn, pictures.flatMap(\.clips).filter { clip in
            guard let media = clip.mediaID.flatMap({ files[$0] }), media.width > 0 else { return false }
            let kept = (clip.crop ?? Crop()).kept(of: CGRect(x: 0, y: 0, width: media.width, height: media.height))
            return min(ratio.size.width / kept.width, ratio.size.height / kept.height) * clip.stops.map(\.scale).max()! > 1.3
        }, "A picture is enlarged so much that it looks soft", "pictures are enlarged so much that they look soft")
        return result.sorted { ($0.level == .stop ? 0 : 1, $0.frame) < ($1.level == .stop ? 0 : 1, $1.frame) }
    }
}

extension Project {
    /// What a viewer sees as one shot. A plain split is no cut, a change of size, colour or effect is.
    func shots() -> [Range<Int>] {
        let layers = tracks.filter { $0.kind == .video && !$0.hidden }.map { $0.clips.filter { $0.visible && !$0.adjustment } }
        let edges = Set(layers.joined().flatMap { [$0.start, $0.end] }).sorted()
        var result: [(range: Range<Int>, clip: Clip)] = []
        for (from, to) in zip(edges, edges.dropFirst()) {
            guard let top = layers.lazy.compactMap({ $0.first { $0.start <= from && from < $0.end } }).first else { continue }
            if let last = result.last, last.range.upperBound == from {
                var before = last.clip
                let runsOn = before.mediaID == top.mediaID && before.speed == top.speed && abs(before.sourceIn + Int(Double(from - before.start) * before.speed) - top.sourceIn - Int(Double(from - top.start) * top.speed)) <= 1
                (before.id, before.start, before.duration, before.sourceIn, before.volume, before.fadeIn, before.fadeOut) = (top.id, top.start, top.duration, top.sourceIn, top.volume, top.fadeIn, top.fadeOut)
                // The parts of a split move carry on from each other.
                let (a, b) = (last.clip.moved(at: from - last.clip.start, rate), top.moved(at: from - top.start, rate))
                if (before.motion != nil) == (top.motion != nil), before.keys.isEmpty == top.keys.isEmpty, before.motion != nil || !top.keys.isEmpty, abs(a.scale - b.scale) + abs(a.rotation - b.rotation) + abs(a.opacity - b.opacity) < 0.001, abs(a.x - b.x) + abs(a.y - b.y) < 0.1 {
                    if let next = top.motion { before.motion?.into = next.into; before.motion?.seconds = next.seconds }
                    before.keys = top.keys
                }
                if before.colorKeys.map(\.grade) == top.colorKeys.map(\.grade), let a = before.colorKeys.first, let b = top.colorKeys.first,
                   abs(a.t - b.t - Double(top.start - last.clip.start) / rate.fps) * rate.fps < 0.5 { before.colorKeys = top.colorKeys }
                before.transition = top.transition
                if runsOn && before == top { result[result.count - 1].range = last.range.lowerBound..<to; continue }
            }
            result.append((from..<to, top))
        }
        return result.map(\.range)
    }

    /// Pace, captions and speech in numbers, without a judgement. `known` gives words that were heard before, in source seconds.
    func numbers(known: (Piece) -> [Word]?) -> [String] {
        func s(_ frames: Int) -> Double { rate.time(frames).seconds }
        func f(_ v: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", v) }
        let shots = shots(), total = s(duration)
        guard let longest = shots.max(by: { $0.count < $1.count }), total > 0 else { return [] }
        var lines = ["\(f(total)) s, \(shots.count) shot\(shots.count == 1 ? "" : "s"), average \(f(s(shots.map(\.count).reduce(0, +)) / Double(shots.count), 2)) s, "
            + "longest \(f(s(longest.count))) s at \(f(s(longest.lowerBound))), \(f(Double(shots.count - 1) / total * 60)) cuts per minute"]
        let step = total > 180 ? 60.0 : 15.0
        if total > step * 1.5 {
            let parts = stride(from: 0, to: total, by: step).map { at in shots.filter { at..<at + step ~= s($0.lowerBound) } }
            lines.append("Average shot per \(Int(step)) s: " + parts.map { $0.isEmpty ? "no cut" : f(s($0.map(\.count).reduce(0, +)) / Double($0.count)) }.joined(separator: ", "))
        }
        let captions = tracks.filter { !$0.hidden }.flatMap(\.clips).filter(\.caption).map(\.duration).reduce(0, +)
        if captions > 0 { lines.append("Captions are on screen \(Int((Double(captions) / Double(duration) * 100).rounded()))% of the time") }

        // Speech, as far as it was transcribed.
        var spoken: [Range<Double>] = [], other: [Range<Int>] = [], inside: [Double] = []
        for clip in tracks.filter({ !$0.muted }).flatMap(\.clips) where clip.volume > 0 {
            guard let piece = Captions.pieces([clip], in: self).first else { continue }
            guard let words = known(piece) else { other.append(clip.start..<clip.end); continue }
            func at(_ t: Double) -> Double { s(clip.start) + (t - piece.from) / clip.speed }
            spoken += words.map { at($0.start)..<max(at($0.end), at($0.start)) }
            // Only a word that runs over the edge by more than the error of its times counts.
            for (edge, frame) in [(piece.from, clip.start), (piece.from + piece.length, clip.end)] {
                var around = piece
                (around.from, around.length) = (max(0, edge - 1), 2)
                if let near = known(around), near.contains(where: { $0.start + 0.15 < edge && edge < $0.end - 0.15 }),
                   !tracks.flatMap(\.clips).contains(where: { $0.id != clip.id && $0.mediaID == clip.mediaID && (frame == clip.start ? $0.end == frame && abs($0.sourceIn + $0.sourceLength - clip.sourceIn) <= 1 : $0.start == frame && abs($0.sourceIn - clip.sourceIn - clip.sourceLength) <= 1) }) {
                    inside.append(s(frame))
                }
            }
        }
        if !spoken.isEmpty {
            var end = 0.0, silent: [Range<Double>] = []
            for word in spoken.sorted(by: { $0.lowerBound < $1.lowerBound }) + [total..<total] {
                if word.lowerBound - end >= 1, !other.contains(where: { s($0.lowerBound) <= end + 0.5 && s($0.upperBound) >= word.lowerBound - 0.5 }) { silent.append(end..<word.lowerBound) }
                end = max(end, word.upperBound)
            }
            if !silent.isEmpty { lines.append("No speech or other sound track for 1 s or more at: " + silent.prefix(12).map { "\(f($0.lowerBound))-\(f($0.upperBound))" }.joined(separator: ", ")) }
            if !inside.isEmpty { lines.append("Cuts that seem to be inside a word at: " + Set(inside).sorted().prefix(12).map { f($0, 2) }.joined(separator: ", ")) }
        }
        return lines
    }
}

/// The list of findings behind a toolbar button.
struct ChecksButton: View {
    let editor: Editor
    @State private var open = false

    var body: some View {
        let findings = editor.project.findings(), stops = findings.contains { $0.level == .stop }
        Button { open = true } label: {
            Image(systemName: "checklist").font(.system(size: 13)).frame(width: 30, height: 28).contentShape(.rect)
                .overlay(alignment: .topTrailing) {
                    if !findings.isEmpty {
                        Text("\(findings.count)").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.onAccent).padding(.horizontal, 4)
                            .background(stops ? Theme.warn : Theme.dim, in: .capsule).offset(x: 1, y: 2)
                    }
                }
        }
        .help("Check timeline").accessibilityLabel("Check timeline, \(findings.count) findings")
        .popover(isPresented: $open, arrowEdge: .top) {
            FindingList(editor: editor, findings: findings)
        }
    }
}

/// What the popover of the button shows. A click goes to the place.
struct FindingList: View {
    let editor: Editor
    let findings: [Finding]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if findings.isEmpty { Label("Nothing found", systemImage: "checkmark.circle").padding(8) }
            ForEach(editor.project.numbers(known: { Captioner.shared.known($0) }), id: \.self) { Text($0).foregroundStyle(Theme.dim).padding(.horizontal, 8).padding(.vertical, 2) }
            ForEach(findings) { finding in
                Button {
                    editor.preview.seek(finding.frame)
                    editor.selection = Set(finding.clips)
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: finding.level == .stop ? "exclamationmark.triangle.fill" : "info.circle").foregroundStyle(finding.level == .stop ? Theme.warn : Theme.dim)
                        Text(finding.text)
                        Spacer(minLength: 24)
                        Text(timecode(finding.frame, editor.project.rate)).monospacedDigit().foregroundStyle(Theme.dim)
                    }
                    .padding(8).contentShape(.rect)
                }
            }
        }
        .buttonStyle(.pointing).padding(8).frame(minWidth: 380)
    }
}

/// Asks before exporting a timeline with likely mistakes. True means go on.
@MainActor
func confirmExport(_ project: Project) -> Bool {
    let findings = project.findings()
    guard findings.contains(where: { $0.level == .stop }) else { return true }
    let alert = NSAlert()
    alert.messageText = "Check these before you export"
    alert.informativeText = findings.prefix(8).map { "\(timecode($0.frame, project.rate))  \($0.text)" }.joined(separator: "\n")
    alert.addButton(withTitle: "Go Back")
    alert.addButton(withTitle: "Export Anyway")
    return alert.runModal() == .alertSecondButtonReturn
}
