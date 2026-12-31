import Accelerate
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// What Kala knows of footage, written next to it in a folder `.kala`, so that another Mac need not read the footage again.
/// A video or sound has a file of its own and the photos of a folder share one: all of that can be made again. What the user said cannot, so each Mac writes it into one file of its own per folder, and all of them are read and merged.
/// Only the index on the Mac is searched. Everything read from a drive is checked first: it can be damaged, or made by someone else.
struct FootageSupport: Sendable {
    let store: FootageStore
    /// A file with speech but without words is to be read once more.
    var listens = false

    static let folder = ".kala", photos = "photos.kala"
    /// Raise it when an older Kala could not read the file rightly. A new field alone is no reason.
    static let format = 1
    /// Raise it when the model or the size of the small pictures changes. What was read with a lower number is written again, what has a higher one is left alone.
    static let reading = 1

    enum Trouble: String, Error { case damaged, newer }
    /// Paths of support files that could not be used.
    struct Report: Equatable { var damaged: [String] = [], newer: [String] = [] }

    // MARK: Format

    /// Enough to know footage again on another Mac, under another name, or with another date.
    private struct Mark: Codable { var name: String; var bytes: Int; var date: Double; var hash: String? }

    private struct Look: Codable {
        struct Moment: Codable { var start, end, at: Double; var smile: Int; var laugh: Double; /** Sizes in bytes. They follow each other in the data. */ var vector, picture: Int }
        struct Line: Codable { var start, end: Double; var text: String }
        var mark: Mark
        var reading: Int
        var model: String
        var seconds, fps: Double
        var width, height: Int
        var camera, profile: String?
        var taken: Double
        var speech: Bool
        var moments: [Moment]
        var said: [Line]
        var size: Int { moments.reduce(0) { $0 + $1.vector + $1.picture } }
    }

    private struct Opinions: Codable {
        /// `kind` is a table: tag, declined or mark. No value is a removal.
        struct Opinion: Codable, Hashable { var kind, name: String; var value: Int?; var date: Double }
        var mark: Mark
        var opinions: [Opinion]
    }

    private struct Looks: Codable { var files: [Look] }
    private struct Mine: Codable { var files: [Opinions] }

    /// One line of text, then JSON, then vectors and pictures. The line must keep its form in every later format, so that an older Kala can tell a newer file from a damaged one:
    /// name, format, size of the JSON, size of the data, size of the footage or 0 for several, and SHA-256 of the line up to here and all that follows.
    private static func pack(_ head: some Encodable, _ data: Data = Data(), footage: Int = 0) throws -> Data { seal(try JSONEncoder().encode(head), data, footage: footage) }
    static func seal(_ head: Data, _ data: Data, footage: Int = 0, format: Int = format) -> Data {
        let line = Data("KALA \(format) \(head.count) \(data.count) \(footage) ".utf8)
        return line + Data((sum([line, head, data]) + "\n").utf8) + head + data
    }

