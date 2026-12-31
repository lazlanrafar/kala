import AppKit
import AVFoundation
import CryptoKit

/// A spoken word. Times are seconds in the joined audio of all pieces.
struct Word: Hashable {
    var text: String
    var start, end: Double
    var piece = 0
}

/// One timeline clip whose sound is transcribed.
struct Piece: Hashable {
    var clip: UUID
    var url: URL
    /// Source seconds.
    var from, length: Double
    /// Where it starts in the joined audio, in seconds.
    var at = 0.0
    var start, duration: Int
    var speed: Double
    /// Plays on from the piece before it without a jump, as after a plain split.
    var joined = false
}

/// The steps between a timeline and its captions, without files or processes.
enum Captions {
    /// Silence put between pieces that do not belong together.
    static let gap = 0.4

    static func pieces(_ clips: [Clip], in project: Project) -> [Piece] {
        let rate = project.rate
        var result: [Piece] = []
        for clip in clips.sorted(by: { $0.start < $1.start }) {
            guard let media = project.media(clip.mediaID), media.hasAudio, !clip.frozen else { continue }
            var next = Piece(clip: clip.id, url: media.url, from: rate.time(clip.sourceIn).seconds, length: rate.time(clip.sourceLength).seconds,
                             start: clip.start, duration: clip.duration, speed: clip.speed)
            if let last = result.last {
                next.joined = last.url == next.url && last.speed == next.speed && last.start + last.duration == next.start
                    && abs(last.from + last.length - next.from) < 0.001
                next.at = last.at + last.length + (next.joined ? 0 : gap)
            }
            result.append(next)
        }
        return result
    }

