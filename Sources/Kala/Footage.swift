import AVFoundation
import Observation

/// Footage in the user's folders, also on drives that are not connected now. Files are only read. They are renamed and moved when the user says so in `TidyView`, and nowhere else.
@MainActor @Observable
final class Footage {
    static let shared = Footage(ProjectStore.root)

    /// A folder the user has added.
    struct Place: Identifiable, Hashable {
        var volume, path, drive: String
        /// nil while the drive is not connected.
        var url: URL?
        var total = 0, done = 0, failed = 0
        /// Files whose support file is there, and those that get none because they are on a camera card.
        var written = 0, card = 0
        /// Support files that cannot be used, by name of the footage.
        var damaged: [String] = [], newer: [String] = []
        var writes = true, readOnly = false
        var id: String { volume + "|" + path }
        var name: String { path.isEmpty ? drive : (path as NSString).lastPathComponent }
    }

    let download: FootageDownload
    private(set) var places: [Place] = []
    private(set) var drives: [String: String] = [:]
    private(set) var collections: [(name: String, filter: FootageFilter)] = []
    private(set) var choices: [String: [String]] = [:]
    private(set) var hits: [FootageHit] = []
    private(set) var groups: [(same: Bool, files: [FootageFile])]?
    /// The first search has an answer, so an empty list means that nothing was found.
    private(set) var searched = false
    /// Name of the file that is looked at now, or what else goes on.
    private(set) var now: String?
    var problem: String?
    var filter = FootageFilter()
    /// Takes the place of the words while it is set. Not part of a collection.
    private(set) var like: FootageLike?
    /// Kept over restarts.
    var paused = UserDefaults.standard.bool(forKey: "footagePaused") { didSet { UserDefaults.standard.set(paused, forKey: "footagePaused"); paused ? job?.cancel() : work() } }
    var listens = UserDefaults.standard.bool(forKey: "footageListens") { didSet {
        UserDefaults.standard.set(listens, forKey: "footageListens")
        // Files with speech that were read before are read once more.
        if listens { attempt { try open().run("UPDATE file SET done = 3 WHERE speech = 1 AND done = 1 AND id NOT IN (SELECT file FROM said)") }; refresh(); work() }
    } }
    /// Tags are suggested once all files are read.
    var suggests = UserDefaults.standard.object(forKey: "footageSuggests") as? Bool ?? true { didSet { UserDefaults.standard.set(suggests, forKey: "footageSuggests"); if suggests { work() } } }
    @ObservationIgnored private(set) lazy var intake = Intake(self)
    /// Reading waits during an export and while `preview` plays.
    @ObservationIgnored var exporting: () -> Bool = { false }
    @ObservationIgnored weak var preview: Preview?

    /// The cursor goes into the search when its page is there.
    var typing = false
    /// Tags and collections to begin a search with: what is used most, first.
    private(set) var ideas: [Idea] = []
    enum Idea: Hashable { case tag(String), collection(String) }

    /// The sheet for moving files is open with this.
    var tidying: Tidying?

    private(set) var store: FootageStore?
    @ObservationIgnored private let root: URL
    @ObservationIgnored private var model: FootageModel?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var searching: Task<Void, Never>?
    /// Nothing reads the folders while files are moved.
    @ObservationIgnored private var halted = false

    init(_ root: URL, download: FootageDownload? = nil) {
        self.root = root
        self.download = download ?? FootageDownload(folder: root.appending(path: "models/footage"))
    }

    func open() throws -> FootageStore {
        if let store { return store }
        let new = try FootageStore(root.appending(path: "footage/index.sqlite"))
        store = new
        return new
    }

    private func attempt(_ work: () throws -> Void) { do { try work() } catch { problem = error.localizedDescription } }

