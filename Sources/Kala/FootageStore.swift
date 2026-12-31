import Accelerate
import Foundation
import SQLite3

/// A drive as macOS knows it. The id stays when the drive is renamed or mounted somewhere else.
struct Volume: Hashable {
    let id, name: String
    let root: URL
    static let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeNameKey, .volumeURLKey, .volumeTotalCapacityKey]

    /// The drive that holds `url`, and the path on it. nil when it cannot be reached.
    static func of(_ url: URL) -> (volume: Volume, path: String)? {
        // A fresh URL: values cached on an old one outlive the drive.
        guard let v = try? URL(filePath: url.path).resourceValues(forKeys: keys), let root = v.volume else { return nil }
        // Files on the startup disk are shown under "/", also when they are on its data part.
        let base = root.path == "/" || !url.path.hasPrefix(root.path + "/") && url.path != root.path ? "/" : root.path + "/"
        let name = v.volumeName ?? root.lastPathComponent
        return (Volume(id: v.volumeUUIDString ?? "\(name) \(v.volumeTotalCapacity ?? 0)", name: name, root: URL(filePath: base)), String(url.path.dropFirst(base.count)))
    }

    static func connected() -> [String: Volume] {
        let all = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys)) ?? []) + [URL(filePath: NSHomeDirectory())]
        return Dictionary(all.compactMap { of($0)?.volume }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }
}

/// A file the app has seen in one of the user's folders.
struct FootageFile: Identifiable, Hashable {
    var id = 0
    var volume, path: String
    var kind = MediaKind.video
    var seconds = 0.0, fps = 0.0
    var width = 0, height = 0
    var camera, profile: String?
    var taken = Date.distantPast
    var speech = false
    var hash: String?
    var name: String { (path as NSString).lastPathComponent }
}

/// What the user or the agent asks for. Saved as a smart collection it fills itself.
struct FootageFilter: Codable, Hashable {
    var words = ""
    var kind: MediaKind?
    var folder, camera, profile, tag: String?
    /// Only files taken within this many days.
    var days: Int?
    var from, to: Date?
    /// Smallest height of the picture, and lowest frame rate.
    var lines: Int?
    var rate: Double?
    var speech, used: Bool?
    /// What must not be in the picture, separated by commas.
    var without: String?
    /// Only files that are on one drive, as far as the index knows.
    var single: Bool?
    /// Only moments the user kept, or only those turned down.
    var kept: Bool?
    var isEmpty: Bool { self == FootageFilter() }

    var excluded: [String] { (without ?? "").split(separator: ",").map(Self.plain).filter { !$0.isEmpty } }
    /// Lowercase words with one space between them, so that whole words can be compared.
    static func plain(_ text: some StringProtocol) -> String { text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") }
}

/// One moment that fits, or a whole file that was not read yet.
struct FootageHit: Identifiable, Hashable {
    /// Of the moment. For a file that was not read yet it is the id of the file below zero.
    var id: Int
    var file: FootageFile
    var start, end, at: Double
    var score = 0.0
    /// What besides the picture spoke for it: a smile, laughter, words that were said.
    var why: [String] = []
    /// Ids of other drives with a file of the same hash. That is a strong sign of a copy, not proof.
    var copies: [String] = []
    /// No other drive has it. false also when that is not known.
    var single = false
    /// Kept (true) or turned down (false) by the user.
    var kept: Bool?
    /// Only its name and its tags are known, and a few facts.
    var unread: Bool { id < 0 }
}

/// The moment to find similar ones of. Its vector is kept: ids of moments change when a file is read again.
struct FootageLike {
    var hit: FootageHit
    var vector: [Float]
}

/// The index on this Mac: files, moments, small pictures, words and tags. Search needs no drive.
final class FootageStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    /// The model that reads files now. Each file keeps the name of the one that read it: vectors of two models cannot be compared.
    let model: String

