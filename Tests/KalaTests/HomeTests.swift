import AppKit
import SwiftUI
import Testing
@testable import Kala

/// Home and the page of Studio: the mixed list, the states of projects, and what waits.
@Suite(.serialized) @MainActor
final class HomeTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "home-" + UUID().uuidString)
    let files = FileManager.default
    var store: ProjectStore { ProjectStore(folder: root.appending(path: "projects"), trash: { try FileManager.default.removeItem(at: $0) }) }
    var photos: PhotoStore { PhotoStore(root: root.appending(path: "photos")) }
    /// Free pictures of the design.
    static let pictures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../designs/kala/img").standardizedFileURL
    static func picture(_ name: String) -> URL { pictures.appending(path: name + ".jpg") }

    init() throws { try files.createDirectory(at: root.appending(path: "projects"), withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func project(_ name: String, seconds: Int = 2, ago hours: Double = 1, cover: String? = nil, media: [URL] = []) throws -> URL {
        var p = Project(name: name, media: media.map { Media(url: $0, kind: .video, seconds: 9) })
        if seconds > 0 { p.place(Clip(text: TextStyle(string: name), duration: seconds * 30), on: nil) }
        for m in p.media { p.place(Clip(mediaID: m.id, duration: 30), on: nil) }
        let file = store.folder.appending(path: name.replacing("/", with: "-") + ".json")
        try JSONEncoder().encode(p).write(to: file)
        if let cover { try files.copyItem(at: Self.picture(cover), to: ProjectStore.cover(file)) }
        try store.setDate(.now - hours * 3600, file)
        return file
    }
    func card(_ file: URL, _ drives: Drives = .now()) -> ProjectCard { store.look([store.card(file)], drives)[0] }

    /// An index with one drive that is connected and holds `count` files that were read, each with one picture.
    func footage(_ count: Int = 4, waiting: Int = 0, connected: Bool = true) throws -> (FootageStore, volume: String) {
        let index = try FootageStore(root.appending(path: "footage/index.sqlite")), volume = connected ? try #require(Volume.of(root)?.volume.id) : "away"
        try index.run("INSERT OR IGNORE INTO volume VALUES (?, 'Drive')", volume)
        try index.run("INSERT OR IGNORE INTO folder VALUES (?, 'raw/Bali')", volume)
        let names = ["wave", "beach", "street", "stream", "dusk", "shore", "city", "rain"]
        for i in 0..<count + waiting {
            let done = i < count
            try index.run("INSERT INTO file (volume, path, bytes, date, hash, kind, seconds, done, model, taken) VALUES (?, ?, 1, 0, ?, 'video', 9, ?, ?, ?)", volume, "raw/Bali/C\(i).MP4", "h\(i)", done ? 1 : 0, done ? index.model : nil, Double(i))
            guard done else { continue }
            let file = index.lastID
            try index.run("INSERT INTO moment (file, start, end, at) VALUES (?, 0, 9, 4.5)", file)
            try index.run("INSERT INTO picture VALUES (?, ?)", index.lastID, Data(contentsOf: Self.picture(names[i % names.count])))
        }
        return (index, volume)
    }
    func keep(_ index: FootageStore, _ count: Int) throws { for hit in try index.search(FootageFilter()).prefix(count) { try index.mark(hit, true) } }

    // MARK: The list

    @Test func newestFirstAndEveryPartHasAPlace() throws {
        let now = Date.now
        func video(_ i: Int) -> Work { Work(ProjectCard(file: URL(filePath: "/p/\(i).json"), name: "\(i)", edited: now - Double(i) * 60)) }
        let folder = Work(PhotoStore.Recent(path: "/f", opened: now - 90000), photos, .now()), old = Work(PhotoStore.Recent(path: "/g"), photos, .now())
        let kept = Work(id: "kept", name: "Kept moments", date: now - 80000, state: WorkState(text: ""), pictures: [], place: .kept)
        let few = [folder, video(3), old, kept, video(1)].shown(nil)
        #expect(few.map(\.name) == ["1", "3", "Kept moments", "f", "g"], "without a date comes last")
        let many = ((0..<20).map(video) + [folder, old, kept]).shown(nil)
        #expect(many.count == 15)
        #expect(many.map(\.name) == (0..<13).map(String.init) + ["Kept moments", "f"], "\(many.map(\.name))")
        #expect(((0..<20).map(video) + [folder, old, kept]).shown(.photo).map(\.name) == ["f", "g"])
        // Nobody is pushed out who is the only one of his part.
        #expect([video(1), folder, kept].shown(nil, limit: 2).count == 2)
    }

    @Test func emptyProjectsAreNoWorkYet() async throws {
        try project("film")
        try project("empty", seconds: 0)
        try Data("junk".utf8).write(to: store.folder.appending(path: "broken.json"))
        let home = Home(root: root)
        #expect(home.works == nil)
        await home.reload()
        #expect(home.cards?.count == 3)
        #expect(Set(home.works!.map(\.name)) == ["film", "broken"])
        #expect(home.works!.first { $0.name == "broken" }?.state == WorkState(kind: .bad, text: "Cannot be read"))
        #expect(home.cards!.first { $0.name == "empty" }?.state.text == "Empty")
    }

    @Test func removedWorkComesBack() async throws {
        let film = try project("film", ago: 3)
        try project("other")
        let home = Home(root: root)
        await home.reload()
        home.remove(try #require(home.works?.first { $0.name == "film" }))
        #expect(home.works?.map(\.name) == ["other"])
        #expect(home.cards?.count == 2, "Studio still has it")
        home.bringBack()
        #expect(home.works?.count == 2 && home.removed == nil)
        home.remove(home.works!.first { $0.name == "film" }!)
        let later = Home(root: root)
        await later.reload()
        #expect(later.works?.map(\.name) == ["other"], "also after a restart")
        try store.setDate(.now, film)
        await later.reload()
        #expect(later.works?.count == 2, "worked on again")
    }

    // MARK: States of projects

    @Test func exportsTellTheState() throws {
        let old = try project("old")
        #expect(card(old).exported == nil, "from before the record")
        let new = try project("new")
        #expect(card(new).state == WorkState(text: "Not exported"))
        var p = try store.read(new)
        try ExportLog.add(p, of: new, to: root.appending(path: "new.mp4"), began: .now)
        try ExportLog.add(try store.read(old), of: old, to: root.appending(path: "old.mp4"), began: .now)
        #expect(card(new).state == WorkState(kind: .good, text: "Exported") && card(old).exported == .done)

        // Saved after the export began, without a change of the video.
        func save() throws { try JSONEncoder().encode(p).write(to: new); try store.setDate(.now + 5, new) }
        p.markers = [Marker(frame: 3)]
        p.name = "Another name"
        p.media.append(Media(url: root.appending(path: "unused.mov"), kind: .video))
        try save()
        #expect(card(new).exported == .done)
        try store.rename(new, to: "Third name")
        #expect(card(new).exported == .done, "written again by a rename")
        p.update(p.tracks.flatMap(\.clips)[0].id) { $0.x = 0.1 }
        try save()
        #expect(card(new).state == WorkState(text: "Changed since export"))
        #expect(card(try store.duplicate(new)).exported == .never)

        // Its name may be given to another project.
        try store.delete(new)
        try project("new")
        #expect(card(new).exported == .never)
        try Data("junk".utf8).write(to: root.appending(path: "exports.json"))
        #expect(card(new).exported == nil && card(old).exported == nil, "nobody knows after the record was damaged")
    }

    @Test func aFileThatMovedChangesNothing() throws {
        let clip = root.appending(path: "a.mov"), file = try project("film", media: [clip])
        var p = try store.read(file)
        let print = ExportLog.print(try JSONEncoder().encode(p))
        p.relink([p.media[0].id: root.appending(path: "b/a.mov")])
        #expect(ExportLog.print(try JSONEncoder().encode(p)) == print)
        p.media[0].input = .sLog3
        #expect(ExportLog.print(try JSONEncoder().encode(p)) != print, "other colours")
    }

    @Test func theExporterWritesTheRecord() async throws {
        let file = try project("film", seconds: 1), exporter = Exporter(), choice = ExportChoice(preset: .youtube, format: .h264, loudness: false)
        exporter.export(try store.read(file), Preview(), choice, to: root.appending(path: "film.mp4"), of: file)
        for _ in 0..<1500 where exporter.target != nil { try await Task.sleep(for: .milliseconds(20)) }
        guard case .done = exporter.outcome else { Issue.record("\(String(describing: exporter.outcome))"); return }
        #expect(card(file).exported == .done)
        let other = try project("other")
        exporter.export(Project(), Preview(), choice, to: root.appending(path: "other.mp4"), of: other)
        for _ in 0..<1500 where exporter.target != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(card(other).exported == .never, "it failed")
    }

    @Test func missingFilesAndDrivesThatAreAway() throws {
        let there = root.appending(path: "there.mov")
        try Data("x".utf8).write(to: there)
        #expect(card(try project("fine", media: [there])).missing == 0)
        #expect(card(try project("gone", media: [there, root.appending(path: "gone.mov"), root.appending(path: "also.mov")])).state == WorkState(kind: .warn, text: "2 files missing"))
        let clip = URL(filePath: "/Volumes/Kala Test/clip.mov"), away = try project("away", media: [there, clip])
        let own = [(path: "/", own: true)]
        #expect(card(away, Drives(own)).state == .away)
        // A drive outside the Mac is never asked, so nothing is said of it.
        let guest = card(away, Drives(own + [(path: "/Volumes/Kala Test", own: false)]))
        #expect(guest.missing == 0 && !guest.away)
        #expect(card(away, Drives(own + [(path: "/Volumes/Kala", own: true)])).away, "another drive whose name begins the same")
        #expect(card(away, Drives(own + [(path: "/Volumes/Kala Test", own: true)])).missing == 1)
        #expect(Drives.now().look(root.path) == .there && Drives.now().look("/Volumes/No Such Drive/a.mov") == .away)
    }

    @Test func olderVersionsComeBack() throws {
        let file = try project("film"), first = try store.read(file)
        #expect(!card(file).versions)
        try Version.keep(Data(contentsOf: file), of: file, agent: true)
        var new = first
        new.name = "new"
        new.agentPictures = .allowed
        try JSONEncoder().encode(new).write(to: file)
        #expect(card(file).versions && card(file).features.contains("agent"))
        try store.restore(try #require(Version.all(of: file).first), file)
        let now = try store.read(file)
        #expect(now.tracks == first.tracks && now.name == "film" && now.agentPictures == .allowed)
        #expect(Version.all(of: file).count == 2, "what was there is kept")
    }

    // MARK: Photo

    @Test func anOldRecordOfFoldersOpens() async throws {
        try files.createDirectory(at: photos.root, withIntermediateDirectories: true)
        try Data(#"[{"path":"/Volumes/No Such Drive/Bali"},{"path":"\#(root.path)","bookmark":"AAAA"}]"#.utf8).write(to: photos.root.appending(path: "recent.json"))
        let home = Home(root: root)
        await home.reload()
        #expect(home.works?.count == 2)
        let work = try #require(home.works?.first { $0.name == root.lastPathComponent })
        #expect(work.state.text == "" && work.when == "" && work.pictures.isEmpty)
        #expect(home.works?.first { $0.name == "Bali" }?.state == .away)
    }

    @Test func anOpenFolderIsNoted() async throws {
        let shoot = root.appending(path: "Ubud")
        try files.createDirectory(at: shoot, withIntermediateDirectories: true)
        for name in ["city", "coffee", "dusk", "rice", "temple"] { try files.copyItem(at: Self.picture(name), to: shoot.appending(path: name + ".jpg")) }
        let desk = PhotoDesk(photos)
        func noted(_ fits: (PhotoStore.Recent) -> Bool) async throws -> PhotoStore.Recent? {
            for _ in 0..<500 { if let entry = photos.recent().first, fits(entry) { return entry }; try await Task.sleep(for: .milliseconds(20)) }
            return photos.recent().first
        }
        desk.open(shoot)
        let first = try #require(try await noted { $0.count != nil })
        #expect(first.count == 5 && first.edited == 0 && first.picked == 0 && first.pictures?.count == 3)
        #expect(Work(first, photos, .now()).state.text == "5 photos")
        desk.select(desk.photos[4])
        desk.flag(.pick)
        desk.select(desk.photos[3])
        desk.change("Exposure") { $0.exposure = 1 }
        desk.select(desk.photos[0])
        desk.flag(.reject)
        desk.saveNow()
        let entry = try #require(photos.recent().first)
        #expect(entry.picked == 1 && entry.edited == 1)
        #expect(entry.pictures?.map { URL(filePath: $0).lastPathComponent } == ["rice.jpg", "temple.jpg", "coffee.jpg"])
        #expect(Work(entry, photos, .now()).state.text == "1 of 5 edited")
        for path in entry.pictures! {
            for _ in 0..<500 where !files.fileExists(atPath: photos.small(path).path) { try await Task.sleep(for: .milliseconds(20)) }
            #expect(files.fileExists(atPath: photos.small(path).path))
        }
        // Without the small copy, for the caches may be emptied, it is made again.
        let small = photos.small(entry.pictures![0])
        try files.removeItem(at: small)
        #expect(Work.image(Work(entry, photos, .now()).pictures[0], 480, nil) != nil && files.fileExists(atPath: small.path))
        desk.close()
        #expect(photos.recent().first?.count == 5)
        // A folder that is opened again keeps what is known until it is read.
        photos.remember(shoot)
        #expect(photos.recent().first?.count == 5)
    }

    // MARK: Archive

    @Test func archiveShowsFoldersThenWhatWasKept() async throws {
        let (index, volume) = try footage(5, waiting: 3), drive = try #require(Volume.of(root)?.volume)
        try index.run("INSERT INTO suggestion VALUES (1, 'pantai', 1), (1, 'laut', 1), (2, 'pantai', 1)")
        var seen = try index.glimpse([volume: drive])
        #expect(seen.works.map(\.name) == ["Bali"] && seen.works[0].state.text == "5 of 8 files read" && seen.works[0].pictures.count == 4 && seen.works[0].date == nil)
        #expect(seen.tagged == 2 && seen.waiting == 3 && seen.places == 1)
        let away = try index.glimpse([:])
        #expect(away.works[0].state == .away && away.waiting == 0, "a drive that is away cannot be read")
        try index.run("INSERT INTO tag VALUES (1, 'pantai')")
        try index.run("INSERT INTO declined VALUES (2, 'pantai')")
        #expect(try index.glimpse([:]).tagged == 1, "one suggestion of the first file is left")

        try keep(index, 3)
        seen = try index.glimpse([volume: drive])
        #expect(seen.works.map(\.name) == ["Kept moments"] && seen.works[0].state.text == "3 moments" && seen.works[0].pictures.count == 3)
        #expect(abs(try #require(seen.works[0].date).timeIntervalSinceNow) < 60)
        #expect(Work.image(seen.works[0].pictures[0], 480, index) != nil)
        try index.save("sunset", FootageFilter(tag: "sunset"))
        #expect(try index.glimpse([:]).works.count == 1, "a collection that was never used")
        try index.used("sunset", try index.search(FootageFilter()))
        let collection = try #require(try index.glimpse([:]).works.last)
        #expect(collection.name == "Collection: sunset" && collection.state.text == "5 moments" && collection.pictures.count == 4 && collection.place == .collection(FootageFilter(tag: "sunset")))

        let home = Home(root: root)
        await home.reload()
        #expect(Set(home.works!.map(\.id)) == ["kept", "collection sunset"] && home.glimpse.waiting == 3)
        #expect(home.used.contains("tags"))
    }

    @Test func homeMakesNoIndex() async {
        await Home(root: root).reload()
        #expect(!files.fileExists(atPath: root.appending(path: "footage").path))
    }

    /// Several folders at once are read one after the other. All but the first were forgotten.
    @Test func severalFoldersAreAdded() async throws {
        let footage = Footage(root.appending(path: "library"), download: FootageDownload(folder: root.appending(path: "none")))
        for name in ["one", "two", "three"] {
            try files.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
            footage.add(folder: root.appending(path: name))
        }
        for _ in 0..<500 where footage.places.count < 3 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(Set(footage.places.map(\.name)) == ["one", "two", "three"])
    }

    @Test func collectionsAreNotedWhenTheyAreUsed() async throws {
        let (_, _) = try self.footage(3)
        let footage = Footage(root, download: FootageDownload(folder: root.appending(path: "none")))
        footage.exporting = { true }
        try footage.save("all video", FootageFilter(kind: .video))
        let index = try footage.open()
        #expect(try index.glimpse([:]).works.count == 1, "only the folder")
        footage.show(FootageFilter(kind: .video))
        for _ in 0..<500 where try index.glimpse([:]).works.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try index.glimpse([:]).works.contains { $0.name == "Collection: all video" && $0.state.text == "3 moments" })
        footage.remove(collection: "all video")
        #expect(try index.glimpse([:]).works.count == 1)
    }

    // MARK: Dropping and features

    @Test func dropsAreToldApart() throws {
        let folder = root.appending(path: "Shoot")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let (video, sound, photo, raw, text) = (root.appending(path: "a.mov"), root.appending(path: "b.wav"), root.appending(path: "c.jpg"), folder.appending(path: "d.arw"), root.appending(path: "e.txt"))
        #expect(Dropped([video, sound]).isVideo && Dropped([sound]).isVideo && Dropped([photo, video]).isVideo)
        let asked = Dropped([folder])
        #expect(!asked.isVideo && asked.folders == [folder] && asked.places == [folder] && asked.question == "Where should “Shoot” go?")
        let pictures = Dropped([photo, raw])
        #expect(!pictures.isVideo && pictures.photos.count == 2 && pictures.places.map(\.lastPathComponent) == [root.lastPathComponent, "Shoot"] && pictures.question == "Where should these 2 photos go?")
        #expect(!Dropped([folder, video]).isVideo, "a folder is never left out silently")
        #expect(Dropped([text]).isEmpty)
    }

    @Test func tasksPreferWhatWasNotUsed() {
        let new = HomePage.tasks(used: [])
        #expect(new.sure && new.ids == ["voice", "captions", "slow", "tags", "agent", "noise"])
        #expect(HomePage.tasks(used: ["voice", "agent"]).ids == ["captions", "slow", "tags", "noise", "reverse", "tidy"])
        let much = HomePage.tasks(used: ["voice", "captions", "slow", "tags"])
        #expect(!much.sure && much.ids == ["looks", "agent", "noise", "beats", "tighten", "similar"])
        #expect(HomePage.tasks(used: ["voice", "captions", "slow", "tags", "agent", "noise", "reverse", "tidy"]).ids.count == 6)
    }

    // MARK: Speed

    @Test func twoHundredProjectsMakeAList() async throws {
        var p = Project(name: "big", media: (0..<20).map { Media(url: root.appending(path: "clip\($0).mov"), kind: .video, seconds: 60) })
        for i in 0..<100 { p.place(Clip(mediaID: p.media[i % 20].id, start: i * 30, duration: 30), on: p.tracks[0].id) }
        let data = try JSONEncoder().encode(p)
        for i in 0..<200 {
            let file = store.folder.appending(path: "\(i).json")
            try data.write(to: file)
            if i % 10 == 0 { try ExportLog.add(p, of: file, to: root, began: .now - 10) }
        }
        let home = Home(root: root)
        let first = await ContinuousClock().measure { await home.reload() }, again = await ContinuousClock().measure { await home.reload() }
        #expect(home.works?.count == 200 && home.cards?.allSatisfy { $0.missing == 20 } == true)
        print("TIMING Home with 200 projects of 100 clips, \(data.count / 1000) kB each, a tenth of them saved after an export: \(first), then \(again)")
        #expect(first < .seconds(5) && again < first)
        // The same length and date as before: only what the disk knows of the file tells that it changed.
        try store.rename(store.folder.appending(path: "7.json"), to: "bug")
        try store.rename(store.folder.appending(path: "8.json"), to: "gib")
        await home.reload()
        #expect(Set(home.cards!.map(\.name)) == ["big", "bug", "gib"])
    }

    @Test func aLargeArchiveTellsQuickly() throws {
        let (index, volume) = try footage(1)
        try index.together {
            for i in 0..<5000 {
                try index.run("INSERT INTO file (volume, path, bytes, date, hash, kind, seconds, done, model, taken) VALUES (?, ?, 1, 0, ?, 'video', 9, 1, ?, ?)", volume, "raw/Bali/D\(i).MP4", "d\(i)", index.model, Double(i))
                let file = index.lastID
                for at in 0..<4 { try index.run("INSERT INTO moment (file, start, end, at) VALUES (?, ?, 9, ?)", file, at, at); try index.run("INSERT INTO picture VALUES (?, ?)", index.lastID, Data(count: 8000)) }
                try index.run("INSERT INTO suggestion VALUES (?, 'pantai', 1)", file)
            }
        }
        var seen = FootageStore.Glimpse()
        let folders = try ContinuousClock().measure { seen = try index.glimpse([:]) }
        #expect(seen.tagged == 5000 && seen.works[0].pictures.count == 4)
        try index.run("INSERT INTO mark SELECT id, 1, 1 FROM file")
        let kept = try ContinuousClock().measure { seen = try index.glimpse([:]) }
        #expect(seen.works[0].state.text == "\(5001.formatted()) moments")
        print("TIMING what Home asks of an index with 5000 files and 20000 moments: \(folders), with 5001 kept moments \(kept)")
        #expect(folders < .seconds(1) && kept < .seconds(1))
    }

    /// Alone with KALA_MEASURE: other tests would count too.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_MEASURE"] != nil)) func atRestHomeDoesNothing() async throws {
        let home = try await filled(15)
        _ = try await show(home, 1300)
        try await Task.sleep(for: .seconds(4))
        func used() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
        let before = used()
        try await Task.sleep(for: .seconds(5))
        let share = (used() - before) / 5
        print("TIMING Home at rest: \((share * 100).formatted(.number.precision(.fractionLength(2)))) % of one core")
        #expect(share < 0.02)
    }

    // MARK: Pictures

    /// Made-up work of all parts, `count` pieces of it.
    func filled(_ count: Int) async throws -> Home {
        guard count > 0 else { let home = Home(root: root); await home.reload(); return home }
        _ = try ExportLog(folder: store.folder).book()
        let gone = root.appending(path: "gone.mov")
        let films: [(String, Int, Double, String, ExportLog.State, Int)] = [
            ("Senang di pantai", 252, 2, "dusk", .never, 0), ("Kopi pagi, episode 4", 388, 14, "coffee", .changed, 0), ("Jakarta malam", 107, 50, "street", .done, 0), ("Hujan_pertama *baru*", 73, 72, "rain", .never, 2),
            ("Perjalanan ke Tampaksiring bersama keluarga besar, bagian pertama", 1134, 120, "garden", .done, 0), ("Air terjun Gitgit", 46, 200, "fall", .never, 0), ("Kota dari atas", 58, 300, "city", .done, 0),
            ("Pagi di pura", 164, 340, "temple", .never, 0), ("Ombak, 9:16", 29, 400, "wave", .done, 0)]
        for (name, seconds, ago, cover, state, missing) in films.prefix(count < 5 ? 2 : 9) {
            let file = try project(name, seconds: seconds, ago: ago, cover: cover, media: (0..<missing).map { gone.appendingPathExtension("\($0)") })
            if state != .never { try ExportLog.add(state == .done ? store.read(file) : Project(), of: file, to: root, began: .now - 1000 * 3600) }
        }
        UserDefaults.standard.set([["file": store.folder.appending(path: "Senang di pantai.json").path, "frame": 4700, "zoom": 1.0]], forKey: "places")
        let shoots: [(String, Double, Int, Int, [String])] = [("Ubud, 28 December", 12, 214, 21, ["rice", "temple", "garden"]), ("Canggu, surf", 100, 86, 12, ["surf", "shore", "wave"]), ("Jatiluwih", 250, 341, 0, ["field", "rice", "garden"]), ("Kafe, menu baru", 380, 48, 9, ["coffee", "rain", "street"])]
        try files.createDirectory(at: photos.root, withIntermediateDirectories: true)
        try JSONEncoder().encode(shoots.prefix(count < 5 ? 1 : 4).map { name, ago, count, edited, pictures in
            try files.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true)
            return PhotoStore.Recent(path: root.appending(path: name).path, opened: .now - ago * 3600, count: count, picked: 0, edited: edited, pictures: pictures.map { Self.picture($0).path })
        }).write(to: photos.root.appending(path: "recent.json"))
        let (index, _) = try footage(8, waiting: 3124)
        try keep(index, 7)
        for i in 1...4 { try index.run("INSERT INTO suggestion VALUES (?, 'pantai', 1)", i) }
        if count > 4 {
            try index.save("sunset, no people", FootageFilter(words: "sunset", without: "people"))
            try index.used("sunset, no people", Array(try index.search(FootageFilter()).suffix(4)))
        }
        try index.run("UPDATE change SET date = ?", Date.now - 17 * 3600)
        try index.run("UPDATE setting SET value = json_set(value, '$.date', ?) WHERE name LIKE 'used%'", (Date.now - 150 * 3600).timeIntervalSinceReferenceDate)
        let home = Home(root: root)
        await home.reload()
        return home
    }

    /// Clicks and keys go through the window, as from a hand.
    @Test func aCardOpensAndKeysMoveOn() async throws {
        let files = try ["a", "b", "c"].enumerated().map { try project($1, ago: Double($0 + 1)) }
        for file in files { try Self.files(copy: "dusk", to: ProjectStore.cover(file)) }
        let home = Home(root: root)
        await home.reload()
        var opened: [URL] = []
        let app = AppActions(open: { opened.append($0) }, create: {}, makeVideo: { _, _ in }, use: { _, _ in }, go: { _ in }, search: {}, show: { _ in })
        let host = NSHostingView(rootView: StudioHome(home: home).environment(\.app, app).foregroundStyle(Theme.text).font(.system(size: 13)).frame(width: 1000, height: 600))
        final class Front: NSWindow { override var isKeyWindow: Bool { true } }
        let window = Front(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        (window.isReleasedWhenClosed, window.contentView, window.alphaValue) = (false, host, 0)
        Self.windows.append(window)
        // SwiftUI only takes clicks in a window that is on. This one is far outside every screen, and clear.
        window.setFrameOrigin(CGPoint(x: -20000, y: -20000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .seconds(1))
        func click(_ x: Double, _ y: Double) async throws {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try #require(NSEvent.mouseEvent(with: kind, location: CGPoint(x: x, y: 600 - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
                try await Task.sleep(for: .milliseconds(40))
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        func press(_ key: Int, _ code: UInt16) async throws {
            let text = String(UnicodeScalar(key)!)
            window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)))
            try await Task.sleep(for: .milliseconds(200))
        }
        try await click(90, 150)
        #expect(opened == [files[0]])
        try await press(NSRightArrowFunctionKey, 124)
        try await press(13, 36)
        #expect(opened == [files[0], files[1]])
        try await press(127, 51)
        #expect(home.deleting.map(\.file) == [files[1]])
    }
    private static func files(copy name: String, to file: URL) throws { try FileManager.default.copyItem(at: picture(name), to: file) }

    static var windows: [NSWindow] = []
    func show(_ home: Home, _ width: Double, _ height: Double = 0) async throws -> NSView {
        let view = NSHostingView(rootView: HomeView(home: home)), size = CGSize(width: width, height: height > 0 ? height : width == 1100 ? 680 : width * 0.625)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        (window.isReleasedWhenClosed, window.contentView, window.appearance) = (false, view, NSAppearance(named: .darkAqua))
        Self.windows.append(window)
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(900))
        return view
    }

    /// States that need a hand: chosen projects, files held over the page, something taken off, and a list that takes long.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOME_SHOTS"] != nil)) func renderStates() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["HOME_SHOTS"]!), home = try await filled(15), cards = ProjectSort.edited.arrange(home.cards!, search: "")
        home.remove(home.works!.shown(nil)[3])
        for (name, page) in [("selection", AnyView(StudioHome(home: home, selection: [cards[1].file, cards[3].file]))), ("drop", AnyView(HomePage(home: home, dropping: true))), ("toast", AnyView(HomePage(home: home))), ("bones", AnyView(HomePage(home: Home(root: root))))] {
            for (theme, look) in [("", NSAppearance.Name.darkAqua), ("-light", .aqua)] {
                let view = NSHostingView(rootView: page.foregroundStyle(Theme.text).font(.system(size: 13)).background(Theme.panel).frame(width: 1034, height: 640))
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1034, height: 640), styleMask: .borderless, backing: .buffered, defer: false)
                (window.isReleasedWhenClosed, window.contentView, window.appearance) = (false, view, NSAppearance(named: look))
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(900))
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "state-\(name)\(theme).png"))
                window.close()
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOME_SHOTS"] != nil)) func render() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["HOME_SHOTS"]!)
        let settings = ["homePart", "homeWorkList", "homeList", "places"], before = settings.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(settings, before) { UserDefaults.standard.set(value, forKey: key) } }
        for (name, count, module, part, asList) in [("new", 0, Module.home, "", false), ("studio-new", 0, .studio, "", false), ("few", 4, .home, "", false), ("full", 15, .home, "", false), ("list", 15, .home, "", true), ("photo", 15, .home, "Photo", false), ("archive", 15, .home, "Archive", false),
                                                    ("studio", 15, .studio, "", false), ("studio-list", 15, .studio, "", true)] {
            try? files.removeItem(at: root)
            try files.createDirectory(at: store.folder, withIntermediateDirectories: true)
            let home = try await filled(count)
            home.module = module
            for (key, value) in zip(settings, [part, asList, asList] as [Any]) { UserDefaults.standard.set(value, forKey: key) }
            for width in [1100.0, 1300, 1700] {
                let view = try await show(home, width)
                for (theme, look) in [("", NSAppearance.Name.darkAqua), ("-light", .aqua)] where width != 1700 || theme == "" {
                    view.window?.appearance = NSAppearance(named: look)
                    view.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(200))
                    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "\(name)-\(Int(width))\(theme).png"))
                }
                view.window?.close()
            }
        }
    }
}