    /// Reads whisper's full JSON. Its own word times drift by up to a second. The DTW time of a token is steady:
    /// measured on speech with known word times it lies about 0.25 s after the word starts and 0.1 s before it ends.
    static func words(_ json: Data) throws -> [Word] {
        struct Output: Decodable {
            struct Segment: Decodable { let text: String; let tokens: [Token] }
            struct Token: Decodable { let text: String; let offsets: Offsets; let t_dtw: Int }
            struct Offsets: Decodable { let from, to: Int }
            let transcription: [Segment]
        }
        // A token can end in the middle of a character, which is not valid UTF-8.
        let output = try JSONDecoder().decode(Output.self, from: Data(String(decoding: json, as: UTF8.self).utf8))
        var words: [Word] = []
        for segment in output.transcription {
            // Sounds, not speech: [Music], (tertawa), ♪.
            let text = segment.text.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text.wholeMatch(of: #/[\[(*♪].*[\])*♪]|♪/#) != nil { continue }
            var fresh = true
            for token in segment.tokens where !token.text.hasPrefix("[_") {
                let spoken = token.text.contains { $0.isLetter || $0.isNumber }
                let start = token.t_dtw < 0 ? Double(token.offsets.from) / 1000 : Double(token.t_dtw) / 100 - 0.25
                let end = token.t_dtw < 0 ? Double(token.offsets.to) / 1000 : Double(token.t_dtw) / 100 + 0.1
                if fresh || token.text.hasPrefix(" "), spoken || words.isEmpty {
                    let begin = max(start, words.last?.end ?? 0)
                    words.append(Word(text: token.text.trimmingCharacters(in: .whitespaces), start: begin, end: max(end, begin + 0.05)))
                } else {
                    words[words.count - 1].text += token.text
                    if spoken { words[words.count - 1].end = max(end, words[words.count - 1].end) }
                }
                fresh = false
            }
        }
        return words.filter { $0.text.contains { $0.isLetter || $0.isNumber } }
    }

    /// The audio whisper hears holds only the speech, with `gap` between spans. This moves word times back to the joined audio
    /// and finds the piece of each word.
    static func place(_ words: [Word], spans: [ClosedRange<Double>], pieces: [Piece]) -> [Word] {
        var heard: [(start: Double, span: ClosedRange<Double>)] = [], at = 0.0
        for span in spans {
            heard.append((at, span))
            at += span.upperBound - span.lowerBound + gap
        }
        return words.compactMap { word in
            let middle = (word.start + word.end) / 2
            guard let hit = heard.last(where: { $0.start - gap / 2 <= middle }) else { return nil }
            func back(_ t: Double) -> Double { min(max(t - hit.start + hit.span.lowerBound, hit.span.lowerBound), hit.span.upperBound) }
            var word = word
            (word.start, word.end) = (back(word.start), back(word.end))
            guard word.end > word.start, let p = pieces.lastIndex(where: { $0.at <= (word.start + word.end) / 2 }) else { return nil }
            word.piece = p
            word.start = max(word.start, pieces[p].at)
            word.end = min(word.end, pieces[p].at + pieces[p].length)
            return word.end > word.start ? word : nil
        }
    }

    /// Groups words into short phrases of at most `limit`, split at pauses, punctuation and cuts.
    static func phrases(_ words: [Word], pieces: [Piece], limit: Int) -> [[Word]] {
        var runs: [[Word]] = []
        for word in words {
            if let last = runs.last?.last {
                let cut = last.piece < word.piece && pieces[last.piece + 1...word.piece].contains { !$0.joined }
                let sentence = last.text.last.map { ".?!…".contains($0) } ?? false
                let comma = last.text.last.map { ",;:".contains($0) } ?? false
                if !cut, !sentence, word.start - last.end < 0.5, !(comma && runs.last!.count > 1) {
                    runs[runs.count - 1].append(word)
                    continue
                }
            }
            runs.append([word])
        }
        return runs.flatMap { split($0, limit) }
    }

    /// Splits a run where a reader expects it: evenly, before a joining word, after a breath, and never after a word that
    /// belongs to the next one, such as "di" or "the".
    private static func split(_ run: [Word], _ limit: Int) -> [[Word]] {
        guard run.count > limit else { return [run] }
        let plain = run.map { SpeechPlan.plain($0.text) }, ideal = Double(run.count) / Double((run.count + limit - 1) / limit)
        /// The best way to split everything before word n: its cost, and where the last part starts.
        var best = [(cost: 0.0, from: 0)]
        for end in 1...run.count {
            best.append((max(0, end - limit)..<end).map { from -> (cost: Double, from: Int) in
                let off = Double(end - from) - ideal
                var cost = best[from].cost + off * off + 1
                if end < run.count {
                    if leading.contains(plain[end - 1]) || ["'s", "’s"].contains(where: run[end - 1].text.hasSuffix) { cost += 12 }
                    if joining.contains(plain[end]) { cost -= 1.5 }
                    cost -= min(max(run[end].start - run[end - 1].end, 0) * 6, 2)
                }
                return (cost, from)
            }.min { $0.cost < $1.cost - 1e-9 }!)
        }
        var parts: [[Word]] = [], end = run.count
        while end > 0 { parts.insert(Array(run[best[end].from..<end]), at: 0); end = best[end].from }
        return parts
    }

    /// Words that need the next one, in Indonesian and English.
    private static let leading: Set<String> = ["di", "ke", "dari", "yang", "dan", "atau", "tapi", "untuk", "dengan", "pada", "dalam", "oleh", "tentang", "karena", "kalau", "jika", "bahwa", "agar",
        "supaya", "sebagai", "seperti", "tanpa", "antara", "para", "si", "sang", "seorang", "sebuah", "suatu", "setiap", "semua", "tidak", "nggak", "gak", "bukan", "belum", "jangan", "akan", "sedang",
        "lagi", "sudah", "udah", "telah", "bisa", "harus", "mau", "sangat", "lebih", "paling", "terlalu",
        "a", "an", "the", "of", "to", "in", "on", "at", "for", "with", "from", "by", "into", "and", "or", "but", "if", "that", "because", "than", "as", "my", "your", "his", "her", "our", "their", "its",
        "this", "these", "those", "is", "are", "was", "were", "am", "be", "been", "im", "youre", "theyre", "were", "not", "dont", "i", "he", "she", "we", "they", "will", "would", "can", "could", "should",
        "have", "has", "had", "very", "so", "too", "no", "every", "some"]
    private static let joining: Set<String> = ["dan", "atau", "tapi", "tetapi", "karena", "kalau", "yang", "supaya", "agar", "untuk", "lalu", "terus", "jadi", "sambil",
        "and", "or", "but", "because", "so", "if", "when", "which", "who", "that", "then", "while"]

    static func clips(_ phrases: [[Word]], pieces: [Piece], style: CaptionStyle, in project: Project) -> [Clip] {
        /// In timeline frames, not rounded.
        func place(_ t: Double, _ p: Piece) -> Double { Double(p.start) + min(max((t - p.at) / p.speed * project.rate.fps, 0), Double(p.duration)) }
        func frame(_ t: Double, _ p: Piece) -> Int { Int(place(t, p).rounded()) }
        var result: [Clip] = [], lastPiece = 0
        for phrase in phrases {
            let first = phrase[0], last = phrase[phrase.count - 1]
            var text = phrase.map(\.text)
            while let end = text[text.count - 1].last, ",;:".contains(end) { text[text.count - 1].removeLast() }
            var clip = style.clip(text, on: project.ratio.size)
            clip.start = max(frame(first.start, pieces[first.piece]), result.last?.end ?? 0)
            clip.duration = max(1, frame(last.end, pieces[last.piece]) - clip.start)
            clip.wordTimes = (zip(phrase, text).flatMap { word, text in
                // A loose dash or number can hang on a word.
                let parts = text.split(whereSeparator: \.isWhitespace).count
                return (0..<parts).map { place(word.start + (word.end - word.start) * Double($0) / Double(parts), pieces[word.piece]) }
            } + [place(last.end, pieces[last.piece])]).map { ($0 - Double(clip.start)) / project.rate.fps }
            // A short gap only flickers, except at a cut, and a caption needs 0.8 s to be read.
            if let before = result.last, clip.start > before.end {
                let free = lastPiece == first.piece ? clip.start : min(clip.start, pieces[lastPiece].start + pieces[lastPiece].duration)
                if lastPiece == first.piece, Double(clip.start - before.end) <= project.rate.fps / 2 { result[result.count - 1].duration = clip.start - before.start }
                else { result[result.count - 1].duration = max(before.duration, min(free - before.start, Int(project.rate.fps * 0.8))) }
            }
            result.append(clip)
            lastPiece = last.piece
        }
        if let end = result.last {
            let free = pieces[lastPiece].start + pieces[lastPiece].duration - end.start
            result[result.count - 1].duration = max(end.duration, min(free, Int(project.rate.fps * 0.8)))
        }
        return result
    }
}

struct CaptionStyle: Identifiable {
    let name: String
    /// Sizes are for a canvas whose short side is 1080.
    var text: TextStyle
    var id: String { name }