    private static func sum(_ parts: [Data]) -> String {
        var hash = SHA256()
        parts.forEach { hash.update(data: $0) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func line(_ raw: Data) -> (format: Int, head: Int, data: Int, footage: Int, sum: String, start: Data)? {
        guard let end = raw.prefix(200).firstIndex(of: 10), let text = String(data: raw[..<end], encoding: .ascii) else { return nil }
        let parts = text.split(separator: " ", omittingEmptySubsequences: false), numbers = parts.dropFirst().prefix(4).compactMap { Int($0) }
        guard parts.count == 6, parts[0] == "KALA", numbers.count == 4, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
        return (numbers[0], numbers[1], numbers[2], numbers[3], String(parts[5]), raw[..<end].dropLast(parts[5].count))
    }

    private static func unpack<T: Decodable>(_ url: URL, _ type: T.Type) throws -> (T, Data) {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        // Some hundred megabytes are a day of footage. A link is no regular file, so nothing outside the folder is read.
        guard values.isRegularFile == true, let size = values.fileSize, size < 1 << 29 else { throw Trouble.damaged }
        let raw = try Data(contentsOf: url)
        guard let line = line(raw), line.head <= 1 << 26, line.data <= raw.count, line.start.count + line.sum.utf8.count + 1 + line.head + line.data == raw.count else { throw Trouble.damaged }
        let data = raw.suffix(line.data), head = raw.dropLast(line.data).suffix(line.head)
        guard sum([line.start, head, data]) == line.sum else { throw Trouble.damaged }
        guard line.format <= format else { throw Trouble.newer }
        guard let value = try? JSONDecoder().decode(type, from: head) else { throw Trouble.damaged }
        return (value, data)
    }

    /// The footage of a file, with what was found in it, or an error when something in it cannot be.
    private static func looks(_ url: URL) throws -> [(look: Look, data: Data)] {
        var (file, data) = try unpack(url, Looks.self)
        func time(_ t: Double) -> Bool { (0...1e7).contains(t) }
        return try file.files.map { look in
            guard time(look.seconds), (0...1e5).contains(look.fps), (0...100_000).contains(look.width), (0...100_000).contains(look.height), abs(look.taken) < 1e11, look.reading >= 0,
                  [look.mark.name, look.model, look.camera ?? "", look.profile ?? ""].allSatisfy({ $0.utf8.count < 1000 }), look.said.allSatisfy({ time($0.start) && time($0.end) && $0.text.utf8.count < 10000 }),
                  look.moments.allSatisfy({ time($0.start) && time($0.end) && time($0.at) && (0...1000).contains($0.smile) && (0...1).contains($0.laugh) && (0...1 << 14).contains($0.vector) && (0...1 << 20).contains($0.picture) }),
                  look.size <= data.count else { throw Trouble.damaged }
            defer { data = data.dropFirst(look.size) }
            return (look, data.prefix(look.size))
        }
    }

    /// The parts of the data, checked: a vector out of range would spoil every search, and a small file can hold a picture that fills the memory.
    private static func moments(_ look: Look, _ data: Data, model: String) throws -> [FootageIndexer.Moment] {
        var data = data
        return try look.moments.map { m in
            let vector = Data(data.prefix(m.vector)), picture = Data(data.dropFirst(m.vector).prefix(m.picture))
            data = data.dropFirst(m.vector + m.picture)
            if !vector.isEmpty {
                guard vector.count % 2 == 0, look.model != model || vector.count == FootageModel.size * 2 else { throw Trouble.damaged }
                let length = vDSP.sumOfSquares(vector.withUnsafeBytes { raw in (0..<raw.count / 2).map { Float(raw.loadUnaligned(fromByteOffset: $0 * 2, as: Float16.self)) } })
                guard length > 0.5, length < 2 else { throw Trouble.damaged }
            }
            if !picture.isEmpty {
                guard let source = CGImageSourceCreateWithData(picture as CFData, nil), CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
                      let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let width = p[kCGImagePropertyPixelWidth] as? Int, let height = p[kCGImagePropertyPixelHeight] as? Int,
                      max(width, height) <= 2048 else { throw Trouble.damaged }
            }
            return .init(start: m.start, end: m.end, at: m.at, smile: m.smile, laugh: m.laugh, vector: vector.isEmpty ? nil : vector, jpeg: picture.isEmpty ? nil : picture)
        }
    }

    // MARK: Disk

    private struct Entry { var bytes: Int; var date: Double }
    private static func name(_ footage: String) -> String { (footage.utf8.count > 200 ? sum([Data(footage.utf8)]) : footage) + ".kala" }

    private static func list(_ home: URL) -> [String: Entry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard (try? home.resourceValues(forKeys: keys))?.isDirectory == true, let all = try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: Array(keys)) else { return [:] }
        return Dictionary(all.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true, let bytes = v.fileSize else { return nil }
            return (url.lastPathComponent, Entry(bytes: bytes, date: (v.contentModificationDate ?? .distantPast).timeIntervalSince1970))
        }, uniquingKeysWith: { a, _ in a })
    }

