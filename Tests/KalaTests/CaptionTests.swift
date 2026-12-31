import AppKit
import AVFoundation
import CryptoKit
import SwiftUI
import Testing
@testable import Kala

@MainActor
struct CaptionTests {
    let talk = Media(url: URL(filePath: "/talk.mov"), kind: .video, seconds: 60, width: 1920, height: 1080, hasAudio: true)
    let other = Media(url: URL(filePath: "/other.mov"), kind: .video, seconds: 60, width: 1920, height: 1080, hasAudio: true)
    let photo = Media(url: URL(filePath: "/photo.png"), kind: .image, width: 100, height: 100)
    let style = CaptionStyle.all[0]

    private func project(_ clips: Clip..., rate: FrameRate = .r30) -> Project {
        var p = Project(media: [talk, other, photo], tracks: [Track(kind: .video, isMain: true, clips: clips)])
        p.rate = rate
        return p
    }

    /// Words half a second long, one after another from `start`.
    private func words(_ text: String, from start: Double = 0, piece: Int = 0) -> [Word] {
        text.split(separator: " ").enumerated().map { Word(text: String($1), start: start + Double($0) / 2, end: start + Double($0 + 1) / 2, piece: piece) }
    }

    @Test func phrasesSplitAtPausesPunctuationAndCuts() {
        let one = [Piece(clip: UUID(), url: talk.url, from: 0, length: 60, start: 0, duration: 1800, speed: 1)]
        func split(_ w: [Word], _ limit: Int, _ pieces: [Piece]? = nil) -> [String] {
            Captions.phrases(w, pieces: pieces ?? one, limit: limit).map { $0.map(\.text).joined(separator: " ") }
        }
        #expect(split(words("one two three four five six seven"), 6) == ["one two three", "four five six seven"])
        #expect(split(words("Two reasons. My Civic died, and then"), 5) == ["Two reasons.", "My Civic died,", "and then"])
        #expect(split(words("well, that is it"), 5) == ["well, that is it"], "one word before a comma stays")
        #expect(split(words("before") + words("after", from: 1.1), 5) == ["before", "after"])
        #expect(split(words("a b c"), 1) == ["a", "b", "c"])
        let cut = Piece(clip: UUID(), url: other.url, from: 0, length: 5, at: 0.5, start: 0, duration: 1, speed: 1)
        #expect(split(words("left") + words("right", from: 0.5, piece: 1), 5, one + [cut]) == ["left", "right"], "never across a cut")
        var plain = cut
        plain.joined = true
        #expect(split(words("left") + words("right", from: 0.5, piece: 1), 5, one + [plain]) == ["left right"], "a plain split is no cut")
        #expect(split([], 5).isEmpty)
    }

