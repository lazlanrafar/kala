import AVFoundation
import Foundation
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
        #expect(done.text.contains("no file on disk") && footage.collections.map(\.name) == ["Pantai"])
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
