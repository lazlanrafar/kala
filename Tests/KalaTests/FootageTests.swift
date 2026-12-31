import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Kala

private let models = URL.applicationSupportDirectory.appending(path: "Kala/models/footage")

private func shell(_ tool: String, _ arguments: String...) throws -> String {
    let p = Process(), out = Pipe()
    (p.executableURL, p.arguments, p.standardOutput, p.standardError) = (URL(filePath: tool), arguments, out, FileHandle.nullDevice)
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw EngineError("\(tool) \(arguments) failed") }
    return String(decoding: data, as: UTF8.self)
}

@Suite(.serialized) @MainActor
struct FootageTests {
    private let base: URL
    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "footage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base.appending(path: "raw/pantai"), withIntermediateDirectories: true)
    }

    private func store() throws -> FootageStore { try FootageStore(base.appending(path: "home/footage/index.sqlite")) }
    private func write(_ name: String, _ text: String, in folder: String = "raw") throws -> URL {
        let url = base.appending(path: folder).appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }
    private func scan(_ store: FootageStore, _ folder: URL) throws {
        let place = try #require(Volume.of(folder))
        try FootageIndexer(store: store).scan(place.volume, place.path)
    }
    private struct Line: Equatable { var name: String; var done, gone: Int }
    private func files(_ store: FootageStore) throws -> [Line] {
        try store.rows("SELECT \(FootageStore.fields), f.done, f.gone FROM file f ORDER BY f.path") { Line(name: FootageStore.file($0).name, done: $0.int(13), gone: $0.int(14)) }
    }
    /// As if the file had been looked at: one moment that points in direction `axis`.
    private func finish(_ store: FootageStore, _ name: String, axis: Int, smile: Int = 0, laugh: Double = 0, at: Double = 1, taken: Double = 0) throws {
        let id = try #require(try store.rows("SELECT \(FootageStore.fields) FROM file f", read: { FootageStore.file($0) }).first { $0.name == name })
        let url = try #require(Volume.connected()[id.volume]).root.appending(path: id.path)
        var v = [Float16](repeating: 0.01, count: FootageModel.size)
        v[axis] = 1
        try store.run("INSERT INTO moment (file, start, end, at, smile, laugh, vector) VALUES (?, ?, ?, ?, ?, ?, ?)", id.id, at - 1, at + 1, at, smile, laugh, v.withUnsafeBytes { Data($0) })
        try store.run("UPDATE file SET done = 1, seconds = 60, height = 1080, width = 1920, taken = ?, hash = ?, model = ? WHERE id = ?", taken, try FootageIndexer.hash(url), store.model, id.id)
    }
    private func direction(_ axis: Int) -> [Float] { (0..<FootageModel.size).map { $0 == axis ? 1 : 0 } }

    @Test func foldersOnlyChangeInTheIndex() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try store(), raw = base.appending(path: "raw")
        let a = try write("pantai/A001.mov", "one"), b = try write("B002.mov", "second")
        _ = try write("notes.txt", "no media")
        _ = try write("M4ROOT/THMBNL/A001.jpg", "camera preview")
        _ = try write(".hidden.mov", "x")
        try scan(store, raw)
        #expect(try files(store) == [Line(name: "B002.mov", done: 0, gone: 0), Line(name: "A001.mov", done: 0, gone: 0)])
        try finish(store, "A001.mov", axis: 1)
        try finish(store, "B002.mov", axis: 2)
        let id = try store.rows("SELECT id FROM file WHERE path LIKE '%A001.mov'") { $0.int(0) }[0]
        try store.run("INSERT INTO tag VALUES (?, 'favorit')", id)

        // Renamed and moved: the same entry with its tags, not read again.
        try FileManager.default.moveItem(at: a, to: raw.appending(path: "ombak pagi.mov"))
        try scan(store, raw)
        #expect(try files(store).map(\.name).sorted() == ["B002.mov", "ombak pagi.mov"] && files(store).allSatisfy { $0.done == 1 && $0.gone == 0 })
        #expect(try store.tags(id) == ["favorit"])

        // Changed on disk: read again. Deleted: out of the results, but known when it comes back.
        try Data("something else".utf8).write(to: b)
        try FileManager.default.removeItem(at: raw.appending(path: "ombak pagi.mov"))
        try scan(store, raw)
        #expect(try files(store) == [Line(name: "B002.mov", done: 0, gone: 0), Line(name: "ombak pagi.mov", done: 1, gone: 1)])
        #expect(try store.search(FootageFilter()).isEmpty)
        _ = try write("back/A001.mov", "one")
        try scan(store, raw)
        #expect(try files(store).contains(Line(name: "A001.mov", done: 1, gone: 0)) && store.tags(id) == ["favorit"])

        // A copy is not looked at again and is listed as a duplicate.
        _ = try write("copy.mov", "one")
        try scan(store, raw)
        #expect(try files(store).filter { $0.done == 1 && $0.gone == 0 }.count == 2)
        #expect(try store.duplicates().map(\.same) == [true])
        #expect(try store.search(FootageFilter(words: "one"), vectors: [direction(1)]).count == 1, "copies are shown once")

        let place = try #require(Volume.of(raw))
        try store.remove(folder: place.path, on: place.volume.id)
        #expect(try files(store).isEmpty && FileManager.default.fileExists(atPath: b.path), "forgetting a folder leaves the files alone")
    }

    @Test func ranksWhatWasAskedFor() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try store()
        for i in 0..<20 { _ = try write("clip\(i).mov", "file \(i)") }
        try scan(store, base.appending(path: "raw"))
        for i in 0..<20 { try finish(store, "clip\(i).mov", axis: 100 + i, smile: i == 7 ? 1 : 0, laugh: i == 8 ? 0.9 : 0, taken: Double(i) * 86400) }
        // Three beaches: with a smile, with laughter, with neither.
        for i in [6, 7, 8] { try finish(store, "clip\(i).mov", axis: 3, smile: i == 7 ? 1 : 0, laugh: i == 8 ? 0.9 : 0, at: 20, taken: Double(i) * 86400) }
        let beach = direction(3)
        func names(_ hits: [FootageHit]) -> [String] { hits.map(\.file.name) }
        #expect(Set(names(try store.search(FootageFilter(words: "pantai"), vectors: [beach])).prefix(3)) == ["clip6.mov", "clip7.mov", "clip8.mov"])
        let glad = try store.search(FootageFilter(words: "senang di pantai"), vectors: [beach])
        #expect(Set(names(glad).prefix(2)) == ["clip7.mov", "clip8.mov"] && glad[0].at == 20, "joy counts when it is asked for")
        #expect(Set(glad.prefix(2).flatMap(\.why)) == ["Smiling", "Laughter or cheers"])

        // Words that were said, and names, are found without the model.
        let said = try store.rows("SELECT id FROM file WHERE path LIKE '%clip4.mov'") { $0.int(0) }[0]
        try store.run("INSERT INTO said VALUES (?, 0, 2, 'aku pindah ke Bali')", said)
        #expect(names(try store.search(FootageFilter(words: "pindah"))) == ["clip4.mov"])
        #expect(names(try store.search(FootageFilter(words: "clip11"))) == ["clip11.mov"])
        try store.run("INSERT INTO tag VALUES (?, 'liburan')", said)
        #expect(names(try store.search(FootageFilter(tag: "Liburan"))) == ["clip4.mov"])

        // Without words: the newest first, one entry for each file.
        let all = try store.search(FootageFilter())
        #expect(all.count == 20 && all[0].file.name == "clip19.mov")
        #expect(try store.search(FootageFilter(from: Date(timeIntervalSince1970: 18 * 86400))).count == 2)
        #expect(try store.search(FootageFilter(lines: 2160)).isEmpty && store.search(FootageFilter(kind: .image)).isEmpty)

        let wish = FootageFilter(words: "pantai", kind: .video, speech: false)
        try store.save("Pantai", wish)
        #expect(try store.collections().map(\.filter) == [wish])
    }

    /// A file that is read again gets new moments. A search that began before must not stop the app.
    @Test func searchesWhileFilesAreReadAgain() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try store()
        for i in 0..<20 { _ = try write("\(i).mov", "\(i)") }
        try scan(store, base.appending(path: "raw"))
        for i in 0..<20 { try finish(store, "\(i).mov", axis: i) }
        let reading = Task.detached {
            while !Task.isCancelled {
                try store.run("UPDATE moment SET id = id + 1000")
                try? await Task.sleep(for: .microseconds(200))
            }
        }
        let vector = direction(3)
        for _ in 0..<200 { #expect(try await Task.detached { try store.search(FootageFilter(words: "x"), vectors: [vector]).count }.value == 20) }
        reading.cancel()
        try await reading.value
    }

    @Test func findsSimilarMoments() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let footage = Footage(base.appending(path: "home"), download: FootageDownload(folder: base.appending(path: "none"))), store = try footage.open(), editor = Editor()
        for name in ["a.mov", "twin.mov", "b.mov", "c.mov", "d.mov", "old.mov"] { _ = try write(name, name == "twin.mov" ? "a.mov" : name) }
        try scan(store, base.appending(path: "raw"))
        // The same shot at 1 and 4 seconds, and again much later. Its copy has the same.
        for name in ["a.mov", "twin.mov"] { for at in [1.0, 4, 30] { try finish(store, name, axis: 3, at: at) } }
        for at in [1.0, 10, 20, 30, 40] { try finish(store, "b.mov", axis: 3, at: at, taken: 86400) }
        try finish(store, "c.mov", axis: 4)
        try finish(store, "d.mov", axis: 5)
        try finish(store, "old.mov", axis: 3)
        try store.run("UPDATE file SET model = 'old' WHERE path LIKE '%old.mov'")
        let all = try store.search(FootageFilter(), limit: 100)
        let hit = try #require(try store.search(FootageFilter(words: "x"), vectors: [direction(3)]).first { ["a.mov", "twin.mov"].contains($0.file.name) && $0.at == 1 })
        func similar(_ filter: FootageFilter = FootageFilter()) async throws -> [String] {
            try await footage.find(filter, like: footage.like, in: editor.project).map { "\($0.file.name) \(Int($0.at))" }
        }

        footage.findSimilar(to: hit)
        #expect(footage.like?.hit == hit && footage.problem == nil)
        let found = try await similar()
        #expect(Set(found.prefix(4)) == ["\(hit.file.name) 30", "b.mov 1", "b.mov 10", "b.mov 20"], "\(found)")
        #expect(Set(found.dropFirst(4)) == ["c.mov 1", "d.mov 1"], "no copy, no neighbour, and nothing without a vector: \(found)")
        // Words are not used meanwhile, other filters are.
        #expect(try await similar(FootageFilter(words: "c")) == found)
        #expect(try await similar(FootageFilter(from: Date(timeIntervalSince1970: 86400))) == ["b.mov 1", "b.mov 10", "b.mov 20"])
        #expect(try await similar(FootageFilter(without: "b"))[0] == "\(hit.file.name) 30")

        // Read again, so that every moment has another id.
        try store.run("UPDATE moment SET id = id + 1000")
        #expect(try await similar() == found && store.vector(of: hit)?.count == FootageModel.size)

        footage.findSimilar(to: try #require(all.first { $0.file.name == "old.mov" }))
        #expect(footage.problem?.contains("old.mov") == true && footage.like?.hit == hit, "says so, and keeps what is there")
        footage.findSimilar(to: nil)
        #expect(footage.like == nil)
    }

    @Test func leavesOutWhatIsNotWanted() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try store(), raw = base.appending(path: "raw")
        for name in ["beach.mov", "crowd.mov", "orang di pantai.mov", "orange.mov", "tagged.mov", "said.mov", "unread.mov"] + (0..<12).map({ "other\($0).mov" }) { _ = try write(name, name) }
        try scan(store, raw)
        func id(_ name: String) throws -> Int { try #require(try store.rows("SELECT id FROM file WHERE path LIKE ?", ["%/" + name]) { $0.int(0) }.first) }
        for (i, name) in ["beach.mov", "crowd.mov", "orang di pantai.mov", "orange.mov", "tagged.mov", "said.mov"].enumerated() { try finish(store, name, axis: 3, taken: Double(50 - i)) }
        for i in 0..<12 { try finish(store, "other\(i).mov", axis: 100 + i, taken: Double(i)) }
        try finish(store, "said.mov", axis: 3, at: 20, taken: 45)
        try finish(store, "unread.mov", axis: 3, taken: 60)
        try store.run("UPDATE file SET model = 'old' WHERE id = ?", try id("unread.mov"))
        // The crowd is on the beach and shows people.
        var both = [Float16](repeating: 0.01, count: FootageModel.size)
        (both[3], both[7]) = (1, 1)
        try store.run("UPDATE moment SET vector = ? WHERE file = ?", both.withUnsafeBytes { Data($0) }, try id("crowd.mov"))
        try store.run("INSERT INTO tag VALUES (?, 'Orang')", try id("tagged.mov"))
        try store.run("INSERT INTO tag VALUES (?, 'liburan')", try id("unread.mov"))
        try store.run("INSERT INTO said VALUES (?, 0, 2, 'ada orang-orang di sana')", try id("said.mov"))
        func names(_ filter: FootageFilter, _ without: [[Float]] = []) throws -> [String] { try store.search(filter, vectors: filter.words.isEmpty ? [] : [direction(3)], without: without).map { "\($0.file.name) \(Int($0.at))" } }

        let plain = try names(FootageFilter(words: "laut"))
        #expect(plain.prefix(7).contains("crowd.mov 1") && plain.contains("orang di pantai.mov 1"))
        // Without the model: names, tags and what was said, as whole words, and only the moment in which it was said.
        let text = try names(FootageFilter(words: "laut", without: "orang"))
        #expect(Set(text.prefix(4)) == ["beach.mov 1", "crowd.mov 1", "orange.mov 1", "said.mov 20"], "\(text)")
        #expect(!text.contains { $0.hasPrefix("orang di") || $0.hasPrefix("tagged") || $0 == "said.mov 1" })
        #expect(try !names(FootageFilter(words: "laut", without: "mobil,  Di Pantai ,")).contains("orang di pantai.mov 1"), "each part between commas counts")
        // With it: the picture goes down.
        let seen = try names(FootageFilter(words: "laut", without: "orang"), [direction(7)])
        #expect(Set(seen.prefix(3)) == ["beach.mov 1", "orange.mov 1", "said.mov 20"] && seen.contains("crowd.mov 1"), "\(seen)")
        // By date it comes last.
        let dated = try names(FootageFilter(without: "orang"), [direction(7)])
        #expect(dated.prefix(3) == ["unread.mov 1", "beach.mov 1", "orange.mov 1"] && dated.last == "crowd.mov 1", "\(dated)")

        // A file without a vector gets the same score as before.
        func score(_ without: [[Float]]) throws -> Double? { try store.search(FootageFilter(words: "liburan", without: "orang"), vectors: [direction(3)], without: without).first { $0.file.name == "unread.mov" }?.score }
        #expect(try score([]) == 0.5 && score([direction(7)]) == 0.5)
    }

    @Test func knowsWhereCopiesAre() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try store()
        for name in ["both.mov", "only.mov", "twice.mov", "twice too.mov", "maybe.mov", "deleted.mov", "unknown.mov"] { _ = try write(name, name.hasPrefix("twice") ? "twice" : name) }
        try scan(store, base.appending(path: "raw"))
        for (i, name) in ["both.mov", "only.mov", "twice.mov", "twice too.mov", "maybe.mov", "deleted.mov", "unknown.mov"].enumerated() { try finish(store, name, axis: i) }
        // Another drive, not connected: a copy, one that is gone, and one of the same size that was not read yet.
        try store.run("INSERT INTO volume VALUES ('B', 'Arsip')")
        let copy = "INSERT INTO file (volume, path, bytes, date, hash, kind, done, gone) SELECT 'B', path, bytes, date, "
        try store.run(copy + "hash, kind, 1, 0 FROM file WHERE path LIKE '%/both.mov'")
        try store.run(copy + "hash, kind, 1, 1 FROM file WHERE path LIKE '%/deleted.mov'")
        try store.run("INSERT INTO file (volume, path, bytes, date, kind) VALUES ('B', 'x.mov', 99, 0, 'video')")
        try store.run("UPDATE file SET bytes = 99 WHERE path LIKE '%/maybe.mov'")
        try store.run("UPDATE file SET hash = NULL WHERE path LIKE '%/unknown.mov'")

        let hits = Dictionary(uniqueKeysWithValues: try store.search(FootageFilter()).filter { $0.file.volume != "B" }.map { ($0.file.name, $0) })
        #expect(hits["both.mov"]?.copies == ["B"] && hits["both.mov"]?.single == false)
        #expect(hits.filter { $0.key != "both.mov" }.allSatisfy { $0.value.copies.isEmpty })
        let single = Set(try store.search(FootageFilter(single: true)).map(\.file.name))
        #expect(single.count == 3 && single.isSuperset(of: ["only.mov", "deleted.mov"]) && single.contains { $0.hasPrefix("twice") }, "\(single)")
        #expect(Set(hits.values.filter(\.single).map(\.file.name)) == single)
    }

    @Test func collectionsFromBeforeStillOpen() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try store()
        try store.run("INSERT INTO collection VALUES ('Lama', '{\"words\":\"pantai\",\"speech\":true}')")
        #expect(try store.collections().map(\.filter) == [FootageFilter(words: "pantai", speech: true)])
        let new = FootageFilter(words: "pantai", without: "orang", single: true)
        try store.save("Lama", new)
        #expect(try store.collections().map(\.filter) == [new])
    }

    /// Draws the panel when KALA_RENDER names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func render() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let footage = Footage(base.appending(path: "home"), download: FootageDownload(folder: base.appending(path: "none"))), store = try footage.open(), editor = Editor()
        for i in 0..<9 { _ = try write("C100\(i).MP4", "\(i)") }
        try scan(store, base.appending(path: "raw"))
        for i in 0..<9 { try finish(store, "C100\(i).MP4", axis: i % 3, taken: 1.78e9 + Double(i) * 9000) }
        try store.run("INSERT INTO volume VALUES ('B', 'Arsip')")
        try store.run("INSERT INTO file (volume, path, bytes, date, hash, kind) SELECT 'B', path, bytes, date, hash, kind FROM file WHERE path LIKE '%C1008.MP4'")
        func shot(_ view: some View, _ name: String, _ width: Double, _ height: Double) async throws {
            let host = NSHostingView(rootView: view.modifier(PanelStyle()).foregroundStyle(Theme.text).font(.system(size: 12)).accentTint())
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
            (window.appearance, window.isReleasedWhenClosed, window.contentView) = (NSAppearance(named: .darkAqua), false, host)
            WindowTests.windows.append(window)
            try await Task.sleep(for: .milliseconds(1200))
            try WindowTests().save(host, name)
        }
        let panel = FootagePanel(editor: editor, footage: footage) { SideButton(name: "Footage", active: true) {} }
        try await shot(panel, "footage", 460, 560)
        let hit = try #require(footage.hits.first)
        #expect(hit.copies == ["B"])
        try await shot(MomentView(editor: editor, footage: footage, hit: hit), "footage-moment", 472, 420)
        footage.filter.without = "orang"
        footage.findSimilar(to: hit)
        try await shot(panel, "footage-similar", 460, 560)
        try await shot(FootageFilters(footage: footage, inProject: true), "footage-filters", 360, 480)
    }

    private func waiting(_ store: FootageStore) throws -> [String] {
        try store.rows("SELECT \(FootageStore.fields) FROM file f WHERE \(FootageStore.waiting) ORDER BY path", [store.model]) { FootageStore.file($0).name }
    }

    @Test func aNewModelReadsAgainAndLosesNothing() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appending(path: "home/index.sqlite"), raw = base.appending(path: "raw")
        for name in ["a.mov", "b.mov", "c.mov"] { _ = try write(name, name) }
        do {
            let store = try FootageStore(file, model: "old")
            try scan(store, raw)
            for (i, name) in ["a.mov", "b.mov", "c.mov"].enumerated() { try finish(store, name, axis: i + 1) }
            try store.run("INSERT INTO tag SELECT id, 'liburan' FROM file WHERE path LIKE '%a.mov'")
            try store.run("INSERT INTO said SELECT id, 0, 2, 'aku pindah ke Bali' FROM file WHERE path LIKE '%b.mov'")
            try store.run("INSERT INTO picture SELECT id, x'01' FROM moment")
        }
        let store = try FootageStore(file)
        func found(_ words: String, _ axis: Int) throws -> [String] { try store.search(FootageFilter(words: words), vectors: [direction(axis)]).map(\.file.name) }
        #expect(try waiting(store) == ["a.mov", "b.mov", "c.mov"])
        #expect(try store.rows("SELECT count(*) FROM moment JOIN picture ON moment = id") { $0.int(0) } == [3])
        #expect(try found("liburan", 3) == ["a.mov"] && found("pindah", 3) == ["b.mov"] && store.search(FootageFilter()).count == 3)
        #expect(try found("ombak", 3).isEmpty, "a vector of the old model is not compared")

        // Read again: found by its picture, and no longer waiting.
        try store.run("DELETE FROM moment WHERE file = (SELECT id FROM file WHERE path LIKE '%c.mov')")
        try finish(store, "c.mov", axis: 3)
        #expect(try found("ombak", 3) == ["c.mov"] && waiting(store) == ["a.mov", "b.mov"])

        // Could not be read again: still known, asked for once, and its old vector is gone.
        let a = try store.rows("SELECT id FROM file WHERE path LIKE '%a.mov'") { $0.int(0) }[0]
        try store.failed(a, "damaged")
        #expect(try waiting(store) == ["b.mov"] && found("liburan", 1).first == "a.mov" && found("ombak", 1) == ["c.mov"])
        // Never read before: not in the results.
        _ = try write("d.mov", "d")
        try scan(store, raw)
        try store.failed(try store.rows("SELECT id FROM file WHERE path LIKE '%d.mov'") { $0.int(0) }[0], "damaged")
        #expect(try waiting(store) == ["b.mov"] && store.search(FootageFilter()).count == 3)
    }

    @Test func anIndexFromBeforeKeepsWhatItKnows() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appending(path: "home/index.sqlite")
        for name in ["a.mov", "b.mov"] { _ = try write(name, name) }
        do {
            let store = try FootageStore(file)
            try scan(store, base.appending(path: "raw"))
            try finish(store, "a.mov", axis: 1)
            try store.run("ALTER TABLE file DROP COLUMN model")
            try store.run("INSERT INTO setting VALUES ('model', ?)", FootageModel.version)
        }
        for _ in 0..<2 {
            let store = try FootageStore(file)
            #expect(try waiting(store) == ["b.mov"] && store.search(FootageFilter(words: "ombak"), vectors: [direction(1)]).map(\.file.name) == ["a.mov"])
        }
        #expect(try waiting(FootageStore(file, model: "new")) == ["a.mov", "b.mov"])
    }

    /// A small disk image stands in for an external drive.
    @Test func searchesWithoutTheDriveAndKnowsItAfterARename() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let image = base.appending(path: "drive.dmg"), name = "GTEST\(Int.random(in: 1000...9999))"
        _ = try shell("/usr/bin/hdiutil", "create", "-size", "20m", "-fs", "ExFAT", "-volname", name, image.path)
        func attach() throws -> URL {
            let out = try shell("/usr/bin/hdiutil", "attach", "-nobrowse", "-noautoopen", image.path)
            return URL(filePath: String(out[try #require(out.range(of: "/Volumes/")).lowerBound...].split(separator: "\n")[0]))
        }
        func detach(_ url: URL) throws { _ = try shell("/usr/bin/hdiutil", "detach", "-force", url.path) }
        let drive = try attach()
        try Data("clip".utf8).write(to: drive.appending(path: "C0001.mov"))

        let footage = Footage(base.appending(path: "home"), download: FootageDownload(folder: base.appending(path: "none")))
        let store = try footage.open()
        try scan(store, drive)
        try finish(store, "C0001.mov", axis: 1)
        footage.refresh()
        #expect(footage.places.map(\.drive) == [name] && footage.places[0].url != nil)
        let editor = Editor()
        var hit = try #require(try await footage.find(FootageFilter(), in: editor.project).first)
        #expect(footage.url(hit.file)?.lastPathComponent == "C0001.mov")

        try detach(drive)
        footage.refresh()
        #expect(footage.places[0].url == nil)
        hit = try #require(try await footage.find(FootageFilter(words: "C0001"), in: editor.project).first)
        #expect(footage.url(hit.file) == nil)
        await footage.add(hit, to: editor)
        #expect(footage.problem?.contains(name) == true && editor.project.media.isEmpty, "\(footage.problem ?? "")")
        let answer = try #require(try await FootageTools.call("search_footage", ["words": "C0001"], editor, footage))
        #expect(answer.text.contains("not_connected") && answer.text.contains(name))
        await #expect(throws: AgentError.self) { _ = try await FootageTools.call("import_footage", ["moments": [Double(hit.id)]], editor, footage) }

        // Another name and another place in Finder, the same drive.
        let again = try attach()
        _ = try shell("/usr/sbin/diskutil", "rename", again.path, "NEW\(name.suffix(4))")
        let renamed = URL(filePath: "/Volumes/NEW\(name.suffix(4))")
        defer { try? detach(renamed) }
        #expect(footage.url(hit.file)?.path == renamed.path + "/C0001.mov")
        try scan(store, renamed)
        #expect(try files(store) == [Line(name: "C0001.mov", done: 1, gone: 0)])
        footage.refresh()
        #expect(footage.places.count == 1 && footage.places[0].drive.hasPrefix("NEW"))
    }

    @Test func downloadsOnceAndRefusesDamage() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        _ = try write("part.bin", "hello", in: "web")
        let good = FootageDownload.File(path: "part.bin", name: "part.bin", bytes: 5, sha256: "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        let bad = FootageDownload.File(path: "part.bin", name: "part.bin", bytes: 5, sha256: "00")
        let folder = base.appending(path: "home/models/footage")
        let broken = FootageDownload(folder: folder, files: [bad], source: base.appending(path: "web"))
        await broken.start()?.value
        #expect(!broken.ready && broken.problem?.contains("damaged") == true && !FileManager.default.fileExists(atPath: folder.path))
        let fine = FootageDownload(folder: folder, files: [good], source: base.appending(path: "web"))
        await fine.start()?.value
        #expect(fine.ready && fine.problem == nil && fine.progress == nil)

        // A later version with files of the same names is not the one that is here.
        func later(_ version: String) -> FootageDownload { FootageDownload(folder: folder, files: [good], source: base.appending(path: "web"), version: version) }
        #expect(later(FootageModel.version).ready && !later("next").ready)
        let next = later("next")
        await next.start()?.value
        #expect(next.ready && later("next").ready && !later(FootageModel.version).ready)
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.deletingLastPathComponent().path).filter { $0.hasPrefix("footage.old-") }
        #expect(kept.count == 1 && FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().appending(path: kept[0] + "/part.bin").path), "the older model is not deleted")

        // Installed before versions were noted: no new download for the version of that time.
        try FileManager.default.removeItem(at: folder.appending(path: "version.txt"))
        #expect(later("embeddinggemma-2 v6.0.2 512").ready && !later("next").ready)
    }

    @Test func agentTagsButCannotTouchFiles() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let footage = Footage(base.appending(path: "home"), download: FootageDownload(folder: base.appending(path: "none"))), editor = Editor(), store = try footage.open()
        await #expect(throws: AgentError.self) { _ = try await FootageTools.call("search_footage", ["words": "x"], editor, footage) }
        let url = try write("a.mov", "one")
        try scan(store, base.appending(path: "raw"))
        try finish(store, "a.mov", axis: 1)
        let id = Double(try store.rows("SELECT id FROM file") { $0.int(0) }[0])
        let done = try #require(try await FootageTools.call("tag_footage", ["files": [id], "tags": ["pantai"], "collection": "Pantai", "tag": "pantai"], editor, footage))
        #expect(done.text.contains("No footage file changed") && footage.collections.map(\.name) == ["Pantai"])
        #expect(try store.search(footage.collections[0].filter).count == 1 && FileManager.default.fileExists(atPath: url.path))
        await #expect(throws: AgentError.self) { _ = try await FootageTools.call("tag_footage", ["files": [999999.0], "tags": ["x"]], editor, footage) }
        #expect(try await FootageTools.call("get_project", [:], editor, footage) == nil)
    }
}

