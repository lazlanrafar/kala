import AppKit

/// Finds media files that were moved or renamed. Notes about each file are taken while it is there.
struct Relinker {
    struct Note: Codable { var bookmark: Data?; var bytes: Int }
    /// One note per path, next to the projects.
    var file = ProjectStore.root.appending(path: "bookmarks.json")

    private func tidied() -> [TidyMover.Run] { (try? JSONDecoder().decode([TidyMover.Run].self, from: Data(contentsOf: file.deletingLastPathComponent().appending(path: "footage/tidied.json")))) ?? [] }
    private func notes() -> [String: Note] { (try? JSONDecoder().decode([String: Note].self, from: Data(contentsOf: file))) ?? [:] }

    private static func bytes(_ url: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int }
    static func missing(_ media: Media) -> Bool { !FileManager.default.isReadableFile(atPath: media.url.path) }

    /// Remembers where the files are and how big they are.
    func note(_ media: [Media]) {
        var notes = notes(), changed = false
        for item in media {
            guard let bytes = Self.bytes(item.url), notes[item.url.path]?.bytes != bytes else { continue }
            notes[item.url.path] = Note(bookmark: try? item.url.bookmarkData(), bytes: bytes)
            changed = true
        }
        guard changed, let data = try? JSONEncoder().encode(notes) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Where missing files are now. In `folder`, or without one by their bookmark. A file with the right name but another
    /// size or length is reported in `other` and never used.
    func find(_ media: [Media], in folder: URL? = nil) async -> (found: [UUID: URL], other: [String]) {
        let gone = media.filter(Self.missing), notes = notes(), runs = tidied(), drives = runs.isEmpty ? [:] : Volume.connected()
        var found: [UUID: URL] = [:], other: [String] = []
        if let folder {
            var candidates: [String: [URL]] = [:]
            let names = Set(gone.map { $0.url.lastPathComponent.lowercased() })
            for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) ?? .init() {
                let name = url.lastPathComponent.lowercased()
                if names.contains(name) { candidates[name, default: []].append(url) }
            }
            for item in gone {
                let same = candidates[item.url.lastPathComponent.lowercased()] ?? []
                var match: [URL] = []
                for url in same where await fits(url, item, notes[item.url.path]) { match.append(url) }
                // Two different files that both fit cannot be told apart.
                if let first = match.first, match.dropFirst().allSatisfy({ FileManager.default.contentsEqual(atPath: $0.path, andPath: first.path) }) { found[item.id] = first }
                else if !same.isEmpty { other.append(item.name) }
            }
        } else {
            for item in gone {
                if let url = TidyMover.place(of: item.url, runs, drives), await fits(url, item, notes[item.url.path]) { found[item.id] = url; continue }
                var stale = false
                guard let note = notes[item.url.path], let mark = note.bookmark, let url = try? URL(resolvingBookmarkData: mark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
                      url.pathComponents.allSatisfy { ![".Trash", ".Trashes"].contains($0) }, await fits(url, item, note) else { continue }
                found[item.id] = url
            }
        }
        return (found, other)
    }

    /// Reads a file the way an import does, in an editor without a project.
    @MainActor private static func read(_ url: URL) async -> Media? { await Editor().importFiles([url]).first }

    private func fits(_ url: URL, _ media: Media, _ note: Note?) async -> Bool {
        guard let bytes = Self.bytes(url), note.map({ $0.bytes == bytes }) ?? true, let new = await Self.read(url) else { return false }
        return new.kind == media.kind && abs(new.seconds - media.seconds) < 0.05 && new.width == media.width && new.height == media.height
    }

    /// Links everything that can be found again, in one undo step. Asks for a folder when bookmarks do not reach.
    @MainActor static func run(_ editor: Editor) async {
        let relinker = Relinker(), opened = editor.file, gone = editor.project.media.filter(missing)
        var (found, other) = await relinker.find(gone)
        if found.count < gone.count, editor.file == opened {
            let panel = NSOpenPanel()
            (panel.canChooseFiles, panel.canChooseDirectories, panel.prompt) = (false, true, "Search Here")
            panel.message = "Choose a folder or drive that holds the missing files. Files are matched by name, size and length."
            if panel.runModal() == .OK, let folder = panel.url {
                let more = await relinker.find(gone.filter { found[$0.id] == nil }, in: folder)
                found.merge(more.found) { a, _ in a }
                other = more.other
            } else if found.isEmpty { return }
        }
        guard editor.file == opened else { return }
        editor.edit { $0.relink(found) }
        relinker.note(editor.project.media)
        let left = gone.filter { found[$0.id] == nil }.map(\.name)
        if !left.isEmpty {
            editor.alert = "Linked \(found.count) of \(gone.count) files. Still missing: \(left.prefix(6).joined(separator: ", "))."
                + (other.isEmpty ? "" : " Files named \(other.prefix(3).joined(separator: ", ")) were found, but their size or length is different, so they were not used.")
        }
    }
}

extension Project {
    /// Gives files their new places. A reversed copy keeps track of the file it came from.
    mutating func relink(_ found: [UUID: URL]) {
        let moved = Dictionary(media.compactMap { m in found[m.id].map { (m.url, $0) } }, uniquingKeysWith: { a, _ in a })
        for i in media.indices {
            if let url = found[media[i].id] { media[i].url = url }
            if let old = media[i].reversed?.url, let url = moved[old] { media[i].reversed?.url = url }
        }
    }

    /// The same for files that were moved, by their old path.
    mutating func relink(moved: [String: URL]) {
        for i in media.indices {
            if let url = moved[media[i].url.path] { media[i].url = url }
            if let old = media[i].reversed?.url.path, let url = moved[old] { media[i].reversed?.url = url }
        }
    }
}