    private static func make(_ home: URL) throws {
        guard !FileManager.default.fileExists(atPath: home.path) else { return }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        // Windows hides nothing for its dot.
        var hidden = URLResourceValues(), home = home
        hidden.isHidden = true
        try? home.setResourceValues(hidden)
    }

    /// The old file stays whole until the new one is: written under another name, flushed, then renamed.
    private static func put(_ data: Data, _ name: String, in home: URL) throws -> Entry {
        let half = home.appending(path: ".new-" + UUID().uuidString), goal = home.appending(path: name)
        do {
            try make(home)
            guard (try URL(filePath: home.path).resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else { throw EngineError("\(home.path) is not a folder.") }
            try data.write(to: half, options: .withoutOverwriting)
            let file = try FileHandle(forUpdating: half)
            defer { try? file.close() }
            // Network drives do not know the first.
            if fcntl(file.fileDescriptor, F_FULLFSYNC) != 0 { try file.synchronize() }
            guard rename(half.path, goal.path) == 0 else { throw EngineError(String(cString: strerror(errno))) }
        } catch {
            try? FileManager.default.removeItem(at: half)
            throw error
        }
        let v = try URL(filePath: goal.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return Entry(bytes: v.fileSize ?? data.count, date: (v.contentModificationDate ?? .distantPast).timeIntervalSince1970)
    }

    // MARK: Folder

    private struct Row {
        var file: FootageFile
        var bytes: Int
        var date: Double
        var done: Int
        var model: String?
        var held: Entry?
        var problem: String?
        var spoken, unsaved: Bool
        var known: Bool { done == 1 || done == 3 }
        func holds(_ entry: Entry?) -> Bool { problem == nil && held != nil && held?.bytes == entry?.bytes && abs(held!.date - (entry?.date ?? 0)) < 2 }
    }

    /// The footage in a folder, without the folders below it.
    private func rows(_ volume: Volume, _ dir: String) throws -> [Row] {
        let start = dir.isEmpty ? "" : dir + "/"
        // "0" comes after "/".
        return try store.rows("SELECT \(FootageStore.fields), f.bytes, f.date, f.done, f.model, s.bytes, s.date, s.problem, EXISTS (SELECT 1 FROM said WHERE file = f.id), EXISTS (SELECT 1 FROM change WHERE file = f.id AND saved = 0) FROM file f LEFT JOIN support s ON s.file = f.id WHERE f.gone = 0 AND f.volume = ? AND f.path >= ? AND f.path < ? AND instr(substr(f.path, ?), '/') = 0 ORDER BY f.path",
                              [volume.id, start, dir.isEmpty ? "\u{10FFFF}" : dir + "0", start.unicodeScalars.count + 1]) { r in
            Row(file: FootageStore.file(r), bytes: r.int(13), date: r.number(14), done: r.int(15), model: r.text(16), held: r.text(17) == nil ? nil : Entry(bytes: r.int(17), date: r.number(18)), problem: r.text(19), spoken: r.int(20) == 1, unsaved: r.int(21) == 1)
        }
    }

    private func drop(_ row: Row) throws { if row.held != nil { try store.run("DELETE FROM support WHERE file = ?", row.file.id) } }
    private func hold(_ row: Row, _ entry: Entry, _ problem: Trouble? = nil) throws { try store.run("INSERT OR REPLACE INTO support VALUES (?, ?, ?, ?)", row.file.id, entry.bytes, entry.date, problem?.rawValue) }

    /// Which of `marks` is this file. By name, size and date, so that the footage need not be read. Where only the size fits, its hash decides, and that also finds a file that got another name.
    private func find(_ row: Row, _ url: URL, _ marks: [Mark], here: Set<String>) -> Int? {
        if let i = marks.firstIndex(where: { $0.name == row.file.name && $0.bytes == row.bytes && abs($0.date - row.date) < 2 }) { return i }
        let near = marks.indices.filter { marks[$0].bytes == row.bytes && marks[$0].hash != nil && (marks[$0].name == row.file.name || !here.contains(marks[$0].name)) }
        guard !near.isEmpty, let hash = row.file.hash ?? (try? FootageIndexer.hash(url)) else { return nil }
        return near.first { marks[$0].hash == hash }
    }

    /// Fills the index from `.kala`, then writes there what only the index knows. Does one folder, without those below it.
    func sync(_ volume: Volume, _ dir: String, write: Bool, _ report: inout Report) throws {
        let place = Folder(volume: volume, path: dir).url, home = place.appending(path: Self.folder), files = FileManager.default
        var there = Self.list(home)
        let rows = try rows(volume, dir)
        let here = Set(rows.map(\.file.name)), path = { (name: String) in (dir.isEmpty ? "" : dir + "/") + Self.folder + "/" + name }
        if write { for (name, entry) in there where name.hasPrefix(".new-") && entry.date < Date.now.timeIntervalSince1970 - 86400 { try? files.removeItem(at: home.appending(path: name)) } }

        // Footage that is new here may have had another name where its file was written.
        let owned = Set(here.map(Self.name))
        let left = there.keys.filter { $0.hasSuffix(".kala") && !$0.hasPrefix(".") && $0 != Self.photos && !$0.hasPrefix("user-") && !owned.contains($0) }
        if !left.isEmpty {
            var sizes: [Int: [String]] = [:]
            for row in rows where row.file.kind != .image && !row.known && there[Self.name(row.file.name)] == nil {
                if sizes.isEmpty { for name in left { if let file = try? FileHandle(forReadingFrom: home.appending(path: name)), let line = Self.line((try? file.read(upToCount: 200)) ?? Data()) { sizes[line.footage, default: []].append(name) } } }
                let url = place.appending(path: row.file.name), hash = sizes[row.bytes] == nil ? nil : try? FootageIndexer.hash(url)
                guard let hash, let name = sizes[row.bytes]!.first(where: { name in (try? Self.looks(home.appending(path: name)))?.first?.look.mark.hash == hash }) else { continue }
                sizes[row.bytes]!.removeAll { $0 == name }
                let new = Self.name(row.file.name)
                // On a drive that cannot be written it is used under its old name.
                if (try? files.moveItem(at: home.appending(path: name), to: home.appending(path: new))) != nil { there[new] = there.removeValue(forKey: name) } else if let old = try? Self.looks(home.appending(path: name)).first { try? learn(row, old.look, old.data) }
            }
        }

        // They share a file, so it is written when all of them are read.
        let photos = rows.filter { $0.file.kind == .image }, whole = photos.allSatisfy { $0.done != 0 && $0.done != 3 && $0.model == store.model }
        for (name, group) in rows.filter({ $0.file.kind != .image }).map({ (Self.name($0.file.name), [$0]) }) + (photos.isEmpty ? [] : [(Self.photos, photos)]) {
            try Task.checkCancellation()
            let entry = there[name]
            if group.allSatisfy({ $0.holds(entry) }) { continue }
            var old: [(look: Look, data: Data)] = []
            if let entry {
                do { old = try Self.looks(home.appending(path: name)) } catch let trouble as Trouble {
                    for row in group { try hold(row, entry, trouble) }
                    let first = group.contains { $0.problem != trouble.rawValue }
                    if trouble == .newer { if first { report.newer.append(path(name)) }; continue }
                    if first { report.damaged.append(path(name)) }
                }
            }
            var kept: [(look: Look, data: Data)] = [], new: [Row] = []
            // One that holds a single file stands for the file whose name it has, whatever that was called before.
            var marks = old.map(\.look.mark), taken: Set<Int> = []
            if name != Self.photos { for i in marks.indices { marks[i].name = group[0].file.name } }
            do {
                for row in group {
                    guard let entry, let i = find(row, place.appending(path: row.file.name), marks, here: here) else {
                        if entry == nil || !old.isEmpty { try drop(row) }
                        if row.done == 1, row.model == store.model { new.append(row) }
                        continue
                    }
                    taken.insert(i)
                    if try take(row, old[i].look, old[i].data) {
                        try hold(row, entry)
                        old[i].look.mark = Mark(name: row.file.name, bytes: row.bytes, date: row.date, hash: old[i].look.mark.hash)
                        kept.append(old[i])
                    } else {
                        try drop(row)
                        new.append(row)
                    }
                }
            } catch Trouble.damaged {
                // The checksum is right but what it holds cannot be.
                for row in group { try hold(row, entry!, .damaged) }
                report.damaged.append(path(name))
                kept = []
                new = try self.rows(volume, dir).filter { row in row.done == 1 && row.model == store.model && group.contains { $0.file.id == row.file.id } }
            }
            guard write, !new.isEmpty, name != Self.photos || whole else { continue }
            // Photos that another Mac has read and this one has not seen yet.
            for i in old.indices where !taken.contains(i) && name == Self.photos && !here.contains(marks[i].name) && !marks[i].name.contains("/") && files.fileExists(atPath: place.appending(path: marks[i].name).path) { kept.append(old[i]) }
            let all = try kept + new.map(look)
            var data = Data()
            for part in all { data.append(part.data) }
            let written = try Self.put(try Self.pack(Looks(files: all.map(\.look)), data, footage: name == Self.photos ? 0 : new[0].bytes), name, in: home)
            let ids = Set(new.map(\.file.id) + (kept.isEmpty ? [] : group.filter { row in kept.contains { $0.look.mark.name == row.file.name } }.map(\.file.id)))
            for row in group where ids.contains(row.file.id) { try hold(row, written) }
        }

        guard !write || rows.contains(where: \.unsaved) else { return }
        let mac = try store.rows("SELECT value FROM setting WHERE name = 'mac'") { $0.text(0)! }[0], mine = "user-\(mac).kala"
        var others: [Opinions] = [], locked = false
        for name in there.keys.sorted() where name.hasPrefix("user-") && name.hasSuffix(".kala") {
            do {
                let all = try Self.unpack(home.appending(path: name), Mine.self).0.files, marks = all.map(\.mark)
                for row in rows { if let i = find(row, place.appending(path: row.file.name), marks, here: here) { try hear(row.file.id, all[i].opinions) } }
                // Footage that is not here now may come back.
                if name == mine { others = all.filter { !here.contains($0.mark.name) } }
            } catch Trouble.newer {
                report.newer.append(path(name))
                if name == mine { locked = true }
            } catch Trouble.damaged { if !write { report.damaged.append(path(name)) } }
        }
        guard write else { return }
        guard !locked else { throw EngineError("Your tags there are in a file from a newer Kala, which is left alone.") }
        let said = try rows.map { row in
            (row, Opinions(mark: Mark(name: row.file.name, bytes: row.bytes, date: row.date, hash: row.file.hash), opinions: try store.rows("SELECT kind, name, value, date FROM change WHERE file = ? ORDER BY kind, name", [row.file.id]) {
                .init(kind: $0.text(0)!, name: $0.text(1)!, value: $0.text(2).flatMap { Int($0) }, date: $0.number(3))
            }))
        }.filter { !$0.1.opinions.isEmpty }
        _ = try Self.put(try Self.pack(Mine(files: said.map(\.1) + others)), mine, in: home)
        // Not what changed while this was written.
        try store.together { for (row, mine) in said where row.unsaved { for o in mine.opinions { try store.run("UPDATE change SET saved = 1 WHERE saved = 0 AND file = ? AND kind = ? AND name = ? AND date = ?", row.file.id, o.kind, o.name, o.date) } } }
    }

    /// Off the main thread, and stops between two files when its task is cancelled.
    func write(_ volume: Volume, _ dir: String) async throws -> Report {
        var report = Report()
        try sync(volume, dir, write: true, &report)
        return report
    }

    /// Takes from the file what the index does not have. False when the index knows more and the file is to be written again.
    private func take(_ row: Row, _ look: Look, _ data: Data) throws -> Bool {
        guard row.known, row.model == store.model || look.model != store.model else {
            try learn(row, look, data)
            return true
        }
        if !row.spoken, !look.said.isEmpty {
            try store.together {
                for s in look.said { try store.run("INSERT INTO said VALUES (?, ?, ?, ?)", row.file.id, s.start, s.end, s.text) }
                if row.model == store.model { try store.run("UPDATE file SET done = 1 WHERE id = ?", row.file.id) }
            }
        }
        return row.done != 1 || row.model != store.model || look.reading > Self.reading || look.model == store.model && look.reading == Self.reading && (!row.spoken || !look.said.isEmpty)
    }

    private func learn(_ row: Row, _ look: Look, _ data: Data) throws {
        var file = row.file
        (file.seconds, file.fps, file.width, file.height, file.camera, file.profile) = (look.seconds, look.fps, look.width, look.height, look.camera, look.profile)
        (file.taken, file.speech, file.hash) = (Date(timeIntervalSince1970: look.taken), look.speech, look.mark.hash)
        let said = row.spoken ? [] : look.said.map { ($0.start, $0.end, $0.text) }
        try store.learn(file, try Self.moments(look, data, model: store.model), said, model: look.model, again: listens && look.speech && !row.spoken && said.isEmpty)
    }

    /// The same from the index.
    private func look(_ row: Row) throws -> (look: Look, data: Data) {
        var data = Data()
        let f = row.file
        let moments = try store.rows("SELECT start, end, at, smile, laugh, vector, jpeg FROM moment m LEFT JOIN picture ON moment = m.id WHERE file = ? ORDER BY at", [f.id]) { r in
            let vector = r.data(5) ?? Data(), picture = r.data(6) ?? Data()
            data.append(vector)
            data.append(picture)
            return Look.Moment(start: r.number(0), end: r.number(1), at: r.number(2), smile: r.int(3), laugh: r.number(4), vector: vector.count, picture: picture.count)
        }
        let said = try store.rows("SELECT start, end, text FROM said WHERE file = ? ORDER BY start", [f.id]) { Look.Line(start: $0.number(0), end: $0.number(1), text: $0.text(2)!) }
        return (Look(mark: Mark(name: f.name, bytes: row.bytes, date: row.date, hash: f.hash), reading: Self.reading, model: store.model, seconds: f.seconds, fps: f.fps, width: f.width, height: f.height,
                     camera: f.camera, profile: f.profile, taken: f.taken.timeIntervalSince1970, speech: f.speech, moments: moments, said: said), data)
    }

    /// The later word counts, for each tag and each moment on its own, so nothing is lost when two Macs both add. A removal is a word too.
    private func hear(_ file: Int, _ opinions: [Opinions.Opinion]) throws {
        let known = Dictionary(uniqueKeysWithValues: try store.rows("SELECT kind, name, value, date FROM change WHERE file = ?", [file]) { ($0.text(0)! + " " + $0.text(1)!, (value: $0.text(2).flatMap { Int($0) }, date: $0.number(3))) })
        let news = opinions.prefix(20_000).compactMap { o -> Opinions.Opinion? in
            guard o.value.map({ (0...1).contains($0) }) ?? true, (0...1e11).contains(o.date) else { return nil }
            switch o.kind {
            case "tag", "declined": guard !o.name.isEmpty, o.name.count <= 60, o.name.utf8.count < 1000 else { return nil }
            case "mark": guard let at = Double(o.name), (0...1e7).contains(at) else { return nil }
            default: return nil
            }
            if let old = known[o.kind + " " + o.name], old.date > o.date || old.date == o.date && (old.value ?? -1) >= (o.value ?? -1) { return nil }
            return o
        }
        guard !news.isEmpty else { return }
        try store.together {
            for o in news {
                let (column, name): (String, Any) = o.kind == "mark" ? ("at", Double(o.name)!) : ("name", o.name)
                try store.run("DELETE FROM \(o.kind) WHERE file = ? AND \(column) = ?", file, name)
                if let value = o.value { if o.kind == "mark" { try store.run("INSERT INTO mark VALUES (?, ?, ?)", file, name, value) } else { try store.run("INSERT INTO \(o.kind) VALUES (?, ?)", file, name) } }
                // Over what the triggers just noted: said there and then, and it stands in a file already.
                try store.run("INSERT OR REPLACE INTO change VALUES (?, ?, ?, ?, ?, 1)", file, o.kind, o.name, o.value, o.date)
            }
        }
    }

    // MARK: Moving

    /// Takes the support file along with footage that has moved on its drive. What cannot be moved is written again later.
    func moved(_ file: Int, from: String, to: String, on volume: Volume) {
        let files = FileManager.default, old = volume.root.appending(path: from), new = volume.root.appending(path: to)
        let home = old.deletingLastPathComponent().appending(path: Self.folder), goal = new.deletingLastPathComponent().appending(path: Self.folder)
        let source = home.appending(path: Self.name(old.lastPathComponent))
        if files.fileExists(atPath: source.path) {
            try? Self.make(goal)
            try? files.moveItem(at: source, to: goal.appending(path: Self.name(new.lastPathComponent)))
        }
        // Only when it is empty.
        rmdir(home.path)
        try? store.run("DELETE FROM support WHERE file = ? AND (SELECT kind FROM file WHERE id = ?) = 'image'", file, file)
        try? store.run("UPDATE change SET saved = 0 WHERE file = ?", file)
    }

    // MARK: What is to be written

    /// Files of cameras, which other programs expect to find as they were.
    static let card = "(" + (["/DCIM/", "/MP_ROOT/", "/BPMV/", "/BPAV/", "/BDMV/", "/AVCHD/", "/M4ROOT/", "/XDROOT/", "/CONTENTS/", ".RDM/", ".RDC/"].map { "instr(upper('/' || f.path), '\($0)') > 0" }).joined(separator: " OR ") + ")"

    static func writable(_ place: URL) -> Bool { access(place.path, W_OK) == 0 }

    struct Folder: Hashable {
        var volume: Volume, path: String
        var url: URL { path.isEmpty ? volume.root : volume.root.appending(path: path) }
    }

    /// Off the main thread.
    func due(_ mounted: [String: Volume]) async throws -> [Folder] { try pending(mounted) }

    /// Folders for which the index knows something that `.kala` does not.
    func pending(_ mounted: [String: Volume]) throws -> [Folder] {
        let off = Set(try store.rows("SELECT name FROM setting WHERE name LIKE 'no support %'") { $0.text(0)! }), folders = try store.folders().sorted { $0.path.count > $1.path.count }
        func dir(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        let unread = Set(try store.rows("SELECT volume, path FROM file f WHERE kind = 'image' AND gone = 0 AND \(FootageStore.waiting)", [store.model]) { $0.text(0)! + "|" + dir($0.text(1)!) })
        var seen: Set<Folder> = [], result: [Folder] = []
        for (id, path, photo, unsaved) in try store.rows("""
            SELECT f.volume, f.path, f.kind = 'image', f.id IN (SELECT file FROM change WHERE saved = 0) AS unsaved FROM file f LEFT JOIN support s ON s.file = f.id
            WHERE f.gone = 0 AND NOT \(Self.card) AND (unsaved OR f.done = 1 AND f.model IS ? AND (s.file IS NULL OR s.problem = 'damaged')) ORDER BY 1, 2
            """, [store.model], read: { ($0.text(0)!, $0.text(1)!, $0.int(2) == 1, $0.int(3) == 1) }) {
            let dir = dir(path)
            guard let volume = mounted[id], unsaved || !photo || !unread.contains(id + "|" + dir) else { continue }
            let folder = Folder(volume: volume, path: dir)
            guard seen.insert(folder).inserted else { continue }
            // The innermost of the user's folders decides.
            guard let place = folders.first(where: { $0.volume == id && ($0.path.isEmpty || path.hasPrefix($0.path + "/")) }), !off.contains(FootageStore.off(id, place.path)),
                  Self.writable(folder.url) else { continue }
            result.append(folder)
        }
        return result
    }
}