    @Test func phrasesKeepWordsTogether() {
        let one = [Piece(clip: UUID(), url: talk.url, from: 0, length: 60, start: 0, duration: 1800, speed: 1)]
        func split(_ text: String, _ limit: Int) -> [String] { Captions.phrases(words(text), pieces: one, limit: limit).map { $0.map(\.text).joined(separator: " ") } }
        #expect(split("because in today's video I am buying a new car", 5) == ["because in today's video", "I am buying", "a new car"])
        for (text, limit) in [("kita akan pergi ke pasar di kota yang ramai", 4), ("aku mau membeli mobil baru untuk adik karena yang lama rusak", 5), ("she asked me to look at the car in the garage", 4)] {
            let parts = split(text, limit)
            #expect(parts.joined(separator: " ") == text && parts.allSatisfy { $0.split(separator: " ").count <= limit })
            for part in parts.dropLast() { #expect(!["ke", "di", "yang", "untuk", "karena", "the", "to", "in", "at"].contains(part.split(separator: " ").last!), "\(parts)") }
        }
    }

    @Test func subtitleFilesRoundTrip() throws {
        var p = project(Clip(mediaID: talk.id, duration: 9000), rate: .r23976)
        var clips: [Clip] = []
        for (i, text) in [["halo", "semuanya"], ["satu", "dua"]].enumerated() { var c = style.clip(text, on: p.ratio.size); c.start = 100 + i * 90; c.duration = 60; clips.append(c) }
        try p.replaceCaptions(with: clips)
        let file = SRT.text(p)
        #expect(file.hasPrefix("1\n00:00:04,171 --> 00:00:06,673\nhalo semuanya\n\n2\n"))
        #expect(try SRT.clips(file, style: style, in: p).map { [$0.start, $0.duration] } == [[100, 60], [190, 60]])
        let odd = try SRT.clips("\u{FEFF}1\r\n00:00:01.5 --> 00:00:02,000\r\n<i>Hai</i> {\\an8}kamu\r\nlagi\r\n\r\n2\r\n00:00:03,000 --> 00:00:02,000\r\nwrong\r\n", style: style, in: project())
        #expect(odd.count == 1 && odd[0].start == 45 && odd[0].duration == 15 && odd[0].text?.string == "Hai kamu lagi" && odd[0].caption)
        #expect(throws: (any Error).self) { try SRT.clips("not a subtitle", style: style, in: p) }
    }

    @Test func piecesFollowTrimSpeedAndSplits() {
        let p = project(Clip(mediaID: talk.id, start: 0, duration: 30, sourceIn: 60), Clip(mediaID: talk.id, start: 30, duration: 30, sourceIn: 90),
                        Clip(mediaID: photo.id, start: 60, duration: 30), Clip(mediaID: talk.id, start: 90, duration: 30, sourceIn: 300, speed: 2))
        let pieces = Captions.pieces(p.tracks[0].clips.reversed(), in: p)
        #expect(pieces.map(\.joined) == [false, true, false] && pieces.map(\.from) == [2, 3, 10] && pieces.map(\.length) == [1, 1, 2])
        #expect(pieces.map(\.at) == [0, 1, 2 + Captions.gap])
    }

    @Test func wordsLandOnTheRightFrames() {
        for (rate, factor) in [(FrameRate.r30, 30.0), (.r23976, 24000 / 1001)] {
            var p = project(Clip(mediaID: talk.id, start: 100, duration: 200, sourceIn: 48), Clip(mediaID: talk.id, start: 300, duration: 100, sourceIn: 500, speed: 2), rate: rate)
            p.magnet = false
            let pieces = Captions.pieces(p.tracks[0].clips, in: p)
            let second = pieces[1].at
            // Whisper heard 1.0 to 3.0 of the first piece, then 0.5 to 2.0 of the second one.
            let heard = [Word(text: "Hello.", start: 0.5, end: 1), Word(text: "World", start: 2 + Captions.gap + 0.5, end: 2 + Captions.gap + 1.1)]
            let placed = Captions.place(heard, spans: [1...3, second + 0.5...second + 2], pieces: pieces)
            #expect(placed.map(\.piece) == [0, 1])
            #expect(abs(placed[0].start - 1.5) < 1e-9 && abs(placed[1].start - second - 1) < 1e-9)
            let clips = Captions.clips(Captions.phrases(placed, pieces: pieces, limit: 5), pieces: pieces, style: style, in: p)
            #expect(clips.map(\.start) == [100 + Int((1.5 * factor).rounded()), 300 + Int((0.5 * factor).rounded())], "speed 2 halves the time")
            #expect(clips[0].duration == Int(factor * 0.8) && clips.allSatisfy { $0.caption && $0.text != nil })
        }
        // A short gap closes inside a clip. A caption is held for 0.8 s where there is room, but never over a cut.
        let q = project(Clip(mediaID: talk.id, duration: 30), Clip(mediaID: other.id, start: 30, duration: 30)), row = Captions.pieces(q.tracks[0].clips, in: q)
        let near = [Word(text: "a.", start: 0, end: 0.5), Word(text: "b", start: 0.56, end: 0.95), Word(text: "c", start: row[1].at + 0.03, end: row[1].at + 0.5, piece: 1)]
        let shown = Captions.clips(Captions.phrases(near, pieces: row, limit: 5), pieces: row, style: style, in: q)
        #expect(shown.map(\.start) == [0, 17, 31] && shown.map(\.end) == [17, 30, 55])
        // Times outside the speech are pulled into it, and never leave the clip.
        let p = project(Clip(mediaID: talk.id, duration: 30)), pieces = Captions.pieces(p.tracks[0].clips, in: p)
        let late = Captions.place([Word(text: "x", start: -0.2, end: 5)], spans: [0.2...1.5], pieces: pieces)
        #expect(late.isEmpty || (late[0].start >= 0.2 && late[0].end <= 1))
    }

    @Test func readsWhisperOutput() throws {
        func token(_ t: String, _ dtw: Int, _ from: Int = 0, _ to: Int = 0) -> String { #"{"text":"\#(t)","offsets":{"from":\#(from),"to":\#(to)},"t_dtw":\#(dtw)}"# }
        let json = #"{"transcription":[{"text":" Halo semuanya, 2","tokens":["# + [token("[_BEG_]", -1), token(" Halo", 100), token(" sem", 150), token("uanya", 180), token(",", 200), token(" 2", -1, 2500, 2700)].joined(separator: ",")
            + #"]},{"text":" [Musik]","tokens":["# + token(" [Musik]", 900) + #"]},{"text":" ♪","tokens":["# + token(" ♪", 950) + "]}]}"
        let words = try Captions.words(Data(json.utf8))
        #expect(words.map(\.text) == ["Halo", "semuanya,", "2"])
        #expect(words[0].start == 0.75 && abs(words[0].end - 1.1) < 1e-9 && abs(words[1].end - 1.9) < 1e-9 && words[2].start == 2.5)
        #expect(throws: (any Error).self) { try Captions.words(Data("{}".utf8)) }
    }

    @Test func replacingKeepsOtherTextAndIsOneStep() throws {
        let e = Editor()
        e.edit { $0 = project(Clip(mediaID: talk.id, duration: 300)) }
        e.addText(TextStyle(string: "title"))
        func caption(_ start: Int, _ text: String) -> Clip { Clip(text: TextStyle(string: text), start: start, duration: 20, caption: true) }
        func texts() -> [String] { e.project.tracks.flatMap(\.clips).filter(\.caption).map { $0.text!.string } }
        e.edit { try? $0.replaceCaptions(with: [caption(0, "a"), caption(100, "b")]) }
        #expect(e.project.tracks.count == 3 && e.project.tracks[0].clips.allSatisfy(\.caption))
        let track = e.project.tracks[0].id
        e.edit { try? $0.replaceCaptions(in: [90..<200], with: [caption(110, "c")]) }
        #expect(texts() == ["a", "c"] && e.project.tracks[0].id == track, "only captions in the range go")
        e.edit { try? $0.replaceCaptions(with: [caption(5, "d")]) }
        #expect(texts() == ["d"] && e.project.tracks.flatMap(\.clips).contains { $0.text?.string == "title" })
        e.undo()
        #expect(texts() == ["a", "c"])
        #expect(Captioner(folder: URL(filePath: "/none")).edited(e, selected: false) == 2, "captions from an earlier session count as changed")
        var locked = e.project
        locked.tracks[0].locked = true
        #expect(throws: (any Error).self) { try locked.replaceCaptions(with: []) }
    }

    @Test func wideCaptionsWrapAndFit() throws {
        let long = "pertanggungjawabannya memperkenalkan ketidakberdayaan sebagaimanamestinya".split(separator: " ").map(String.init)
        for ratio in Ratio.allCases {
            let clip = style.clip(long, on: ratio.size)
            #expect(clip.text!.string.contains("\n") || ratio == .wide)
            #expect(try #require(clip.text?.image).extent.width * clip.scale <= ratio.size.width)
        }
        #expect(!style.clip(["so", "much", "fun"], on: Ratio.vertical.size).text!.string.contains("\n"))
    }

    @Test func fontsAndOutline() throws {
        for font in Fonts.all { #expect(CTFontCopyPostScriptName(CTFontCreateWithName(font.id as CFString, 20, nil)) as String == font.id) }
        func count(_ s: TextStyle) throws -> (white: Int, dark: Int) {
            let image = try #require(s.image), w = Int(image.extent.width), h = Int(image.extent.height)
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            CIContext().render(image, toBitmap: &bytes, rowBytes: w * 4, bounds: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            let pixels = stride(from: 0, to: bytes.count, by: 4)
            // Nothing may touch the border of the image, or the outline is cut off.
            #expect((0..<w).allSatisfy { bytes[$0 * 4 + 3] == 0 && bytes[((h - 1) * w + $0) * 4 + 3] == 0 } && (0..<h).allSatisfy { bytes[$0 * w * 4 + 3] == 0 })
            return (pixels.filter { bytes[$0 + 3] > 250 && bytes[$0] > 250 }.count, pixels.filter { bytes[$0 + 3] > 250 && bytes[$0] < 5 }.count)
        }
        let plain = try count(TextStyle(string: "gjÅ why", font: "Dosis-ExtraBold", size: 100))
        let outlined = try count(TextStyle(string: "gjÅ why", font: "Dosis-ExtraBold", size: 100, outline: 0.1))
        #expect(plain.dark == 0 && outlined.dark > 1000 && abs(outlined.white - plain.white) < plain.white / 50, "the letters stay full")
    }

    @Test func downloadChecksTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), source = folder.appending(path: "model.bin")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data("a model".utf8), target = folder.appending(path: "models")
        try data.write(to: source)
        let good = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let bad = Captioner(folder: target, files: [.init(url: source, bytes: data.count, sha256: "00")])
        await bad.download()?.value
        #expect(!bad.ready && bad.problem?.contains("damaged") == true && bad.phase == .idle)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        let fine = Captioner(folder: target, files: [.init(url: source, bytes: data.count, sha256: good)])
        #expect(!fine.ready)
        await fine.download()?.value
        #expect(fine.ready && fine.problem == nil)
    }

    /// The whole path with real files, about half a minute. Set KALA_SPEECH to a folder with en.wav, id.wav and mixed.wav.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_SPEECH"] != nil))
    func realSpeech() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["KALA_SPEECH"]!)
        func plain(_ s: String) -> [String] { s.lowercased().split(whereSeparator: \.isWhitespace).map { $0.filter { $0.isLetter || $0.isNumber } }.filter { !$0.isEmpty } }
        for (file, language, truths) in [("en", "en", ["en"]), ("id", "id", ["id"]), ("mixed", "id", ["en", "id"]), ("noise", "id", [])] {
            let e = Editor()
            let media = await e.importFiles([folder.appending(path: file + ".wav")])
            e.add(media[0])
            let captioner = Captioner.shared, clock = ContinuousClock.now
            await captioner.generate(e, selected: true, language: language, style: style, limit: 5)?.value
            let seconds = (ContinuousClock.now - clock) / .seconds(1)
            let captions = e.project.tracks.flatMap(\.clips).filter(\.caption)
            let truth = plain(try truths.map { try String(contentsOf: folder.appending(path: $0 + ".txt"), encoding: .utf8) }.joined(separator: " "))
            let heard = plain(captions.map { $0.text!.string }.joined(separator: " "))
            // Word error rate: the edit distance between the two word lists.
            var row = Array(0...heard.count)
            for (i, t) in truth.enumerated() {
                var last = row[0]
                row[0] = i + 1
                for (j, h) in heard.enumerated() { (last, row[j + 1]) = (row[j + 1], min(row[j + 1] + 1, row[j] + 1, last + (t == h ? 0 : 1))) }
            }
            print("SPEECH \(file): \(media[0].seconds) s audio in \(seconds) s, \(row[heard.count]) errors in \(truth.count) words, \(captions.count) captions, \(captioner.problem ?? "ok")")
            for c in captions { print("  \(timecode(c.start, .r30)) \(timecode(c.end, .r30)) \(c.text!.string)") }
        }
    }

