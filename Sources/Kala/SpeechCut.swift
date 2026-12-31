import SwiftUI

/// How loud the joined sound of some pieces is, in steps of 10 ms.
struct Envelope {
    static let step = 0.01
    let level: [Float]
    /// Decibels below which nobody speaks. nil when speech does not stand out, for example over loud music.
    let quiet: Float?

    init(_ samples: [Int16], rate: Double = 16000) {
        let size = Int(rate * Self.step)
        level = stride(from: 0, to: samples.count, by: size).map { at in
            let part = samples[at..<min(at + size, samples.count)]
            let power = part.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(part.count)
            return Float(10 * log10(max(power, 1)) - 90.3)
        }
        let sorted = level.sorted()
        guard sorted.count > 20 else { quiet = nil; return }
        // The loud part of the file is speech, however long its silences are.
        let speech = sorted[sorted.count - 1 - sorted.count / 200] - 8, floor = sorted[sorted.count / 20]
        let limit = max(floor + 6, speech - 30)
        quiet = limit < speech - 10 ? limit : nil
    }

    private func index(_ t: Double) -> Int { min(max(Int((t / Self.step).rounded()), 0), level.count) }

    /// Quiet stretches of at least 0.1 s. A click of up to 30 ms does not end one.
    func runs(_ from: Double, _ to: Double) -> [ClosedRange<Double>] {
        guard let quiet, to > from else { return [] }
        var result: [ClosedRange<Int>] = []
        for i in index(from)..<index(to) where level[i] < quiet {
            if let last = result.last, i - last.upperBound <= 4 { result[result.count - 1] = last.lowerBound...i } else { result.append(i...i) }
        }
        return result.filter { $0.count >= 10 }.map { Double($0.lowerBound) * Self.step...Double($0.upperBound + 1) * Self.step }
    }

    /// The quietest moment within 30 ms of `t` that is still between `low` and `high`.
    func quietest(_ t: Double, _ low: Double, _ high: Double, reach: Double = 0.03) -> Double {
        let from = index(max(t - reach, low)), to = index(min(t + reach, high))
        guard from < to, let best = (from..<to).min(by: { (level[$0], abs(Double($0) * Self.step - t)) < (level[$1], abs(Double($1) * Self.step - t)) }) else { return min(max(t, low), high) }
        return min(max(Double(best) * Self.step + Self.step / 2, low), high)
    }
}

/// What can be cut from some speech, and where exactly. Times are seconds in the joined sound of the pieces.
struct SpeechPlan {
    /// A repeated take or a sound without words. Someone has to decide whether it goes.
    struct Choice: Identifiable, Hashable {
        enum Kind { case retake, sound }
        var id: String
        var kind: Kind
        /// Seconds on the timeline.
        var start, end: Double
        var text: String
        /// What is said right after it: for a retake, the take that stays.
        var next: String
    }
    /// A word or a sound, from the moment it starts to be heard until it has faded.
    private struct Part {
        var word: Int?
        var piece: Int
        var on, off: Double
        var retake: String?
        var sound: String?
        var filler = false
    }

    let pieces: [Piece]
    let words: [Word]
    private(set) var choices: [Choice] = []
    private(set) var fillers: [String] = []
    private var parts: [Part] = []
    private let envelope: Envelope
    private let rate: FrameRate

    init(words: [Word], pieces: [Piece], envelope: Envelope, rate: FrameRate) {
        (self.words, self.pieces, self.envelope, self.rate) = (words, pieces, envelope, rate)
        for (p, piece) in pieces.enumerated() {
            let mine = words.indices.filter { words[$0].piece == p }
            guard !mine.isEmpty else { continue }
            let end = piece.at + piece.length
            var on = piece.at
            for n in 0...mine.count {
                let before = n > 0 ? words[mine[n - 1]] : nil, after = n < mine.count ? words[mine[n]] : nil
                let gap = Self.gap(before, after, from: piece.at, to: end, envelope)
                if n > 0 { parts.append(Part(word: mine[n - 1], piece: p, on: on, off: gap.off)) }
                parts += gap.sounds.map { Part(piece: p, on: $0.lowerBound, off: $0.upperBound) }
                on = gap.on
            }
        }
        let plain = words.map { Self.plain($0.text) }
        for i in parts.indices { if let w = parts[i].word, Self.hesitations.contains(plain[w]) { parts[i].filler = true; fillers.append(plain[w]) } }
        let spoken = words.indices.filter { !Self.hesitations.contains(plain[$0]) }
        for (n, range) in Self.retakes(spoken.map { plain[$0] }, spoken.map { words[$0].start }).enumerated() {
            let id = "r\(n + 1)", first = spoken[range.lowerBound], next = spoken[range.upperBound]
            for i in parts.indices { if let w = parts[i].word, w >= first, w < next { parts[i].retake = id } }
            choices.append(Choice(id: id, kind: .retake, start: seconds(words[first].start, words[first].piece), end: seconds(words[next - 1].end, words[next - 1].piece),
                                  text: said(first..<next), next: said(next..<min(next + range.count + 3, words.count))))
        }
        var n = 0
        for i in parts.indices where parts[i].word == nil {
            n += 1
            parts[i].sound = "s\(n)"
            let next = parts[i...].first { $0.word != nil }?.word
            choices.append(Choice(id: "s\(n)", kind: .sound, start: seconds(parts[i].on, parts[i].piece), end: seconds(parts[i].off, parts[i].piece),
                                  text: "", next: next.map { said($0..<min($0 + 4, words.count)) } ?? ""))
        }
        choices.sort { $0.start < $1.start }
    }

