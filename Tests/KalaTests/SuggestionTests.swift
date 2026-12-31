import AppKit
import CoreImage
import SwiftUI
import Testing
@testable import Kala

private let models = URL.applicationSupportDirectory.appending(path: "Kala/models/footage")

@Suite(.serialized) @MainActor
struct SuggestionTests {
    private let base: URL, footage: Footage, store: FootageStore

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "suggest-" + UUID().uuidString)
        // Looks installed, but holds no model.
        try FileManager.default.createDirectory(at: base.appending(path: "model"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: base.appending(path: "model/part.bin"))
        let file = FootageDownload.File(path: "part.bin", name: "part.bin", bytes: 5, sha256: "")
        footage = Footage(base.appending(path: "home"), download: FootageDownload(folder: base.appending(path: "model"), files: [file]))
        // The work of the app waits, for these tests do it step by step.
        footage.exporting = { true }
        store = try footage.open()
        try store.run("INSERT INTO volume VALUES ('A', 'Drive')")
        try store.run("INSERT INTO folder VALUES ('A', 'raw')")
    }

    private func direction(_ axis: Int, _ part: Float16 = 1) -> [Float16] { (0..<FootageModel.size).map { $0 == axis ? part : 0 } }

    /// A file that was read, with one moment for each vector. `picture` nil: it was all of one colour.
    @discardableResult
    private func file(_ name: String, _ vectors: [[Float16]], picture: CGImage? = nil, hash: String? = nil, labels: String? = nil, volume: String = "A", kind: String = "video", taken: Double = 0) throws -> Int {
        try store.run("INSERT INTO file (volume, path, bytes, date, hash, kind, seconds, done, model, taken) VALUES (?, ?, 1, 0, ?, ?, ?, 1, ?, ?)", volume, "raw/" + name, hash ?? name, kind, Double(vectors.count) * 7, store.model, taken)
        let id = store.lastID
        for (i, v) in vectors.enumerated() {
            try store.run("INSERT INTO moment (file, start, end, at, vector) VALUES (?, ?, ?, ?, ?)", id, Double(i) * 7, Double(i) * 7 + 7, Double(i) * 7, v.isEmpty ? nil : v.withUnsafeBytes { Data($0) })
            let moment = store.lastID
            if let picture { try store.run("INSERT INTO picture VALUES (?, ?)", moment, FootageIndexer.jpeg(picture, 288, 0.5)) }
            if let labels { try store.run("INSERT INTO look VALUES (?, ?, 1, 1)", moment, labels) }
        }
        return id
    }

    /// Word number n points in direction n.
    @discardableResult
    private func suggest() async throws -> Bool {
        let new = try await Suggester(store: store).suggest { texts in texts.indices.map { self.direction($0).map(Float.init) } }
        footage.intake.reload()
        #expect(footage.problem == nil, "\(footage.problem ?? "")")
        return new
    }
    private func tags(_ id: Int) -> [String] { footage.intake.items.first { $0.id == id }?.tags ?? [] }
    private func use(_ words: String...) throws { try Suggester(store: store).save(words.map { TagWord(name: $0, look: $0 == "pantai" ? "beach, sandy shore" : "") }) }

    @Test func suggestsWhatStandsOut() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try use("pantai", "sawah", "kota", "Pantai", " ")
        let others = try (0..<14).map { try file("other\($0).mov", [direction(100 + $0)], labels: "") }
        let beach = try file("beach.mov", [direction(0), direction(0), direction(60)], labels: "")
        // One moment of ten is not the clip.
        let passing = try file("passing.mov", [direction(1)] + (0..<9).map { direction(70 + $0) }, labels: "")
        // A little like it: too little alone, enough when Vision agrees.
        let faint = try file("faint.mov", [direction(0, 0.4)], labels: ""), agreed = try file("agreed.mov", [direction(0, 0.4)], labels: "sky=2 sandy_shore=1")
        #expect(try await suggest() && tags(beach) == ["pantai"] && tags(agreed) == ["pantai"])
        #expect(tags(faint).isEmpty && tags(passing).isEmpty && others.allSatisfy { tags($0).isEmpty })
        #expect(try await suggest() == false, "nothing to do again")

        // They are no tags.
        #expect(try store.search(FootageFilter(words: "pantai")).isEmpty && store.search(FootageFilter(tag: "pantai")).isEmpty && store.choices("tag").isEmpty && store.tags(beach).isEmpty)
        #expect(try store.search(FootageFilter(without: "pantai")).count == 18)
        footage.intake.decide([beach], accept: true)
        #expect(try store.search(FootageFilter(tag: "pantai")).map(\.file.id) == [beach] && Set(store.search(FootageFilter(words: "pantai")).map(\.file.id)) == [beach])
        #expect(footage.choices["tag"] == ["pantai"])

        // A vector of another model says nothing.
        try store.run("UPDATE file SET model = 'old' WHERE id = ?", agreed)
        #expect(try await suggest() && tags(agreed).isEmpty)
    }

    @Test func suggestsNothingWhenAllIsAlike() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try use("pantai", "sawah")
        #expect(try await suggest() && footage.intake.items.isEmpty, "no footage")
        for i in 0..<20 { try file("a\(i).mov", [direction(0, 0.5 + 0.002 * Float16(i % 7))], labels: "") }
        #expect(try await suggest() && footage.intake.items.isEmpty, "very like a beach, but all the same")
        try use()
        #expect(try await suggest() && footage.intake.items.isEmpty, "no words")
        #expect(Suggester.rank([]).isEmpty)
        // At most five, and a third of the moments is enough.
        let part = Suggester.rank((0..<20).map { f in Suggester.Seen(likeness: (0..<9).map { [f == 3 && $0 < 3 || f == 4 && $0 < 2 ? 1 : 0] }, sure: (0..<9).map { _ in [0] }) })
        #expect(part[3].count == 1 && part[4].isEmpty)
        let many = Suggester.rank((0..<20).map { f in Suggester.Seen(likeness: [(0..<9).map { _ in f == 3 ? 1 : 0 }], sure: [[UInt8](repeating: 0, count: 9)]) })
        #expect(many[3].count == 5 && many.enumerated().allSatisfy { $0.offset == 3 || $0.element.isEmpty })
    }

    @Test func aRefusalStays() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try use("pantai", "sawah")
        for i in 0..<14 { try file("other\(i).mov", [direction(100 + i)], labels: "") }
        let both = try file("both.mov", [direction(0).enumerated().map { $0.offset == 1 ? 1 : $0.element }], labels: ""), backup = try file("backup.mov", [direction(0)], hash: "both.mov", labels: "", volume: "B")
        #expect(try await suggest() && Set(tags(both)) == ["pantai", "sawah"] && tags(backup).isEmpty, "a copy is asked about once")
        footage.intake.decide([both], only: "pantai", accept: false)
        #expect(tags(both) == ["sawah"])
        #expect(try Set(store.rows("SELECT file FROM declined WHERE name = 'pantai'") { $0.int(0) }) == [both, backup], "and the answer holds for the copy")

        // Read again, so that its moments are new.
        try store.run("DELETE FROM moment WHERE file = ?", both)
        try store.run("INSERT INTO moment (file, start, end, at, vector) SELECT id, 0, 7, 0, ? FROM file WHERE id = ?", direction(0).withUnsafeBytes { Data($0) }, both)
        try store.run("INSERT INTO look VALUES (?, 'beach=2', 1, 1)", store.lastID)
        #expect(try await suggest() && tags(both).isEmpty)
        // Another list, another spelling.
        try use("sawah", "PANTAI")
        #expect(try await Suggester(store: store).suggest { $0.indices.map { self.direction(1 - $0).map(Float.init) } })
        footage.intake.reload()
        #expect(try store.rows("SELECT name FROM suggestion WHERE file = ?", [both]) { $0.text(0)! } == ["PANTAI"] && tags(both).isEmpty)

        // Taken off by hand after it was accepted: no is no.
        try footage.tag([both], ["PANTAI"])
        try footage.tag([both], ["PANTAI"], remove: true)
        #expect(tags(both).isEmpty)
    }

    @Test func acceptsAndUndoes() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try use("pantai", "sawah")
        for i in 0..<30 { try file("other\(i).mov", [direction(100 + i)], labels: "") }
        let both = direction(0).enumerated().map { $0.offset == 1 ? 1 : $0.element }
        let ids = try (0..<3).map { try file("b\($0).mov", [both], labels: "", taken: Double(9 - $0)) }, intake = footage.intake
        try await suggest()
        #expect(intake.items.map(\.id) == ids && intake.selection == [ids[0]] && !intake.canUndo)
        func rows(_ table: String) throws -> Int { try store.rows("SELECT count(*) FROM \(table)") { $0.int(0) }[0] }

        // By keys: the first tag, then the rest of the file. The selection goes on to the next one.
        let first = tags(ids[0])[0]
        #expect(intake.press("1", option: false) && !intake.press("5", option: false) && !intake.press("x", option: false))
        #expect(try store.tags(ids[0]) == [first] && tags(ids[0]).count == 1 && intake.selection == [ids[0]])
        #expect(intake.press("\u{7F}", option: false))
        #expect(try store.tags(ids[0]) == [first] && rows("declined") == 1 && intake.selection == [ids[1]])
        intake.selection = [ids[1], ids[2]]
        #expect(!intake.press("1", option: false), "a number is for one file")
        #expect(intake.press("\r", option: false))
        #expect(try rows("tag") == 5 && intake.items.isEmpty && intake.selection.isEmpty)
        intake.undo()
        #expect(try rows("tag") == 1 && intake.items.count == 2 && intake.selection == [ids[1], ids[2]])
        intake.undo()
        intake.undo()
        #expect(try rows("tag") == 0 && rows("declined") == 0 && intake.items.count == 3 && !intake.canUndo)
        intake.selection = [ids[2]]
        #expect(intake.press("2", option: true))
        #expect(try rows("declined") == 1 && rows("tag") == 0)
    }

    /// 288 by 162, as the index keeps them.
    private func picture(_ light: Double = 1, blur: Double = 0) -> CGImage {
        let c = CGContext(data: nil, width: 1152, height: 648, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for y in 0..<9 { for x in 0..<16 { c.setFillColor(gray: (x + y) % 2 == 0 ? 0.8 * light : 0.2 * light, alpha: 1); c.fill([CGRect(x: x * 72, y: y * 72, width: 72, height: 72)]) } }
        let whole = CIImage(cgImage: c.makeImage()!)
        return CIContext().createCGImage(blur > 0 ? whole.clampedToExtent().applyingGaussianBlur(sigma: blur).cropped(to: whole.extent) : whole, from: whole.extent)!
    }

    @Test func marksWhatMayBeOfNoUse() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try use("pantai")
        let sharp = picture(), soft = picture(blur: 24), night = picture(0.09)
        let good = try file("good.mov", [direction(1)], picture: sharp), dark = try file("dark.mov", [direction(2)], picture: night), smeared = try file("smeared.mov", [direction(3), direction(4)], picture: soft)
        // Reading leaves out flat pictures, so nothing is left of this one.
        let cap = try file("cap.mov", [[]])
        let sound = try file("sound.wav", [[]], kind: "audio")
        let twin = try file("twin.mov", [direction(1)], picture: sharp, taken: 5), copy = try file("copy.mov", [direction(1)], picture: sharp, hash: "good.mov", taken: 9)
        let backup = try file("backup.mov", [direction(1)], picture: sharp, hash: "good.mov", volume: "B", taken: 10)
        while try await Suggester(store: store).look() {}
        #expect(try store.rows("SELECT count(*) FROM look") { $0.int(0) } == [7])
        try await suggest()
        let marks = Dictionary(uniqueKeysWithValues: footage.intake.marked.map { ($0.id, $0.flaws) })
        #expect(marks[dark] == [Flaw(kind: .black)] && marks[cap] == [Flaw(kind: .black)] && marks[smeared] == [Flaw(kind: .blurred)], "\(marks)")
        #expect(marks[twin] == [Flaw(kind: .twin, other: "good.mov")] && marks[copy] == [Flaw(kind: .copy, other: "good.mov")])
        #expect(marks[good] == nil && marks[sound] == nil && marks[backup] == nil && marks.count == 5, "a copy on another drive is a backup")
        #expect(try store.search(FootageFilter()).count == 6 && store.rows("SELECT count(*) FROM file WHERE gone = 0") { $0.int(0) } == [8], "nothing is taken away")

        // Part of it sharp, or fog without any edge: no fault.
        #expect(Suggester.judge(picture()).sharp! > 0.5 && Suggester.judge(picture(blur: 24)).sharp! < 0.25 && Suggester.judge(picture(blur: 400)).sharp == nil)
    }

    @Test func keysReachTheList() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try use("pantai", "sawah")
        for i in 0..<30 { try file("other\(i).mov", [direction(100 + i)], labels: "") }
        let both = direction(0).enumerated().map { $0.offset == 1 ? 1 : $0.element }, ids = try (0..<4).map { try file("b\($0).mov", [both], labels: "", taken: Double(9 - $0)) }
        try await suggest()
        let host = NSHostingView(rootView: SuggestionList(footage: footage).frame(width: 800, height: 500))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        (window.isReleasedWhenClosed, window.contentView) = (false, host)
        WindowTests.windows.append(window)
        try await Task.sleep(for: .milliseconds(500))
        func table(_ view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(table).first }
        #expect(window.makeFirstResponder(try #require(table(host))))
        func press(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) async throws {
            window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
            try await Task.sleep(for: .milliseconds(200))
        }
        func rows(_ table: String) throws -> [Int] { try store.rows("SELECT file FROM \(table) ORDER BY file") { $0.int(0) } }
        try await press("\u{F701}", 125, [.function, .numericPad])
        #expect(footage.intake.selection == [ids[1]], "down")
        try await press("\r", 36)
        #expect(try rows("tag") == [ids[1], ids[1]] && footage.intake.selection == [ids[2]])
        try await press("\u{7F}", 51)
        #expect(try rows("declined") == [ids[2], ids[2]] && footage.intake.selection == [ids[3]])
        try await press("2", 19, .option)
        try await press("1", 18)
        #expect(try rows("declined").count == 3 && rows("tag").count == 3 && footage.intake.items.map(\.id) == [ids[0]])
    }

    private func looks() throws -> Int { try store.rows("SELECT count(*) FROM look") { $0.int(0) }[0] }
    private func wait(_ done: () throws -> Bool) async throws { for _ in 0..<200 where try !done() { try await Task.sleep(for: .milliseconds(50)) } }

    @Test func waitsForAnExportAndForTheSetting() async throws {
        defer { try? FileManager.default.removeItem(at: base); UserDefaults.standard.removeObject(forKey: "footageSuggests") }
        #expect(footage.suggests, "on from the start")
        try file("a.mov", [direction(1)], picture: picture())
        footage.suggests = false
        footage.work()
        try await Task.sleep(for: .milliseconds(600))
        #expect(try looks() == 0 && !Footage(base.appending(path: "other")).suggests, "off, and remembered")

        var exporting = true
        footage.exporting = { exporting }
        footage.suggests = true
        try await Task.sleep(for: .milliseconds(1200))
        #expect(try looks() == 0, "the export goes first")
        exporting = false
        try await wait { try looks() == 1 }
        #expect(try looks() == 1)
        // There is no model in this test, and it says so.
        try await wait { footage.problem != nil }
        #expect(footage.problem != nil && footage.intake.items.isEmpty)
    }

    @Test func staysFastWithThousandsOfFiles() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try Suggester(store: store).save(TagWord.standard)
        #expect(try Suggester(store: store).words().map(\.name) == TagWord.standard.map(\.name) && Set(TagWord.standard.map(\.name)).count == 46)
        try store.together { for i in 0..<3000 { try file("c\(i).mov", [direction(i % 500), direction((i * 7) % 500)], labels: "outdoor=2 sky=2 beach=1") } }
        let clock = ContinuousClock()
        let work = try await clock.measure { try await suggest() }, count = footage.intake.items.count
        #expect(count > 100)
        let load = clock.measure { footage.intake.reload() }, decide = clock.measure { footage.intake.decide(footage.intake.selection, accept: true) }
        print("TIMING suggestions for 3000 files: \(work), reading \(count) of them: \(load), one decision: \(decide)")
        #expect(work < .seconds(20) && load < .seconds(1) && decide < .seconds(1))
    }

    // MARK: Pictures

    private func shot(_ view: some View, _ name: String, _ width: Double, _ height: Double) async throws {
        let host = NSHostingView(rootView: view.modifier(PanelStyle()).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
        (window.appearance, window.isReleasedWhenClosed, window.contentView) = (NSAppearance(named: .darkAqua), false, host)
        WindowTests.windows.append(window)
        try await Task.sleep(for: .milliseconds(1200))
        try WindowTests().save(host, name)
    }

    /// Draws the page and the entry in the footage panel when KALA_RENDER names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func render() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try await shot(AIHome(footage: Footage(base.appending(path: "none"), download: footage.download)), "ai-empty", 1200, 740)
        // The page must not start its own work here.
        footage.exporting = { true }
        try await shot(AIHome(footage: footage), "ai-nothing", 1200, 740)
        try Suggester(store: store).save(TagWord.standard)
        for i in 0..<30 { try file("x\(i).mov", [direction(100 + i)], picture: picture(), labels: "") }
        for i in 0..<9 { try file("C100\(i).MP4", [(0..<FootageModel.size).map { $0 % (i + 3) == 0 && $0 < 46 ? 0.5 : 0 }], picture: picture(0.4 + 0.07 * Double(i), blur: i == 2 ? 20 : 0), taken: 1.78e9 + Double(i)) }
        _ = try file("C0999.MP4", [[]], taken: 1.78e9)
        while try await Suggester(store: store).look() {}
        try store.run("UPDATE look SET labels = 'street=2 road=1'")
        try await suggest()
        try await shot(AIHome(footage: footage), "ai-suggestions", 1200, 740)
        for part in [Intake.Part.marked, .words, .about] {
            footage.intake.part = part
            try await shot(AIHome(footage: footage), "ai-\(part)", 1200, 740)
        }
        try await shot(SuggestionSheet(footage: footage), "ai-sheet", 860, 600)
        try await shot(FootagePanel(editor: Editor(), footage: footage) { SideButton(name: "Footage", active: true) {} }, "ai-footage-panel", 460, 560)
    }
}

