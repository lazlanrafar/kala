import AVFoundation
import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import Kala

/// Support files in `.kala`. A "Mac" is an index in a folder of its own.
@Suite(.serialized) @MainActor
struct FootageSupportTests {
    private let base: URL, raw: URL
    init() throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "support-" + UUID().uuidString)
        raw = base.appending(path: "raw")
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
    }

    // MARK: Helpers

    private func mac(_ name: String, model: String = FootageModel.version) throws -> FootageStore { try FootageStore(base.appending(path: "\(name)/footage/index.sqlite"), model: model) }
    private func put(_ name: String, _ text: String? = nil, in folder: URL? = nil) throws {
        let url = (folder ?? raw).appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((text ?? "footage " + name).utf8).write(to: url)
    }
    @discardableResult private func scan(_ store: FootageStore, _ folder: URL? = nil) throws -> FootageSupport.Report {
        let place = try #require(Volume.of(folder ?? raw))
        return try FootageIndexer(store: store).scan(place.volume, place.path)
    }
    private func id(_ store: FootageStore, _ name: String) throws -> Int { try #require(try store.rows("SELECT id, path FROM file WHERE gone = 0") { ($0.int(0), ($0.text(1)! as NSString).lastPathComponent) }.first { $0.1 == name }?.0, "\(name)") }
    private static let picture: Data = {
        let context = CGContext(data: nil, width: 288, height: 162, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for i in 0..<400 {
            context.setFillColor(CGColor(srgbRed: Double(i * 7 % 13) / 13, green: Double(i * 5 % 11) / 11, blue: Double(i % 17) / 17, alpha: 1))
            context.fill(CGRect(x: i * 37 % 288, y: i * 23 % 162, width: 24, height: 18))
        }
        return FootageIndexer.jpeg(context.makeImage()!, 288, 0.5)!
    }()
    private func vector(_ axis: Int) -> Data {
        var v = [Float16](repeating: 0.01, count: FootageModel.size)
        v[axis] = 1
        return v.withUnsafeBytes { Data($0) }
    }
    /// As if the file had been looked at.
    private func read(_ store: FootageStore, _ name: String, moments: Int = 3, said: [(Double, Double, String)] = []) throws {
        var file = try store.rows("SELECT \(FootageStore.fields) FROM file f WHERE id = ?", [try id(store, name)]) { FootageStore.file($0) }[0]
        file.hash = try FootageIndexer.hash(try #require(Volume.connected()[file.volume]).root.appending(path: file.path))
        (file.seconds, file.fps, file.width, file.height, file.camera, file.profile, file.taken, file.speech) = (61.5, 23.976, 3840, 2160, "Sony ILCE-7M4", "S-LOG3", Date(timeIntervalSince1970: 1.78e9 + 0.125), !said.isEmpty)
        try store.learn(file, (0..<moments).map { i in
            .init(start: Double(i) * 7.3, end: Double(i + 1) * 7.3, at: Double(i) * 7.3 + 1.001, smile: i % 3, laugh: Double(i % 4) / 4, vector: file.kind == .audio ? nil : vector(i % 500), jpeg: file.kind == .audio ? nil : Self.picture)
        }, said, model: store.model)
    }
    private func write(_ store: FootageStore) throws -> FootageSupport.Report {
        let support = FootageSupport(store: store), mounted = Volume.connected()
        var report = FootageSupport.Report()
        for folder in try support.pending(mounted) { try support.sync(folder.volume, folder.path, write: true, &report) }
        return report
    }
    private func pending(_ store: FootageStore) throws -> Int { try FootageSupport(store: store).pending(Volume.connected()).count }
    /// Everything that is known, without the ids of this index.
    private func dump(_ store: FootageStore) throws -> [String] {
        try store.rows("SELECT path, bytes, date, hash, kind, seconds, fps, width, height, camera, profile, taken, speech, done, model FROM file WHERE gone = 0 ORDER BY path") { r in (0..<15).map { r.text($0) ?? "-" }.joined(separator: " ") }
            + store.rows("SELECT f.path, start, end, at, smile, laugh, hex(vector), hex(jpeg) FROM moment m JOIN file f ON f.id = m.file LEFT JOIN picture ON moment = m.id ORDER BY 1, 4") { r in (0..<8).map { r.text($0) ?? "-" }.joined(separator: " ") }
            + store.rows("SELECT f.path, start, end, text FROM said s JOIN file f ON f.id = s.file ORDER BY 1, 2") { r in (0..<4).map { r.text($0) ?? "-" }.joined(separator: " ") } + opinions(store)
    }
    private func opinions(_ store: FootageStore) throws -> [String] {
        try ["SELECT f.path, 'tag', name FROM tag t JOIN file f ON f.id = t.file", "SELECT f.path, 'declined', name FROM declined t JOIN file f ON f.id = t.file", "SELECT f.path, 'mark', at || ' ' || keep FROM mark t JOIN file f ON f.id = t.file"].flatMap {
            try store.rows($0 + " ORDER BY 1, 3") { "\(($0.text(0)! as NSString).lastPathComponent) \($0.text(1)!) \($0.text(2)!)" }
        }
    }
    /// The checksum of every file that is not in `.kala`.
    private func sums(_ folder: URL? = nil) throws -> [String: String] {
        let folder = folder ?? raw
        return Dictionary(uniqueKeysWithValues: try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { !$0.contains(".kala") && !$0.contains("._") && !$0.hasPrefix(".") }.compactMap { path in
            let url = folder.appending(path: path), v = try url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard v.isRegularFile == true else { return nil }
            return (path, SHA256.hash(data: try Data(contentsOf: url)).description + " \(v.contentModificationDate!)")
        })
    }
    private func support(_ folder: URL? = nil) throws -> [String] {
        let folder = folder ?? raw
        return try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.contains(".kala/") && !$0.contains("/._") }.map { $0.replacing(#/user-\w{8}/#, with: "user-ID") }.sorted()
    }
    private func lock(_ names: [String], _ mode: Int) throws { for name in names { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: raw.appending(path: name).path) } }
    /// Takes a file apart, changes it, and closes it again with a right checksum.
    private func forge(_ url: URL, format: Int = FootageSupport.format, _ change: (inout [String: Any], inout Data) -> Void = { _, _ in }) throws {
        let all = try Data(contentsOf: url), end = try #require(all.firstIndex(of: 10)), sizes = String(decoding: all[..<end], as: UTF8.self).split(separator: " ").compactMap { Int($0) }
        var head = try #require(try JSONSerialization.jsonObject(with: all.dropFirst(end + 1).prefix(sizes[1])) as? [String: Any]), data = Data(all.suffix(sizes[2]))
        change(&head, &data)
        try FootageSupport.seal(try JSONSerialization.data(withJSONObject: head), data, footage: sizes[3], format: format).write(to: url)
    }
    private func disk(_ arguments: String...) throws { try run("/usr/bin/hdiutil", arguments) }
    private func run(_ tool: String, _ arguments: [String]) throws {
        let p = Process()
        (p.executableURL, p.arguments, p.standardOutput, p.standardError) = (URL(filePath: tool), arguments, FileHandle.nullDevice, FileHandle.nullDevice)
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw EngineError("\(tool) \(arguments) failed") }
    }

    // MARK: Another Mac

    @Test func anotherMacKnowsAllWithoutReadingTheFootage() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let names = ["pantai/A001.MP4", "pantai/ombak é.wav", "foto/1.jpg", "foto/2.jpg", "B 2.mov"]
        for name in names { try put(name) }
        let before = try sums(), a = try mac("a")
        try scan(a)
        try read(a, "A001.MP4", moments: 40, said: [(1, 2.5, "aku pindah ke Bali"), (4, 5, "“ya”")])
        try read(a, "ombak é.wav", moments: 1)
        for name in ["1.jpg", "2.jpg"] { try read(a, name, moments: 1) }
        try read(a, "B 2.mov", moments: 0)
        for (name, tag) in [("A001.MP4", "liburan"), ("A001.MP4", "Pantai/Senang"), ("1.jpg", "liburan")] { try a.run("INSERT INTO tag VALUES (?, ?)", try id(a, name), tag) }
        try a.run("INSERT INTO declined VALUES (?, 'mobil')", try id(a, "A001.MP4"))
        let hits = try a.search(FootageFilter(words: "x"), vectors: [(0..<FootageModel.size).map { $0 == 4 ? 1 : 0 }])
        try a.mark(hits[0], true)
        #expect(try write(a) == .init() && pending(a) == 0)
        #expect(try support() == [".kala/B 2.mov.kala", "foto/.kala/photos.kala", "foto/.kala/user-ID.kala", "pantai/.kala/A001.MP4.kala", "pantai/.kala/ombak é.wav.kala", "pantai/.kala/user-ID.kala"])
        #expect(try sums() == before, "the footage did not change, and neither did its date")

        // Not one byte of the footage can be read now.
        try lock(names, 0)
        let b = try mac("b")
        #expect(try scan(b) == .init())
        try lock(names, 0o644)
        #expect(try dump(b) == dump(a) && dump(b).count > 50)
        #expect(try pending(b) == 0, "nothing to write: it all stands there")
        #expect(try b.search(FootageFilter(tag: "liburan")).count == 2)
        // A second scan reads and writes nothing, and `.kala` is no footage.
        let state = try dump(b)
        #expect(try scan(b) == .init() && dump(b) == state && pending(b) == 0)
        // What cannot be known is not taken: the same name and size, another date and other bytes.
        try put("B 2.mov", "FOOTAGE B 2.mov")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1e9)], ofItemAtPath: raw.appending(path: "B 2.mov").path)
        let c = try mac("c")
        try scan(c)
        #expect(try c.rows("SELECT path FROM file WHERE done = 0") { ($0.text(0)! as NSString).lastPathComponent } == ["B 2.mov"])
    }

    @Test func knowsFootageUnderAnotherNameAndDate() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["day/C1.MP4", "day/C2.MP4", "day/1.jpg", "day/2.jpg"] { try put(name) }
        let a = try mac("a")
        try scan(a)
        for name in ["C1.MP4", "C2.MP4", "1.jpg", "2.jpg"] { try read(a, name) }
        try a.run("INSERT INTO tag VALUES (?, 'satu')", try id(a, "C1.MP4"))
        try a.run("INSERT INTO tag VALUES (?, 'foto')", try id(a, "1.jpg"))
        _ = try write(a)
        let files = FileManager.default
        // The folder and files get other names in Finder, and one gets another date, as after a copy.
        try files.moveItem(at: raw.appending(path: "day"), to: raw.appending(path: "hari"))
        try files.moveItem(at: raw.appending(path: "hari/C1.MP4"), to: raw.appending(path: "hari/ombak.MP4"))
        try files.moveItem(at: raw.appending(path: "hari/1.jpg"), to: raw.appending(path: "hari/laut.jpg"))
        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1.5e9)], ofItemAtPath: raw.appending(path: "hari/C2.MP4").path)
        let b = try mac("b")
        #expect(try scan(b) == .init())
        #expect(try b.rows("SELECT count(*) FROM file WHERE done = 1") { $0.int(0) } == [4])
        #expect(try opinions(b) == ["laut.jpg tag foto", "ombak.MP4 tag satu"])
        #expect(try support().contains("hari/.kala/ombak.MP4.kala") && !support().contains("hari/.kala/C1.MP4.kala"), "the support file has the new name too")
        // The Mac that wrote them finds them again as well.
        try scan(a)
        _ = try write(a)
        #expect(try opinions(a) == opinions(b) && a.rows("SELECT count(*) FROM file WHERE done = 1 AND gone = 0") { $0.int(0) } == [4])
        let c = try mac("c")
        try scan(c)
        #expect(try opinions(c) == opinions(b) && c.rows("SELECT count(*) FROM moment") { $0.int(0) } == [12])
    }

    @Test func twoMacsAddUpAndTheLastWordCounts() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try put("a.mov")
        let a = try mac("a"), b = try mac("b")
        try scan(a)
        try read(a, "a.mov")
        try a.run("INSERT INTO tag VALUES (?, 'lama')", try id(a, "a.mov"))
        _ = try write(a)
        try scan(b)
        func tag(_ store: FootageStore, _ name: String) throws { try store.run("INSERT OR IGNORE INTO tag VALUES (?, ?)", try id(store, "a.mov"), name) }
        func untag(_ store: FootageStore, _ name: String) throws { try store.run("DELETE FROM tag WHERE file = ? AND name = ?", try id(store, "a.mov"), name) }
        // Taken off and put on again, as `Footage.tag` does it: the last word is that it is there.
        try untag(a, "lama")
        try tag(a, "lama")
        _ = try write(a)
        try scan(b)
        #expect(try opinions(a) == ["a.mov tag lama"] && opinions(b) == ["a.mov tag lama"])
        // Both change something before either sees the other.
        try tag(a, "dari A")
        try untag(a, "lama")
        try b.run("INSERT INTO declined VALUES (?, 'mobil')", try id(b, "a.mov"))
        try tag(b, "dari B")
        let hit = try #require(try b.search(FootageFilter()).first)
        try b.mark(hit, false)
        _ = try write(a)
        _ = try write(b)
        try scan(a)
        try scan(b)
        #expect(try opinions(a) == ["a.mov tag dari A", "a.mov tag dari B", "a.mov declined mobil", "a.mov mark 1.001 0"])
        #expect(try opinions(b) == opinions(a) && support().filter { $0.contains("user") }.count == 2, "each Mac writes only its own file")

        // Taken off, then put back by the other, then the moment is no longer turned down.
        try untag(b, "dari A")
        _ = try write(b)
        try scan(a)
        #expect(try !opinions(a).contains("a.mov tag dari A"))
        try tag(a, "dari A")
        try a.mark(hit, nil)
        try a.run("DELETE FROM mark")
        _ = try write(a)
        try scan(b)
        #expect(try opinions(b) == ["a.mov tag dari A", "a.mov tag dari B", "a.mov declined mobil"] && opinions(a) == opinions(b))

        // A clock that ran ahead does not win for ever.
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: raw.appending(path: ".kala").path).first { $0.hasPrefix("user-") })
        try forge(raw.appending(path: ".kala/" + name)) { head, _ in
            var files = head["files"] as! [[String: Any]]
            files[0]["opinions"] = [["kind": "tag", "name": "dari B", "date": 9e9]]
            head["files"] = files
        }
        for store in [a, b] { try scan(store) }
        #expect(try !opinions(b).contains("a.mov tag dari B"))
        try tag(b, "dari B")
        _ = try write(b)
        try scan(a)
        #expect(try opinions(a).contains("a.mov tag dari B"))

        // Forgetting the folder leaves all of it there, and nothing is noted as a removal.
        let place = try #require(Volume.of(raw)), there = try support()
        try b.remove(folder: place.path, on: place.volume.id)
        #expect(try support() == there && b.rows("SELECT count(*) FROM change") { $0.int(0) } == [0])
        try scan(b)
        #expect(try dump(b) == dump(a))
    }

    @Test func tagsFromBeforeAreWrittenToo() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try put("a.mov")
        do {
            let old = try mac("a")
            try scan(old)
            try read(old, "a.mov")
            for sql in ["DROP TRIGGER tag_set", "DROP TRIGGER tag_unset", "INSERT INTO tag SELECT id, 'lama' FROM file", "DROP TABLE change", "DROP TABLE support"] { try old.run(sql) }
        }
        let a = try mac("a"), b = try mac("b")
        _ = try write(a)
        try scan(b)
        #expect(try opinions(b) == ["a.mov tag lama"])
        #expect(try mac("a").rows("SELECT value FROM setting WHERE name = 'mac'") { $0.text(0) } == a.rows("SELECT value FROM setting WHERE name = 'mac'") { $0.text(0) })
    }

    // MARK: Damage

    @Test func damageIsNamedAndMadeAgain() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["a.mov", "b.mov"] { try put(name) }
        let a = try mac("a")
        try scan(a)
        for name in ["a.mov", "b.mov"] { try read(a, name) }
        try a.run("INSERT INTO tag VALUES (?, 'liburan')", try id(a, "a.mov"))
        _ = try write(a)
        let file = raw.appending(path: ".kala/a.mov.kala"), good = try Data(contentsOf: file), whole = try dump(a)
        var broken: [Data] = [Data(), Data("KALA".utf8), Data(good.prefix(good.count / 2)), good + Data([0]), Data("KALA 1 99999999999999999999 0 0 x\n".utf8), Data("KALA 1 9223372036854775807 9223372036854775807 0 x\n".utf8)]
        // One byte, at places in the line, the text, the vectors and the pictures.
        for at in [0, 5, 8, 14, 60, 200, 900, good.count / 2, good.count - 1] { var d = good; d[at] ^= 1; broken.append(d) }
        var random = SystemRandomNumberGenerator()
        for size in [1, 100, 5000] { for _ in 0..<20 { broken.append(Data((0..<size).map { _ in UInt8.random(in: 0...255, using: &random) })) } }
        for (i, data) in broken.enumerated() {
            try data.write(to: file)
            let b = try mac("b\(i)")
            #expect(try scan(b).damaged.map { ($0 as NSString).lastPathComponent } == ["a.mov.kala"], "\(i)")
            #expect(try b.rows("SELECT path, done FROM file ORDER BY path") { $0.int(1) } == [0, 1] && opinions(b) == ["a.mov tag liburan"], "\(i): the other file and the tags are fine")
        }
        // The Mac that knows the footage writes it again.
        #expect(try scan(a).damaged.count == 1 && scan(a).damaged.isEmpty, "named once")
        let footage = Footage(base.appending(path: "a"), download: FootageDownload(folder: base.appending(path: "none")))
        footage.refresh()
        #expect(footage.places[0].damaged == ["a.mov"] && footage.places[0].written == 1)
        #expect(try write(a) == .init() && pending(a) == 0 && dump(a) == whole)
        let c = try mac("c")
        #expect(try scan(c) == .init() && dump(c) == whole)

        // The file with the tags: the other Mac names it and does not touch it.
        let user = raw.appending(path: ".kala/user-\(try a.rows("SELECT value FROM setting WHERE name = 'mac'") { $0.text(0)! }[0]).kala")
        try Data("no".utf8).write(to: user)
        #expect(try scan(c).damaged.count == 1 && opinions(c) == ["a.mov tag liburan"])
        try c.run("INSERT INTO tag VALUES (?, 'baru')", try id(c, "a.mov"))
        _ = try write(c)
        #expect(try Data(contentsOf: user) == Data("no".utf8))
        // Its own Mac takes in the rest and writes it again.
        try scan(a)
        try a.run("INSERT INTO tag VALUES (?, 'lagi')", try id(a, "b.mov"))
        _ = try write(a)
        let d = try mac("d")
        #expect(try scan(d) == .init() && opinions(d) == ["a.mov tag baru", "a.mov tag liburan", "b.mov tag lagi"])
    }

    /// The checksum is right, but what is in it is made to do harm.
    @Test func aHostileFileDoesNothing() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try put("a.mov")
        try put("1.jpg")
        let a = try mac("a")
        try scan(a)
        try read(a, "a.mov", said: [(0, 1, "halo")])
        try read(a, "1.jpg", moments: 1)
        try a.run("INSERT INTO tag VALUES (?, 'liburan')", try id(a, "a.mov"))
        _ = try write(a)
        let file = raw.appending(path: ".kala/a.mov.kala"), good = try Data(contentsOf: file)
        typealias Item = [String: Any]
        typealias Change = (inout Item, inout Data) -> Void
        func look(_ change: @escaping (inout Item) -> Void) -> Change { { head, _ in var f = head["files"] as! [Item]; change(&f[0]); head["files"] = f } }
        func moment(_ key: String, _ value: Any) -> Change { look { var m = $0["moments"] as! [Item]; m[1][key] = value; $0["moments"] = m } }
        let nan: Change = { _, data in data.replaceSubrange(0..<2, with: [0x00, 0x7E]) }
        let loud: Change = { _, data in data.replaceSubrange(0..<2, with: [0xFF, 0x7B]) }
        let bomb: Change = { _, data in
            // A picture that says it is 65,000 pixels wide.
            let at = data.firstRange(of: Data([0xFF, 0xC0]))!.lowerBound
            data.replaceSubrange((at + 5)..<(at + 9), with: [0xFD, 0xE8, 0xFD, 0xE8])
        }
        let changes: [Change] = [look { $0["seconds"] = 1e308 }, look { $0["taken"] = -1e300 }, look { $0["width"] = -5 }, look { $0["camera"] = String(repeating: "x", count: 5000) }, look { $0["said"] = [["start": 0, "end": -1, "text": "x"]] },
                            moment("at", 1e300), moment("vector", -1024), moment("vector", 1000), moment("picture", 1 << 40), moment("picture", Int.max), moment("smile", Int.max), moment("laugh", 7), nan, loud, bomb,
                            { head, _ in head = [:] }, { head, _ in head["files"] = "no" }]
        for (i, change) in changes.enumerated() {
            try good.write(to: file)
            try forge(file, change)
            let b = try mac("b\(i)")
            #expect(try scan(b).damaged.count == 1, "\(i)")
            #expect(try b.rows("SELECT done FROM file WHERE path LIKE '%a.mov'") { $0.int(0) } == [0] && opinions(b) == ["a.mov tag liburan"] && b.rows("SELECT count(*) FROM moment") { $0.int(0) } == [1], "\(i)")
        }
        try good.write(to: file)

        // Names lead nowhere, and what no Kala writes is left out.
        let user = raw.appending(path: ".kala/user-\(try a.rows("SELECT value FROM setting WHERE name = 'mac'") { $0.text(0)! }[0]).kala")
        try forge(user) { head, _ in
            var f = head["files"] as! [Item]
            f[0]["opinions"] = [("tag", "../../etc"), ("tag", ""), ("tag", String(repeating: "x", count: 9000)), ("mark", "nan"), ("mark", "-1"), ("mark", "1e99"), ("tag; DROP TABLE file", "x"), ("file", "x")].map { ["kind": $0.0, "name": $0.1, "value": 1, "date": 5] } + [["kind": "mark", "name": "3", "value": 7, "date": 5]]
            var stray = f[0]
            stray["mark"] = ["name": "../../outside.mov", "bytes": 3, "date": 1]
            head["files"] = f + [stray]
        }
        let photos = raw.appending(path: ".kala/photos.kala")
        try forge(photos) { head, _ in
            var f = head["files"] as! [Item]
            var stray = f[0]
            (stray["mark"], stray["moments"]) = (["name": "../raw/a.mov", "bytes": 3, "date": 1], [Item]())
            f.append(stray)
            head["files"] = f
        }
        let c = try mac("c")
        try scan(c)
        #expect(try opinions(c) == ["a.mov tag ../../etc"] && c.rows("SELECT count(*) FROM file") { $0.int(0) } == [2])

        // A link in place of the folder: nothing is read there and nothing is written there.
        let away = base.appending(path: "away")
        try FileManager.default.moveItem(at: raw.appending(path: ".kala"), to: away)
        try FileManager.default.createSymbolicLink(at: raw.appending(path: ".kala"), withDestinationURL: away)
        let there = try FileManager.default.contentsOfDirectory(atPath: away.path).count
        let d = try mac("d")
        try scan(d)
        #expect(try d.rows("SELECT sum(done) FROM file") { $0.int(0) } == [0] && opinions(d).isEmpty)
        try a.run("DELETE FROM support")
        #expect(throws: (any Error).self) { _ = try write(a) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: away.path).count == there)
    }

    @Test func aNewerFormatIsLeftAlone() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try put("a.mov")
        try put("1.jpg")
        let a = try mac("a")
        try scan(a)
        try read(a, "a.mov")
        try read(a, "1.jpg", moments: 1)
        try a.run("INSERT INTO tag VALUES (?, 'liburan')", try id(a, "a.mov"))
        _ = try write(a)
        let home = raw.appending(path: ".kala"), names = try FileManager.default.contentsOfDirectory(atPath: home.path)
        #expect(names.count == 3)
        for name in names { try forge(home.appending(path: name), format: 2) { head, _ in head["files"] = "in another form" } }
        let there = try names.map { try Data(contentsOf: home.appending(path: $0)) }
        func same() throws -> Bool { try names.map { try Data(contentsOf: home.appending(path: $0)) } == there }
        let b = try mac("b")
        #expect(try scan(b).newer.count == 3 && scan(b).damaged.isEmpty)
        // Read here instead, and tagged: the files stay as they are.
        for store in [a, b] {
            try scan(store)
            try read(store, "a.mov")
            try read(store, "1.jpg", moments: 1)
            try store.run("INSERT OR IGNORE INTO tag VALUES (?, 'baru')", try id(store, "a.mov"))
            if store === a { #expect(throws: EngineError.self) { _ = try write(a) } } else { _ = try write(b) }
            #expect(try same())
        }
        let footage = Footage(base.appending(path: "a"), download: FootageDownload(folder: base.appending(path: "none")))
        footage.refresh()
        #expect(footage.places[0].newer == ["1.jpg", "a.mov"] && footage.places[0].damaged.isEmpty)
        // The other Mac could write its own words, as that file is its own.
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path).count == 4)
    }

    @Test func whatAnOlderModelReadIsWrittenAgain() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try put("a.mov")
        try put("1.jpg")
        let old = try mac("old", model: "old"), file = raw.appending(path: ".kala/a.mov.kala")
        try scan(old)
        try read(old, "a.mov", said: [(0, 2, "aku di pantai")])
        try read(old, "1.jpg", moments: 1)
        _ = try write(old)
        let first = try Data(contentsOf: file), new = try mac("new")
        try scan(new)
        // Found by words, waits to be read, and is not written over with less.
        #expect(try new.search(FootageFilter(words: "pantai")).map(\.file.name) == ["a.mov"] && pending(new) == 0)
        #expect(try new.rows("SELECT count(*) FROM file f WHERE \(FootageStore.waiting)", [new.model]) { $0.int(0) } == [2])
        try read(new, "a.mov")
        try new.run("UPDATE file SET speech = 1")
        #expect(try pending(new) == 1)
        _ = try write(new)
        #expect(try Data(contentsOf: file) != first && pending(new) == 0)
        // Photos share a file, which waits for the last of them.
        try read(new, "1.jpg", moments: 1)
        _ = try write(new)
        let next = try mac("next")
        try scan(next)
        #expect(try next.rows("SELECT DISTINCT model FROM file") { $0.text(0) } == [FootageModel.version] && next.search(FootageFilter(words: "pantai")).count == 1, "the words stayed")

        // A file that a later Kala read is not written over by one with an older model.
        try forge(file) { head, _ in var f = head["files"] as! [[String: Any]]; (f[0]["reading"], f[0]["model"]) = (99, "later"); head["files"] = f }
        let later = try Data(contentsOf: file), last = try mac("last")
        try scan(last)
        #expect(try last.search(FootageFilter(words: "pantai")).count == 1)
        for store in [new, last] {
            try scan(store)
            try read(store, "a.mov")
            _ = try write(store)
            #expect(try Data(contentsOf: file) == later && pending(store) == 0)
        }
        // Another model or picture size needs a higher number in `FootageSupport.reading`, or two versions of Kala would write over each other for ever.
        #expect(FootageModel.version == "embeddinggemma-2 v6.0.2 512" && FootageSupport.reading == 1)
    }

    // MARK: Where

    @Test func notOnCameraCardsNorWhereItIsOff() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["PRIVATE/M4ROOT/CLIP/C1.MP4", "DCIM/100/1.jpg", "contents/VIDEO/1.mxf.mov", "PRIVATE/AVCHD/BDMV/x.mov", "Bali/b.mov", "Bali/x/c.mov", "d.mov"] { try put(name) }
        let footage = Footage(base.appending(path: "a"), download: FootageDownload(folder: base.appending(path: "none"))), a = try footage.open()
        try scan(a)
        try scan(a, raw.appending(path: "Bali"))
        for name in ["C1.MP4", "1.jpg", "1.mxf.mov", "x.mov", "b.mov", "c.mov", "d.mov"] { try read(a, name) }
        for name in ["C1.MP4", "b.mov"] { try a.run("INSERT INTO tag VALUES (?, 'x')", try id(a, name)) }
        // The inner of two folders of the user decides.
        footage.refresh()
        let inner = try #require(footage.places.first { $0.name == "Bali" })
        try a.run("INSERT INTO setting VALUES (?, '')", FootageStore.off(inner.volume, inner.path))
        _ = try write(a)
        #expect(try support() == [".kala/d.mov.kala"])
        footage.refresh()
        #expect(footage.places.map(\.writes) == [true, false] && footage.places.map(\.card) == [4, 0] && footage.places.map(\.written) == [1, 0])
        try a.run("DELETE FROM setting WHERE name LIKE 'no support%'")
        _ = try write(a)
        #expect(try support() == [".kala/d.mov.kala", "Bali/.kala/b.mov.kala", "Bali/.kala/user-ID.kala", "Bali/x/.kala/c.mov.kala"])
    }

    @Test func tidyingTakesItAlong() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let names = ["C1.MP4", "C2.MP4", "1.jpg", "2.jpg"]
        for name in names { try put(name) }
        let a = try mac("a"), place = try #require(Volume.of(raw)), before = Set(try sums().values)
        try scan(a)
        for name in names { try read(a, name) }
        try a.run("INSERT INTO tag VALUES (?, 'satu')", try id(a, "C1.MP4"))
        try a.run("INSERT INTO tag VALUES (?, 'foto')", try id(a, "1.jpg"))
        _ = try write(a)
        let files = try a.rows("SELECT \(FootageStore.fields) FROM file f ORDER BY path") { FootageStore.file($0) }, mover = TidyMover(store: a, log: base.appending(path: "a/tidied.json"))
        func file(_ name: String) -> FootageFile { files.first { $0.name == name }! }
        // Two videos trade names on the way, and one photo leaves the other.
        let plan = TidyPlan([(file("C1.MP4"), place.path + "/Bali", "C2", nil), (file("C2.MP4"), place.path + "/Bali", "C1", nil), (file("1.jpg"), place.path + "/Foto", nil, nil)], numbered: false)
        #expect(try mover.move(plan.ready, on: place.volume).failed.isEmpty)
        #expect(try support() == [".kala/photos.kala", ".kala/user-ID.kala", "Bali/.kala/C1.MP4.kala", "Bali/.kala/C2.MP4.kala"], "at once, before anything is written")
        _ = try write(a)
        try lock(["Bali/C1.MP4", "Bali/C2.MP4", "Foto/1.jpg", "2.jpg"], 0)
        let b = try mac("b")
        #expect(try scan(b) == .init())
        try lock(["Bali/C1.MP4", "Bali/C2.MP4", "Foto/1.jpg", "2.jpg"], 0o644)
        #expect(try dump(b) == dump(a) && opinions(b) == ["C2.MP4 tag satu", "1.jpg tag foto"])
        _ = try mover.undo([place.volume.id: place.volume])
        try scan(a)
        _ = try write(a)
        let c = try mac("c")
        try scan(c)
        #expect(try dump(c) == dump(a) && opinions(c) == ["1.jpg tag foto", "C1.MP4 tag satu"] && Set(sums().values) == before)
        // The folder of the support files that moved away went with them.
        #expect(try !support().contains { $0.hasPrefix("Bali/.kala/C") })
    }

    /// A disk image stands in for an external drive in the format most of them have.
    @Test func survivesAPulledDriveAReadOnlyOneAndARename() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let number = Int.random(in: 1000...9999), image = base.appending(path: "d.dmg").path, mount = URL(filePath: "/Volumes/KSUP\(number)"), folder = mount.appending(path: "raw")
        try disk("create", "-quiet", "-size", "120m", "-fs", "ExFAT", "-volname", mount.lastPathComponent, image)
        func attach(_ more: String...) throws { try run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-noautoopen"] + more + [image]) }
        func detach() throws { try disk("detach", "-quiet", "-force", mount.path) }
        try attach()
        defer { try? detach() }
        for name in ["a.mov", "1.jpg"] { try put(name, in: folder) }
        let a = try mac("a")
        try scan(a, folder)
        for name in ["a.mov", "1.jpg"] { try read(a, name) }
        try a.run("INSERT INTO tag VALUES (?, 'liburan')", try id(a, "a.mov"))
        #expect(try write(a) == .init() && pending(a) == 0)
        try scan(a, folder)
        #expect(try pending(a) == 0, "the times of this format are coarse, and still known again")
        let small = try dump(a), footage = try sums(folder)

        // Pulled while a much larger one is written. Pulling takes a moment too, so writing starts at different times after it.
        for wait in [0, 10, 20, 30, 45, 60] {
            // Words make it more than what stands there, so that it is written.
            try read(a, "a.mov", moments: 2500, said: [(0, 1, "halo")])
            let store = a, large = try dump(a), folders = try FootageSupport(store: a).pending(Volume.connected()), p = Process()
            (p.executableURL, p.arguments, p.standardOutput) = (URL(filePath: "/usr/bin/hdiutil"), ["detach", "-quiet", "-force", mount.path], FileHandle.nullDevice)
            try p.run()
            let writing = Task.detached { () -> Bool in
                usleep(UInt32(wait) * 1000)
                var report = FootageSupport.Report()
                do { for folder in folders { try FootageSupport(store: store).sync(folder.volume, folder.path, write: true, &report) }; return true } catch { return false }
            }
            await Task.detached { p.waitUntilExit() }.value
            let done = await writing.value
            #expect(!FileManager.default.fileExists(atPath: mount.path), "it was pulled")
            try attach()
            let b = try mac("b\(wait)")
            #expect(try scan(b, folder) == .init(), "\(wait)")
            let found = try dump(b)
            #expect(found == small || found == large, "\(wait): the old file or the new one, whole")
            print("pulled, writing after \(wait) ms: written \(done), found \(found == large ? "the new" : "the old") one")
            try a.run("DELETE FROM said")
            try read(a, "a.mov")
            try FileManager.default.removeItem(at: folder.appending(path: ".kala/a.mov.kala"))
            _ = try write(a)
            #expect(try dump(a) == small)
        }
        #expect(try sums(folder) == footage)
        // A drive that is full: the old file stays, and nothing half is left.
        try read(a, "a.mov", moments: 2500, said: [(0, 1, "halo")])
        let filler = mount.appending(path: "full.bin"), free = try #require(try mount.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity)
        #expect(FileManager.default.createFile(atPath: filler.path, contents: Data(count: free - 10_000_000)))
        let there = try support(folder)
        #expect(throws: (any Error).self) { _ = try write(a) }
        #expect(try support(folder) == there)
        let e = try mac("full")
        #expect(try scan(e, folder) == .init() && dump(e) == small)
        try FileManager.default.removeItem(at: filler)
        try a.run("DELETE FROM said")
        try read(a, "a.mov")
        _ = try write(a)
        // What was left half written goes away after a day.
        let half = folder.appending(path: ".kala/.new-x")
        try Data("half".utf8).write(to: half)
        try FileManager.default.setAttributes([.modificationDate: Date.now - 2 * 86400], ofItemAtPath: half.path)
        try a.run("DELETE FROM support")
        _ = try write(a)
        #expect(!FileManager.default.fileExists(atPath: half.path))

        // Read-only: known on another Mac, a tag there stays on that Mac, and nobody is told of an error.
        try detach()
        try attach("-readonly")
        let library = Footage(base.appending(path: "c"), download: FootageDownload(folder: base.appending(path: "none"))), c = try library.open()
        library.add(folder: folder)
        for _ in 0..<200 where library.places.isEmpty || library.now != nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(try dump(c) == dump(a))
        try library.tag([try id(c, "a.mov")], ["hanya di sini"])
        try await Task.sleep(for: .milliseconds(300))
        #expect(library.problem == nil && library.now == nil && library.places[0].readOnly && library.places[0].written == 2)
        #expect(try pending(c) == 0 && c.search(FootageFilter(tag: "hanya di sini")).count == 1)

        // Writable again and under another name: the same drive, and the tag is written now.
        try detach()
        try attach()
        let renamed = URL(filePath: "/Volumes/LAIN\(number)"), place = renamed.appending(path: "mentah")
        try run("/usr/sbin/diskutil", ["rename", mount.path, renamed.lastPathComponent])
        defer { try? disk("detach", "-quiet", "-force", renamed.path) }
        try FileManager.default.moveItem(at: renamed.appending(path: "raw"), to: place)
        #expect(try pending(c) == 0)
        try scan(c, place)
        _ = try write(c)
        let d = try mac("d")
        #expect(try scan(d, place) == .init() && opinions(d) == ["a.mov tag hanya di sini", "a.mov tag liburan"])
    }

    @Test func theAppWritesByItself() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["a.mov", "lain/b.mov"] { try put(name) }
        let footage = Footage(base.appending(path: "a"), download: FootageDownload(folder: base.appending(path: "none"))), a = try footage.open()
        /// Quiet for a while: between two jobs it is quiet for a moment too.
        func settle() async throws {
            var quiet = 0
            for _ in 0..<600 where quiet < 10 { try await Task.sleep(for: .milliseconds(20)); quiet = footage.now == nil ? quiet + 1 : 0 }
        }
        try scan(a)
        for name in ["a.mov", "b.mov"] { try read(a, name) }
        // In the index already: written at the next look for files.
        footage.refresh()
        footage.rescan()
        try await settle()
        #expect(try support() == [".kala/a.mov.kala", "lain/.kala/b.mov.kala"] && footage.places[0].written == 2 && footage.problem == nil)
        try footage.tag([try id(a, "b.mov")], ["liburan"])
        try await settle()
        #expect(try support().contains("lain/.kala/user-ID.kala"))
        let hit = try #require(try a.search(FootageFilter()).first { $0.file.name == "a.mov" })
        footage.write(false, for: footage.places[0])
        footage.mark(hit, true)
        try await settle()
        #expect(try !support().contains(".kala/user-ID.kala") && footage.places[0].writes == false)
        footage.write(true, for: footage.places[0])
        try await settle()
        let b = try mac("b")
        try scan(b)
        #expect(try opinions(b) == ["b.mov tag liburan", "a.mov mark 1.001 1"])
        // Damaged: the app says which.
        try Data("x".utf8).write(to: raw.appending(path: ".kala/a.mov.kala"))
        footage.rescan()
        try await settle()
        #expect(footage.problem?.contains(".kala/a.mov.kala") == true && footage.places[0].damaged.isEmpty && footage.places[0].written == 2)
        // A folder that cannot be written says so once and does not go on trying.
        footage.problem = nil
        try FileManager.default.removeItem(at: raw.appending(path: "lain/.kala"))
        try Data("in the way".utf8).write(to: raw.appending(path: "lain/.kala"))
        footage.rescan()
        try await settle()
        #expect(footage.problem?.contains("lain") == true && footage.now == nil)
    }

    // MARK: Keep and turn down

    @Test func keptRisesAndTurnedDownSinks() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let a = try mac("a")
        for i in 0..<12 { try put("\(i).mov") }
        try put("copy.mov", "footage 3.mov")
        try scan(a)
        for i in 0..<12 { try read(a, "\(i).mov", moments: 1); try a.run("UPDATE moment SET vector = ? WHERE file = ?", vector(i < 4 ? 3 : 20 + i), try id(a, "\(i).mov")); try a.run("UPDATE file SET taken = ? WHERE id = ?", Double(i), try id(a, "\(i).mov")) }
        try read(a, "copy.mov", moments: 1)
        try a.run("UPDATE moment SET vector = ? WHERE file = ?", vector(3), try id(a, "copy.mov"))
        try a.run("UPDATE file SET taken = 3 WHERE id = ?", try id(a, "copy.mov"))
        let beach: [Float] = (0..<FootageModel.size).map { $0 == 3 ? 1 : 0 }
        func names(_ filter: FootageFilter = FootageFilter(words: "pantai")) throws -> [String] { try a.search(filter, vectors: filter.words.isEmpty ? [] : [beach]).map(\.file.name) }
        let first = try a.search(FootageFilter(words: "pantai"), vectors: [beach])
        func hit(_ name: String) -> FootageHit { first.first { $0.file.name == name }! }
        try a.mark(hit("2.mov"), true)
        #expect(try names()[0] == "2.mov")
        try a.mark(hit("2.mov"), false)
        #expect(try names().last == "2.mov" && names().count == first.count, "last, but still there")
        #expect(try names(FootageFilter()).last == "2.mov" && names(FootageFilter()).first == "11.mov")
        // A copy does not step into the place of what was turned down.
        let three = try #require(first.first { ["3.mov", "copy.mov"].contains($0.file.name) })
        try a.mark(three, false)
        #expect(try Set(names().suffix(2).map { $0 == "copy.mov" ? "3.mov" : $0 }) == ["2.mov", "3.mov"])
        #expect(try names(FootageFilter(kept: false)).count == 2 && names(FootageFilter(kept: true)).isEmpty)
        try a.mark(three, true)
        #expect(try a.search(FootageFilter(kept: true)).map(\.kept) == [true] && a.rows("SELECT count(*) FROM mark") { $0.int(0) } == [2])
        try a.mark(three, nil)
        #expect(try names(FootageFilter(kept: true)).isEmpty)
        // All kept moments of one long file are listed, not the best one.
        try read(a, "0.mov", moments: 6)
        for m in try a.rows("SELECT at FROM moment WHERE file = ?", [try id(a, "0.mov")], read: { $0.number(0) }).prefix(5) { var h = hit("0.mov"); h.at = m; try a.mark(h, true) }
        #expect(try a.search(FootageFilter(kept: true)).count == 5)
        #expect(try JSONDecoder().decode(FootageFilter.self, from: Data("{\"words\":\"x\"}".utf8)).kept == nil)
    }

    /// Draws the page of KALA Archive when KALA_RENDER names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func render() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        func library(_ name: String) -> Footage { Footage(base.appending(path: name), download: FootageDownload(folder: base.appending(path: "none"))) }
        func shot(_ view: some View, _ name: String, _ width: Double = 1080, _ height: Double = 720, then: () -> Void = {}) async throws {
            let host = NSHostingView(rootView: view.modifier(PanelStyle()).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
            (window.appearance, window.isReleasedWhenClosed, window.contentView) = (NSAppearance(named: .darkAqua), false, host)
            WindowTests.windows.append(window)
            try await Task.sleep(for: .milliseconds(1200))
            then()
            try await Task.sleep(for: .milliseconds(600))
            try WindowTests().save(host, name)
        }
        try await shot(ArchiveHome(footage: library("empty")), "archive-empty")
        let footage = library("a"), a = try footage.open()
        for i in 0..<14 { try put("Bali 2026/C100\(i).MP4") }
        for i in 0..<5 { try put("Foto/IMG_\(i).jpg") }
        try put("Kartu/DCIM/1.MP4")
        try scan(a, raw.appending(path: "Bali 2026"))
        try await shot(ArchiveHome(footage: footage), "archive-unread")
        for folder in ["Foto", "Kartu"] { try scan(a, raw.appending(path: folder)) }
        for i in 0..<12 { try read(a, "C100\(i).MP4") }
        for i in 0..<5 { try read(a, "IMG_\(i).jpg", moments: 1) }
        try read(a, "1.MP4")
        for name in ["pantai", "liburan", "keluarga"] { try a.run("INSERT INTO tag VALUES (?, ?)", try id(a, "C1003.MP4"), name) }
        try a.run("INSERT INTO volume VALUES ('B', 'Arsip SSD')")
        try a.run("INSERT INTO folder VALUES ('B', 'Lombok')")
        try a.run("INSERT INTO file (volume, path, bytes, date, hash, kind, done, model) SELECT 'B', 'Lombok/C1001.MP4', bytes, date, hash, kind, 1, model FROM file WHERE path LIKE '%C1001.MP4'")
        for (i, hit) in try a.search(FootageFilter()).prefix(3).enumerated() where i != 1 { try a.mark(hit, i == 0) }
        try footage.save("Senang di pantai", FootageFilter(words: "pantai"))
        try await shot(ArchiveHome(footage: footage), "archive-results")
        #expect(footage.places.first { $0.name == "Bali 2026" }?.support?.text == "Support files written")
        #expect(footage.places.first { $0.name == "Kartu" }?.support?.text == "Camera card, no support files")
        let hit = try #require(footage.hits.first { $0.file.name == "C1003.MP4" })
        try await shot(MomentView(editor: nil, footage: footage, hit: hit), "archive-moment", 832, 640)
        try await shot(FootagePanel(editor: nil, footage: footage) { EmptyView() }.filters, "archive-filters", 320, 440)
        // The page searches when it opens.
        try await shot(ArchiveHome(footage: footage), "archive-duplicates") { footage.findDuplicates() }
        try Data("x".utf8).write(to: raw.appending(path: "Bali 2026/.kala/C1002.MP4.kala"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: raw.appending(path: "Foto").path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: raw.appending(path: "Bali 2026").path)
        footage.rescan()
        try await shot(ArchiveHome(footage: footage), "archive-trouble")
        try await shot(FootagePanel(editor: Editor(), footage: footage) { SideButton(name: "Footage", active: true) {} }, "archive-in-editor", 460, 560)
        for name in ["Foto", "Bali 2026"] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: raw.appending(path: name).path) }
    }

    // MARK: Size

    /// An hour with a cut every two seconds, the most that is read, and a folder of a thousand photos.
    @Test func sizeAndTime() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try put("hour.mov")
        for i in 0..<1000 { try put("foto/\(i).jpg") }
        let a = try mac("a"), clock = ContinuousClock()
        try scan(a)
        try read(a, "hour.mov", moments: 1800, said: (0..<700).map { (Double($0) * 5, Double($0) * 5 + 4, "beberapa kata yang diucapkan di dalam video ini") })
        for i in 0..<1000 { try read(a, "\(i).jpg", moments: 1) }
        let writing = try clock.measure { _ = try write(a) }
        let b = try mac("b"), reading = try clock.measure { try scan(b) }, again = try clock.measure { try scan(b) }
        func size(_ path: String) throws -> Double { Double(try Data(contentsOf: raw.appending(path: path)).count) / 1e6 }
        let hour = try size(".kala/hour.mov.kala"), photos = try size("foto/.kala/photos.kala")
        print("an hour \(hour) MB, 1000 photos \(photos) MB, picture \(Self.picture.count) bytes, written in \(writing), read in \(reading), scanned again in \(again)")
        #expect(try dump(b) == dump(a))
        #expect(hour < 40 && photos < 25 && writing < .seconds(20) && reading < .seconds(20))
    }
}
