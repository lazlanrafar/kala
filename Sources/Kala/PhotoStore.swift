import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// A photo file in the open folder.
struct Photo: Identifiable, Hashable {
    let url: URL
    let bytes: Int
    let changed: Date
    let raw: Bool
    var id: URL { url }
    var name: String { url.lastPathComponent }

    static let kinds: [UTType] = [.rawImage, .jpeg, .heic, .heif, .png, .tiff]
}

/// Everything done to the look of one photo. Defaults change nothing.
struct PhotoEdit: Codable, Hashable {
    struct White: Codable, Hashable {
        /// Kelvin. Higher is warmer.
        var temperature = 6500.0
        var tint = 0.0
    }
    /// Stops.
    var exposure = 0.0
    /// nil is as shot.
    var white: White?
    /// -1 to 1, 0 is unchanged.
    var highlights = 0.0, shadows = 0.0, contrast = 0.0
    /// 0 to 1. nil is what macOS advises for this camera, and nothing for a file that is not RAW.
    var sharpness, noise: Double?
    /// The same colour work as on a clip of the video editor.
    var grade = ColorGrade()
    var look = Look.none
    /// Of the straightened picture.
    var crop: Crop?
    /// Degrees, clockwise.
    var angle = 0.0

    /// Only what is cut off.
    var shape: PhotoEdit { PhotoEdit(crop: crop, angle: angle) }
}

/// What Kala knows of one photo.
struct PhotoRecord: Codable, Hashable {
    enum Flag: String, Codable { case pick, reject }
    /// In the folder of its sheet.
    var name: String
    var bytes: Int
    /// `FootageIndexer.hash`, to know the file again elsewhere. nil until it could be read.
    var hash: String?
    var stars = 0
    var flag: Flag?
    var edit = PhotoEdit()
    /// The version of Apple's RAW engine the edit was made with. A new macOS brings a new one, which would change finished photos.
    var decoder: String?
}

/// The records of the photos in one folder: one file per folder, so that it could stand in the `.kala` of that folder later.
struct PhotoSheet: Codable {
    static let version = 1
    var version = Self.version
    var folder: String
    var photos: [PhotoRecord] = []
}

extension PhotoEdit {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        exposure = try c.read(.exposure, exposure)
        white = try c.decodeIfPresent(White.self, forKey: .white)
        highlights = try c.read(.highlights, highlights)
        shadows = try c.read(.shadows, shadows)
        contrast = try c.read(.contrast, contrast)
        sharpness = try c.decodeIfPresent(Double.self, forKey: .sharpness)
        noise = try c.decodeIfPresent(Double.self, forKey: .noise)
        grade = try c.read(.grade, grade)
        look = try c.read(.look, look)
        crop = try c.decodeIfPresent(Crop.self, forKey: .crop)
        angle = try c.read(.angle, angle)
    }
}

extension PhotoRecord {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name), bytes: try c.decode(Int.self, forKey: .bytes))
        hash = try c.decodeIfPresent(String.self, forKey: .hash)
        stars = try c.read(.stars, stars)
        flag = try c.decodeIfPresent(Flag.self, forKey: .flag)
        edit = try c.read(.edit, edit)
        self.decoder = try c.decodeIfPresent(String.self, forKey: .decoder)
    }
}

/// The files of KALA Photo: a sheet per folder, and the folders opened last. Photos are only ever read.
struct PhotoStore {
    let root: URL
    private var files: FileManager { .default }

    struct Opened {
        var photos: [Photo] = []
        var records: [URL: PhotoRecord] = [:]
        /// Records of files that are not there (now), by folder. They stay in the sheet.
        var others: [URL: [PhotoRecord]] = [:]
        /// Folders whose sheet must not be written.
        var locked: Set<URL> = []
        var problems: [String] = []
    }

    // MARK: Folders opened last

