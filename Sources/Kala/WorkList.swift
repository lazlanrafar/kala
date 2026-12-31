import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A piece of work from any part of Kala, as Home shows it.
struct Work: Identifiable, Hashable {
    enum Place: Hashable { case project(ProjectCard), folder(PhotoStore.Recent), kept, collection(FootageFilter), footage(folder: String, URL?) }
    enum Picture: Hashable {
        /// With the date of the file, so that a new one is read again.
        case file(URL, Date?)
        /// The small copy of a photo, and the photo to make it from when that is on the Mac itself.
        case photo(small: URL, from: URL?)
        case moment(Int)
    }
    let id: String
    let part: Part
    let name: String
    /// When it was last worked on. nil when that is not known: such work comes last.
    var date: Date?
    var state = WorkState(text: "")
    var pictures: [Picture] = []
    var length: String?
    var played: Double?
    let place: Place

    var when: String { date?.ago() ?? "" }

    init(_ card: ProjectCard) {
        (id, part, name, date, state, place) = ("project " + card.file.lastPathComponent, .studio, card.name, card.edited, card.state, .project(card))
        if card.problem == nil {
            length = card.lengthText
            if card.left > 0, card.frames > 0 { played = min(1, Double(card.left) / Double(card.frames)) }
        }
        if card.coverDate != nil { pictures = [.file(card.cover, card.coverDate)] }
    }

    init(_ folder: PhotoStore.Recent, _ store: PhotoStore, _ drives: Drives) {
        (id, part, name, date, place) = ("folder " + folder.path, .photo, folder.url.lastPathComponent, folder.opened, .folder(folder))
        state = switch drives.look(folder.path) {
        case .away: .away
        case .missing: WorkState(kind: .warn, text: "Folder not found")
        default: WorkState(text: folder.count.map { count in if let edited = folder.edited, edited > 0 { "\(edited.formatted()) of \(count.formatted()) edited" } else { Self.count(count, "photo") } } ?? "")
        }
        pictures = (folder.pictures ?? []).map { .photo(small: store.small($0), from: drives.look($0) == .there ? URL(filePath: $0) : nil) }
    }

    init(id: String, name: String, date: Date?, state: WorkState, pictures: [Int], place: Place) {
        (self.id, part, self.name, self.date, self.state, self.pictures, self.place) = (id, .archive, name, date, state, pictures.map(Picture.moment), place)
    }

    static func count(_ n: Int, _ thing: String) -> String { "\(n.formatted()) \(thing)\(n == 1 ? "" : "s")" }

    /// A picture no larger than `size`. Reads the disk, so call it off the main thread.
    static func image(_ picture: Picture, _ size: Int, _ footage: FootageStore?) -> NSImage? {
        func read(_ url: URL) -> CGImage? {
            CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
                CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)
            }
        }
        switch picture {
        case .file(let url, _): return read(url).map { NSImage(cgImage: $0, size: .zero) }
        case .photo(let small, let photo):
            if let image = read(small) { return NSImage(cgImage: image, size: .zero) }
            guard let photo, let image = read(photo) else { return nil }
            if let data = FootageIndexer.jpeg(image, 480, 0.8) {
                try? FileManager.default.createDirectory(at: small.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: small, options: .atomic)
            }
            return NSImage(cgImage: image, size: .zero)
        case .moment(let id): return (try? footage?.picture(id)).flatMap { NSImage(data: $0) }
        }
    }
}

extension [Work] {
    /// What Home shows: the newest first, and of every part that has work at least one piece.
    func shown(_ part: Part?, limit: Int = 15) -> [Work] {
        let all = filter { part == nil || $0.part == part }.sorted { a, b in a.date == b.date ? a.name.localizedStandardCompare(b.name) == .orderedAscending : a.date ?? .distantPast > b.date ?? .distantPast }
        var shown = Array(all.prefix(limit))
        for work in all.dropFirst(limit) where !shown.contains(where: { $0.part == work.part }) {
            guard let last = shown.lastIndex(where: { one in shown.count { $0.part == one.part } > 1 }) else { break }
            shown.remove(at: last)
            shown.append(work)
        }
        return shown
    }
}

/// What was dropped on Home, by what can be done with it.
struct Dropped: Equatable {
    var folders: [URL] = [], photos: [URL] = [], clips: [URL] = []

    init(_ files: [URL]) {
        for url in files {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { folders.append(url); continue }
            guard let type = UTType(filenameExtension: url.pathExtension) else { continue }
            if type.conforms(to: .audiovisualContent) { clips.append(url) } else if type.conforms(to: .image) { photos.append(url) }
        }
    }
    var isEmpty: Bool { folders.isEmpty && photos.isEmpty && clips.isEmpty }
    /// Videos and sounds can only be meant for a video, also with photos among them.
    var isVideo: Bool { !clips.isEmpty && folders.isEmpty }
    /// Archive takes whole folders.
    var places: [URL] { folders.isEmpty ? photos.map { $0.deletingLastPathComponent() }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } : folders }
    var question: String {
        if let folder = folders.first { return folders.count == 1 ? "Where should “\(folder.lastPathComponent)” go?" : "Where should these \(folders.count) folders go?" }
        return photos.count == 1 ? "Where should “\(photos[0].lastPathComponent)” go?" : "Where should these \(photos.count) photos go?"
    }
}

// MARK: Archive