/// The whole way with the real model, when it is installed on this Mac.
@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: models.appending(path: "vision.mlmodelc").path)))
@MainActor struct FootageModelTests {
    @Test func findsThePictureThatWasDescribed() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "footage-" + UUID().uuidString), raw = base.appending(path: "raw")
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // Drawn scenes: a red circle, then a black screen, then blue stripes, with a voice under the end.
        _ = try shell("/usr/bin/say", "-o", base.appending(path: "voice.aiff").path, "Today we go to the beach with all our friends and we stay until the sun goes down.")
        _ = try shell("/opt/homebrew/bin/ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=white:s=640x360:r=24:d=6,geq=r='255':g='if(lt(hypot(X-320,Y-180),120),0,255)':b='if(lt(hypot(X-320,Y-180),120),0,255)'",
                      "-f", "lavfi", "-i", "color=black:s=640x360:r=24:d=4", "-f", "lavfi", "-i", "color=white:s=640x360:r=24:d=6,geq=r='if(mod(floor(X/40),2),0,255)':g='if(mod(floor(X/40),2),0,255)':b='255'",
                      "-i", base.appending(path: "voice.aiff").path, "-filter_complex", "[0][1][2]concat=n=3[v];[3]apad=whole_dur=16[a]", "-map", "[v]", "-map", "[a]", "-shortest", raw.appending(path: "scenes.mp4").path)
        let footage = Footage(base.appending(path: "home"), download: FootageDownload(folder: models)), editor = Editor()
        footage.add(folder: raw)
        for _ in 0..<1200 { if footage.places.first?.done == 1, footage.now == nil { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(footage.places.map(\.done) == [1] && footage.problem == nil, "\(footage.problem ?? "")")
        let red = try #require(try await footage.find(FootageFilter(words: "lingkaran merah"), also: ["a red circle"], in: editor.project).first)
        let blue = try #require(try await footage.find(FootageFilter(words: "garis-garis biru"), also: ["blue stripes"], in: editor.project).first)
        #expect(red.at < 6 && blue.at >= 10 && red.end <= 9, "\(red.at) \(blue.at)")
        #expect(red.file.speech && red.file.width == 640 && red.file.fps == 24)
        // Two moments are too few to change places: each stands out by exactly one step. The scores show what was pushed.
        func scores(_ without: String?) async throws -> [Int: Double] { Dictionary(uniqueKeysWithValues: try await footage.find(FootageFilter(words: "a drawing", without: without), in: editor.project).map { ($0.id, $0.score) }) }
        let before = try await scores(nil), after = try await scores("a red circle")
        #expect(after[red.id]! < before[red.id]! - 1 && abs(after[blue.id]! - before[blue.id]!) < 0.01, "\(before) \(after)")
        footage.findSimilar(to: red)
        #expect(try #require(try await footage.find(FootageFilter(), like: footage.like, in: editor.project).first).at >= 10, "not the moment itself")

        await footage.add(blue, to: editor)
        let clip = try #require(editor.project.tracks[editor.project.mainIndex].clips.first)
        #expect(clip.sourceIn > 9 * 24 && clip.duration > 24 && clip.duration <= 6 * 24)
        #expect(try await footage.find(FootageFilter(used: true), in: editor.project).count == 1)
        #expect(try await FootageTools.call("view_footage", ["moments": [Double(red.id), Double(blue.id)]], editor, footage)?.jpeg != nil)
        let taken = try #require(try await FootageTools.call("import_footage", ["moments": [Double(red.id)]], editor, footage))
        #expect(taken.text.contains("source_out") && editor.project.media.count == 1, "the file is in the library once: \(taken.text)")

        // Read once more, as for a new model: the words that were heard stay, and it can be found meanwhile.
        let store = try footage.open()
        try store.run("INSERT INTO said VALUES (?, 11, 15, 'today we go to the beach')", red.file.id)
        try store.run("UPDATE file SET model = 'old'")
        #expect(try await footage.find(FootageFilter(words: "beach"), in: editor.project).map(\.file.id) == [red.file.id])
        footage.refresh()
        #expect(footage.places.map(\.done) == [0])
        footage.work()
        for _ in 0..<1200 { if footage.places.first?.done == 1, footage.now == nil { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(try store.rows("SELECT model, (SELECT count(*) FROM said) FROM file") { "\($0.text(0)!) \($0.int(1))" } == [FootageModel.version + " 1"])
    }
}