    private func said(_ range: Range<Int>) -> String { words[range].map(\.text).joined(separator: " ") }
    private func seconds(_ t: Double, _ p: Int) -> Double { rate.time(pieces[p].start).seconds + (t - pieces[p].at) / pieces[p].speed }

    // MARK: Finding

    /// Where the sound of one word ends and that of the next starts, and what is heard between them. Word times are up to
    /// 0.15 s off, so the sound decides. Without a clear silence both are one point, or a safe distance from the words.
    private static func gap(_ a: Word?, _ b: Word?, from: Double, to: Double, _ envelope: Envelope) -> (off: Double, on: Double, sounds: [ClosedRange<Double>]) {
        let low = a.map { ($0.start + $0.end) / 2 } ?? from, high = b.map { ($0.start + $0.end) / 2 } ?? to
        // A short silence can also be inside a word, before a "t" or "k".
        let runs = envelope.runs(low, high).filter { $0.upperBound > (a?.end ?? from) - 0.1 && $0.lowerBound < (b?.start ?? to) + 0.1 }
        if let first = runs.first, let last = runs.last {
            let sounds = zip(runs, runs.dropFirst()).map { $0.upperBound...$1.lowerBound }.filter { $0.upperBound - $0.lowerBound >= 0.12 }
            // Something is heard before the first silence or after the last one only at the ends of a piece.
            return (a == nil && first.lowerBound > from + 0.12 ? from : first.lowerBound, b == nil && last.upperBound < to - 0.12 ? to : last.upperBound,
                    a == nil && first.lowerBound > from + 0.12 ? [from...first.lowerBound] + sounds : b == nil && last.upperBound < to - 0.12 ? sounds + [last.upperBound...to] : sounds)
        }
        guard let a else { return (from, envelope.quiet == nil ? max(from, b!.start - 0.15) : from, []) }
        guard let b else { return (envelope.quiet == nil ? min(to, a.end + 0.15) : to, to, []) }
        if envelope.quiet == nil, b.start - a.end > 0.3 { return (a.end + 0.15, b.start - 0.15, []) }
        let point = envelope.quietest((a.end + b.start) / 2, low, high, reach: max(0.05, (b.start - a.end) / 2 + 0.05))
        return (point, point, [])
    }

    private static let hesitations: Set<String> = ["um", "umm", "uh", "uhm", "uhh", "er", "erm", "hm", "hmm", "mm", "mmm", "eh", "ehm", "em", "emm", "ee", "eee", "eeee", "anu", "ah", "aah"]
    static func plain(_ word: String) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Words that are said again right after, as when a sentence is started over. Each range ends where the next take starts.
    static func retakes(_ words: [String], _ times: [Double]) -> [Range<Int>] {
        var result: [Range<Int>] = [], i = 0
        while i + 3 < words.count {
            let hit = (i + 2...min(i + 40, words.count - 2)).first { j in
                guard words[i] == words[j], words[i + 1] == words[j + 1], times[j] - times[i] < 30 else { return false }
                let same = common(Array(words[i..<j]), Array(words[j..<min(2 * j - i, words.count)]))
                return same >= 3 && Double(same) >= 0.6 * Double(j - i)
            }
            if let hit { result.append(i..<hit); i = hit } else { i += 1 }
        }
        return result
    }

    /// Length of the longest common subsequence.
    private static func common(_ a: [String], _ b: [String]) -> Int {
        var row = Array(repeating: 0, count: b.count + 1)
        for x in a {
            var last = 0
            for (j, y) in b.enumerated() { (last, row[j + 1]) = (row[j + 1], x == y ? last + 1 : max(row[j + 1], row[j])) }
        }
        return row[b.count]
    }

    // MARK: Cutting