    /// Set KALA_RENDER to a folder to look at the results.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil))
    func renders() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["KALA_RENDER"]!)
        let e = Editor()
        let media = await e.importFiles([folder.appending(path: "back.png")])
        e.add(media[0])
        for (i, (style, text)) in zip(CaptionStyle.all, ["why are you buying another car?", "for my older sister.", "but how?", "tapi... gimana?"]).enumerated() {
            var p = e.project
            var clip = style.clip(text.split(separator: " ").map(String.init), on: p.ratio.size)
            clip.duration = 60
            try p.replaceCaptions(with: [clip])
            let cut = try await Cut(Timing(p), known: [:]), generator = AVAssetImageGenerator(asset: cut.composition)
            generator.videoComposition = cut.visuals(p).0
            let image = try await generator.image(at: CMTime(value: 1, timescale: 2)).image
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: folder.appending(path: "style\(i).png"))
        }
        e.edit { try? $0.replaceCaptions(with: [style.clip(["TechJoyce"], on: $0.ratio.size)]) }
        for (name, view) in [("captions", AnyView(LibraryPanel(editor: e, tab: .captions))), ("text", AnyView(LibraryPanel(editor: e, tab: .text)))] {
            let host = NSHostingView(rootView: view.frame(width: 600, height: 500).background(Theme.panel).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name + ".png"))
        }
    }
}

