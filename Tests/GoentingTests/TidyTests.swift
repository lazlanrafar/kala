import Foundation
import Testing
@testable import Goenting

@Suite(.serialized) @MainActor
struct TidyTests {
    private let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "tidy-" + UUID().uuidString)
    private let day = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 5, day: 3, hour: 9))!

    private func file(_ id: Int, _ path: String, _ kind: MediaKind = .video, camera: String? = nil, minutes: Double = 0) -> FootageFile {
        FootageFile(id: id, volume: "v", path: path, kind: kind, camera: camera, taken: day + minutes * 60)
    }

    @Test func plansFoldersAndNames() {
        let files = [file(1, "raw/B.MP4", minutes: 5), file(2, "raw/A.MOV", camera: "Sony A7: IV"), file(3, "raw/IMG_1.CR3", .image, minutes: 1), file(4, "raw/IMG_1.JPG", .image, minutes: 1),
                     file(5, "raw/PRIVATE/M4ROOT/CLIP/C1.MP4"), file(6, "raw/x/A.MOV", minutes: 9)]
        func plan(_ f: TidyPlan.Folders, _ n: TidyPlan.Names, read: Set<Int> = [1, 2, 3, 4, 5, 6]) -> [Int: String] {
            Dictionary(uniqueKeysWithValues: TidyPlan(files, root: "raw", folders: f, names: n, tags: [2: "pantai/senang"], read: read).ready.map { ($0.id, $0.to) })
        }
        #expect(plan(.date, .keep) == [1: "raw/2026-05-03/B.MP4", 2: "raw/2026-05-03/A.MOV", 3: "raw/2026-05-03/IMG_1.CR3", 4: "raw/2026-05-03/IMG_1.JPG", 6: "raw/2026-05-03/A (1).MOV"])
        #expect(plan(.keep, .date) == [2: "raw/2026-05-03_001.MOV", 3: "raw/2026-05-03_002.CR3", 4: "raw/2026-05-03_002.JPG", 1: "raw/2026-05-03_003.MP4", 6: "raw/x/2026-05-03_001.MOV"], "a photo and its raw stay a pair")
        #expect(plan(.camera, .keep)[2] == "raw/Sony A7- IV/A.MOV" && plan(.tag, .tag)[2] == "raw/pantai-senang/pantai-senang_001.MOV")
        #expect(plan(.date, .keep, read: [1]).keys.sorted() == [1], "without a date a file stays")
        #expect(plan(.keep, .keep).isEmpty)
        #expect(TidyPlan.safe("..") == "footage" && TidyPlan.safe("../../etc") == "-..-etc" && TidyPlan.safe("a\nb") == "a-b")
    }

    private func library(_ raw: URL) throws -> (FootageStore, TidyMover, Volume, String) {
        let store = try FootageStore(base.appending(path: "home/footage/index.sqlite")), place = try #require(Volume.of(raw))
        try FootageIndexer(store: store).scan(place.volume, place.path)
        return (store, TidyMover(store: store, log: base.appending(path: "home/footage/tidied.json")), place.volume, place.path)
    }
    private func write(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func tree(_ raw: URL) -> [String: String] {
        var result: [String: String] = [:]
        for case let url as URL in FileManager.default.enumerator(at: raw, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)! where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            result[String(url.resolvingSymlinksInPath().path.dropFirst(raw.path.count + 1))] = try? String(contentsOf: url, encoding: .utf8)
        }
        return result
    }

    @Test func movesAndTakesBack() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try await moves(in: base.appending(path: "raw"))
    }

    /// The format most external drives have.
    @Test func movesOnAnExternalDrive() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        func disk(_ arguments: String...) throws -> Int32 {
            let p = Process()
            (p.executableURL, p.arguments, p.standardOutput) = (URL(filePath: "/usr/bin/hdiutil"), arguments, FileHandle.nullDevice)
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }
        let image = base.appending(path: "d.dmg").path, mount = base.appending(path: "drive")
        try #require(try disk("create", "-quiet", "-size", "20m", "-fs", "ExFAT", "-volname", "TIDY", image) == 0)
        try #require(try disk("attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image) == 0)
        defer { _ = try? disk("detach", "-quiet", "-force", mount.path) }
        try await moves(in: mount.appending(path: "raw"))
    }

    private func moves(in raw: URL) async throws {
        for (name, text) in [("C1.MP4", "one"), ("C1.XML", "notes of one"), ("C2.MP4", "two!"), ("kartu/C1.MP4", "other"), ("free.txt", "mine")] { try write(raw.appending(path: name), text) }
        let before = tree(raw), (store, mover, volume, path) = try library(raw)
        let files = try store.rows("SELECT \(FootageStore.fields) FROM file f ORDER BY path") { FootageStore.file($0) }
        #expect(files.count == 3)
        // Swapped names, and one that is taken by a file of the user.
        try write(raw.appending(path: "Bali/taken.MP4"), "not in the list")
        func id(_ name: String) -> FootageFile { files.first { $0.path == path + "/" + name }! }
        let plan = TidyPlan([(id("C1.MP4"), path, "C3", nil), (id("C2.MP4"), path + "/Bali", "taken", nil), (id("kartu/C1.MP4"), path + "/Bali/Pantai", "ombak", nil)], numbered: false)
        let result = try mover.move(plan.ready, on: volume)
        #expect(tree(raw) == ["C3.MP4": "one", "C3.XML": "notes of one", "C2.MP4": "two!", "Bali/taken.MP4": "not in the list", "Bali/Pantai/ombak.MP4": "other", "free.txt": "mine"])
        #expect(result.failed.count == 1 && result.failed[0].hasPrefix("C2.MP4"))
        #expect(try store.rows("SELECT path FROM file ORDER BY path") { $0.text(0)! } == [path + "/Bali/Pantai/ombak.MP4", path + "/C2.MP4", path + "/C3.MP4"])
        // A project that was closed finds its file by the list of moves.
        let old = volume.root.appending(path: path + "/C1.MP4"), connected = [volume.id: volume]
        #expect(TidyMover.place(of: old, mover.runs(), connected)?.path == volume.root.appending(path: path + "/C3.MP4").path)
        #expect(TidyMover.place(of: volume.root.appending(path: path + "/C2.MP4"), mover.runs(), connected) == nil)
        // A second scan sees nothing new.
        try FootageIndexer(store: store).scan(volume, path)
        #expect(try store.rows("SELECT count(*) FROM file WHERE gone = 0") { $0.int(0) } == [4])

        _ = try mover.undo(connected)
        try FileManager.default.removeItem(at: raw.appending(path: "Bali/taken.MP4"))
        #expect(tree(raw) == before)
        #expect(try mover.undo(connected).done.isEmpty, "only once")
        #expect(TidyMover.place(of: volume.root.appending(path: path + "/C3.MP4"), mover.runs(), connected)?.lastPathComponent == "C1.MP4")
        // A file that changed since it was read is not touched.
        try write(raw.appending(path: "C2.MP4"), "a longer text now")
        #expect(try mover.move(TidyPlan([(id("C2.MP4"), path, "C9", nil)], numbered: false).ready, on: volume).done.isEmpty)
        #expect(tree(raw)["C2.MP4"] == "a longer text now")
        // Files with the same ending places trade them.
        let a = try store.rows("SELECT \(FootageStore.fields) FROM file f WHERE path = ?", [path + "/C1.MP4"]) { FootageStore.file($0) }[0]
        #expect(try mover.move([TidyPlan.Move(file: a, to: path + "/kartu/new/deep.MP4")], on: volume).failed.isEmpty)
        #expect(tree(raw)["kartu/new/deep.MP4"] == "one" && tree(raw)["kartu/new/deep.XML"] == "notes of one")
    }

    private func list(_ store: FootageStore) throws -> [FootageFile] { try store.rows("SELECT \(FootageStore.fields) FROM file f WHERE gone = 0 ORDER BY path") { FootageStore.file($0) } }

    /// Bugs that a review found.
    @Test func aNameIsNeverGivenToAnotherFile() {
        let old = file(1, "raw/2026-05-03/C0001.MP4", minutes: 60), new = file(2, "raw/CARD/C0001.MP4"), all: Set<Int> = [1, 2]
        func plan(_ names: TidyPlan.Names, _ files: [FootageFile], _ occupied: Set<String> = []) -> [Int: String] {
            Dictionary(uniqueKeysWithValues: TidyPlan(files, root: "raw", folders: .date, names: names, tags: [:], read: all, occupied: occupied).ready.map { ($0.id, $0.to) })
        }
        #expect(plan(.keep, [old, new]) == [2: "raw/2026-05-03/C0001 (1).MP4"], "the one that is there stays")
        #expect(plan(.date, [file(1, "raw/2026-05-03/2026-05-03_001.MP4", minutes: 60), new]) == [2: "raw/2026-05-03/2026-05-03_002.MP4"])
        // In use by a file outside the plan, or given up by one that a closed project may still name.
        #expect(plan(.keep, [new], ["raw/2026-05-03/c0001"]) == [2: "raw/2026-05-03/C0001 (1).MP4"])
        // Tidying twice changes nothing, and capitals alone are no move.
        #expect(plan(.keep, [file(1, "raw/2026-05-03/C0001 (1).MP4")]).isEmpty)
        #expect(TidyPlan([file(1, "raw/video/a.mp4")], root: "raw", folders: .kind, names: .keep, tags: [:], read: all).ready.isEmpty)
        // The partner of a planned file goes with it, and the list says so.
        let pair = TidyPlan([file(1, "raw/I1.JPG", .image), file(2, "raw/I1.CR3", .image)], root: "raw", folders: .date, names: .keep, tags: [:], read: [2])
        #expect(Set(pair.ready.map(\.to)) == ["raw/2026-05-03/I1.CR3", "raw/2026-05-03/I1.JPG"])
    }

    @Test func foldersOfTheSameNameStayAndCapitalsFollowTheDrive() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let raw = base.appending(path: "raw")
        for (name, text) in [("Wedding.mp4", "film"), ("Wedding/a.mp4", "clip"), ("Wedding.prproj", "edit"), ("Wedding.srt", "words"), ("video/old.mp4", "old one")] { try write(raw.appending(path: name), text) }
        let (store, mover, volume, path) = try library(raw), files = try list(store), film = files.first { $0.name == "Wedding.mp4" }!
        try store.run("INSERT INTO tag VALUES (?, 'favorit')", film.id)
        let result = try mover.move(TidyPlan(files, root: path, folders: .kind, names: .keep, tags: [:], read: []).ready.filter { $0.file.id == film.id }, on: volume)
        #expect(result.failed.isEmpty)
        #expect(tree(raw).keys.sorted() == ["Wedding.prproj", "Wedding/a.mp4", "video/Wedding.mp4", "video/Wedding.srt", "video/old.mp4"])
        try FootageIndexer(store: store).scan(volume, path)
        #expect(try store.rows("SELECT gone FROM file WHERE id = ?", [film.id]) { $0.int(0) } == [0] && store.tags(film.id) == ["favorit"])
        #expect(try list(store).count == 3)
    }

    @Test func aFailedUndoCanBeTriedAgain() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let raw = base.appending(path: "raw")
        for (name, text) in [("C1.MP4", "one"), ("C2.MP4", "two!")] { try write(raw.appending(path: name), text) }
        let (store, mover, volume, path) = try library(raw), connected = [volume.id: volume], before = tree(raw)
        _ = try mover.move(try list(store).map { TidyPlan.Move(file: $0, to: path + "/new/" + $0.name) }, on: volume)
        try write(raw.appending(path: "C1.MP4"), "a new card")
        let first = try mover.undo(connected)
        #expect(first.done.count == 1 && first.failed.count == 1 && tree(raw) == ["C1.MP4": "a new card", "C2.MP4": "two!", "new/C1.MP4": "one"])
        func place(_ name: String) -> String? { TidyMover.place(of: volume.root.appending(path: path + "/" + name), mover.runs(), connected).map { String($0.path.dropFirst(raw.path.count + 1)) } }
        #expect(place("C1.MP4") == "new/C1.MP4" && place("new/C2.MP4") == "C2.MP4")
        try FileManager.default.removeItem(at: raw.appending(path: "C1.MP4"))
        #expect(try mover.undo(connected).done.count == 1 && tree(raw) == before)
        // After that the same tidying gives the same names.
        #expect(mover.runs().allSatisfy { $0.undone })
    }

    @Test func undoInTheProjectKeepsTheNewPlaces() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let raw = base.appending(path: "raw"), footage = Footage(base.appending(path: "home")), editor = Editor(file: base.appending(path: "p.json"))
        try write(raw.appending(path: "C1.MP4"), "one")
        let store = try footage.open(), place = try #require(Volume.of(raw))
        try FootageIndexer(store: store).scan(place.volume, place.path)
        let media = Media(url: raw.appending(path: "C1.MP4"), kind: .video)
        // Its original is no longer in the project.
        let copy = Media(url: base.appending(path: "x.mov"), kind: .video, reversed: Reversed(url: media.url, from: 0, to: 1))
        editor.edit { $0.media = [media, copy] }
        editor.edit { $0.name = "A" }
        editor.edit { $0.name = "B" }
        editor.undo()
        // An old entry for the new place must not stop the index.
        try store.run("INSERT INTO file (volume, path, bytes, date, kind) VALUES (?, ?, 5, 0, 'video')", place.volume.id, place.path + "/new/C1.MP4")
        let first = try list(store).first { $0.path == place.path + "/C1.MP4" }!
        let text = await footage.carryOut(TidyPlan([(first, place.path + "/new", nil, nil)], numbered: false), editor)
        #expect(text == "1 file moved.")
        #expect(try list(store).map(\.path) == [place.path + "/new/C1.MP4"] && list(store)[0].id == first.id)
        func good() -> Bool { editor.project.media.allSatisfy { !$0.url.path.hasSuffix("raw/C1.MP4") && $0.reversed?.url.path.hasSuffix("raw/C1.MP4") != true } }
        #expect(good() && editor.project.media[1].reversed?.url.path.hasSuffix("new/C1.MP4") == true)
        editor.undo()
        #expect(editor.project.name == "Untitled" && editor.project.media.count == 2 && good())
        editor.redo(); editor.redo()
        #expect(editor.project.name == "B" && good())
    }

    @Test func agentOnlySuggests() async throws {
        defer { try? FileManager.default.removeItem(at: base) }
        let raw = base.appending(path: "raw"), footage = Footage(base.appending(path: "home")), editor = Editor(file: base.appending(path: "p.json"))
        try write(raw.appending(path: "DSC1.MP4"), "one")
        let store = try footage.open(), place = try #require(Volume.of(raw))
        try FootageIndexer(store: store).scan(place.volume, place.path)
        let id = try store.rows("SELECT id FROM file") { Double($0.int(0)) }[0], before = tree(raw)
        editor.edit { $0.media = [Media(url: raw.appending(path: "DSC1.MP4"), kind: .video)] }
        let r = try #require(try await FootageTools.call("suggest_tidying", ["files": [["file": id, "folder": "../Bali/Pantai", "name": "ombak"]]], editor, footage))
        #expect(!r.failed && tree(raw) == before, "nothing moves before the user agrees")
        let plan = try #require(footage.tidying?.plan)
        #expect(plan.ready.map(\.to) == [place.path + "/footage/Bali/Pantai/ombak.MP4"], "it cannot leave the folder")
        await #expect(throws: AgentError.self) { try await FootageTools.call("suggest_tidying", ["files": [["file": id]]], editor, footage) }
        let text = await footage.carryOut(plan, editor)
        #expect(text == "1 file moved." && tree(raw) == ["footage/Bali/Pantai/ombak.MP4": "one"], "\(text)")
        #expect(editor.project.media[0].url.path.hasSuffix("Pantai/ombak.MP4"), "the open project follows")
        _ = await footage.undoTidying(editor)
        #expect(tree(raw) == before && editor.project.media[0].url.lastPathComponent == "DSC1.MP4")
    }

    @Test func sweepKeepsWhatProjectsUse() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        var trashed: [String] = []
        var store = ProjectStore(folder: base.appending(path: "projects"))
        store.trash = { trashed.append($0.lastPathComponent) }
        let made = base.appending(path: "reversed")
        for name in ["a.mov", "b.mov", "c.mov"] { try write(made.appending(path: name), name) }
        func project(_ name: String) throws -> Data { try JSONEncoder().encode(Project(media: [Media(url: made.appending(path: name), kind: .video)])) }
        let file = try store.create()
        try project("a.mov").write(to: file)
        try Version.keep(project("b.mov"), of: file)
        try store.sweep(made)
        #expect(trashed.isEmpty, "a project deleted yesterday can still come back")
        for name in ["a.mov", "b.mov", "c.mov"] { try store.setDate(.now - 31 * 86400, made.appending(path: name)) }
        try store.sweep(made)
        #expect(trashed == ["c.mov"])
        trashed = []
        try write(store.folder.appending(path: "broken.json"), "{")
        #expect(throws: (any Error).self) { try store.sweep(made) }
        #expect(trashed.isEmpty)
    }
}
