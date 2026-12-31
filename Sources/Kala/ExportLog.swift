import CryptoKit
import Foundation

/// The last export of each project on this Mac, so that its card can say whether the video is finished. Lies beside the folder of the projects.
struct ExportLog {
    enum State: Hashable { case never, done, changed }
    struct Entry: Codable, Hashable {
        /// Where the video went.
        var file: String
        /// When the export began: what was edited after that is not in the video.
        var date: Date
        var print: String
    }
    struct Book: Codable {
        /// Projects that were there before the record. Nobody knows whether those were exported.
        var before: Set<String>
        var projects: [String: Entry] = [:]

        /// nil when that is not known. Reads the project only when it was saved after its export began.
        func state(_ card: inout ProjectCard) -> State? {
            let name = card.file.lastPathComponent
            guard let last = projects[name] else { return before.contains(name) ? nil : .never }
            if card.edited <= last.date { return .done }
            if card.print == nil { card.print = (try? Data(contentsOf: card.file)).flatMap(ExportLog.print) }
            return card.print == last.print ? .done : .changed
        }
    }
    /// Of the projects.
    let folder: URL
    private var file: URL { folder.deletingLastPathComponent().appending(path: "exports.json") }
    /// Home reads in the background while an export ends.
    private static let lock = NSRecursiveLock()

    /// Begins the record when there is none, also in place of one that is damaged.
    func book() throws -> Book {
        try Self.lock.withLock {
            if let book = try? JSONDecoder().decode(Book.self, from: Data(contentsOf: file)) { return book }
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [], book = Book(before: Set(files.filter { $0.hasSuffix(".json") }))
            try write(book)
            return book
        }
    }

    private func write(_ book: Book) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(book).write(to: file, options: .atomic)
    }

    static func add(_ project: Project, of file: URL, to video: URL, began: Date) throws {
        // It may have been deleted meanwhile, and its name can be given again.
        guard FileManager.default.fileExists(atPath: file.path), let print = print(try JSONEncoder().encode(project)) else { return }
        let log = ExportLog(folder: file.deletingLastPathComponent())
        try lock.withLock {
            var book = try log.book()
            book.projects[file.lastPathComponent] = Entry(file: video.path, date: began, print: print)
            try log.write(book)
        }
    }

    /// The name of a deleted project can be given again.
    func forget(_ project: URL) throws {
        try Self.lock.withLock {
            var book = try book()
            let (name, count) = (project.lastPathComponent, book.projects.count + book.before.count)
            book.projects[name] = nil
            book.before.remove(name)
            if book.projects.count + book.before.count != count { try write(book) }
        }
    }

    /// Changes with everything that changes the video. Works on plain JSON, so that a field that a later version adds does not turn finished videos into changed ones.
    static func print(_ data: Data) -> String? {
        guard var project = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for key in ["name", "magnet", "linked", "markers", "reference", "agentPictures"] { project[key] = nil }
        let clips = (project["tracks"] as? [[String: Any]] ?? []).flatMap { $0["clips"] as? [[String: Any]] ?? [] }, used = Set(clips.compactMap { $0["mediaID"] as? String })
        // A file that moved is the same file, and one that is only in the library is not in the video.
        project["media"] = (project["media"] as? [[String: Any]] ?? []).filter { used.contains($0["id"] as? String ?? "") }.map { $0.filter { !["url", "reversed"].contains($0.key) } }
        guard let plain = try? JSONSerialization.data(withJSONObject: project, options: .sortedKeys) else { return nil }
        return SHA256.hash(data: plain).map { String(format: "%02x", $0) }.joined()
    }
}

/// Which files are there, without a look at any drive outside the Mac: that could wake it.
struct Drives {
    enum Found { case there, missing, away, unknown }
    /// Mounted places, the longest path first, and whether they are drives of the Mac itself.
    let mounts: [(path: String, own: Bool)]

    init(_ mounts: [(path: String, own: Bool)]) { self.mounts = mounts.sorted { $0.path.count > $1.path.count } }
    static func now() -> Drives {
        Drives((FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsInternalKey]) ?? []).map { url in
            (url.path, url.path == "/" || (try? url.resourceValues(forKeys: [.volumeIsInternalKey]))?.volumeIsInternal == true)
        } + [("/", true)])
    }

    func look(_ path: String) -> Found {
        guard let mount = mounts.first(where: { $0.path == "/" || (path + "/").hasPrefix($0.path + "/") }), mount.path != "/" || !path.hasPrefix("/Volumes/") else { return .away }
        return !mount.own ? .unknown : FileManager.default.fileExists(atPath: path) ? .there : .missing
    }
}