@MainActor struct CaptionRestyleTests {
    @Test func anotherLookLeavesWhatTheUserChangesMeanwhile() async throws {
        let editor = Editor(), captioner = Captioner(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        editor.edit { p in
            for i in 0..<200 { p.place(Clip(text: TextStyle(string: "caption number \(i)"), start: i * 60, duration: 50, caption: true), on: p.tracks.first { $0.kind == .text }?.id) }
        }
        let first = editor.project.tracks[0].clips[0].id
        let job = try #require(captioner.restyle(editor, CaptionStyle.all[3]))
        try await Task.sleep(for: .milliseconds(5))
        editor.edit { $0.update(first) { $0.text?.string = "mine" } }
        await job.value
        let texts = editor.project.tracks[0].clips.compactMap(\.text)
        #expect(texts.count == 200 && texts.filter { $0.font == "ReenieBeanie" }.count == 199 && editor.project.clip(first)?.text?.string == "mine")
    }
}

/// The times of the words in captions.
@MainActor struct CaptionWordTests {
    let rate = FrameRate.r30

    /// "one two three four", spoken at 0, 0.5, 1.5 and 2 s, until 2.5 s.
    private func caption(_ start: Int = 0, over: Double = 1, highlight: String? = "#00FF00") -> Clip {
        Clip(text: TextStyle(string: "one two\nthree four", highlight: highlight), start: start, duration: 90, caption: true, wordsOver: over, wordTimes: [0, 0.5, 1.5, 2, 2.5])
    }
    private func editor(_ clips: Clip...) -> Editor {
        let editor = Editor()
        editor.edit { $0.tracks.insert(Track(kind: .text, clips: clips), at: 0) }
        return editor
    }
    private func close(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-6 } }