    struct Recent: Codable, Hashable {
        var path: String
        var bookmark: Data?
        /// When it was last worked on. This and what follows is missing in entries from before Home showed them.
        var opened: Date?
        var count, picked, edited: Int?
        /// Paths of up to three photos for its card.
        var pictures: [String]?
        var url: URL { URL(filePath: path, directoryHint: .isDirectory) }
    }
    private var recentFile: URL { root.appending(path: "recent.json") }

    func recent() -> [Recent] { (try? JSONDecoder().decode([Recent].self, from: Data(contentsOf: recentFile))) ?? [] }

    func remember(_ folder: URL) {
        let old = recent()
        var entry = old.first { $0.path == folder.path } ?? Recent(path: folder.path)
        entry.bookmark = try? folder.bookmarkData()
        write(Array(([entry] + old.filter { $0.path != folder.path }).prefix(8)))
    }

    /// Writes down what Home shows of an open folder, so that Home never reads the folder. Returns the photos for its card: those edited or picked first.
    @discardableResult
    func note(_ folder: URL, _ photos: [Photo], _ records: [URL: PhotoRecord], now: Date = .now) -> [Photo] {
        var list = recent()
        guard let i = list.firstIndex(where: { $0.path == folder.path }) else { return [] }
        func good(_ photo: Photo) -> Bool { records[photo.url].map { $0.flag != .reject && ($0.edit != PhotoEdit() || $0.flag == .pick) } ?? false }
        let known = photos.compactMap { records[$0.url] }, cover = Array((photos.filter(good) + photos.filter { !good($0) && records[$0.url]?.flag != .reject }).prefix(3))
        (list[i].opened, list[i].count, list[i].picked, list[i].edited) = (now, photos.count, known.count { $0.flag == .pick }, known.count { $0.edit != PhotoEdit() })
        list[i].pictures = cover.map(\.url.path)
        write(list)
        return cover
    }

    /// The small picture of a photo for its card on Home. shortcut: old ones stay until macOS empties the caches, clean them when they get large
    func small(_ path: String) -> URL {
        // Next to the rest for a store that is not the user's, such as in tests.
        let folder = root.path.hasPrefix(URL.applicationSupportDirectory.path) ? URL.cachesDirectory.appending(path: "Kala/home") : root.appending(path: "small")
        return folder.appending(path: SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() + ".jpg")
    }

    func forget(_ folder: Recent) { write(recent().filter { $0.path != folder.path }) }

    private func write(_ list: [Recent]) {
        try? files.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(list).write(to: recentFile, options: .atomic)
    }