    /// Frames to take out of each clip, counted from its start. Pauses over 0.4 s shrink to `pause`; `drop` holds ids of `choices`.
    func holes(pause: Double, fillers: Bool, drop: Set<String>) -> [UUID: [Range<Int>]] {
        var result: [UUID: [Range<Int>]] = [:]
        // Sound takes longer to fade than to start.
        let after = max(pause * 0.6, 0.08), before = max(pause * 0.4, 0.05), limit = max(0.4, after + before + 0.1)
        for (p, piece) in pieces.enumerated() {
            let all = parts.filter { $0.piece == p }
            // A clip without speech is a picture, not a pause.
            guard !all.isEmpty else { continue }
            func goes(_ part: Part) -> Bool { (fillers && part.filler) || [part.retake, part.sound].contains { $0.map(drop.contains) ?? false } }
            let kept = all.filter { !goes($0) }, end = piece.at + piece.length
            var cuts: [ClosedRange<Double>] = []
            if kept.isEmpty { cuts = [piece.at...end] }
            else {
                for n in 0...kept.count {
                    let a = n > 0 ? kept[n - 1] : nil, b = n < kept.count ? kept[n] : nil
                    let low = a?.off ?? piece.at, high = b?.on ?? end
                    let gone = all.filter { goes($0) && $0.on >= low - 0.001 && $0.off <= high + 0.001 }
                    guard high - low > limit || !gone.isEmpty else { continue }
                    let from = a == nil ? piece.at : min(low + after, gone.first?.on ?? .infinity), to = b == nil ? end : max(high - before, gone.last?.off ?? 0)
                    let cut = (a == nil ? from : envelope.quietest(from, low, high), b == nil ? to : envelope.quietest(to, low, high))
                    if cut.1 - cut.0 > 0.05 { cuts.append(cut.0...cut.1) }
                }
            }
            result[piece.clip] = cuts.compactMap { cut in
                func frame(_ t: Double, _ rule: FloatingPointRoundingRule) -> Int { min(max(Int(((t - piece.at) / piece.speed * rate.fps).rounded(rule)), 0), piece.duration) }
                let from = frame(cut.lowerBound, .up), to = cut.upperBound >= end - 0.001 ? piece.duration : frame(cut.upperBound, .down)
                return to > from ? from..<to : nil
            }
        }
        return result.filter { !$0.value.isEmpty }
    }

    /// The part of one piece from the word at `from` to the word at `to`, with room to breathe and never inside a word.
    /// Times are source seconds. Without speech there the times stay as they are.
    func snug(_ from: Double, _ to: Double) -> (from: Double, to: Double) {
        let piece = pieces[0], move = piece.at - piece.from
        let spoken = parts.filter { part in part.word.map { (words[$0].start + words[$0].end) / 2 + 0.02 > from + move && (words[$0].start + words[$0].end) / 2 - 0.02 < to + move } ?? false }
        guard let first = spoken.first, let last = spoken.last, let a = parts.firstIndex(where: { $0.word == first.word }), let b = parts.firstIndex(where: { $0.word == last.word }) else { return (from, to) }
        let low = a > 0 ? parts[a - 1].off : piece.at, high = b + 1 < parts.count ? parts[b + 1].on : piece.at + piece.length
        return (envelope.quietest(max(first.on - 0.05, low), low, first.on) - move, envelope.quietest(min(last.off + 0.08, high), last.off, high) - move)
    }
}

