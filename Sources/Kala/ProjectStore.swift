import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// What the home page shows of one project file.
struct ProjectCard: Identifiable, Hashable {
    let file: URL
    var name: String
    var seconds = 0.0
    var edited = Date.distantPast
    var bytes = 0
    /// When the cover image was made. nil when there is none.
    var coverDate: Date?
    /// Why the file cannot be opened. nil when it is fine.
    var problem: String?
    /// When the file last changed in any way. A rename keeps `edited`, but not this.
    var stamp: Date?
    /// `ExportLog.print`, once it was needed.
    var print: String?
    var frames = 0
    /// The files that its clips play.
    var media: Set<String> = []
    /// Features that show in the file, by the id of `Feature`.
    var features: Set<String> = []
    // From here on filled in by `ProjectStore.look`.
    var missing = 0
    /// Some files are on a drive that is not connected.
    var away = false
    /// nil when that is not known.
    var exported: ExportLog.State?
    var versions = false
    /// The frame at which it was left.
    var left = 0
    var state: WorkState {
        if problem != nil { return WorkState(kind: .bad, text: "Cannot be read") }
        if missing > 0 { return WorkState(kind: .warn, text: missing == 1 ? "1 file missing" : "\(missing) files missing") }
        if away { return .away }
        if frames == 0 { return WorkState(text: "Empty") }
        return switch exported { case nil: WorkState(text: ""); case .never: WorkState(text: "Not exported"); case .changed: WorkState(text: "Changed since export"); case .done: WorkState(kind: .good, text: "Exported") }
    }
    var lengthText: String { Duration.seconds(seconds.rounded()).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
    var id: URL { file }
    var cover: URL { ProjectStore.cover(file) }
}

enum ProjectSort: String, CaseIterable {
    case edited = "Last edited", name = "Name", duration = "Duration", size = "Size"