    static let all = [
        CaptionStyle(name: "TechJoyce style", text: TextStyle(string: "so much fun", font: "Dosis-Bold", size: 88, outline: 0.07)),
        CaptionStyle(name: "Second speaker", text: TextStyle(string: "wait, what?", font: "Dosis-Bold", size: 88, color: "#4FC3F7", outline: 0.07)),
        CaptionStyle(name: "Small subtitle", text: TextStyle(string: "but how?", font: "Helvetica", size: 36)),
        CaptionStyle(name: "Handwritten", text: TextStyle(string: "tapi... gimana?", font: "ReenieBeanie", size: 92, color: "#F2D64B")),
    ]

    /// A caption low in the picture, on two lines when it is too wide for one, and smaller when it is still too wide.
    func clip(_ words: [String], on canvas: CGSize) -> Clip {
        var style = text
        style.size = (text.size * min(canvas.width, canvas.height) / 1080).rounded()
        style.string = words.joined(separator: " ")
        func width() -> Double { style.extent.width }
        // TikTok's buttons need 120 of 1080 pixels at each side of a vertical video.
        let room = canvas.width * (canvas.height > canvas.width ? 0.777 : 0.92)
        if width() > room, words.count > 1 {
            let half = (words.count + 1) / 2
            style.string = words[..<half].joined(separator: " ") + "\n" + words[half...].joined(separator: " ")
        }
        let scale = min(1, room / max(width(), 1))
        // TikTok and Reels cover the bottom third of a vertical video.
        let y = canvas.height > canvas.width ? -0.15 * canvas.height + style.extent.height * scale / 2 : -0.34 * canvas.height
        return Clip(text: style, scale: scale, y: y.rounded(), caption: true)
    }
}

extension Project {
    /// Swaps automatic captions for new ones on a track of their own. `ranges` limits which old ones go; nil means all.
    mutating func replaceCaptions(in ranges: [Range<Int>]? = nil, with clips: [Clip]) throws {
        func old(_ clip: Clip) -> Bool {
            clip.caption && ranges.map { $0.contains { $0.overlaps(clip.start..<clip.end) } } ?? true
        }
        guard !tracks.contains(where: { $0.locked && $0.clips.contains(where: old) }) else {
            throw EngineError("The caption track is locked. Unlock it, then try again.")
        }
        let home = tracks.first { $0.kind == .text && !$0.locked && !$0.clips.isEmpty && $0.clips.allSatisfy(\.caption) }?.id
        for t in tracks.indices { tracks[t].clips.removeAll(where: old) }
        let t = tracks.firstIndex { $0.id == home } ?? { tracks.insert(Track(kind: .text), at: 0); return 0 }()
        tracks[t].hidden = false
        tracks[t].clips += clips
        normalize()
    }
}

extension Clip {
    /// Whether both show or play the same moment of the same file at the same time, as a picture and its detached sound do.
    func inStep(_ other: Clip) -> Bool {
        mediaID != nil && mediaID == other.mediaID && speed == other.speed && start < other.end && other.start < end
            && abs(Double(start - other.start) - Double(sourceIn - other.sourceIn) / speed) <= (speed == 1 ? 0 : 1)
    }
}

/// Subtitle files. Styles are not part of the format.
enum SRT {
    static func text(_ project: Project) -> String {
        func time(_ frame: Int) -> String {
            let ms = Int((project.rate.time(frame).seconds * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
        }
        let captions = project.tracks.filter { !$0.hidden }.flatMap(\.clips).filter(\.caption).sorted { $0.start < $1.start }
        return captions.enumerated().map { "\($0 + 1)\n\(time($1.start)) --> \(time($1.end))\n\($1.text?.string ?? "")\n" }.joined(separator: "\n")
    }

    static func clips(_ file: String, style: CaptionStyle, in project: Project) throws -> [Clip] {
        let lines = file.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var result: [Clip] = [], open: (Int, Int)?, words: [String] = []
        func close() {
            defer { (open, words) = (nil, []) }
            guard let (from, to) = open, to > from, !words.isEmpty else { return }
            var clip = style.clip(words, on: project.ratio.size)
            (clip.start, clip.duration) = (from, to - from)
            result.append(clip)
        }
        for line in lines {
            if let t = line.firstMatch(of: #/(\d+):(\d\d):(\d\d)[,.](\d{1,3})\s*-->\s*(\d+):(\d\d):(\d\d)[,.](\d{1,3})/#) {
                close()
                func frame(_ h: Substring, _ m: Substring, _ s: Substring, _ f: Substring) -> Int {
                    Int(((Double(h)! * 3600 + Double(m)! * 60 + Double(s)! + Double("0." + f)!) * project.rate.fps).rounded())
                }
                open = (frame(t.1, t.2, t.3, t.4), frame(t.5, t.6, t.7, t.8))
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty { close() }
            else if open != nil { words += line.replacing(#/<[^>]*>|\{\\[^}]*\}/#, with: "").split(separator: " ").map(String.init) }
        }
        close()
        guard !result.isEmpty else { throw EngineError("This file holds no subtitles that can be read.") }
        return result
    }
}

/// Turns speech into captions with whisper.cpp. Everything runs on this Mac; only the model is downloaded, once.
@MainActor @Observable
final class Captioner {
    static let shared = Captioner(folder: ProjectStore.root.appending(path: "models"))

    struct File { let url: URL; let bytes: Int; let sha256: String }
    nonisolated static let files = [
        File(url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin")!,
             bytes: 574_041_195, sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
        File(url: URL(string: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin")!,
             bytes: 885_098, sha256: "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987"),
    ]

    enum Phase: Equatable { case idle, downloading(Double), working(String, Double?) }
    private(set) var phase = Phase.idle
    /// What went wrong last, for the user.
    private(set) var problem: String?
    private(set) var result: String?
    private(set) var ready = false
    /// Captions as they were made. One that differs now, or is unknown after a restart, may hold the user's own changes.
    @ObservationIgnored private var made: [UUID: Clip] = [:]
    /// What was heard per file, in source seconds.
    /// shortcut: by path only and gone after a restart, keep it on disk with the file date if long footage is reopened often
    private struct Heard { var language: String; var from, to: Double; var words: [Word] }
    @ObservationIgnored private var heard: [String: [Heard]] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let files: [File]

    init(folder: URL, files: [File] = Captioner.files) {
        (self.folder, self.files) = (folder, files)
        check()
    }

    private func place(_ file: File) -> URL { folder.appending(path: file.url.lastPathComponent) }

    private func check() {
        ready = files.allSatisfy { (try? place($0).resourceValues(forKeys: [.fileSizeKey]).fileSize) == $0.bytes }
    }

    static var installed: Bool { tool("whisper-cli") != nil && tool("whisper-vad-speech-segments") != nil }

    /// An app opened from Finder has no Homebrew in its PATH.
    nonisolated private static func tool(_ name: String) -> URL? {
        ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(filePath: $0).appending(path: name) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func cancel() { task?.cancel() }

    /// Runs one job at a time and reports how it ended.
    @discardableResult
    private func start(_ first: Phase, _ job: @escaping @MainActor () async throws -> String?) -> Task<Void, Never>? {
        guard task == nil else { return nil }
        (phase, problem, result) = (first, nil, nil)
        task = Task {
            do { result = try await job() } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            (phase, task) = (.idle, nil)
            check()
        }
        return task
    }

    // MARK: Model

    /// shortcut: a cancelled download starts over, keep resume data if that hurts
    @discardableResult
    func download() -> Task<Void, Never>? {
        start(.downloading(0)) { [self] in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let total = Double(files.map(\.bytes).reduce(0, +))
            var done = 0.0
            for file in files {
                let before = done
                let meter = Meter { part in Task { @MainActor in if self.task != nil { self.phase = .downloading((before + part * Double(file.bytes)) / total) } } }
                let (temporary, response) = try await URLSession.shared.download(from: file.url, delegate: meter)
                defer { try? FileManager.default.removeItem(at: temporary) }
                if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw EngineError("The download failed (server answer \(status)). Try again later.") }
                guard try await Self.sha256(temporary) == file.sha256 else { throw EngineError("The downloaded file is damaged. Nothing was installed. Try again.") }
                try? FileManager.default.removeItem(at: place(file))
                try FileManager.default.moveItem(at: temporary, to: place(file))
                done += Double(file.bytes)
            }
            return nil
        }
    }

    private final class Meter: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let report: @Sendable (Double) -> Void
        var watch: NSKeyValueObservation?
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            watch = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted) }
        }
    }

    nonisolated private static func sha256(_ url: URL) async throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let part = try file.read(upToCount: 1 << 23), !part.isEmpty {
            try Task.checkCancellation()
            hash.update(data: part)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Captions

    /// The clips whose speech is transcribed: the selected ones, or the audible main track.
    static func sources(_ editor: Editor, selected: Bool) -> [Clip] {
        let project = editor.project, main = project.tracks[project.mainIndex]
        let detached = project.tracks.filter { $0.kind == .audio && !$0.muted }.flatMap(\.clips).filter { $0.audioOnly && $0.volume > 0 }
        var clips = selected ? project.tracks.flatMap(\.clips).filter { editor.selection.contains($0.id) } : main.muted ? [] : main.clips.filter { $0.volume > 0 }
        // The words of a silent picture are in its detached sound. The words of one that is heard are not counted twice.
        let heard = clips.filter { !$0.audioOnly && $0.volume > 0 }, silent = clips.filter { !$0.audioOnly && $0.volume == 0 }
        let sounds = selected ? detached.filter { s in clips.contains(s) || silent.contains(where: s.inStep) } : detached
        clips.removeAll { clip in clip.audioOnly || silent.contains(clip) && detached.contains(where: clip.inStep) }
        clips += sounds.filter { s in !heard.contains(where: s.inStep) }
        return clips.filter { project.media($0.mediaID)?.hasAudio == true }.sorted { $0.start < $1.start }
    }

    private static func ranges(_ clips: [Clip], selected: Bool) -> [Range<Int>]? { selected ? clips.map { $0.start..<$0.end } : nil }

    /// Captions that `generate` would replace although the user may have changed them.
    func edited(_ editor: Editor, selected: Bool) -> Int {
        let ranges = Self.ranges(Self.sources(editor, selected: selected), selected: selected)
        return editor.project.tracks.flatMap(\.clips).filter { clip in
            clip.caption && made[clip.id] != clip && ranges.map { $0.contains { $0.overlaps(clip.start..<clip.end) } } ?? true
        }.count
    }

    /// New captions for the clips, and the ranges they replace. nil when the project was closed meanwhile.
    func captions(_ editor: Editor, selected: Bool, language: String, style: CaptionStyle, limit: Int,
                  report: @escaping @Sendable (String, Double?) -> Void = { _, _ in }) async throws -> (clips: [Clip], ranges: [Range<Int>]?)? {
        let clips = Self.sources(editor, selected: selected), opened = editor.file
        let pieces = Captions.pieces(clips, in: editor.project)
        guard !pieces.isEmpty else { throw EngineError("There is no clip with sound to listen to.") }
        let words = try await listen(pieces, language: language, report: report)
        // The clips may have moved while whisper was listening. A moved clip is fine, a changed one is not.
        let now = Captions.pieces(clips.compactMap { editor.project.clip($0.id) }, in: editor.project)
        guard editor.file == opened else { return nil }
        guard now.map({ [$0.from, $0.length, $0.at, $0.speed] }) == pieces.map({ [$0.from, $0.length, $0.at, $0.speed] }), now.map(\.clip) == pieces.map(\.clip) else {
            throw EngineError("The clips were changed while the app was listening. Generate the captions again.")
        }
        // Every caption is drawn once to measure it, which takes seconds for a long talk.
        let project = editor.project
        let captions = try await Task.detached { Captions.clips(Captions.phrases(words, pieces: now, limit: limit), pieces: now, style: style, in: project) }.cancellable()
        guard editor.file == opened else { return nil }
        guard !captions.isEmpty else { throw EngineError("No speech was found. The project is unchanged.") }
        return (captions, Self.ranges(clips.compactMap { editor.project.clip($0.id) }, selected: selected))
    }

    /// The words spoken in `pieces`. The last results are kept, so asking twice costs nothing.
    func listen(_ pieces: [Piece], language: String, report: @escaping @Sendable (String, Double?) -> Void = { _, _ in }) async throws -> [Word] {
        let known = pieces.compactMap { self.known($0, language == "auto" ? nil : language) }
        if known.count == pieces.count {
            return known.enumerated().flatMap { p, words in
                words.map { word in
                    var word = word
                    (word.start, word.end, word.piece) = (word.start - pieces[p].from + pieces[p].at, word.end - pieces[p].from + pieces[p].at, p)
                    return word
                }
            }
        }
        let model = place(files[0]), voice = place(files[1])
        guard [model, voice].allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            throw EngineError("The speech model is not installed. The user can download it in the Captions tab.")
        }
        let words = try await Task.detached { try await Self.transcribe(pieces, language: language, model: model, voice: voice, report: report) }.cancellable()
        for (p, piece) in pieces.enumerated() {
            let source = words.filter { $0.piece == p }.map { word in
                var word = word
                (word.start, word.end) = (word.start - piece.at + piece.from, word.end - piece.at + piece.from)
                return word
            }
            heard[piece.url.path, default: []].append(Heard(language: language, from: piece.from, to: piece.from + piece.length, words: source))
        }
        return words
    }

    /// Words of a source range that was listened to before, in source seconds. nil when it was not. No language takes any.
    func known(_ piece: Piece, _ language: String? = nil) -> [Word]? {
        let from = piece.from, to = piece.from + piece.length
        guard let hit = heard[piece.url.path]?.last(where: { (language == nil || $0.language == language) && $0.from <= from + 0.05 && $0.to >= to - 0.05 }) else { return nil }
        return hit.words.filter { from...to ~= ($0.start + $0.end) / 2 }.map { word in
            var word = word
            (word.start, word.end) = (max(word.start, from), min(word.end, to))
            return word
        }
    }

    /// What can be cut from the speech of some clips.
    func plan(_ pieces: [Piece], language: String, rate: FrameRate, report: @escaping @Sendable (String, Double?) -> Void = { _, _ in }) async throws -> SpeechPlan {
        guard !pieces.isEmpty else { throw EngineError("There is no clip with sound to listen to.") }
        let words = try await listen(pieces, language: language, report: report)
        guard !words.isEmpty else { throw EngineError("No speech was found. The project is unchanged.") }
        return try await Task.detached { SpeechPlan(words: words, pieces: pieces, envelope: Envelope(try await Self.samples(pieces)), rate: rate) }.cancellable()
    }

    /// Finds what the user may want to cut and hands it over for a decision.
    @discardableResult
    func tighten(_ editor: Editor, selected: Bool, language: String, show: @escaping @MainActor (SpeechPlan) -> Void) -> Task<Void, Never>? {
        start(.working("Reading audio", nil)) { [self] in
            let pieces = Captions.pieces(Self.sources(editor, selected: selected), in: editor.project), opened = editor.file
            let plan = try await plan(pieces, language: language, rate: editor.project.rate) { step, part in
                Task { @MainActor in if self.task != nil { self.phase = .working(step, part) } }
            }
            guard editor.file == opened else { return nil }
            guard pieces == Captions.pieces(pieces.compactMap { editor.project.clip($0.clip) }, in: editor.project) else {
                throw EngineError("The clips were changed while the app was listening. Try again.")
            }
            show(plan)
            return nil
        }
    }

    func remember(_ captions: [Clip], _ editor: Editor) { for clip in captions { made[clip.id] = editor.project.clip(clip.id) } }

    /// `language` is a whisper code, or "auto".
    @discardableResult
    func generate(_ editor: Editor, selected: Bool, language: String, style: CaptionStyle, limit: Int) -> Task<Void, Never>? {
        start(.working("Reading audio", nil)) { [self] in
            guard let (captions, ranges) = try await captions(editor, selected: selected, language: language, style: style, limit: limit, report: { step, part in
                Task { @MainActor in if self.task != nil { self.phase = .working(step, part) } }
            }) else { return nil }
            var failure: (any Error)?
            editor.edit { p in do { try p.replaceCaptions(in: ranges, with: captions) } catch { failure = error } }
            if let failure { throw failure }
            remember(captions, editor)
            return "Added \(captions.count) captions. Check them: speech recognition makes mistakes."
        }
    }

    /// Gives all captions another look without listening again.
    @discardableResult
    func restyle(_ editor: Editor, _ style: CaptionStyle) -> Task<Void, Never>? {
        start(.working("Applying the style", nil)) { [self] in
            let project = editor.project, opened = editor.file, captions = project.tracks.flatMap(\.clips).filter(\.caption)
            // Every caption is drawn once to measure it, which takes seconds for a long talk.
            let new = await Task.detached {
                captions.map { old in
                    let words = old.text!.string.split(whereSeparator: \.isWhitespace).map(String.init)
                    return words.isEmpty ? old : style.clip(words, on: project.ratio.size)
                }
            }.value
            guard editor.file == opened else { return nil }
            // A caption the user has changed meanwhile stays as it is.
            let same = zip(captions, new).filter { old, _ in editor.project.clip(old.id)?.text == old.text }
            editor.edit { p in for (old, new) in same { p.update(old.id) { ($0.text, $0.scale, $0.x, $0.y) = (new.text, new.scale, new.x, new.y) } } }
            for (old, _) in same where made[old.id] == old { made[old.id] = editor.project.clip(old.id) }
            return nil
        }
    }

    // MARK: Whisper

    nonisolated private static func transcribe(_ pieces: [Piece], language: String, model: URL, voice: URL,
                                               report: @escaping @Sendable (String, Double?) -> Void) async throws -> [Word] {
        guard let whisper = tool("whisper-cli"), let detector = tool("whisper-vad-speech-segments") else { throw EngineError("whisper-cli is not installed.") }
        let folder = FileManager.default.temporaryDirectory.appending(path: "captions-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let samples = try await Self.samples(pieces), all = folder.appending(path: "all.wav"), speech = folder.appending(path: "speech.wav")
        try wave(samples).write(to: all)
        report("Finding speech", nil)
        // Whisper makes words up in silence and noise, so it only gets the speech.
        let found = try await run(detector, ["-f", all.path, "-vm", voice.path, "-vp", "80", "-np"], output: folder.appending(path: "voice.txt")) { _ in }
        let spans = String(decoding: found, as: UTF8.self).matches(of: #/start = ([\d.]+), end = ([\d.]+)/#).compactMap { match -> ClosedRange<Double>? in
            guard let from = Double(match.1), let to = Double(match.2), to > from else { return nil }
            return from / 100...min(to / 100, Double(samples.count) / rate)
        }
        guard !spans.isEmpty else { return [] }
        var heard: [Int16] = []
        for span in spans {
            heard += samples[Int(span.lowerBound * rate)..<Int(span.upperBound * rate)]
            heard += [Int16](repeating: 0, count: Int(Captions.gap * rate))
        }
        try wave(heard).write(to: speech)
        report("Transcribing", 0)
        // --dtw is silently ignored while flash attention is on, hence -nfa.
        _ = try await run(whisper, ["-m", model.path, "-f", speech.path, "-l", language, "-ojf", "-of", folder.appending(path: "words").path,
                                    "-pp", "-sns", "-nfa", "-dtw", "large.v3.turbo"], output: folder.appending(path: "log.txt")) { line in
            if let match = line.firstMatch(of: #/progress =\s*(\d+)%/#), let part = Double(match.1) { report("Transcribing", part / 100) }
        }
        let words = try Captions.words(Data(contentsOf: folder.appending(path: "words.json")))
        return Captions.place(words, spans: spans, pieces: pieces)
    }

    nonisolated private static let rate = 16000.0

    /// The sound of all pieces in one row, 16 kHz mono. Samples are put at their own time stamps, so nothing drifts.
    nonisolated private static func samples(_ pieces: [Piece]) async throws -> [Int16] {
        guard let last = pieces.last else { return [] }
        var all = [Int16](repeating: 0, count: Int((last.at + last.length) * rate) + 1)
        for piece in pieces {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: piece.url)
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { throw EngineError("Cannot read the sound of \(piece.url.lastPathComponent).") }
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: piece.from, preferredTimescale: 48000), duration: CMTime(seconds: piece.length, preferredTimescale: 48000))
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? EngineError("Cannot read the sound of \(piece.url.lastPathComponent).") }
            let first = Int(piece.at * rate), end = min(first + Int(piece.length * rate), all.count)
            while let buffer = output.copyNextSampleBuffer() {
                guard let block = buffer.dataBuffer, let data = try? block.dataBytes() else { continue }
                let at = first + Int(((buffer.presentationTimeStamp.seconds - piece.from) * rate).rounded())
                data.withUnsafeBytes { raw in
                    for (i, sample) in raw.bindMemory(to: Int16.self).enumerated() where at + i >= first && at + i < end { all[at + i] = sample }
                }
            }
            if reader.status == .failed { throw reader.error ?? EngineError("Cannot read the sound of \(piece.url.lastPathComponent).") }
        }
        return all
    }

    /// A 16-bit mono WAV file.
    nonisolated private static func wave(_ samples: [Int16]) -> Data {
        func bytes(_ v: some FixedWidthInteger) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        let size = UInt32(samples.count * 2), hertz = UInt32(rate)
        var data = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8) + bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1))
        data += bytes(hertz) + bytes(hertz * 2) + bytes(UInt16(2)) + bytes(UInt16(16)) + Data("data".utf8) + bytes(size)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// Runs a tool, hands over its messages line by line and returns its output. Ends it on cancel and when the app quits.
    nonisolated static func run(_ tool: URL, _ arguments: [String], output: URL, line: @Sendable (String) -> Void) async throws -> Data {
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let process = Process(), messages = Pipe()
        (process.executableURL, process.arguments) = (tool, arguments)
        (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, try FileHandle(forWritingTo: output), messages)
        try process.run()
        let quit = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: await NSApplication.shared, queue: nil) { _ in process.terminate() }
        defer { NotificationCenter.default.removeObserver(quit) }
        var last = ""
        try await withTaskCancellationHandler {
            for try await text in messages.fileHandleForReading.bytes.lines {
                line(text)
                last = text
            }
        } onCancel: { process.terminate() }
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationReason == .exit else { throw EngineError("Speech recognition was stopped before it was done. Nothing was changed. Try again.") }
        guard process.terminationStatus == 0 else { throw EngineError("Speech recognition failed. Nothing was changed. Try again. (\(tool.lastPathComponent), code \(process.terminationStatus): \(last.prefix(160)))") }
        return try Data(contentsOf: output)
    }
}

private extension Task where Failure == any Error {
    /// The value of a detached task, which does not hear about cancellation by itself.
    func cancellable() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}