extension Project {
    /// Takes frames out of clips and closes the gaps on their tracks. The first part keeps the id.
    /// Holes in a detached sound also go out of its picture, so both stay in step.
    mutating func cutOut(_ holes: [UUID: [Range<Int>]]) {
        var holes = holes, pairs: [(sound: UUID, picture: UUID)] = [], origin: [UUID: UUID] = [:]
        let pictures = tracks.filter { $0.kind == .video && !$0.locked }.flatMap(\.clips)
        for sound in tracks.flatMap(\.clips) where sound.audioOnly {
            guard let cuts = holes[sound.id] else { continue }
            for picture in pictures where picture.inStep(sound) {
                pairs.append((sound.id, picture.id))
                let move = sound.start - picture.start
                let mapped = cuts.map { ($0.lowerBound + move..<$0.upperBound + move).clamped(to: 0..<picture.duration) }.filter { !$0.isEmpty }
                // One picture can have two sounds, so holes are joined.
                var joined: [Range<Int>] = []
                for hole in ((holes[picture.id] ?? []) + mapped).sorted(by: { $0.lowerBound < $1.lowerBound }) {
                    if let last = joined.last, hole.lowerBound <= last.upperBound { joined[joined.count - 1] = last.lowerBound..<max(last.upperBound, hole.upperBound) } else { joined.append(hole) }
                }
                if !joined.isEmpty { holes[picture.id] = joined }
            }
        }
        for t in tracks.indices where !tracks[t].locked && tracks[t].clips.contains(where: { holes[$0.id] != nil }) {
            var result: [Clip] = [], shift = 0
            for clip in tracks[t].clips {
                var at = 0, kept: [Clip] = []
                for hole in (holes[clip.id] ?? []) + [clip.duration..<clip.duration] {
                    if hole.lowerBound > at {
                        var part = clip
                        if !kept.isEmpty { (part.id, part.transition) = (UUID(), nil) }
                        if holes[clip.id] != nil { part.motion = clip.motion(from: at, rate); part.shiftKeys(-at, rate) }
                        origin[part.id] = clip.id
                        part.start = clip.start + at - shift
                        part.duration = hole.lowerBound - at
                        part.sourceIn = clip.source(at: at)
                        (part.fadeIn, part.fadeOut) = (0, 0)
                        kept.append(part)
                    }
                    shift += hole.count
                    at = hole.upperBound
                }
                if !kept.isEmpty { (kept[0].fadeIn, kept[kept.count - 1].fadeOut) = (clip.fadeIn, clip.fadeOut) }
                result += kept
            }
            tracks[t].clips = result
        }
        // A sound that reaches beyond its picture lost more than the picture did, so its place comes from the picture.
        let parts = tracks.filter { $0.kind == .video }.flatMap(\.clips)
        for t in tracks.indices where tracks[t].kind == .audio {
            for c in tracks[t].clips.indices where tracks[t].clips[c].audioOnly {
                let sound = tracks[t].clips[c]
                func shared(_ p: Clip) -> Int { min(p.sourceIn + p.sourceLength, sound.sourceIn + sound.sourceLength) - max(p.sourceIn, sound.sourceIn) }
                let mine = parts.filter { p in pairs.contains { $0.sound == origin[sound.id] && $0.picture == origin[p.id] ?? p.id } && shared(p) > 0 }
                guard let picture = mine.max(by: { shared($0) < shared($1) }) else { continue }
                tracks[t].clips[c].start = max(0, picture.start + Int((Double(sound.sourceIn - picture.sourceIn) / sound.speed).rounded()))
            }
        }
        normalize()
    }
}

/// Shows what would go before anything is cut.
struct SpeechCutSheet: View {
    let editor: Editor
    let plan: SpeechPlan
    @Environment(\.dismiss) private var dismiss
    @State private var pause = 0.2
    @State private var fillers = true
    @State private var drop: Set<String> = []

    var body: some View {
        let holes = plan.holes(pause: pause, fillers: fillers, drop: drop)
        let frames = holes.values.joined().map(\.count).reduce(0, +)
        VStack(alignment: .leading, spacing: 14) {
            Text("Tighten speech").font(.headline)
            HStack {
                Text("Pauses become")
                Slider(value: $pause, in: 0.13...0.6).accessibilityLabel("Pause length")
                Text(String(format: "%.2f s", pause)).monospacedDigit()
            }
            Toggle(plan.fillers.isEmpty ? "No filler words were heard" : "Remove \(plan.fillers.count) filler word\(plan.fillers.count == 1 ? "" : "s"): \(Set(plan.fillers).sorted().joined(separator: ", "))", isOn: $fillers).disabled(plan.fillers.isEmpty)
            if !plan.choices.isEmpty {
                Text("Choose what else goes").fontWeight(.semibold)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(plan.choices) { choice in
                            Toggle(isOn: Binding(get: { drop.contains(choice.id) }, set: { if $0 { drop.insert(choice.id) } else { drop.remove(choice.id) } })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(choice.kind == .retake ? "Said again: \"\(choice.text)\"" : String(format: "Sound without words, %.1f s", choice.end - choice.start))
                                    Text(choice.next.isEmpty ? "" : "Then: \"\(choice.next)\"").foregroundStyle(Theme.dim)
                                }
                            }
                            .contextMenu { Button("Go There") { go(choice) } }
                            .onTapGesture(count: 2) { go(choice) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)
            }
            HStack {
                Text(frames == 0 ? "Nothing to cut" : String(format: "Cuts: %d, %.1f s shorter", holes.values.map(\.count).reduce(0, +), editor.project.rate.time(frames).seconds)).monospacedDigit().foregroundStyle(Theme.dim)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.quiet)
                Button("Cut") { editor.edit { $0.cutOut(holes) }; dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.main).disabled(frames == 0)
            }
        }
        .padding(20).frame(width: 460)
    }

    private func go(_ choice: SpeechPlan.Choice) { editor.preview.seek(editor.project.rate.frame(choice.start)) }
}