    /// Where the folder is now: at its place, or where it was moved to.
    func find(_ folder: Recent) -> URL? {
        if files.fileExists(atPath: folder.path) { return folder.url }
        var stale = false
        return folder.bookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale) }
            .flatMap { $0.pathComponents.contains { [".Trash", ".Trashes"].contains($0) } ? nil : $0 }
    }

    // MARK: Reading

    /// The photos in a folder and its subfolders with what is known of them. Reads the disk, so call it off the main thread.
    func open(_ folder: URL) throws -> Opened {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentTypeKey, .fileSizeKey, .contentModificationDateKey]
        // Not `resourceValues`: a URL remembers those after the folder is gone.
        guard files.fileExists(atPath: folder.path), files.isReadableFile(atPath: folder.path) else { throw CocoaError(.fileReadNoSuchFile) }
        guard let all = files.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { throw CocoaError(.fileReadNoPermission) }
        var opened = Opened()
        for case let url as URL in all {
            try Task.checkCancellation()
            guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true, let type = v.contentType, let bytes = v.fileSize, bytes > 0, Photo.kinds.contains(where: type.conforms) else { continue }
            opened.photos.append(Photo(url: url, bytes: bytes, changed: v.contentModificationDate ?? .distantPast, raw: type.conforms(to: .rawImage)))
        }
        opened.photos.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        for (place, photos) in Dictionary(grouping: opened.photos, by: \.folder) {
            let (sheet, problem, locked) = read(place)
            if let problem { opened.problems.append(problem) }
            if locked { opened.locked.insert(place) }
            var left = sheet.photos
            for photo in photos {
                // Another file with this name is another photo: cameras start counting again.
                guard let i = left.firstIndex(where: { $0.name == photo.name && $0.bytes == photo.bytes }) else { continue }
                opened.records[photo.url] = left.remove(at: i)
            }
            opened.others[place] = left
        }
        return opened
    }

    func file(_ folder: URL) -> URL {
        let path = folder.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: "sheets/\(folder.lastPathComponent.prefix(60).replacing("/", with: "-"))-\(hash).json")
    }

    /// A sheet that cannot be read is put aside, never written over.
    private func read(_ folder: URL) -> (PhotoSheet, problem: String?, locked: Bool) {
        let file = file(folder), empty = PhotoSheet(folder: folder.path)
        guard files.fileExists(atPath: file.path) else { return (empty, nil, false) }
        struct Head: Decodable { var version: Int }
        do {
            let data = try Data(contentsOf: file)
            if try JSONDecoder().decode(Head.self, from: data).version > PhotoSheet.version {
                return (empty, "The ratings and edits in \"\(folder.lastPathComponent)\" were made by a newer version of Kala. They are not shown, and nothing is changed here.", true)
            }
            return (try JSONDecoder().decode(PhotoSheet.self, from: data), nil, false)
        } catch {
            let aside = file.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date.now.timeIntervalSince1970)).json")
            do {
                try files.moveItem(at: file, to: aside)
                return (empty, "The ratings and edits in \"\(folder.lastPathComponent)\" could not be read. They were kept as \(aside.lastPathComponent).", false)
            } catch {
                return (empty, "The ratings and edits in \"\(folder.lastPathComponent)\" could not be read. The file was left as it is, and nothing is changed here: \(file.path)", true)
            }
        }
    }

    /// All records that can be known again, by the size of their file.
    func known() -> [Int: [PhotoRecord]] {
        let sheets = (try? files.contentsOfDirectory(at: root.appending(path: "sheets"), includingPropertiesForKeys: nil)) ?? []
        let all = sheets.filter { $0.pathExtension == "json" && !$0.lastPathComponent.contains(".unreadable-") }.compactMap { try? JSONDecoder().decode(PhotoSheet.self, from: Data(contentsOf: $0)) }
        return Dictionary(grouping: all.filter { $0.version <= PhotoSheet.version }.flatMap(\.photos).filter { $0.hash != nil }, by: \.bytes)
    }

    /// The record of the same file from another place. The old record stays: its drive may only be unplugged.
    static func adopt(_ photo: Photo, _ known: [Int: [PhotoRecord]]) -> PhotoRecord? {
        guard let same = known[photo.bytes], let hash = try? FootageIndexer.hash(photo.url), var record = same.first(where: { $0.hash == hash }) else { return nil }
        record.name = photo.name
        return record
    }

    // MARK: Writing

    /// Fills in what is only known from the file, then writes the sheet. Returns the records as written.
    @discardableResult
    func write(_ records: [Photo: PhotoRecord], others: [PhotoRecord], in folder: URL) throws -> [Photo: PhotoRecord] {
        var records = records
        for (photo, record) in records {
            if record.hash == nil { records[photo]!.hash = try? FootageIndexer.hash(photo.url) }
            if record.edit == PhotoEdit() { records[photo]!.decoder = nil } else if photo.raw, record.decoder == nil { records[photo]!.decoder = PhotoFile.decoder(photo.url) }
        }
        let file = file(folder), encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sheet = PhotoSheet(folder: folder.path, photos: (records.values + others).sorted { ($0.name, $0.bytes) < ($1.name, $1.bytes) })
        try encoder.encode(sheet).write(to: file, options: .atomic)
        return records
    }
}

extension Photo { var folder: URL { url.deletingLastPathComponent() } }

private extension String {
    func trimmingSuffix(_ end: String) -> String { hasSuffix(end) && count > end.count ? String(dropLast(end.count)) : self }
}