    /// Reads the state of the index for the panel. The suggestions stay as they are while files are read.
    func refresh(reading: Bool = false) {
        attempt {
            let store = try open(), mounted = Volume.connected()
            drives = try store.volumeNames()
            places = try store.folders().map { volume, path in
                let url = mounted[volume].map { path.isEmpty ? $0.root : $0.root.appending(path: path) }
                var place = Place(volume: volume, path: path, drive: drives[volume] ?? "Unknown drive", url: url)
                (place.total, place.done, place.failed, place.written, place.card) = try store.rows("""
                    SELECT count(*), sum(done = 1 AND model IS ?), sum(done = 2), sum(done = 1 AND s.file IS NOT NULL AND s.problem IS NULL), sum(done = 1 AND s.file IS NULL AND \(FootageSupport.card))
                    FROM file f LEFT JOIN support s ON s.file = f.id WHERE gone = 0 AND \(FootageStore.inside)
                    """, [store.model, volume, path, path, path]) { ($0.int(0), $0.int(1), $0.int(2), $0.int(3), $0.int(4)) }[0]
                for (name, problem) in try store.rows("SELECT f.path, s.problem FROM support s JOIN file f ON f.id = s.file WHERE s.problem IS NOT NULL AND gone = 0 AND \(FootageStore.inside) ORDER BY 1", [volume, path, path, path], read: { (($0.text(0)! as NSString).lastPathComponent, $0.text(1)!) }) {
                    if problem == FootageSupport.Trouble.newer.rawValue { place.newer.append(name) } else { place.damaged.append(name) }
                }
                place.writes = try store.rows("SELECT 1 FROM setting WHERE name = ?", [FootageStore.off(volume, path)], read: { _ in }).isEmpty
                place.readOnly = url.map { !FootageSupport.writable($0) } ?? false
                return place
            }
            // While files are read this comes with every one of them, and only the folders change.
            if reading { return }
            collections = try store.collections()
            for column in ["camera", "profile", "tag"] { choices[column] = try store.choices(column) }
            let tags = try store.rows("SELECT name FROM tag JOIN file f ON f.id = file WHERE gone = 0 GROUP BY name ORDER BY count(*) DESC, name LIMIT 5") { $0.text(0)! }
            ideas = tags.prefix(5 - min(2, collections.count)).map(Idea.tag) + collections.prefix(2).map { .collection($0.name) }
        }
        if !reading { intake.reload() }
    }

    // MARK: Folders

    func add(folder url: URL) { scan([url]) }
    func rescan() { scan(places.compactMap(\.url)) }

    private var scanning: Task<Void, Never>?
    /// Folders that wait for their turn, such as the others of several that were added together.
    @ObservationIgnored private var queue: [URL] = []
    var isScanning: Bool { scanning != nil }
    @discardableResult
    private func scan(_ folders: [URL]) -> Task<Void, Never>? {
        guard !halted else { return nil }
        queue += folders.filter { !queue.contains($0) }
        guard scanning == nil else { return scanning }
        job?.cancel()
        now = "Looking for files"
        scanning = Task {
            while !queue.isEmpty {
                let url = queue.removeFirst()
                do {
                    guard let place = Volume.of(url) else { throw EngineError("\(url.lastPathComponent) cannot be reached. Connect the drive and try again.") }
                    let indexer = FootageIndexer(store: try open(), listens: listens)
                    tell(try await Task.detached(priority: .utility) { try indexer.scan(place.volume, place.path) }.value)
                } catch { problem = error.localizedDescription }
            }
            (scanning, now) = (nil, nil)
            refresh()
            search()
            work()
        }
        return scanning
    }

    /// Names support files that could not be used.
    private func tell(_ report: FootageSupport.Report) {
        func list(_ paths: [String]) -> String { paths.prefix(3).map { $0.split(separator: "/").suffix(3).joined(separator: "/") }.joined(separator: ", ") + (paths.count > 3 ? " and \(paths.count - 3) more" : "") }
        if !report.damaged.isEmpty { problem = "Damaged support files were skipped. Kala writes them again where it can: \(list(report.damaged))" }
        if !report.newer.isEmpty { problem = "Support files from a newer Kala were left alone. Update Kala to use them: \(list(report.newer))" }
    }

