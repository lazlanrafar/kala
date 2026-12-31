import AppKit
import SwiftUI

/// The state of KALA Photo and all changes to it: mouse, keys and menus come here. Lives on while a project is open.
@MainActor @Observable
final class PhotoDesk {
    static let shared = PhotoDesk(PhotoStore(root: ProjectStore.root.appending(path: "photos")))

    enum Mark: String, CaseIterable { case all = "All", pick = "Picked", edited = "Edited", none = "Unmarked", reject = "Rejected" }

    @ObservationIgnored let store: PhotoStore
    @ObservationIgnored let stage = PhotoStage()
    private(set) var recent: [PhotoStore.Recent] = []
    private(set) var folder: URL?
    /// The folder cannot be read now, for example because its drive is unplugged.
    private(set) var missing = false
    private(set) var loading = false
    private(set) var photos: [Photo] = []
    private(set) var records: [URL: PhotoRecord] = [:]
    @ObservationIgnored private var others: [URL: [PhotoRecord]] = [:]
    @ObservationIgnored private var locked: Set<URL> = []
    var alert: String?

    /// What Export, ratings and Paste work on in the grid.
    private(set) var selection: Set<URL> = []
    /// The photo that is open, or was clicked last.
    private(set) var current: Photo?
    /// The large view with the settings.
    var large = false { didSet { if !large { leaveLarge() } } }
    var cropping = false { didSet { (shape, spot) = (nil, nil); if cropping { before = false } } }
    /// Width by height that the crop keeps. nil is free.
    var shape: Double?
    /// Shows the photo without its edit.
    var before = false
    /// Shows the photo at full size around this place.
    var spot: CGPoint?
    var mark = Mark.all { didSet { refilter() } }
    /// At least so many stars.
    var stars = 0 { didSet { refilter() } }
    /// How many photos stand side by side in the grid, for the arrow keys.
    @ObservationIgnored var columns = 1

    private struct Copied { let edit: PhotoEdit; let raw: Bool }
    private var copied: Copied?
    var pastesWhite = true
    var pastesShape = false
    /// The colours of the clip that was copied last in the video editor.
    @ObservationIgnored var clip: () -> Clip? = { nil }

    private struct Step { var name: String; var before: [Photo: PhotoRecord] }
    private var undoStack: [Step] = []
    private var redoStack: [Step] = []
    @ObservationIgnored private var last: (key: String, press: Int, at: Date)?
    /// Counts mouse presses, so that one drag is one step.
    @ObservationIgnored var press = 0
    @ObservationIgnored var pressed = { NSEvent.pressedMouseButtons & 1 == 1 }

    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var edits: [URL: Int] = [:]
    @ObservationIgnored private var saved: [URL: Int] = [:]
    /// Sheets are written here one after the other, so an older state never comes last.
    @ObservationIgnored private let disk = DispatchQueue(label: "photo sheets", qos: .utility)

    init(_ store: PhotoStore) {
        self.store = store
        recent = store.recent()
    }

    // MARK: Folder

    func open(_ url: URL, showing file: URL? = nil) {
        guard saveNow() else { return }
        large = false
        (folder, photos, records, others, locked, selection, current, missing) = (url, [], [:], [:], [], [], nil, false)
        (undoStack, redoStack, last, mark, stars) = ([], [], nil, .all, 0)
        read(url, showing: file)
    }

    func open(_ entry: PhotoStore.Recent) {
        guard let url = store.find(entry) else { return alert = "\"\(entry.url.lastPathComponent)\" was not found. Connect its drive, or open the folder at its new place." }
        if url.path != entry.path { store.forget(entry) }
        open(url)
    }

    func forget(_ entry: PhotoStore.Recent) {
        store.forget(entry)
        recent = store.recent()
    }

