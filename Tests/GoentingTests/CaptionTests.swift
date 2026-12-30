import AppKit
import AVFoundation
import CryptoKit
import SwiftUI
import Testing
@testable import Goenting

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

    /// The whole path with real files, about half a minute. Set GOENTING_SPEECH to a folder with en.wav, id.wav and mixed.wav.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GOENTING_SPEECH"] != nil))
    func realSpeech() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["GOENTING_SPEECH"]!)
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

    /// Set GOENTING_RENDER to a folder to look at the results.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GOENTING_RENDER"] != nil))
    func renders() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["GOENTING_RENDER"]!)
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