    @Test func timesComeFromTheSpeech() {
        let talk = Media(url: URL(filePath: "/talk.mov"), kind: .video, seconds: 60, hasAudio: true)
        for rate in [FrameRate.r30, .r23976] {
            var p = Project(media: [talk], tracks: [Track(kind: .video, isMain: true, clips: [Clip(mediaID: talk.id, duration: 200, sourceIn: 48), Clip(mediaID: talk.id, start: 200, duration: 100, sourceIn: 900, speed: 2)])])
            p.rate = rate
            let pieces = Captions.pieces(p.tracks[0].clips, in: p), at = pieces[1].at
            let words = [Word(text: "Halo", start: 1.01, end: 1.3), Word(text: "semua -", start: 1.4, end: 2), Word(text: "ini,", start: 2.1, end: 2.4), Word(text: "cepat", start: at + 1, end: at + 1.4, piece: 1), Word(text: "ya", start: at + 1.6, end: at + 2, piece: 1)]
            let clips = Captions.clips(Captions.phrases(words, pieces: pieces, limit: 5), pieces: pieces, style: CaptionStyle.all[0], in: p)
            #expect(clips.map(\.text?.string) == ["Halo semua - ini", "cepat ya"])
            // Each time leads back to the moment of the word on the timeline, and a loose dash is a word of the text too.
            func moments(_ c: Clip) -> [Double] { c.wordTimes.map { Double(c.start) / rate.fps + $0 } }
            #expect(close(moments(clips[0]), [1.01, 1.4, 1.7, 2.1, 2.4]))
            let second = 200 / rate.fps
            #expect(close(moments(clips[1]), [second + 0.5, second + 0.8, second + 1]), "speed 2 halves the time")
            #expect(clips.allSatisfy { var c = $0; c.wordsOver = 1; return c.words(at: 0, rate) == 1 }, "the first word is there from the first frame")
        }
    }