    func choose() { ask() }
    /// false when the user cancels.
    @discardableResult
    func ask() -> Bool {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.prompt) = (false, true, "Open")
        panel.message = "Choose a folder with photos. Kala only reads them: ratings and edits are kept in the app."
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        open(url)
        return true
    }

    /// Takes a folder, or a photo: then its folder opens with that photo selected.
    @discardableResult
    func drop(_ urls: [URL]) -> Bool {
        guard let url = urls.first else { return false }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { open(url) } else { open(url.deletingLastPathComponent(), showing: url) }
        return true
    }

    /// Back to the start page.
    func close() {
        guard saveNow() else { return }
        note()
        reading?.cancel()
        large = false
        (folder, photos, records, selection, current, loading, missing) = (nil, [], [:], [], nil, false, false)
        (undoStack, redoStack, last) = ([], [], nil)
    }

    /// Looks at the disk again, for new files and for a drive that is back.
    func refresh() {
        guard let folder, !loading, saveNow() else { return }
        read(folder)
    }

    private func read(_ url: URL, showing file: URL? = nil) {
        reading?.cancel()
        loading = true
        let store = store
        reading = Task {
            let work = Task.detached(priority: .userInitiated) { try store.open(url) }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard !Task.isCancelled, folder == url else { return }
            loading = false
            guard let opened = try? result.get() else { (missing, large) = (true, false); return }
            missing = false
            if photos != opened.photos { photos = opened.photos }
            // Edits that were made while the disk was read are newer.
            var new = opened.records, left = opened.others
            for (url, record) in records where edits[url.deletingLastPathComponent()] != saved[url.deletingLastPathComponent()] { new[url] = record }
            for place in others.keys where edits[place] != saved[place] { left[place] = others[place] }
            if records != new { records = new }
            (others, locked) = (left, opened.locked)
            if !opened.problems.isEmpty { alert = opened.problems.joined(separator: "\n") }
            let there = Set(photos.map(\.url))
            selection.formIntersection(there)
            // The date of a file can change without its place.
            current = current.flatMap { old in photos.first { $0.url == old.url } } ?? photos.first { $0.url.standardizedFileURL == file?.standardizedFileURL }
            if let current, selection.isEmpty { selection = [current.url] }
            if current == nil { large = false }
            store.remember(url)
            note()
            await adopt()
        }
    }

    /// The edits that the small pictures for Home show.
    @ObservationIgnored private var carded: [Photo: PhotoEdit] = [:]
    /// Keeps the card of the folder on Home up to date.
    private func note() {
        guard let folder, !missing, !loading else { return }
        let cover = store.note(folder, photos, records)
        recent = store.recent()
        for photo in cover {
            let record = records[photo.url], edit = record?.edit ?? PhotoEdit(), file = store.small(photo.url.path)
            guard carded[photo] != edit else { continue }
            carded[photo] = edit
            Task.detached(priority: .utility) {
                guard let image = try? await PhotoThumbs.shared.image(photo, record), let data = FootageIndexer.jpeg(image, CGFloat(PhotoThumbs.size), 0.8) else { return }
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
        }
    }

    /// Finds the records of files that came from another place, by their contents.
    private func adopt() async {
        let new = photos.filter { records[$0.url] == nil && !locked.contains($0.folder) }, store = store
        guard !new.isEmpty else { return }
        let known = await Task.detached(priority: .utility) { store.known() }.value
        guard !known.isEmpty else { return }
        for photo in new where known[photo.bytes] != nil {
            let found = await Task.detached(priority: .utility) { PhotoStore.adopt(photo, known) }.value
            if Task.isCancelled { return }
            guard let found, records[photo.url] == nil else { continue }
            put([photo: found])
        }
    }

    // MARK: What is shown

    var shown: [Photo] {
        guard mark != .all || stars > 0 else { return photos }
        return photos.filter { photo in
            let record = records[photo.url]
            guard (record?.stars ?? 0) >= stars else { return false }
            return switch mark { case .all: true; case .pick: record?.flag == .pick; case .edited: isEdited(photo); case .reject: record?.flag == .reject; case .none: record?.flag == nil }
        }
    }

    func record(_ photo: Photo) -> PhotoRecord { records[photo.url] ?? PhotoRecord(name: photo.name, bytes: photo.bytes) }
    func isEdited(_ photo: Photo) -> Bool { records[photo.url].map { $0.edit != PhotoEdit() } ?? false }
    var edit: PhotoEdit { current.map { record($0).edit } ?? PhotoEdit() }
    /// What a rating, a paste or an export works on. The sliders change only the open photo.
    var targets: [Photo] { shown.filter { selection.contains($0.url) } }

    func select(_ photo: Photo, adding: Bool = false, to range: Bool = false) {
        let shown = shown
        if range, let current, let a = shown.firstIndex(of: current), let b = shown.firstIndex(of: photo) {
            selection.formUnion(shown[min(a, b)...max(a, b)].map(\.url))
            return
        }
        if adding, selection.contains(photo.url), selection.count > 1 { selection.remove(photo.url) } else if adding { selection.insert(photo.url) } else { selection = [photo.url] }
        if current != photo { (current, before, cropping, spot) = (photo, false, false, nil) }
    }

    func selectAll() { selection = Set(shown.map(\.url)) }

    func step(_ by: Int) {
        let shown = shown
        guard !shown.isEmpty else { return }
        let at = current.flatMap(shown.firstIndex)
        select(shown[at.map { min(max($0 + by, 0), shown.count - 1) } ?? 0])
    }

    /// A photo that does not fit the filter any more makes room for the one after it.
    private func refilter(_ old: [Photo]? = nil) {
        let shown = shown, there = Set(shown.map(\.url))
        selection.formIntersection(there)
        guard let now = current, !there.contains(now.url) else { return }
        if let old, let at = old.firstIndex(of: now), let next = old[at...].first(where: { there.contains($0.url) }) ?? old[..<at].last(where: { there.contains($0.url) }) { select(next) }
        else if let first = shown.first, large { select(first) }
        else { (current, large) = (nil, false) }
    }

    private func leaveLarge() {
        (before, cropping, spot) = (false, false, nil)
        stage.rest()
    }

    // MARK: Changes

    /// One change that can be undone. Changes with the same key during one press of the mouse are one step.
    func change(_ name: String, key: String? = nil, _ photos: [Photo]? = nil, _ change: (Photo, inout PhotoRecord) -> Void) {
        var new: [Photo: PhotoRecord] = [:], old: [Photo: PhotoRecord] = [:], refused = false
        for photo in photos ?? current.map({ [$0] }) ?? [] {
            let now = record(photo)
            var next = now
            change(photo, &next)
            guard next != now else { continue }
            if locked.contains(photo.folder) { refused = true; continue }
            (new[photo], old[photo]) = (next, now)
        }
        if refused { alert = "The ratings and edits of this folder cannot be changed here, because its saved file could not be read." }
        guard !new.isEmpty else { return }
        let merges = last.map { $0.key == key && $0.press == press && (pressed() || Date.now.timeIntervalSince($0.at) < 1) } ?? false
        if !merges || undoStack.last?.before.keys != old.keys { undoStack.append(Step(name: name, before: old)) }
        last = key.map { ($0, press, .now) }
        redoStack = []
        let shown = shown
        put(new)
        refilter(shown)
    }

    func change(_ name: String, key: String? = nil, _ change: (inout PhotoEdit) -> Void) { self.change(name, key: key) { change(&$1.edit) } }

    private func put(_ new: [Photo: PhotoRecord]) {
        for (photo, record) in new {
            records[photo.url] = record
            edits[photo.folder, default: 0] += 1
        }
        save()
    }

    var undoName: String? { undoStack.last?.name }
    var redoName: String? { redoStack.last?.name }
    func undo() { undoStack.popLast().map { redoStack.append(swap($0)) } }
    func redo() { redoStack.popLast().map { undoStack.append(swap($0)) } }

    private func swap(_ step: Step) -> Step {
        let now = Step(name: step.name, before: Dictionary(uniqueKeysWithValues: step.before.keys.map { ($0, record($0)) }))
        last = nil
        put(step.before)
        // What came back must be in sight.
        if !step.before.keys.contains(where: shown.contains) { (mark, stars) = (.all, 0) }
        if large, let current, step.before[current] == nil, let photo = shown.first(where: { step.before[$0] != nil }) { select(photo) }
        else if !large { selection = Set(step.before.keys.map(\.url)); current = shown.first { selection.contains($0.url) } ?? current }
        else { refilter() }
        return now
    }

    func rate(_ stars: Int) { change("Rating", targets) { $1.stars = stars } }
    /// The same flag again takes it away.
    func flag(_ flag: PhotoRecord.Flag?) {
        let targets = targets, again = targets.allSatisfy { record($0).flag == flag }
        change(flag == .pick ? "Pick" : flag == .reject ? "Reject" : "Unmark", targets) { $1.flag = again ? nil : flag }
    }

    // MARK: Copy and paste

    var canCopy: Bool { current != nil }
    var hasCopied: Bool { copied != nil }
    var canPaste: Bool { copied != nil && !targets.isEmpty }
    func copy() { if let current { copied = Copied(edit: edit, raw: current.raw) } }

    func paste() {
        guard let copied else { return }
        change("Paste Settings", targets) { photo, record in
            let old = record.edit
            record.edit = copied.edit
            // As shot means something else for each photo, and kelvins only compare between photos of one kind.
            if !pastesWhite || photo.raw != copied.raw { record.edit.white = old.white }
            if !pastesShape { (record.edit.crop, record.edit.angle) = (old.crop, old.angle) }
        }
    }

    func resetEdit() { change("Reset", targets) { $1.edit = PhotoEdit() } }

    /// The wheels, LUT and look of the clip that was copied in the video editor. Not the camera input: that belongs to the video file.
    func pasteClip() {
        guard let clip = clip() else { return }
        change("Paste Clip Color", targets) { ($1.edit.grade, $1.edit.look) = (clip.colorKeys.first?.grade ?? clip.grade, clip.look) }
    }

    // MARK: Saving

    private func save() {
        // Half a second after the first unsaved change, as in the video editor.
        guard saving == nil else { return }
        saving = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
            saving = nil
            let batch = pack(), store = store
            let results = await withCheckedContinuation { done in disk.async { done.resume(returning: Self.write(batch, store)) } }
            finish(batch, results)
        }
    }

    /// Returns whether everything is safe on disk.
    @discardableResult
    func saveNow() -> Bool {
        saving?.cancel()
        saving = nil
        let batch = pack(), store = store
        guard !batch.isEmpty else { return true }
        return finish(batch, disk.sync { Self.write(batch, store) })
    }

    private struct Batch: Sendable { let folder: URL; let edit: Int; let records: [Photo: PhotoRecord]; let others: [PhotoRecord] }

    private func pack() -> [Batch] {
        let open = edits.filter { $0.value != saved[$0.key] }
        guard !open.isEmpty else { return [] }
        let groups = Dictionary(grouping: photos.filter { open[$0.folder] != nil && records[$0.url] != nil }, by: \.folder)
        return open.map { folder, edit in Batch(folder: folder, edit: edit, records: Dictionary(uniqueKeysWithValues: (groups[folder] ?? []).map { ($0, records[$0.url]!) }), others: others[folder] ?? []) }
    }

    private nonisolated static func write(_ batch: [Batch], _ store: PhotoStore) -> [Result<[Photo: PhotoRecord], any Error>] {
        batch.map { part in Result { try store.write(part.records, others: part.others, in: part.folder) } }
    }

    @discardableResult
    private func finish(_ batch: [Batch], _ results: [Result<[Photo: PhotoRecord], any Error>]) -> Bool {
        var fine = true
        for (part, result) in zip(batch, results) {
            switch result {
            case .success(let written):
                saved[part.folder] = part.edit
                // What was read from the file belongs to the record from now on.
                for (photo, record) in written where records[photo.url] != nil && record != records[photo.url] {
                    records[photo.url]!.hash = record.hash
                    if records[photo.url]!.edit != PhotoEdit() { records[photo.url]!.decoder = record.decoder }
                }
            case .failure(let error):
                fine = false
                alert = "The ratings and edits could not be saved. \(error.localizedDescription)"
            }
        }
        if fine { note() }
        return fine
    }

    // MARK: Export

    struct Outcome { var files: [URL] = []; var failed: [String] = []; var stopped = false }
    private(set) var progress: (done: Int, total: Int)?
    var outcome: Outcome?
    @ObservationIgnored private var exporting: Task<Void, Never>?

    func export(_ settings: PhotoExport, to folder: URL) {
        let work = targets.map { ($0, records[$0.url]) }
        guard progress == nil, !work.isEmpty else { return }
        (progress, outcome) = ((0, work.count), nil)
        exporting = Task {
            var result = Outcome()
            for (photo, record) in work {
                if Task.isCancelled { result.stopped = true; break }
                let made = await Task.detached(priority: .userInitiated) { Result { try autoreleasepool { try settings.write(photo, record, to: folder) } } }.value
                switch made {
                case .success(let file): result.files.append(file)
                case .failure(let error): result.failed.append("\(photo.name): \(error.localizedDescription)")
                }
                progress?.done += 1
            }
            (progress, outcome, exporting) = (nil, result, nil)
        }
    }

    func stopExport() { exporting?.cancel() }
    func exported() async { await exporting?.value }

    /// Saves, and asks before quitting loses something. True means go on.
    func confirmQuit() -> Bool {
        if let progress {
            guard Self.ask("Photos are still being exported", "\(progress.done) of \(progress.total) are ready. If you quit now, the others are not written.", "Keep Exporting", "Stop and Quit") else { return false }
        }
        guard !saveNow() else { return true }
        defer { alert = nil }
        return Self.ask("The ratings and edits could not be saved", "\(alert ?? "") If you quit now, your latest changes are lost.", "Go Back", "Quit Without Saving")
    }

    private static func ask(_ title: String, _ text: String, _ stay: String, _ quit: String) -> Bool {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (title, text)
        [stay, quit].forEach { alert.addButton(withTitle: $0) }
        return alert.runModal() == .alertSecondButtonReturn
    }

    // MARK: Keys

    /// Single keys while the page is shown.
    func handle(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard window?.attachedSheet == nil, !(window is NSPanel), !(window?.firstResponder is NSText), event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return false }
        return handle(event.charactersIgnoringModifiers?.lowercased() ?? "", event.keyCode)
    }

    func handle(_ key: String, _ code: UInt16) -> Bool {
        guard folder != nil, !missing, !photos.isEmpty else { return false }
        switch (code, key) {
        case (123, _): step(-1)
        case (124, _): step(1)
        case (126, _) where !large: step(-columns)
        case (125, _) where !large: step(columns)
        case (36, _), (49, _): if cropping { cropping = false } else if large { large = false } else if current != nil { large = true }
        case (53, _): if cropping { cropping = false } else if spot != nil { spot = nil } else if large { large = false } else { return false }
        case (_, "p"): flag(.pick)
        case (_, "x"): flag(.reject)
        case (_, "u"): flag(nil)
        case (_, "0"), (_, "1"), (_, "2"), (_, "3"), (_, "4"), (_, "5"): rate(Int(key)!)
        case (_, "b") where large && !cropping: before.toggle()
        case (_, "c") where large: cropping.toggle()
        case (_, "z") where large && !cropping: spot = spot == nil ? CGPoint(x: 0.5, y: 0.5) : nil
        default: return false
        }
        return true
    }
}