    func arrange(_ cards: [ProjectCard], search: String) -> [ProjectCard] {
        let found = search.isEmpty ? cards : cards.filter { $0.name.localizedCaseInsensitiveContains(search) }
        return found.sorted { a, b in
            switch self {
            case .edited where a.edited != b.edited: a.edited > b.edited
            case .duration where a.seconds != b.seconds: a.seconds > b.seconds
            case .size where a.bytes != b.bytes: a.bytes > b.bytes
            default: a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }
}

/// The project files on disk: one .json per project, with a .jpg cover of the same name next to it.
struct ProjectStore {
    /// KALA_FOLDER keeps test runs away from the user's projects.
    static let root = ProcessInfo.processInfo.environment["KALA_FOLDER"].map { URL(filePath: $0) }
        // Tests too, also when nobody sets it.
        ?? (ProcessInfo.processInfo.arguments.contains { $0.contains(".xctest") } ? URL.temporaryDirectory : .applicationSupportDirectory).appending(path: "Kala")
    let folder: URL
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    private var files: FileManager { .default }

    static func cover(_ file: URL) -> URL { file.deletingPathExtension().appendingPathExtension("jpg") }

    /// False when another copy of the app uses this folder: two copies would save over each other. Ends with the app.
    func claim() -> Bool {
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let lock = open(folder.appending(path: ".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        return lock < 0 || flock(lock, LOCK_EX | LOCK_NB) == 0 || errno != EWOULDBLOCK
    }

    // MARK: List

    /// Only the fields a card needs.
    private struct Head: Decodable {
        struct Track: Decodable { var clips: [Clip] }
        struct Clip: Decodable { var start, duration: Int; var mediaID: String?; var cleanVoice, denoise: Double?; var smooth, caption: Bool? }
        struct Media: Decodable { var id: String; var url: URL; var reversed: Reversed? }
        var name: String
        var rate: FrameRate?
        var tracks: [Track]
        var media: [Media]?
    }

    /// Reads every file that is not in `known` as it is now, so call it off the main thread.
    func list(_ known: [ProjectCard] = []) throws -> [ProjectCard] {
        guard files.fileExists(atPath: folder.path) else { return [] }
        let known = Dictionary(known.map { ($0.file.path, $0) }, uniquingKeysWith: { a, _ in a })
        return try files.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { name in
            let file = folder.appending(path: name)
            guard var card = known[file.path], card.stamp != nil, card.stamp == stamp(file) else { return card(file) }
            card.coverDate = date(card.cover)
            return card
        }
    }

    private func stamp(_ file: URL) -> Date? { try? URL(filePath: file.path).resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate }

    func card(_ file: URL) -> ProjectCard {
        var card = ProjectCard(file: file, name: file.deletingPathExtension().lastPathComponent)
        // Before the content is read: a change right after that must show the next time.
        card.stamp = stamp(file)
        // A fresh URL: values cached on an old one would hide a later edit.
        let values = try? URL(filePath: file.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        card.edited = values?.contentModificationDate ?? .distantPast
        card.bytes = values?.fileSize ?? 0
        card.coverDate = date(card.cover)
        do {
            let head = try JSONDecoder().decode(Head.self, from: Data(contentsOf: file))
            card.name = head.name
            let clips = head.tracks.flatMap(\.clips), used = Set(clips.compactMap(\.mediaID)), media = (head.media ?? []).filter { used.contains($0.id) }
            card.frames = clips.map { $0.start + $0.duration }.max() ?? 0
            card.seconds = Double(card.frames) / (head.rate ?? .r30).fps
            card.media = Set(media.map(\.url.path))
            for (feature, on) in [("voice", clips.contains { $0.cleanVoice != nil }), ("noise", clips.contains { $0.denoise != nil }), ("slow", clips.contains { $0.smooth == true }),
                                  ("captions", clips.contains { $0.caption == true }), ("reverse", media.contains { $0.reversed != nil })] where on { card.features.insert(feature) }
        } catch {
            card.problem = "This project file cannot be read"
        }
        return card
    }

    var exports: ExportLog { ExportLog(folder: folder) }

    /// Adds what a project file does not tell itself: missing files, exports and older versions.
    func look(_ cards: [ProjectCard], _ drives: Drives = .now()) -> [ProjectCard] {
        let book = try? exports.book(), left = Editor.left()
        var known: [String: Drives.Found] = [:]
        return cards.map { card in
            var card = card
            (card.missing, card.away) = (0, false)
            for path in card.media {
                let found = known[path] ?? drives.look(path)
                known[path] = found
                if found == .missing { card.missing += 1 } else if found == .away { card.away = true }
            }
            card.exported = book.flatMap { $0.state(&card) }
            let versions = (try? files.contentsOfDirectory(atPath: Version.folder(card.file).path)) ?? []
            card.versions = !versions.isEmpty
            card.left = left[card.file.path] ?? 0
            if versions.contains(where: { $0.contains("-agent") }) { card.features.insert("agent") }
            return card
        }
    }

    /// The whole project. Check with this before `Editor.open`, which moves a broken file aside.
    func read(_ file: URL) throws -> Project { try JSONDecoder().decode(Project.self, from: Data(contentsOf: file)) }

    func date(_ file: URL) -> Date? {
        (try? files.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    func setDate(_ date: Date, _ file: URL) throws { try files.setAttributes([.modificationDate: date], ofItemAtPath: file.path) }

    // MARK: Changes

    /// Makes an empty project named after the day, such as "0414" or "0414 (1)".
    func create(on day: Date = .now) throws -> URL {
        let parts = Calendar.current.dateComponents([.month, .day], from: day)
        let name = try freeName(String(format: "%02d%02d", parts.month!, parts.day!))
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = freeFile(name)
        try JSONEncoder().encode(Project(name: name)).write(to: file, options: .withoutOverwriting)
        return file
    }

    /// Changes the shown name only. The file keeps its own name and its last edited date.
    func rename(_ file: URL, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let edited = date(file)
        // Edited as plain JSON, so fields this version does not know survive.
        guard var project = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        project["name"] = name
        try JSONSerialization.data(withJSONObject: project).write(to: file, options: .atomic)
        if let edited { try setDate(edited, file) }
    }

    @discardableResult
    func duplicate(_ file: URL) throws -> URL {
        let name = try freeName(card(file).name + " copy"), copy = freeFile(name)
        try files.copyItem(at: file, to: copy)
        try rename(copy, to: name)
        try? files.copyItem(at: Self.cover(file), to: Self.cover(copy))
        try setDate(.now, copy)
        return copy
    }

    func delete(_ file: URL) throws {
        try trash(file)
        if files.fileExists(atPath: Self.cover(file).path) { try? trash(Self.cover(file)) }
        try? exports.forget(file)
    }

    /// Puts an older version in the place of a project that is not open. What was there becomes a version itself.
    func restore(_ version: Version, _ file: URL) throws {
        var old = try read(version.url)
        old.agentPictures = try read(file).agentPictures
        try Version.keep(Data(contentsOf: file), of: file)
        try JSONEncoder().encode(old).write(to: file, options: .atomic)
    }

    /// Moves the single project of version 0.1 into the list. If that fails, the old file stays where it is.
    func adopt(_ old: URL) throws {
        guard files.fileExists(atPath: old.path) else { return }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.moveItem(at: old, to: freeFile((try? read(old).name) ?? "Recovered project"))
    }

    private func freeName(_ name: String) throws -> String {
        let taken = Set(try list().map(\.name))
        return Self.free(name) { taken.contains($0) }
    }

    private func freeFile(_ name: String) -> URL {
        // Short, and without the characters a file name cannot have or that would hide the file.
        let safe = String(name.map { "/:".contains($0) ? "-" : $0 }.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        // Versions of a deleted project stay, and must not turn up in a new one.
        return folder.appending(path: Self.free(safe.isEmpty ? "project" : safe) { name in
            let file = folder.appending(path: name + ".json")
            return [file, Self.cover(file), Version.folder(file)].contains { files.fileExists(atPath: $0.path) }
        } + ".json")
    }

    private static func free(_ name: String, _ taken: (String) -> Bool) -> String {
        guard taken(name) else { return name }
        return (1...).lazy.map { "\(name) (\($0))" }.first { !taken($0) }!
    }

    // MARK: Reversed files

    /// Puts files in `folder` that no project and no older version of one uses in the Trash, a month after they were made, or sooner when they take too much room: a deleted project may come back. When any of those cannot be read, everything stays.
    func sweep(_ folder: URL) throws {
        guard try !files.contentsOfDirectory(atPath: folder.path).isEmpty else { return }
        struct Used: Decodable { struct Media: Decodable { var url: URL }; var media: [Media]? }
        var broken: (any Error)?
        guard let all = files.enumerator(at: self.folder, includingPropertiesForKeys: nil, errorHandler: { broken = $1; return false }) else { return }
        var used: Set<String> = []
        for case let file as URL in all where file.pathExtension == "json" {
            used.formUnion((try JSONDecoder().decode(Used.self, from: Data(contentsOf: file)).media ?? []).map(\.url.lastPathComponent))
        }
        if let broken { throw broken }
        try Copies.clean(folder, used: used, remove: trash)
    }

    // MARK: Cover

    /// Covers were 480 pixels wide and often black before Home had a large card.
    private static func isOld(_ cover: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(cover as CFURL, nil), let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
        return max(facts[kCGImagePropertyPixelWidth] as? Int ?? 0, facts[kCGImagePropertyPixelHeight] as? Int ?? 0) == 480
    }

    /// Draws a picture of the video when the project is newer than its cover. Returns whether the cover changed.
    func refreshCover(_ card: ProjectCard) async throws -> Bool {
        guard card.problem == nil, card.coverDate.map({ $0 < card.edited }) ?? true || Self.isOld(card.cover) else { return false }
        let project = try read(card.file)
        let shown = project.tracks.filter { $0.kind != .audio && !$0.hidden }.flatMap(\.clips)
        guard let first = shown.map(\.start).min(), let end = shown.map(\.end).max() else {
            guard card.coverDate != nil else { return false }
            try files.removeItem(at: card.cover)
            return true
        }
        let cut = try await Cut(Timing(project), known: [:])
        // With a drive unplugged the old cover says more than a black one.
        guard cut.missing.isEmpty else { return false }
        let generator = AVAssetImageGenerator(asset: cut.composition)
        generator.videoComposition = cut.visuals(project).0
        // Enough for the large card of Home.
        generator.maximumSize = CGSize(width: 960, height: 960)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        // Many videos fade in from black, so the first frame says little.
        var best: (image: CGImage, light: Double)?
        for part in [0.1, 0.25, 0.5, 0.75, 0] {
            let image = try await generator.image(at: project.rate.time(first + Int(Double(end - first - 1) * part))).image, (light, detail) = Self.look(image)
            if light > best?.light ?? -1 { best = (image, light) }
            if light > 0.12, detail > 0.04 { best = (image, light); break }
        }
        guard let image = best?.image else { return false }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { return false }
        // The project may have been deleted while its cover was drawn.
        guard files.fileExists(atPath: card.file.path) else { return false }
        try (data as Data).write(to: card.cover, options: .atomic)
        return true
    }

    /// How bright a picture is, and how much its parts differ, both 0 to 1. Measured on 32 by 32 points.
    static func look(_ image: CGImage) -> (light: Double, detail: Double) {
        var points = [UInt8](repeating: 0, count: 1024)
        points.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let light = points.reduce(0) { $0 + Double($1) } / 1024
        return (light / 255, (points.reduce(0) { $0 + pow(Double($1) - light, 2) } / 1024).squareRoot() / 255)
    }
}