    init(_ file: URL, model: String = FootageModel.version) throws {
        self.model = model
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw problem() }
        sqlite3_busy_timeout(db, 3000)
        try run("PRAGMA journal_mode = WAL")
        try run("PRAGMA synchronous = NORMAL")
        try run("PRAGMA foreign_keys = ON")
        for table in [
            "setting (name TEXT PRIMARY KEY, value TEXT)",
            "volume (id TEXT PRIMARY KEY, name TEXT NOT NULL)",
            "folder (volume TEXT NOT NULL, path TEXT NOT NULL, PRIMARY KEY (volume, path))",
            "file (id INTEGER PRIMARY KEY, volume TEXT NOT NULL, path TEXT NOT NULL, bytes INTEGER NOT NULL, date REAL NOT NULL, hash TEXT, kind TEXT NOT NULL, seconds REAL DEFAULT 0, fps REAL DEFAULT 0, width INTEGER DEFAULT 0, height INTEGER DEFAULT 0, camera TEXT, profile TEXT, taken REAL DEFAULT 0, speech INTEGER DEFAULT 0, done INTEGER DEFAULT 0, gone INTEGER DEFAULT 0, problem TEXT, model TEXT, UNIQUE (volume, path))",
            "moment (id INTEGER PRIMARY KEY, file INTEGER NOT NULL REFERENCES file ON DELETE CASCADE, start REAL, end REAL, at REAL, smile INTEGER DEFAULT 0, laugh REAL DEFAULT 0, vector BLOB)",
            "picture (moment INTEGER PRIMARY KEY REFERENCES moment ON DELETE CASCADE, jpeg BLOB)",
            // A picture of a file that was not read yet. Goes when it is read.
            "glimpse (file INTEGER PRIMARY KEY REFERENCES file ON DELETE CASCADE, jpeg BLOB)",
            "said (file INTEGER NOT NULL REFERENCES file ON DELETE CASCADE, start REAL, end REAL, text TEXT)",
            "tag (file INTEGER NOT NULL REFERENCES file ON DELETE CASCADE, name TEXT NOT NULL, PRIMARY KEY (file, name))",
            "collection (name TEXT PRIMARY KEY, filter TEXT NOT NULL)",
            // Tags that were suggested and turned down, so that they do not come back.
            "declined (file INTEGER NOT NULL REFERENCES file ON DELETE CASCADE, name TEXT NOT NULL, PRIMARY KEY (file, name))",
            // Moments the user has kept (1) or turned down (0), by time, since ids of moments change when a file is read again.
            "mark (file INTEGER NOT NULL REFERENCES file ON DELETE CASCADE, at REAL NOT NULL, keep INTEGER NOT NULL, PRIMARY KEY (file, at))",
            // When each of the three above last changed, so that two Macs can be merged. No value is a removal. `saved` is 1 when it stands in a file in `.kala`.
            "change (file INTEGER NOT NULL REFERENCES file ON DELETE CASCADE, kind TEXT NOT NULL, name TEXT NOT NULL, value INTEGER, date REAL NOT NULL, saved INTEGER DEFAULT 0, PRIMARY KEY (file, kind, name))",
            // Size and date of the file in `.kala` that holds what is known of a file. `problem` is damaged or newer.
            "support (file INTEGER PRIMARY KEY REFERENCES file ON DELETE CASCADE, bytes INTEGER NOT NULL, date REAL NOT NULL, problem TEXT)",
            // Made by `Suggester`, and can be made again at any time. Search does not read them.
            "look (moment INTEGER PRIMARY KEY REFERENCES moment ON DELETE CASCADE, labels TEXT NOT NULL, light REAL, sharp REAL)",
            "suggestion (file INTEGER NOT NULL REFERENCES file ON DELETE CASCADE, name TEXT NOT NULL, score REAL NOT NULL, PRIMARY KEY (file, name))",
            "flaw (file INTEGER NOT NULL REFERENCES file ON DELETE CASCADE, kind TEXT NOT NULL, other INTEGER, PRIMARY KEY (file, kind))",
        ] { try run("CREATE TABLE IF NOT EXISTS " + table) }
        for index in ["moment_file ON moment (file)", "said_file ON said (file)", "file_bytes ON file (bytes)", "file_hash ON file (hash)"] { try run("CREATE INDEX IF NOT EXISTS " + index) }
        // By trigger, so that nobody who writes a tag can forget it. Not while the file itself goes.
        // Not OR REPLACE: SQLite takes the rule of the statement that sets off the trigger, and INSERT OR IGNORE would leave a removal standing.
        let over = "ON CONFLICT (file, kind, name) DO UPDATE SET value = excluded.value, date = excluded.date, saved = 0"
        for (kind, name, value) in [("tag", "name", "1"), ("declined", "name", "1"), ("mark", "at", "NEW.keep")] {
            // Later than all that is known of it, also when the clock of another Mac runs ahead.
            func now(_ row: String) -> String { "max(unixepoch('subsec'), coalesce((SELECT date + 0.001 FROM change WHERE file = \(row).file AND kind = '\(kind)' AND name = CAST(\(row).\(name) AS TEXT)), 0))" }
            try run("CREATE TRIGGER IF NOT EXISTS \(kind)_set AFTER INSERT ON \(kind) BEGIN INSERT INTO change VALUES (NEW.file, '\(kind)', NEW.\(name), \(value), \(now("NEW")), 0) \(over); END")
            try run("CREATE TRIGGER IF NOT EXISTS \(kind)_unset AFTER DELETE ON \(kind) WHEN EXISTS (SELECT 1 FROM file WHERE id = OLD.file) BEGIN INSERT INTO change VALUES (OLD.file, '\(kind)', OLD.\(name), NULL, \(now("OLD")), 0) \(over); END")
            // From before the table was there.
            try run("INSERT OR IGNORE INTO change SELECT file, '\(kind)', \(name), \(value.replacing("NEW.", with: "")), 0, 0 FROM \(kind)")
        }
        try run("INSERT OR IGNORE INTO setting VALUES ('mac', ?)", String(UUID().uuidString.prefix(8).lowercased()))
        // Before 2027 one model was noted for the whole index.
        if try rows("SELECT 1 FROM pragma_table_info('file') WHERE name = 'model'", read: { _ in }).isEmpty {
            try together {
                try run("ALTER TABLE file ADD COLUMN model TEXT")
                try run("UPDATE file SET model = (SELECT value FROM setting WHERE name = 'model') WHERE done > 0")
            }
        }
    }

    deinit { sqlite3_close_v2(db) }

    // MARK: SQL

    private func problem() -> EngineError { EngineError("The footage index could not be used: \(db.map { String(cString: sqlite3_errmsg($0)) } ?? "no memory").") }

    struct Row {
        fileprivate let s: OpaquePointer?
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
        func number(_ i: Int32) -> Double { sqlite3_column_double(s, i) }
        func text(_ i: Int32) -> String? { sqlite3_column_text(s, i).map { String(cString: $0) } }
        func data(_ i: Int32) -> Data? { sqlite3_column_blob(s, i).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(s, i))) } }
        fileprivate func bytes(_ i: Int32) -> UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: sqlite3_column_blob(s, i), count: Int(sqlite3_column_bytes(s, i))) }
    }

    @discardableResult
    func rows<T>(_ sql: String, _ values: [Any?] = [], read: (Row) throws -> T) throws -> [T] {
        lock.lock()
        defer { lock.unlock() }
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK else { throw problem() }
        defer { sqlite3_finalize(s) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let i = Int32(i + 1)
            switch value {
            case let v as Int: sqlite3_bind_int64(s, i, Int64(v))
            case let v as Bool: sqlite3_bind_int(s, i, v ? 1 : 0)
            case let v as Double: sqlite3_bind_double(s, i, v)
            case let v as Date: sqlite3_bind_double(s, i, v.timeIntervalSince1970)
            case let v as String: sqlite3_bind_text(s, i, v, -1, copy)
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(s, i, $0.baseAddress, Int32($0.count), copy) }
            default: sqlite3_bind_null(s, i)
            }
        }
        var result: [T] = []
        while true {
            switch sqlite3_step(s) {
            case SQLITE_ROW: result.append(try read(Row(s: s)))
            case SQLITE_DONE: return result
            default: throw problem()
            }
        }
    }

    func run(_ sql: String, _ values: Any?...) throws { try rows(sql, values) { _ in } }

    /// All of `work` or nothing of it.
    func together(_ work: () throws -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        try run("BEGIN IMMEDIATE")
        do { try work(); try run("COMMIT") } catch { try? run("ROLLBACK"); throw error }
    }
    var lastID: Int { Int(sqlite3_last_insert_rowid(db)) }

    // MARK: Files

    /// `done` is 0 for a file that is new or changed, 1 when it was read, 2 when it could not be read, and 3 when it was read and is to be read once more.
    /// What is known of a file can be searched until the new reading takes its place, also when its drive is away.
    static let known = "f.done IN (1, 3)"
    /// Takes the name of the model.
    static let waiting = "(f.done IN (0, 3) OR f.model IS NOT ?)"

    static let fields = "f.id, f.volume, f.path, f.kind, f.seconds, f.fps, f.width, f.height, f.camera, f.profile, f.taken, f.speech, f.hash"
    static func file(_ r: Row, _ i: Int32 = 0) -> FootageFile {
        FootageFile(id: r.int(i), volume: r.text(i + 1)!, path: r.text(i + 2)!, kind: MediaKind(rawValue: r.text(i + 3)!) ?? .video, seconds: r.number(i + 4), fps: r.number(i + 5),
                    width: r.int(i + 6), height: r.int(i + 7), camera: r.text(i + 8), profile: r.text(i + 9), taken: Date(timeIntervalSince1970: r.number(i + 10)), speech: r.int(i + 11) == 1, hash: r.text(i + 12))
    }

    /// In a folder, or in one below it. An empty path is the whole drive.
    static let inside = "f.volume = ? AND (? = '' OR substr(f.path, 1, length(?) + 1) = ? || '/')"

    func folders() throws -> [(volume: String, path: String)] { try rows("SELECT volume, path FROM folder ORDER BY volume, path") { ($0.text(0)!, $0.text(1)!) } }
    func volumeNames() throws -> [String: String] { Dictionary(uniqueKeysWithValues: try rows("SELECT id, name FROM volume") { ($0.text(0)!, $0.text(1)!) }) }

    /// The setting that is there while no support files are written for a folder.
    static func off(_ volume: String, _ path: String) -> String { "no support \(volume)|\(path)" }

    /// Forgets a folder. The files in it are not touched, and those in `.kala` neither.
    func remove(folder path: String, on volume: String) throws {
        try together {
            try run("DELETE FROM folder WHERE volume = ? AND path = ?", volume, path)
            try run("DELETE FROM setting WHERE name = ?", Self.off(volume, path))
            let left = try folders().filter { $0.volume == volume }
            for file in try rows("SELECT \(Self.fields) FROM file f WHERE \(Self.inside)", [volume, path, path, path], read: { Self.file($0) })
            where !left.contains(where: { $0.path.isEmpty || file.path.hasPrefix($0.path + "/") }) { try run("DELETE FROM file WHERE id = ?", file.id) }
        }
    }

    /// A file that could not be read. What was known of it stays, without vectors of a model that is gone.
    func failed(_ file: Int, _ problem: String) throws {
        try together {
            try run("UPDATE moment SET vector = NULL WHERE file = ? AND (SELECT model FROM file WHERE id = ?) IS NOT ?", file, file, model)
            try run("UPDATE file AS f SET done = iif(\(Self.known), 1, 2), problem = ?, model = ? WHERE id = ?", problem, model, file)
        }
    }

    /// Values to choose from in the filters.
    func choices(_ column: String) throws -> [String] {
        try rows(column == "tag" ? "SELECT DISTINCT name FROM tag ORDER BY 1" : "SELECT DISTINCT \(column) FROM file WHERE \(column) IS NOT NULL AND gone = 0 ORDER BY 1") { $0.text(0)! }
    }

    func tags(_ file: Int) throws -> [String] { try rows("SELECT name FROM tag WHERE file = ? ORDER BY 1", [file]) { $0.text(0)! } }
    func picture(_ moment: Int) throws -> Data? { try rows("SELECT jpeg FROM picture WHERE moment = ?", [moment]) { $0.data(0) }.first ?? nil }

    /// Of a file without a known moment. No row: nobody has looked yet.
    func glimpse(_ file: Int) throws -> Data?? {
        try rows("SELECT jpeg FROM glimpse WHERE file = ?1 UNION ALL SELECT jpeg FROM picture JOIN moment m ON m.id = moment WHERE m.file = ?1 LIMIT 1", [file]) { $0.data(0) }.first
    }
    /// Facts and a picture of a file that waits to be read. It goes on waiting.
    func glanced(_ f: FootageFile, _ jpeg: Data?) throws {
        try together {
            try run("INSERT OR REPLACE INTO glimpse SELECT id, ? FROM file WHERE id = ? AND done = 0", jpeg, f.id)
            try run("UPDATE file SET seconds = ?, fps = ?, width = ?, height = ?, camera = ?, profile = ?, taken = ? WHERE id = ? AND done = 0", f.seconds, f.fps, f.width, f.height, f.camera, f.profile, f.taken, f.id)
        }
    }
    func file(_ id: Int) throws -> FootageFile? { try rows("SELECT \(Self.fields) FROM file f WHERE id = ?", [id]) { Self.file($0) }.first }

    /// nil when the moment has no vector of this model. Looks by file and time, which stay when a file is read again.
    func vector(of hit: FootageHit) throws -> [Float]? {
        try rows("SELECT m.vector FROM moment m JOIN file f ON f.id = m.file WHERE m.file = ? AND m.at = ? AND f.model IS ?", [hit.file.id, hit.at, model]) { r in
            r.bytes(0).count == FootageModel.size * 2 ? r.bytes(0).bindMemory(to: Float16.self).map(Float.init) : nil
        }.first ?? nil
    }

    /// What the user said of moments, by the key under which copies of a file count as one.
    private func marks() throws -> [String: [(at: Double, keep: Bool)]] {
        Dictionary(grouping: try rows("SELECT coalesce(f.hash, f.id), at, keep FROM mark JOIN file f ON f.id = file") { ($0.text(0)!, (at: $0.number(1), keep: $0.int(2) == 1)) }, by: \.0).mapValues { $0.map(\.1) }
    }

    /// Keeps a moment, turns it down, or takes that back. Holds for all copies of the file.
    func mark(_ hit: FootageHit, _ keep: Bool?) throws {
        try together {
            try run("DELETE FROM mark WHERE abs(at - ?) < 0.5 AND (file = ? OR file IN (SELECT id FROM file WHERE hash = ?))", hit.at, hit.file.id, hit.file.hash)
            // Whole milliseconds are the same number again after they were text.
            if let keep { try run("INSERT INTO mark VALUES (?, ?, ?)", hit.file.id, (hit.at * 1000).rounded() / 1000, keep) }
        }
    }

    func collections() throws -> [(name: String, filter: FootageFilter)] {
        try rows("SELECT name, filter FROM collection ORDER BY name") { ($0.text(0)!, try JSONDecoder().decode(FootageFilter.self, from: Data($0.text(1)!.utf8))) }
    }
    func save(_ name: String, _ filter: FootageFilter) throws {
        try run("INSERT OR REPLACE INTO collection VALUES (?, ?)", name, String(decoding: try JSONEncoder().encode(filter), as: UTF8.self))
    }

    // MARK: Search

    /// Words for joy, in Indonesian and English. A picture of joy is hard to tell from its vector alone, so smiles and laughter count too.
    private static let joy = #/\b(senang|bahagia|gembira|ceria|seru|tawa|(ke|ter)?tawa|ketawa|tertawa|tersenyum|senyum|riang|girang|happy|happi\w*|joy\w*|laugh\w*|smil\w*|cheer\w*|fun|excited|giggl\w*)\b/#.ignoresCase()

    /// How strongly an excluded word pushes a moment down, for each step it stands out. shortcut: a guess, tune it on real footage
    private static let push: Float = 1.5

    /// How far a kept moment goes up and one that was turned down goes down, in all searches. It does not leave: what is wrong for one wish can be right for the next.
    private static let (rise, fall): (Float, Float) = (1.5, 3)

    /// The hash is on no other drive. A file elsewhere with the same size and no hash yet could be a copy, so then it is not known.
    private static let single = "(f.hash IN (SELECT hash FROM file WHERE gone = 0 GROUP BY hash HAVING count(DISTINCT volume) = 1) AND NOT EXISTS (SELECT 1 FROM file c WHERE c.bytes = f.bytes AND c.hash IS NULL AND c.gone = 0 AND c.volume <> f.volume))"

    private func condition(_ filter: FootageFilter, unread: Bool) -> (sql: String, values: [Any?]) {
        var parts = ["f.gone = 0", unread ? "f.done <> 2" : Self.known], values: [Any?] = []
        // Until someone has looked, the date of the file itself.
        let taken = "iif(f.done = 0 AND f.taken = 0, f.date, f.taken)"
        func add(_ sql: String, _ v: Any?...) { parts.append(sql); values += v }
        if let kind = filter.kind { add("f.kind = ?", kind.rawValue) }
        if let folder = filter.folder, let split = folder.firstIndex(of: "|") {
            let path = String(folder[folder.index(after: split)...])
            add(Self.inside, String(folder[..<split]), path, path, path)
        }
        if let v = filter.camera { add("f.camera = ?", v) }
        if let v = filter.profile { add("f.profile = ?", v) }
        if let v = filter.tag { add("f.id IN (SELECT file FROM tag WHERE name = ? COLLATE NOCASE)", v) }
        if let v = filter.days { add("\(taken) >= ?", Date.now - Double(v) * 86400) }
        if let v = filter.from { add("\(taken) >= ?", v) }
        if let v = filter.to { add("\(taken) < ?", v) }
        // The short side, so that upright video counts too.
        if let v = filter.lines { add("min(f.width, f.height) >= ?", v) }
        if let v = filter.rate { add("f.fps >= ?", v) }
        if let v = filter.speech { add("f.speech = ?", v) }
        if filter.single == true { add(Self.single) }
        return (parts.joined(separator: " AND "), values)
    }

    /// The best moments, best first. `vectors` are the same wish in one or more wordings, `without` one for each excluded word. `like` takes the place of words. `allowed` can leave files out.
    /// `unread` lists files that were not read yet too, by name, tag and date. What a search by meaning finds comes before them.
    func search(_ filter: FootageFilter, vectors: [[Float]] = [], without: [[Float]] = [], like: FootageLike? = nil, limit: Int = 60, unread: Bool = false, allowed: (FootageFile) -> Bool = { _ in true }) throws -> [FootageHit] {
        // Whether someone speaks in them, or what was kept of them, is not known.
        let unread = unread && like == nil && filter.speech == nil && filter.kept == nil
        let (sql, values) = condition(filter, unread: unread), vectors = like.map { [$0.vector] } ?? vectors, ranked = like != nil || !filter.words.isEmpty
        var files = Dictionary(uniqueKeysWithValues: try rows("SELECT \(Self.fields) FROM file f WHERE \(sql)", values) { Self.file($0) }.filter(allowed).map { ($0.id, $0) })
        guard !files.isEmpty else { return [] }
        let fresh = unread ? Dictionary(uniqueKeysWithValues: try rows("SELECT id, date FROM file WHERE done = 0 AND gone = 0") { ($0.int(0), Date(timeIntervalSince1970: $0.number(1))) }) : [:]
        for (id, date) in fresh where files[id]?.taken.timeIntervalSince1970 == 0 { files[id]!.taken = date }

        struct Seen { var id, file: Int; var picture: Float; var bonus: Float; var why: UInt8; var unwanted: Float = 0; var kept: Bool? }
        let glad = filter.words.contains(Self.joy)
        var spoken: [Int: [(Double, Double, String)]] = [:], named: Set<Int> = []
        for word in Set(filter.words.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) where word.count > 3 {
            for r in try rows("SELECT file, start, end, text FROM said WHERE instr(lower(text), ?)", [word], read: { ($0.int(0), $0.number(1), $0.number(2), $0.text(3)!) }) { spoken[r.0, default: []].append((r.1, r.2, r.3)) }
            named.formUnion(try rows("SELECT file FROM tag WHERE lower(name) = ?", [word]) { $0.int(0) })
            named.formUnion(files.values.filter { $0.name.lowercased().contains(word) }.map(\.id))
        }
        // As it was typed too, also when it is short: "DJI" is how a name begins.
        let typed = filter.words.lowercased().trimmingCharacters(in: .whitespaces)
        if unread, typed.count > 1 { named.formUnion(files.values.filter { $0.name.lowercased().contains(typed) }.map(\.id)) }

        // Whole words here, unlike above: "orang" must not take away an orange.
        var barred: [Int: [(Double, Double)]] = [:]
        for word in filter.excluded {
            func holds(_ text: String) -> Bool { " \(FootageFilter.plain(text)) ".contains(" \(word) ") }
            let first = String(word.prefix { $0 != " " })
            for r in try rows("SELECT file, start, end, text FROM said WHERE instr(lower(text), ?)", [first], read: { ($0.int(0), $0.number(1), $0.number(2), $0.text(3)!) }) where holds(r.3) { barred[r.0, default: []].append((r.1, r.2)) }
            let tagged = Set(try rows("SELECT file, name FROM tag") { ($0.int(0), $0.text(1)!) }.filter { holds($0.1) }.map(\.0))
            files = files.filter { !tagged.contains($0.key) && !holds($0.value.name) }
        }

        let marks = try marks()
        // Every vector is read from disk for each search. That is fast enough for hundreds of hours and holds no memory.
        var seen: [Seen] = [], row = [Float](repeating: 0, count: FootageModel.size), against = without.map { _ in [Float]() }
        try rows("SELECT m.id, m.file, m.smile, m.laugh, m.start, m.end, iif(f.model IS ?, m.vector, NULL), m.at FROM moment m JOIN file f ON f.id = m.file", [model]) { r in
            let file = r.int(1)
            guard let known = files[file], barred[file]?.contains(where: { $0.0 < r.number(5) && $0.1 > r.number(4) }) != true else { return }
            if let hit = like?.hit {
                // The moment itself, those next to it, and copies of its file.
                if file == hit.file.id { if abs(r.number(7) - hit.at) <= 6 || r.number(4) <= hit.end && r.number(5) >= hit.start { return } } else if let hash = known.hash, hash == hit.file.hash { return }
            }
            var s = Seen(id: r.int(0), file: file, picture: -1, bonus: 0, why: 0)
            s.kept = marks[known.hash ?? "\(file)"]?.first { abs($0.at - r.number(7)) < 0.5 }?.keep
            if let kept = filter.kept, kept != s.kept { return }
            let raw = r.bytes(6), readable = raw.count == row.count * 2
            if like != nil, !readable { return }
            if !vectors.isEmpty || !without.isEmpty, readable {
                row.withUnsafeMutableBufferPointer { out in
                    var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw.baseAddress!), height: 1, width: UInt(out.count), rowBytes: raw.count)
                    var to = vImage_Buffer(data: out.baseAddress!, height: 1, width: UInt(out.count), rowBytes: out.count * 4)
                    vImageConvert_Planar16FtoPlanarF(&from, &to, 0)
                }
                s.picture = vectors.map { vDSP.dot($0, row) }.max() ?? -1
            }
            for (i, v) in without.enumerated() { against[i].append(readable ? vDSP.dot(v, row) : -1) }
            if glad, r.int(2) > 0 { s.bonus += 0.8; s.why |= 1 }
            if glad, r.number(3) > 0.3 { s.bonus += 0.8; s.why |= 2 }
            if spoken[file]?.contains(where: { $0.0 < r.number(5) && $0.1 > r.number(4) }) == true { s.bonus += 3; s.why |= 4 }
            if named.contains(file) { s.bonus += 1.5; s.why |= 8 }
            seen.append(s)
        }
        for file in fresh.keys where files[file] != nil {
            seen.append(Seen(id: -file, file: file, picture: -1, bonus: named.contains(file) ? 1.5 : 0, why: named.contains(file) ? 8 : 0))
            for i in against.indices { against[i].append(-1) }
        }

        // How far a picture stands out, not its raw likeness: that differs from query to query.
        func apart(_ likeness: [Float], unknown: Float) -> [Float] {
            let known = likeness.filter { $0 > -1 }
            guard !known.isEmpty else { return likeness.map { _ in unknown } }
            let mean = vDSP.mean(known), spread = max(vDSP.rootMeanSquare(vDSP.add(-mean, known)), 1e-4)
            return likeness.map { $0 > -1 ? ($0 - mean) / spread : unknown }
        }
        // Only what stands out goes down. The rest does not go up, and a file without a vector stays where it was.
        for likeness in against { for (i, z) in apart(likeness, unknown: 0).enumerated() { seen[i].unwanted = max(seen[i].unwanted, z) } }
        if !ranked {
            seen.sort { a, b in
                // By date there is no score to lower, so what clearly shows an excluded word comes last.
                let (low, lower) = (a.unwanted > 1 || a.kept == false, b.unwanted > 1 || b.kept == false)
                if low != lower { return lower }
                if a.file == b.file, a.kept != b.kept { return a.kept == true }
                return (files[a.file]!.taken, b.id) > (files[b.file]!.taken, a.id)
            }
        } else {
            for (i, z) in apart(seen.map(\.picture), unknown: -1).enumerated() { seen[i].bonus += z }
            // Without a vector of this model only names, tags and words that were said can be found.
            seen.removeAll { $0.picture == -1 && $0.bonus <= 0 }
            for i in seen.indices { seen[i].bonus += (seen[i].kept.map { $0 ? Self.rise : -Self.fall } ?? 0) - Self.push * seen[i].unwanted }
            seen.sort { a, b in !vectors.isEmpty && (a.id < 0) != (b.id < 0) ? b.id < 0 : a.bonus > b.bonus }
        }

        // One long shot would fill the list: at most three moments of a file, some seconds apart. Without words one per file. Copies count as one.
        var hits: [FootageHit] = [], taken: [String: [FootageHit]] = [:]
        // By meaning everything read fits a little, so files that are only known by name need room of their own.
        for s in seen where hits.count < limit + (s.id < 0 && !vectors.isEmpty ? 20 : 0) {
            let key = files[s.file]!.hash ?? "\(s.file)", mine = taken[key] ?? []
            // All that were kept, when those are asked for.
            guard filter.kept != nil || mine.count < (ranked ? 3 : 1) else { continue }
            var hit = s.id < 0 ? FootageHit(id: s.id, file: files[s.file]!, start: 0, end: files[s.file]!.seconds > 0 ? files[s.file]!.seconds : 4, at: 0) : try rows("SELECT start, end, at FROM moment WHERE id = ?", [s.id]) { FootageHit(id: s.id, file: files[s.file]!, start: $0.number(0), end: $0.number(1), at: $0.number(2), score: Double(s.bonus)) }[0]
            guard mine.allSatisfy({ abs($0.at - hit.at) > (filter.kept == nil ? 6 : 1) }) else { continue }
            hit.kept = s.kept
            if s.why & 1 > 0 { hit.why.append("Smiling") }
            if s.why & 2 > 0 { hit.why.append("Laughter or cheers") }
            if s.why & 4 > 0, let line = spoken[s.file]!.first(where: { $0.0 < hit.end && $0.1 > hit.start }) { hit.why.append("“\(line.2)”") }
            if s.why & 8 > 0 { hit.why.append("Name or tag") }
            hits.append(hit)
            taken[key, default: []].append(hit)
        }

        let shown = Array(Set(hits.map(\.file.id))), places = shown.map { _ in "?" }.joined(separator: ", ")
        let single = Set(try rows("SELECT f.id FROM file f WHERE f.id IN (\(places)) AND \(Self.single)", shown) { $0.int(0) })
        let copies = Dictionary(grouping: try rows("SELECT DISTINCT f.id, c.volume FROM file c JOIN file f ON c.bytes = f.bytes AND c.hash = f.hash AND c.volume <> f.volume WHERE f.id IN (\(places)) AND c.gone = 0 ORDER BY 2", shown) { ($0.int(0), $0.text(1)!) }, by: \.0)
        for i in hits.indices { (hits[i].single, hits[i].copies) = (single.contains(hits[i].file.id), copies[hits[i].file.id]?.map(\.1) ?? []) }
        return hits
    }

    /// Files that hold the same or nearly the same. The first of a group is the oldest.
    /// shortcut: compares every pair, fine for some thousand files, group by date first when libraries get larger
    func duplicates() throws -> [(same: Bool, files: [FootageFile])] {
        var files = try rows("SELECT \(Self.fields) FROM file f WHERE gone = 0 AND \(Self.known) ORDER BY taken, id") { Self.file($0) }
        var result: [(Bool, [FootageFile])] = []
        for group in Dictionary(grouping: files.filter { $0.hash != nil }, by: { $0.hash! }).values where group.count > 1 {
            result.append((true, group))
            let extra = Set(group.dropFirst().map(\.id))
            files.removeAll { extra.contains($0.id) }
        }
        var means: [Int: [Float]] = [:]
        try rows("SELECT m.file, m.vector FROM moment m JOIN file f ON f.id = m.file WHERE m.vector IS NOT NULL AND f.model IS ?", [model]) { r in
            guard r.bytes(1).count == FootageModel.size * 2 else { return }
            means[r.int(0)] = vDSP.add(means[r.int(0)] ?? [Float](repeating: 0, count: FootageModel.size), r.bytes(1).bindMemory(to: Float16.self).map(Float.init))
        }
        for (id, v) in means { means[id] = vDSP.divide(v, max(vDSP.sumOfSquares(v).squareRoot(), 1e-6)) }
        var taken: Set<Int> = []
        for (i, a) in files.enumerated() where !taken.contains(a.id) {
            guard let va = means[a.id] else { continue }
            let near = files[(i + 1)...].filter { b in
                !taken.contains(b.id) && a.kind == b.kind && abs(a.seconds - b.seconds) <= 0.2 * max(a.seconds, b.seconds) && means[b.id].map { vDSP.dot(va, $0) > 0.96 } == true
            }
            if !near.isEmpty { result.append((false, [a] + near)); taken.formUnion(near.map(\.id)) }
        }
        return result.sorted { ($0.0 ? 0 : 1, $0.1[0].path) < ($1.0 ? 0 : 1, $1.1[0].path) }
    }
}