extension FootageStore {
    /// No tag or refusal of this suggestion `s` for the file `f`. A decision counts for every file with the same hash.
    static func undecided(_ table: String) -> String { "NOT EXISTS (SELECT 1 FROM \(table) t JOIN file c ON c.id = t.file WHERE t.name = s.name COLLATE NOCASE AND (c.id = f.id OR c.hash = f.hash))" }

    // MARK: Collections that were used

    private struct Use: Codable { var date = Date.now; var count: Int; /** File and second: ids of moments change when a file is read again. */ var moments: [Spot] }
    private struct Spot: Codable { var file: Int; var at: Double }
    static func used(_ name: String) -> String { "used collection " + name }
    /// Notes what a collection showed. To find that out later would need the search model.
    func used(_ name: String, _ hits: [FootageHit]) throws {
        let use = Use(count: hits.count, moments: hits.prefix(4).map { Spot(file: $0.file.id, at: $0.at) })
        try run("INSERT OR REPLACE INTO setting VALUES (?, ?)", Self.used(name), String(decoding: try JSONEncoder().encode(use), as: UTF8.self))
    }

    // MARK: Home

    /// What Home tells of the footage.
    struct Glimpse {
        var works: [Work] = []
        /// Files with suggested tags, and files on connected drives that are not read yet.
        var tagged = 0, waiting = 0
        var places = 0
        var features: Set<String> = []
    }

    /// Only asks the index: no footage is opened and no model loaded.
    func glimpse(_ connected: [String: Volume]) throws -> Glimpse {
        var result = Glimpse()
        func picture(_ spot: Spot) throws -> Int? { try rows("SELECT m.id FROM moment m JOIN picture p ON p.moment = m.id WHERE m.file = ? ORDER BY abs(m.at - ?) LIMIT 1", [spot.file, spot.at]) { $0.int(0) }.first }

        let kept = try rows("""
            SELECT k.file, k.at, max(c.date) FROM mark k JOIN file f ON f.id = k.file LEFT JOIN change c ON c.file = k.file AND c.kind = 'mark' AND c.name = CAST(k.at AS TEXT)
            WHERE k.keep = 1 AND f.gone = 0 AND \(Self.known) GROUP BY coalesce(f.hash, f.id), k.at ORDER BY 3 DESC
            """) { (spot: Spot(file: $0.int(0), at: $0.number(1)), date: $0.number(2)) }
        if let last = kept.first {
            // 0 is from before dates were noted.
            result.works.append(Work(id: "kept", name: "Kept moments", date: last.date > 0 ? Date(timeIntervalSince1970: last.date) : nil, state: WorkState(text: Work.count(kept.count, "moment")), pictures: try kept.prefix(4).compactMap { try picture($0.spot) }, place: .kept))
        }
        for (name, filter) in try collections() {
            guard let text = try rows("SELECT value FROM setting WHERE name = ?", [Self.used(name)], read: { $0.text(0) }).first ?? nil, let use = try? JSONDecoder().decode(Use.self, from: Data(text.utf8)) else { continue }
            // A search stops at 60.
            result.works.append(Work(id: "collection " + name, name: "Collection: " + name, date: use.date, state: WorkState(text: use.count == 60 ? "60+ moments" : Work.count(use.count, "moment")), pictures: try use.moments.compactMap(picture), place: .collection(filter)))
        }
        let folders = try folders()
        result.places = folders.count
        if kept.isEmpty, !folders.isEmpty {
            let drives = try volumeNames()
            for (volume, path) in folders {
                let here = [volume, path, path, path], (total, done) = try rows("SELECT count(*), sum(\(Self.known)) FROM file f WHERE gone = 0 AND \(Self.inside)", here) { ($0.int(0), $0.int(1)) }[0]
                let pictures = try rows("SELECT (SELECT m.id FROM moment m JOIN picture p ON p.moment = m.id WHERE m.file = f.id ORDER BY m.at LIMIT 1) AS picture FROM file f WHERE gone = 0 AND \(Self.inside) AND picture IS NOT NULL ORDER BY taken DESC LIMIT 4", here) { $0.int(0) }
                let drive = connected[volume], url = drive.map { path.isEmpty ? $0.root : $0.root.appending(path: path) }
                let state = drive == nil ? .away : WorkState(text: done < total ? "\(done.formatted()) of \(total.formatted()) files read" : Work.count(total, "file"))
                result.works.append(Work(id: "footage \(volume)|\(path)", name: path.isEmpty ? drives[volume] ?? "Drive" : (path as NSString).lastPathComponent, date: nil, state: state, pictures: pictures, place: .footage(folder: volume + "|" + path, url)))
            }
        }
        result.tagged = try rows("SELECT count(DISTINCT s.file) FROM suggestion s JOIN file f ON f.id = s.file WHERE f.gone = 0 AND \(Self.known) AND \(Self.undecided("tag")) AND \(Self.undecided("declined"))") { $0.int(0) }[0]
        let volumes = Array(connected.keys)
        result.waiting = try rows("SELECT count(*) FROM file f WHERE \(Self.waiting) AND gone = 0 AND volume IN (\(volumes.map { _ in "?" }.joined(separator: ", ")))", [model] + volumes) { $0.int(0) }[0]
        if try !rows("SELECT 1 FROM tag LIMIT 1", read: { _ in }).isEmpty { result.features.insert("tags") }
        return result
    }
}