/// How good the suggestions are, with the real model on photos of your own choice: KALA_PHOTOS names a folder of folders. It only prints; a person has to judge.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KALA_PHOTOS"] != nil && FileManager.default.fileExists(atPath: models.appending(path: "vision.mlmodelc").path)))
@MainActor struct SuggestionQualityTests {
    @Test func printsSuggestions() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "suggest-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        for folder in try FileManager.default.contentsOfDirectory(at: URL(filePath: ProcessInfo.processInfo.environment["KALA_PHOTOS"]!), includingPropertiesForKeys: nil) where folder.hasDirectoryPath {
            let footage = Footage(base.appending(path: folder.lastPathComponent), download: FootageDownload(folder: models))
            let start = ContinuousClock.now
            footage.add(folder: folder)
            func finished() throws -> Bool { try footage.now == nil && footage.places.first.map { $0.total > 0 && $0.done + $0.failed == $0.total } == true && footage.open().rows("SELECT 1 FROM setting WHERE name = 'suggested'") { _ in }.count == 1 }
            for _ in 0..<6000 { if try finished() || footage.problem != nil { break }; try await Task.sleep(for: .milliseconds(50)) }
            #expect(try finished() && footage.problem == nil, "\(footage.problem ?? "")")
            let items = footage.intake.items
            print("PHOTOS \(folder.lastPathComponent): \(footage.places.map(\.total)) files, \(items.count) with suggestions, \(items.flatMap(\.tags).count) tags, \(ContinuousClock.now - start)")
            for item in items.sorted(by: { $0.file.name < $1.file.name }) { print("PHOTO \(folder.lastPathComponent) \(item.file.name) \(item.tags.joined(separator: ", "))") }
            for item in footage.intake.marked { print("MARK \(folder.lastPathComponent) \(item.file.name) \(item.flaws.map(\.text).joined(separator: ", "))") }
        }
    }
}