    /// Whether Kala writes `.kala` for a folder. What is there already stays.
    func write(_ writes: Bool, for place: Place) {
        attempt { try open().run(writes ? "DELETE FROM setting WHERE name = ?" : "INSERT OR REPLACE INTO setting VALUES (?, '')", FootageStore.off(place.volume, place.path)) }
        refresh()
        work()
    }

    /// Runs `move` while no file is read, then goes on.
    func halting<T>(_ move: () async -> T) async -> T {
        halted = true
        await scanning?.value
        job?.cancel()
        await job?.value
        let result = await move()
        halted = false
        refresh()
        search()
        work()
        return result
    }

    var log: URL { root.appending(path: "footage/tidied.json") }

    func remove(_ place: Place) {
        attempt { try open().remove(folder: place.path, on: place.volume) }
        refresh()
        search()
    }

    /// Where a file is now, or a copy of it on another drive. nil when none is connected.
    func url(_ file: FootageFile) -> URL? {
        let mounted = Volume.connected()
        let copies = file.hash.flatMap { try? store?.rows("SELECT \(FootageStore.fields) FROM file f WHERE hash = ? AND gone = 0", [$0]) { FootageStore.file($0) } } ?? []
        return ([file] + copies).lazy.compactMap { mounted[$0.volume]?.root.appending(path: $0.path) }.first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    // MARK: Pictures

    @ObservationIgnored private var glances = 0
    /// Files that gave no picture. They are not tried again before the next start.
    @ObservationIgnored private var blind: Set<Int> = []

    /// The small picture of a moment. Of a file that was not read yet it is made now, with its facts, when the drive is there: at most two at a time, and only while someone waits for it.
    func picture(_ hit: FootageHit) async -> Data? {
        guard let store = try? open() else { return nil }
        guard hit.unread else { return await Task.detached { try? store.picture(hit.id) }.value }
        if let known = await Task.detached(operation: { try? store.glimpse(hit.file.id) }).value { return known }
        guard !blind.contains(hit.file.id) else { return nil }
        while glances >= 2, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        await rest()
        guard !Task.isCancelled else { return nil }
        glances += 1
        defer { glances -= 1 }
        let (made, away) = await Task.detached(priority: .utility) { () -> (Data?, Bool) in
            guard let url = Volume.connected()[hit.file.volume]?.root.appending(path: hit.file.path), FileManager.default.isReadableFile(atPath: url.path) else { return (nil, true) }
            guard let (file, jpeg) = try? await FootageIndexer.glance(at: hit.file, url) else { return (nil, false) }
            try? store.glanced(file, jpeg)
            return (jpeg, false)
        }.value
        if made == nil, !away { blind.insert(hit.file.id) }
        return made
    }

    // MARK: Index

    private func loaded() async throws -> FootageModel {
        if let model { return model }
        guard download.ready else { throw EngineError("The search model is not installed. The user can download it under Media, Footage.") }
        let folder = download.folder
        let new = try await Task.detached { try FootageModel(folder: folder) }.value
        model = new
        return new
    }

    /// Looks at every file that is new, one after the other, and writes what is known into `.kala`. Stops at the end, so that drives can sleep and be ejected.
    func work() {
        guard job == nil, scanning == nil, !paused, !halted else { return }
        job = Task(priority: .utility) {
            var changed = false
            do {
                let store = try open(), support = FootageSupport(store: store, listens: listens)
                var skip: Set<Int> = [], stuck: Set<FootageSupport.Folder> = [], rounds: [FootageSupport.Folder: Int] = [:]
                while !Task.isCancelled {
                    let mounted = Volume.connected()
                    let volumes = Array(mounted.keys), marks = volumes.map { _ in "?" }.joined(separator: ", ")
                    // A folder that cannot be written is not tried again in this round, and none is tried for ever.
                    let folders = try await support.due(mounted).filter { !stuck.contains($0) && rounds[$0, default: 0] < 5 }
                    for folder in folders where !Task.isCancelled {
                        (now, changed) = ("Writing support files", true)
                        rounds[folder, default: 0] += 1
                        await rest()
                        do { tell(try await support.write(folder.volume, folder.path)) } catch {
                            stuck.insert(folder)
                            // A drive that was pulled out is no fault either.
                            if !Task.isCancelled, FileManager.default.fileExists(atPath: folder.url.path) { problem = "Support files could not be written in \(folder.url.lastPathComponent). \(error.localizedDescription)" }
                        }
                    }
                    if !folders.isEmpty { refresh(); continue }
                    guard download.ready else { break }
                    guard let next = try store.rows("SELECT \(FootageStore.fields) FROM file f WHERE \(FootageStore.waiting) AND gone = 0 AND volume IN (\(marks)) ORDER BY done > 0, volume, path LIMIT \(skip.count + 1)", [store.model] + volumes, read: { FootageStore.file($0) })
                        .first(where: { !skip.contains($0.id) }) else {
                        guard suggests, try await suggest(store) else { break }
                        continue
                    }
                    (now, changed, rounds) = (next.name, true, [:])
                    let model = try await loaded(), url = mounted[next.volume]!.root.appending(path: next.path), indexer = FootageIndexer(store: store, rest: { [weak self] in await self?.rest() })
                    let hear = listens && next.kind != .image && Captioner.installed && Captioner.shared.ready ? Self.hear : nil
                    do { try await indexer.look(at: next.id, url, model: model, hear: hear) } catch {
                        if Task.isCancelled { break }
                        // A drive that was pulled out is no fault of the file.
                        if FileManager.default.isReadableFile(atPath: url.path) { try store.failed(next.id, error.localizedDescription) } else { skip.insert(next.id) }
                    }
                    refresh(reading: true)
                }
            } catch { problem = error.localizedDescription }
            (job, now) = (nil, nil)
            if changed { refresh(); search() }
            // Folders may have come in while this was stopping.
            if Task.isCancelled { work() }
        }
    }

    /// One part of the work on suggestions. false when nothing is left to do.
    private func suggest(_ store: FootageStore) async throws -> Bool {
        let suggester = Suggester(store: store, rest: { [weak self] in await self?.rest() })
        if try await suggester.look() { now = "Looking for tags"; return true }
        let new = try await suggester.suggest { texts in
            now = "Looking for tags"
            let model = try await loaded()
            return try await Task.detached(priority: .utility) { try texts.map { try model.vector(for: $0) } }.value
        }
        if new { intake.reload() }
        return new
    }

    private func rest() async {
        while !Task.isCancelled, ProcessInfo.processInfo.isLowPowerModeEnabled || preview?.isPlaying == true || exporting() { try? await Task.sleep(for: .seconds(1)) }
    }

    private static let hear: @Sendable (URL, Double) async throws -> [(Double, Double, String)] = { url, seconds in
        let piece = Piece(clip: UUID(), url: url, from: 0, length: seconds, start: 0, duration: 1, speed: 1)
        let words = try await Captioner.shared.listen([piece], language: "auto")
        return Captions.phrases(words, pieces: [piece], limit: 12).map { ($0[0].start, $0.last!.end, $0.map(\.text).joined(separator: " ")) }
    }

    /// The model takes about 200 MB, so it goes when nobody needs it.
    func close() { if job == nil { model = nil } }

    // MARK: Search

    /// `also` are other wordings of the same wish, such as its English translation. `like` takes the place of all words.
    /// `unread` adds files that wait to be read, by their names.
    func find(_ filter: FootageFilter, also: [String] = [], like: FootageLike? = nil, in project: Project, limit: Int = 60, unread: Bool = true) async throws -> [FootageHit] {
        let store = try open(), excluded = filter.excluded, words = (like == nil ? [filter.words] + also : []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let model = words.isEmpty && excluded.isEmpty || !download.ready ? nil : try await loaded(), media = project.media.map(\.url.path), used = filter.used
        var filter = filter
        filter.words = words.joined(separator: " ")
        return try await Task.detached { [filter] in
            func vectors(_ texts: [String]) throws -> [[Float]] { try model.map { model in try texts.map { try model.vector(for: $0) } } ?? [] }
            return try store.search(filter, vectors: try vectors(words), without: try vectors(excluded), like: like, limit: limit, unread: unread) { file in
                used == nil || media.contains { $0.hasSuffix("/" + file.path) } == used
            }
        }.value
    }

    private var project = Project()
    func search(in project: Project) {
        self.project = project
        search()
    }
    private func search() {
        searching?.cancel()
        searching = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            do {
                let found = try await find(filter, like: like, in: project)
                if !Task.isCancelled { (hits, groups, searched) = (found, nil, true); noteCollection() }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    /// Home shows the collections that were looked at.
    private func noteCollection() {
        guard like == nil, let name = collections.first(where: { $0.filter == filter })?.name else { return }
        attempt { try open().used(name, hits) }
    }

    /// nil goes back to the words.
    func findSimilar(to hit: FootageHit?) {
        attempt {
            like = try hit.map { hit in
                guard let vector = try open().vector(of: hit) else { throw EngineError("“\(hit.file.name)” cannot be compared until it has been read again.") }
                return FootageLike(hit: hit, vector: vector)
            }
            search()
        }
    }

    func findDuplicates() {
        searching?.cancel()
        searching = Task {
            do {
                let store = try open(), found = try await Task.detached { try store.duplicates() }.value
                if !Task.isCancelled { groups = found }
            } catch { problem = error.localizedDescription }
        }
    }

    // MARK: Tags

    func tag(_ files: [Int], _ names: [String], remove: Bool = false) throws {
        let store = try open(), names = names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        try store.together {
            for file in files { for name in names { try store.run(remove ? "DELETE FROM tag WHERE file = ? AND name = ?" : "INSERT OR IGNORE INTO tag VALUES (?, ?)", file, String(name.prefix(60))) } }
            // Otherwise a tag that is taken off would be suggested again.
            if remove { for file in files { for name in names { try store.run("INSERT OR IGNORE INTO declined SELECT file, name FROM suggestion WHERE file = ? AND name = ?", file, name) } } }
        }
        refresh()
        work()
    }
    /// nil takes it back.
    func mark(_ hit: FootageHit, _ keep: Bool?) {
        attempt { try open().mark(hit, keep) }
        search()
        work()
    }
    func save(_ name: String, _ filter: FootageFilter) throws { try open().save(name, filter); refresh(); if filter == self.filter { noteCollection() } }
    func remove(collection name: String) { attempt { try open().run("DELETE FROM collection WHERE name = ?", name); try open().run("DELETE FROM setting WHERE name = ?", FootageStore.used(name)) }; refresh() }

    // MARK: Use

    func `import`(_ hit: FootageHit, to editor: Editor) async -> Media? {
        guard let url = url(hit.file) else {
            problem = "\(hit.file.name) is on the drive “\(drives[hit.file.volume] ?? "unknown")”. Connect it to use the file."
            return nil
        }
        return await editor.importFiles([url]).first
    }

    /// Puts the moment at the end of the main track, or a sound at the playhead.
    func add(_ hit: FootageHit, to editor: Editor) async {
        guard let media = await self.import(hit, to: editor) else { return }
        guard media.kind == .video else { return editor.add(media) }
        var clip = Clip(mediaID: media.id)
        editor.edit { p in
            p.adoptRate(of: media)
            let length = p.frames(media)
            clip.sourceIn = min(p.rate.frame(hit.range.start), length - 1)
            clip.duration = max(1, min(p.rate.frame(hit.range.end), length) - clip.sourceIn)
            clip.start = p.tracks[p.mainIndex].clips.last?.end ?? 0
            p.place(clip, on: p.tracks[p.mainIndex].id)
        }
        editor.selection = [clip.id]
    }
}

extension FootageHit {
    /// What to use of a long moment: a little before the picture that matched, some seconds after it.
    var range: Span { Span(start: max(start, at - 2), end: min(end, at + 4)) }
}