    @Test func wordsAppearAndLightUpWhenSpoken() {
        let clip = caption()
        #expect([0, 14, 15, 44, 45, 60, 89].map { clip.words(at: $0, rate) } == [1, 1, 2, 2, 3, nil, nil])
        #expect([0, 14, 15, 44, 45, 60, 89].map { clip.spoken(at: $0, rate) } == [0, 0, 1, 1, 2, 3, 3])
        #expect(caption(over: 0).words(at: 0, rate) == nil && caption(over: 0).spoken(at: 45, rate) == 2, "all words are there")
        #expect(caption(highlight: nil).spoken(at: 45, rate) == nil)
        // Without times both go evenly, over the whole clip when nothing else is set.
        var title = caption()
        (title.wordTimes, title.wordsOver) = ([], 2)
        #expect([0, 15, 30, 45].map { title.words(at: $0, rate) } == [1, 2, 3, nil] && [0, 15, 30, 45, 89].map { title.spoken(at: $0, rate) } == [0, 1, 2, 3, 3])
        title.wordsOver = 0
        #expect([0, 22, 23, 45, 68, 89].map { title.spoken(at: $0, rate) } == [0, 0, 1, 2, 3, 3])
    }

    @Test func everyCutKeepsWordsAtTheirMoment() throws {
        /// The word at each frame of the timeline.
        func row(_ p: Project) -> [Int: Int] {
            Dictionary(p.tracks[0].clips.flatMap { c in (0..<c.duration).compactMap { i in c.spoken(at: i, p.rate).map { (c.start + i, $0) } } }, uniquingKeysWith: { a, _ in a })
        }
        let e = editor(caption(30)), id = e.project.tracks[0].clips[0].id, whole = row(e.project)
        func same(_ change: (inout Project) -> Void) -> Bool {
            var p = e.project
            change(&p)
            let now = row(p)
            return !now.isEmpty && now.allSatisfy { whole[$0.key] == nil || whole[$0.key] == $0.value }
        }
        #expect(same { $0.trim(id, .leading, by: 20) } && same { $0.trim(id, .trailing, by: -20) } && same { $0.split(at: 80, ids: [id]) })
        #expect(same { $0.split(at: 80, ids: [id]); let left = $0.tracks[0].clips[0].id; $0.roll(left, by: -13) })
        var p = e.project
        p.trim(id, .leading, by: -10)
        #expect(p.clip(id)?.spoken(at: 9, rate) == nil && p.clip(id)?.words(at: 9, rate) == 0 && p.clip(id)?.spoken(at: 10, rate) == 0, "nobody speaks yet")
        p.trim(id, .leading, by: 10)
        p.move(id, to: p.tracks[0].id, start: 300)
        #expect(close(p.clip(id)!.wordTimes, caption().wordTimes))
        p.setSpeed(id, 2)
        #expect(p.clip(id)?.duration == 45 && close(p.clip(id)!.wordTimes, [0, 0.25, 0.75, 1, 1.25]))
    }

