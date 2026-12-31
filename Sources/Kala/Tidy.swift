import Foundation
import SwiftUI

/// New places for raw files. A plan only names them; files move when the user presses the button, on their own drive, and never over another file.
struct TidyPlan {
    struct Move: Identifiable, Hashable {
        var file: FootageFile
        /// Path on the same drive.
        var to: String
        /// Why this file stays where it is.
        var problem: String?
        var id: Int { file.id }
    }
    var moves: [Move] = []
    /// A change of capitals only is no move: most drives take both names for the same file.
    var ready: [Move] { moves.filter { $0.problem == nil && $0.to.lowercased() != $0.file.path.lowercased() } }

    enum Folders: String, CaseIterable { case keep = "Keep folders", date = "By date", camera = "By camera", tag = "By tag", kind = "By kind" }
    enum Names: String, CaseIterable { case keep = "Keep names", date = "Date and number", tag = "Tag and number" }

    /// `root` is the folder the new folders go into. `tags` and `read` belong to the ids of the files.
    init(_ files: [FootageFile], root: String, folders: Folders, names: Names, tags: [Int: String], read: Set<Int>, occupied: Set<String> = []) {
        let day = Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian))
        // In order of time, so that the numbers tell it too.
        self.init(files.sorted { ($0.taken, $0.path) < ($1.taken, $1.path) }.map { file in
            let old = file.path as NSString, date = file.taken.formatted(day), tag = tags[file.id]
            let needsDate = folders == .date || names == .date, inside = switch folders {
            case .keep: old.deletingLastPathComponent
            case .date: Self.join(root, date)
            case .camera: Self.join(root, Self.safe(file.camera ?? "Unknown camera"))
            case .tag: Self.join(root, Self.safe(tag ?? "No tag"))
            case .kind: Self.join(root, [.video: "Video", .image: "Photos", .audio: "Sound"][file.kind]!)
            }
            let name: String? = switch names {
            case .keep: nil
            case .date: date
            case .tag: Self.safe(tag ?? "footage")
            }
            return (file, inside, name, needsDate && !read.contains(file.id) ? "Not read yet, so its date is not known" : nil)
        }, numbered: names != .keep, occupied: occupied)
    }

    /// `name` is without its ending. nil keeps the old one.
    /// `occupied` are names that other files have or once had, see `stem`. None is given twice: a project that still names it would show another file.
    init(_ wishes: [(file: FootageFile, folder: String, name: String?, problem: String?)], numbered: Bool, occupied: Set<String> = []) {
        // A photo as raw and JPEG, or a video with its sound, share a name and must go on sharing it.
        let pair = Self.stem, wishes = wishes.filter { $0.problem == nil } + wishes.filter { $0.problem != nil }
        var stems: [String: String] = [:], taken = occupied.union(wishes.map { pair($0.file.path) }), count: [String: Int] = [:]
        for wish in wishes {
            let old = wish.file.path as NSString, ending = old.pathExtension
            // One that could not be planned alone goes with its partner.
            if let problem = Self.card(wish.file.path) ?? (stems[pair(wish.file.path)] == nil ? wish.problem : nil) { moves.append(Move(file: wish.file, to: wish.file.path, problem: problem)); continue }
            let stem: String, base = Self.join(wish.folder, wish.name ?? (old.lastPathComponent as NSString).deletingPathExtension)
            if let known = stems[pair(wish.file.path)] { stem = known } else if Self.fits(pair(wish.file.path), base.lowercased(), numbered: numbered && wish.name != nil) {
                // Tidied before.
                stem = old.deletingPathExtension
                stems[pair(wish.file.path)] = stem
            } else {
                var n = count[base.lowercased()] ?? 0, next = base
                repeat {
                    n += 1
                    next = numbered && wish.name != nil ? base + String(format: "_%03d", n) : n == 1 ? base : "\(base) (\(n - 1))"
                } while taken.contains(next.lowercased())
                count[base.lowercased()] = n
                taken.insert(next.lowercased())
                (stems[pair(wish.file.path)], stem) = (next, next)
            }
            moves.append(Move(file: wish.file, to: ending.isEmpty ? stem : stem + "." + ending))
        }
    }

    /// The path without its ending, as names are compared.
    static func stem(_ path: String) -> String { (path as NSString).deletingPathExtension.lowercased() }

    /// Whether a name is `base` already, with or without a number.
    private static func fits(_ name: String, _ base: String, numbered: Bool) -> Bool {
        guard name.hasPrefix(base) else { return false }
        let rest = name.dropFirst(base.count)
        return numbered ? rest.wholeMatch(of: #/_\d{3,}/#) != nil : rest.isEmpty || rest.wholeMatch(of: #/\ \(\d+\)/#) != nil
    }

    private static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    /// One part of a path, valid on Mac and Windows drives.
    static func safe(_ name: String) -> String {
        let plain = String(name.map { "/\\:*?\"<>|".contains($0) || $0.isNewline ? "-" : $0 }.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return plain.isEmpty ? "footage" : plain
    }

    /// Cameras and other apps look for their files by these folders.
    private static func card(_ path: String) -> String? {
        let parts = path.uppercased().split(separator: "/")
        return parts.contains { ["AVCHD", "BDMV", "M4ROOT", "XDROOT", "CONTENTS"].contains($0) || $0.hasSuffix(".RDC") || $0.hasSuffix(".FCPBUNDLE") } ? "Part of a camera card, which only works as a whole" : nil
    }
}

/// Moves files as planned and remembers it, so that it can be taken back and projects find their files again.
struct TidyMover: Sendable {
    struct Step: Codable, Hashable { var from, to: String }
    struct Run: Codable { var date: Date; var volume: String; var steps: [Step]; var undone = false }
    let store: FootageStore
    /// The list of all runs.
    let log: URL

    func runs() -> [Run] { (try? JSONDecoder().decode([Run].self, from: Data(contentsOf: log))) ?? [] }
    private func write(_ runs: [Run]) throws {
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(runs).write(to: log, options: .atomic)
    }

    /// Returns what was moved on this drive, and what could not be.
    func move(_ moves: [TidyPlan.Move], on volume: Volume) throws -> (done: [Step], failed: [String]) {
        let files = FileManager.default
        var steps: [Step] = [], failed: [String] = []
        for move in moves {
            let from = volume.root.appending(path: move.file.path)
            let bytes = (try? files.attributesOfItem(atPath: from.path))?[.size] as? Int
            guard let bytes, try store.rows("SELECT bytes FROM file WHERE id = ?", [move.file.id], read: { $0.int(0) }).first == bytes else { failed.append("\(move.file.name): changed or gone"); continue }
            let goal = Self.spelled(move.to, on: volume)
            guard goal != move.file.path else { continue }
            steps.append(Step(from: move.file.path, to: goal))
            // Notes, subtitles and thumbnails of the same name belong to the file. Folders and projects of other programs do not.
            let folder = from.deletingLastPathComponent(), stem = from.deletingPathExtension().lastPathComponent
            for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where !name.hasPrefix(".") {
                let path = (move.file.path as NSString).deletingLastPathComponent, side = path.isEmpty ? name : path + "/" + name
                guard (name as NSString).deletingPathExtension.lowercased() == stem.lowercased(), Self.sidecars.contains((name as NSString).pathExtension.lowercased()),
                      (try? folder.appending(path: name).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      try store.rows("SELECT 1 FROM file WHERE volume = ? AND path = ? AND gone = 0", [volume.id, side], read: { _ in 1 }).isEmpty, !steps.contains(where: { $0.from == side }) else { continue }
                steps.append(Step(from: side, to: (goal as NSString).deletingPathExtension + "." + (name as NSString).pathExtension))
            }
        }
        // Written first: after a crash or a pulled drive the way back is still known.
        var runs = runs()
        runs.append(Run(date: .now, volume: volume.id, steps: steps))
        try write(runs)
        let result = carry(steps, on: volume)
        runs[runs.count - 1].steps = result.done
        if result.done.isEmpty { runs.removeLast() }
        try write(runs)
        return (result.done, failed + result.left.map(\.why))
    }

    private static let sidecars: Set<String> = ["xml", "xmp", "srt", "vtt", "thm", "lrf", "lrv", "aae", "txt", "json", "cube", "sav", "bim", "modd", "moff"]

    /// The path with the spelling of the folders that are there: "Video" in a drive with "video" is that folder, and the index must say so.
    private static func spelled(_ path: String, on volume: Volume) -> String {
        var at = volume.root, parts = path.split(separator: "/").map(String.init), known = true
        for i in parts.indices.dropLast() {
            if known, let here = try? FileManager.default.contentsOfDirectory(atPath: at.path) {
                if !here.contains(parts[i]) { if let same = here.first(where: { $0.lowercased() == parts[i].lowercased() }) { parts[i] = same } else { known = false } }
            }
            at.append(path: parts[i])
        }
        return parts.joined(separator: "/")
    }

    /// Takes back the last run on a drive that is connected.
    func undo(_ connected: [String: Volume]) throws -> (done: [Step], failed: [String]) {
        var runs = runs()
        guard let i = runs.lastIndex(where: { !$0.undone }) else { return ([], []) }
        guard let volume = connected[runs[i].volume] else { throw EngineError("The drive with these files is not connected.") }
        let result = carry(runs[i].steps.reversed().map { Step(from: $0.to, to: $0.from) }, on: volume), back = Set(result.done.map { Step(from: $0.to, to: $0.from) })
        // What could not go back stays in the run, so that it can be tried again. A file that is gone for good does not.
        let here = FileManager.default.fileExists(atPath: volume.root.path)
        let left = runs[i].steps.filter { !back.contains($0) && !(here && !FileManager.default.fileExists(atPath: volume.root.appending(path: $0.to).path)) }
        var gone = runs[i]
        (gone.steps, gone.undone) = (gone.steps.filter(back.contains), true)
        runs[i].steps = left
        if !gone.steps.isEmpty { runs.insert(gone, at: i + 1) }
        if left.isEmpty { runs.remove(at: i) }
        try write(runs)
        return (result.done, result.left.map(\.why))
    }

    private func carry(_ steps: [Step], on volume: Volume) -> (done: [Step], left: [(step: Step, why: String)]) {
        let files = FileManager.default
        var done: [Step] = [], left: [(step: Step, why: String)] = [], waiting = steps
        // A file can go to the place of one that moves away later, so what is blocked is tried again as long as something moves.
        while !waiting.isEmpty {
            var blocked: [Step] = []
            for step in waiting {
                let from = volume.root.appending(path: step.from), to = volume.root.appending(path: step.to)
                if files.fileExists(atPath: to.path) { blocked.append(step); continue }
                do {
                    try files.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try files.moveItem(at: from, to: to)
                    done.append(step)
                    // Nothing was at the new place, so an entry for it is old. When the index cannot be written now, the next scan finds the file.
                    try? store.together {
                        if try !store.rows("SELECT 1 FROM file WHERE volume = ? AND path = ?", [volume.id, step.from], read: { _ in 1 }).isEmpty { try store.run("DELETE FROM file WHERE volume = ? AND path = ?", volume.id, step.to) }
                        try store.run("UPDATE file SET path = ?, gone = 0 WHERE volume = ? AND path = ?", step.to, volume.id, step.from)
                    }
                    if let id = try? store.rows("SELECT id FROM file WHERE volume = ? AND path = ?", [volume.id, step.to], read: { $0.int(0) }).first { FootageSupport(store: store).moved(id, from: step.from, to: step.to, on: volume) }
                } catch { left.append((step, "\((step.from as NSString).lastPathComponent): \(error.localizedDescription)")) }
            }
            if blocked.count == waiting.count { left += blocked.map { ($0, "\(($0.from as NSString).lastPathComponent): there is already a file at the new place") }; break }
            waiting = blocked
        }
        return (done, left)
    }

    /// Where a file of a project went, over all runs. nil when none moved it.
    static func place(of url: URL, _ runs: [Run], _ connected: [String: Volume]) -> URL? {
        var path = url.path, moved = false
        for run in runs {
            guard let root = connected[run.volume]?.root else { continue }
            for step in run.steps {
                let (from, to) = run.undone ? (step.to, step.from) : (step.from, step.to)
                // An undone run changes nothing for a project that was not saved in between.
                if root.appending(path: from).path == path { path = root.appending(path: to).path; moved = true; break }
            }
        }
        return moved ? URL(filePath: path) : nil
    }
}

extension Footage {
    /// What the sheet is about: files, and the plan when the agent has made one.
    struct Tidying: Identifiable {
        let id = UUID()
        var files: [FootageFile]
        /// The folder on the drive for new folders.
        var root: String
        var plan: TidyPlan?
    }

    var mover: TidyMover? { (try? open()).map { TidyMover(store: $0, log: log) } }

    func startTidying(_ place: Place) {
        do {
            let files = try open().rows("SELECT \(FootageStore.fields) FROM file f WHERE gone = 0 AND \(FootageStore.inside)", [place.volume, place.path, place.path, place.path]) { FootageStore.file($0) }
            tidying = Tidying(files: files, root: place.path)
        } catch { problem = error.localizedDescription }
    }

    func plan(_ request: Tidying, _ folders: TidyPlan.Folders, _ names: TidyPlan.Names) -> TidyPlan {
        if let plan = request.plan { return plan }
        let tags = (try? open().rows("SELECT file, min(name) FROM tag GROUP BY file") { ($0.int(0), $0.text(1) ?? "") }) ?? [], read = (try? open().rows("SELECT id FROM file f WHERE \(FootageStore.known)") { $0.int(0) }) ?? []
        return TidyPlan(request.files, root: request.root, folders: folders, names: names, tags: Dictionary(tags, uniquingKeysWith: { a, _ in a }), read: Set(read), occupied: occupied(on: request.files.first?.volume ?? ""))
    }

    /// Names on a drive that must not be given to another file: those in the index, also of files that are gone, and all that tidying gave or took away.
    func occupied(on volume: String) -> Set<String> {
        let known = (try? open().rows("SELECT path FROM file WHERE volume = ?", [volume]) { TidyPlan.stem($0.text(0) ?? "") }) ?? []
        return Set(known + (mover?.runs() ?? []).filter { $0.volume == volume && !$0.undone }.flatMap(\.steps).flatMap { [TidyPlan.stem($0.from), TidyPlan.stem($0.to)] })
    }

    /// Moves the files of a plan and links the open project to their new places. Returns what to tell the user.
    func carryOut(_ plan: TidyPlan, _ editor: Editor?) async -> String {
        await tidy(editor) { mover, connected in
            var done: [(String, [TidyMover.Step])] = [], failed: [String] = []
            for (volume, moves) in Dictionary(grouping: plan.ready, by: \.file.volume) {
                guard let drive = connected[volume] else { failed.append("\(moves.count) files are on a drive that is not connected"); continue }
                let result = try mover.move(moves, on: drive)
                done.append((volume, result.done))
                failed += result.failed
            }
            return (done, failed)
        }
    }

    func undoTidying(_ editor: Editor?) async -> String {
        await tidy(editor) { mover, connected in
            let volume = mover.runs().last { !$0.undone }?.volume ?? "", result = try mover.undo(connected)
            return ([(volume, result.done)], result.failed)
        }
    }

    private func tidy(_ editor: Editor?, _ work: @escaping @Sendable (TidyMover, [String: Volume]) throws -> (done: [(String, [TidyMover.Step])], failed: [String])) async -> String {
        guard !exporting(), !Reverser.shared.busy else { return "Wait until the export or the reversing is done." }
        guard let mover else { return problem ?? "The footage index could not be opened." }
        return await halting {
            do {
                let connected = Volume.connected(), result = try await Task.detached { try work(mover, connected) }.value
                var places: [String: URL] = [:]
                for (volume, steps) in result.done { for step in steps { if let root = connected[volume]?.root { places[root.appending(path: step.from).path] = root.appending(path: step.to) } } }
                editor?.moved(places)
                let count = result.done.map(\.1.count).reduce(0, +)
                return "\(count) file\(count == 1 ? "" : "s") moved." + (result.failed.isEmpty ? "" : " \(result.failed.count) stayed: " + result.failed.prefix(5).joined(separator: "; ") + ".")
            } catch { return error.localizedDescription }
        }
    }
}

struct TidyView: View {
    /// The one with the open project, if there is one.
    let editor: Editor?
    let footage: Footage
    let request: Footage.Tidying
    @State private var folders = TidyPlan.Folders.date
    @State private var names = TidyPlan.Names.keep
    @State private var working = false
    @State private var note: String?

    var body: some View {
        let plan = footage.plan(request, folders, names), ready = plan.ready, stuck = plan.moves.filter { $0.problem != nil }
        VStack(alignment: .leading, spacing: 12) {
            Text(request.plan == nil ? "Tidy Files" : "The agent suggests new places").font(.system(size: 17, weight: .semibold))
            if request.plan == nil {
                HStack(spacing: 16) {
                    Choice(name: "Folders", value: $folders, options: TidyPlan.Folders.allCases.map { ($0.rawValue, $0) })
                    Choice(name: "Names", value: $names, options: TidyPlan.Names.allCases.map { ($0.rawValue, $0) })
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(ready) { row($0.file.path, $0.to, problem: nil) }
                    ForEach(stuck) { row($0.file.path, "", problem: $0.problem) }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 320).background(Theme.header, in: .rect(cornerRadius: Theme.rPanel))
            Text("Files are moved and renamed on their own drive, together with notes and subtitles of the same name. Nothing is copied, deleted or written over. Other programs that use these files will have to find them again; projects of this app do so with Find Files.")
                .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            if let note { Text(note).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Undo Last Tidying") { run { await footage.undoTidying(editor) } }.buttonStyle(.bare).disabled(footage.mover?.runs().contains { !$0.undone } != true)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button(note == nil ? "Cancel" : "Close", role: .cancel) { footage.tidying = nil }.keyboardShortcut(.cancelAction)
                if note == nil { Button("Move \(ready.count) File\(ready.count == 1 ? "" : "s")") { run { await footage.carryOut(plan, editor) } }.buttonStyle(.main).disabled(ready.isEmpty) }
            }
            .buttonStyle(.quiet).disabled(working)
        }
        .padding(24).frame(width: 680).sheetStyle().interactiveDismissDisabled(working)
    }

    private func run(_ work: @escaping () async -> String) {
        working = true
        Task { (note, working) = (await work(), false) }
    }

    private func row(_ from: String, _ to: String, problem: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(from).lineLimit(1).truncationMode(.head).foregroundStyle(Theme.dim)
            Text(problem ?? to).lineLimit(1).truncationMode(.head).foregroundStyle(problem == nil ? Theme.text : Theme.warn)
        }
        .font(.system(size: 12)).accessibilityElement(children: .combine)
    }
}