    @Test func captionsFollowASpeedChangeOfTheSpeech() throws {
        let talk = Media(url: URL(filePath: "/talk.mov"), kind: .video, seconds: 60, hasAudio: true), e = Editor()
        e.edit { p in
            p.media = [talk]
            p.tracks = [Track(kind: .text, clips: [caption(30), caption(120), Clip(text: TextStyle(string: "title"), start: 210, duration: 40)]), Track(kind: .video, isMain: true, clips: [Clip(mediaID: talk.id, duration: 300)])]
        }
        e.edit { p in p.setSpeed(p.tracks[1].clips[0].id, 2) }
        let clips = e.project.tracks[0].clips
        #expect(clips.map(\.start) == [15, 60, 105] && clips.map(\.duration) == [45, 45, 40])
        #expect(close(clips[1].wordTimes, [0, 0.25, 0.75, 1, 1.25]))
    }

    @Test func editedTextKeepsTheTimesOfItsWords() {
        for (text, times) in [
            ("one two three four", [0, 0.5, 1.5, 2, 2.5]), // only the line break went
            ("one too three four", [0, 0.5, 1.5, 2, 2.5]),
            ("one tw o three four", [0, 0.5, 1, 1.5, 2, 2.5]), // two share the time of one
            ("one two and three four", [0, 0.5, 1, 1.5, 2, 2.5]),
            ("one three four", [0, 1.5, 2, 2.5]),
            ("two three four", [0.5, 1.5, 2, 2.5]),
            ("so one two three four", [0, 0.25, 0.5, 1.5, 2, 2.5]),
            ("one two three four five", [0, 0.5, 1.5, 2, 2.25, 2.5]),
            ("one two three", [0, 0.5, 1.5, 2.5]),
            ("a b", [0, 1.25, 2.5]),
            ("", [0, 2.5]),
        ] as [(String, [Double])] {
            let e = editor(caption()), id = e.project.tracks[0].clips[0].id
            e.edit { $0.update(id) { $0.text?.string = text } }
            #expect(close(e.project.clip(id)!.wordTimes, times), "\(text): \(e.project.clip(id)!.wordTimes)")
        }
        // Typed anew after everything was deleted. Then undo.
        let e = editor(caption()), id = e.project.tracks[0].clips[0].id
        for text in ["", "new", "new words"] { e.edit { $0.update(id) { $0.text?.string = text } } }
        #expect(close(e.project.clip(id)!.wordTimes, [0, 1.25, 2.5]))
        for _ in 0..<3 { e.undo() }
        #expect(e.project.clip(id)?.wordTimes == caption().wordTimes)
    }

    @Test func anotherStyleKeepsTheTimes() async throws {
        let e = editor(caption(), caption(100)), captioner = Captioner(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        var style = CaptionStyle.all[3]
        style.text.highlight = "#FF0000"
        await captioner.restyle(e, style)?.value
        #expect(e.project.captions.allSatisfy { $0.wordTimes == caption().wordTimes && $0.text?.font == "ReenieBeanie" && $0.text?.highlight == "#FF0000" })
        let subtitles = try SRT.clips("1\n00:00:01,000 --> 00:00:02,000\nhalo semua\n", style: style, in: e.project)
        #expect(subtitles[0].wordTimes.isEmpty && subtitles[0].spoken(at: 15, rate) == 1)
    }

    @Test func olderFilesStayTheSame() throws {
        var old = caption(highlight: nil)
        old.wordTimes = []
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json["wordTimes"] = nil
        #expect((json["text"] as? [String: Any])?["highlight"] == nil)
        #expect(try JSONDecoder().decode(Clip.self, from: JSONSerialization.data(withJSONObject: json)) == old)
        let new = caption()
        #expect(try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(new)) == new)
        #expect([0, 7, 8, 15, 23].map { old.words(at: $0, rate) } == [1, 1, 2, 3, nil])
    }

    /// Set KALA_RENDER to a folder to look at the pictures.
    @Test func theHighlightChangesAtTheRightFrame() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.35, green: 0.3, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!.write(to: folder.appending(path: "back.png"))
        let back = Media(url: folder.appending(path: "back.png"), kind: .image, width: 64, height: 64)
        var style = CaptionStyle.all[0]
        style.text.highlight = "#00FF00"
        for ratio in [Ratio.wide, .vertical] {
            for over in [0.0, 1] {
                var clip = style.clip("because everyone was already talking about pemandangan itu".split(separator: " ").map(String.init), on: ratio.size)
                #expect(clip.text!.string.contains("\n"))
                (clip.duration, clip.wordsOver, clip.wordTimes) = (60, over, [0, 0.3, 0.6, 0.7, 1, 1.2, 1.4, 1.6, 1.8])
                var p = Project(media: [back], tracks: [Track(kind: .text, clips: [clip]), Track(kind: .video, isMain: true, clips: [Clip(mediaID: back.id, duration: 60, scale: 4)])])
                p.ratio = ratio
                let cut = try await Cut(Timing(p), known: [:]), generator = AVAssetImageGenerator(asset: cut.composition)
                (generator.videoComposition, generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (cut.visuals(p).0, .zero, .zero)
                func picture(_ frame: Int) async throws -> NSBitmapImageRep { NSBitmapImageRep(cgImage: try await generator.image(at: rate.time(frame)).image) }
                func columns(_ image: NSBitmapImageRep, _ test: (NSColor) -> Bool) -> [Int] {
                    stride(from: 0, to: image.pixelsWide, by: 3).filter { x in stride(from: 0, to: image.pixelsHigh, by: 3).contains { test(image.colorAt(x: x, y: $0)!) } }
                }
                func green(_ c: NSColor) -> Bool { c.greenComponent > 0.7 && c.redComponent < 0.4 && c.blueComponent < 0.4 }
                // "everyone" is spoken from frame 9 to 17.
                let before = columns(try await picture(8), green), first = columns(try await picture(9), green), last = columns(try await picture(17), green), next = columns(try await picture(18), green)
                #expect(!before.isEmpty && !first.isEmpty && first == last && before.last! < first[0] && first.last! < next[0], "\(ratio) \(over)")
                let image = try await picture(24)
                #expect(columns(image) { $0.redComponent > 0.9 && $0.greenComponent > 0.9 && $0.blueComponent > 0.9 }.isEmpty == false)
                if let out = ProcessInfo.processInfo.environment["KALA_RENDER"] {
                    try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: out).appending(path: "highlight-\(ratio == .wide ? "wide" : "vertical")-\(over > 0 ? "spoken" : "all").png"))
                }
                if over > 0, ratio == .wide {
                    let target = folder.appending(path: "out.mp4")
                    try await Preview().export(p, to: target) { _ in }
                    let file = AVAssetImageGenerator(asset: AVURLAsset(url: target))
                    (file.requestedTimeToleranceBefore, file.requestedTimeToleranceAfter) = (.zero, .zero)
                    for (frame, wanted) in [(8, before), (9, first), (17, last), (18, next)] {
                        let found = columns(NSBitmapImageRep(cgImage: try await file.image(at: rate.time(frame)).image), green)
                        #expect(!found.isEmpty && abs(found[0] - wanted[0]) <= 6 && abs(found.last! - wanted.last!) <= 6, "export, frame \(frame)")
                    }
                }
            }
        }
    }

    /// Draws the settings when KALA_RENDER names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func renderSettings() async throws {
        let e = editor(caption(), caption(100)), suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "captionHighlight")
        var title = caption(200, highlight: nil)
        title.wordTimes = []
        e.edit { $0.tracks[0].clips.append(title) }
        let ids = e.project.tracks[0].clips.map(\.id)
        for (name, selection, view) in [("inspector-spoken", Set(ids.prefix(2)), AnyView(Inspector(editor: e, tab: "Animation"))), ("inspector-title", [ids[2]], AnyView(Inspector(editor: e, tab: "Animation"))),
                                        ("panel", [], AnyView(CaptionsPanel(editor: Editor()).background(Theme.panel).defaultAppStorage(defaults)))] {
            e.selection = selection
            let host = NSHostingView(rootView: view.modifier(PanelStyle()).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: name == "panel" ? 420 : 300, height: 560), styleMask: [.borderless], backing: .buffered, defer: true)
            (window.appearance, window.isReleasedWhenClosed, window.contentView) = (NSAppearance(named: .darkAqua), false, host)
            try await Task.sleep(for: .milliseconds(500))
            try WindowTests().save(host, "highlight-" + name)
        }
    }
}
