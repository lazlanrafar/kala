import AVFoundation
import SwiftUI
import Testing
@testable import Kala

/// The pages of Archive, AI and Photo around their lists. What those do is tested with footage, suggestions and photos.
@Suite(.serialized) @MainActor
final class PagesTests {
    private let base: URL, footage: Footage, store: FootageStore
    private let design = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../designs/kala/img").standardizedFileURL

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "pages-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base.appending(path: "raw"), withIntermediateDirectories: true)
        footage = Footage(base.appending(path: "home"), download: FootageDownload(folder: base.appending(path: "none")))
        store = try footage.open()
    }
    deinit { try? FileManager.default.removeItem(at: base) }

    /// Looks installed, but holds no model.
    private func ready() throws -> FootageDownload {
        try FileManager.default.createDirectory(at: base.appending(path: "model"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: base.appending(path: "model/part.bin"))
        return FootageDownload(folder: base.appending(path: "model"), files: [.init(path: "part.bin", name: "part.bin", bytes: 5, sha256: "")])
    }
    private func put(_ name: String, _ text: String? = nil, day: Double = 0) throws {
        let url = base.appending(path: "raw/" + name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((text ?? name).utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1.7e9 + day * 86400)], ofItemAtPath: url.path)
    }
    private func scan(_ folder: String = "raw") throws {
        let place = try #require(Volume.of(base.appending(path: folder)))
        try FootageIndexer(store: store).scan(place.volume, place.path)
    }
    private func id(_ name: String) throws -> Int { try #require(try store.rows("SELECT id FROM file WHERE path LIKE ?", ["%/" + name]) { $0.int(0) }.first) }
    /// As if the file had been read: one moment that points in direction `axis`.
    private func read(_ name: String, axis: Int, at: Double = 1) throws {
        var file = try #require(try store.file(id(name)))
        var v = [Float16](repeating: 0.01, count: FootageModel.size)
        v[axis] = 1
        (file.hash, file.seconds, file.taken) = (name, 60, Date(timeIntervalSince1970: 1.6e9))
        let picture = try? Data(contentsOf: design.appending(path: ["dusk", "beach", "shore", "wave", "surf", "fall", "stream", "city", "garden", "rice", "rain", "street"][axis % 12] + ".jpg"))
        try store.learn(file, [.init(start: at - 1, end: at + 1, at: at, vector: v.withUnsafeBytes { Data($0) }, jpeg: picture)], [], model: store.model)
    }
    private func names(_ filter: FootageFilter = FootageFilter()) throws -> [String] { try store.search(filter, unread: true).map(\.file.name) }
    private func waiting() throws -> [String] { try store.rows("SELECT \(FootageStore.fields) FROM file f WHERE \(FootageStore.waiting) ORDER BY path", [store.model]) { FootageStore.file($0).name } }
    private func wait(_ done: () throws -> Bool) async throws { for _ in 0..<200 where try !done() { try await Task.sleep(for: .milliseconds(25)) } }

    // MARK: Files without a model

    @Test func filesAreListedAndFoundByNameBeforeTheyAreRead() async throws {
        for (i, name) in ["C0412.MP4", "DJI_0071.MP4", "Pantai/IMG_2207.MOV", "suara.wav", "rusak.mov"].enumerated() { try put(name, day: Double(i)) }
        try scan()
        try store.failed(id("rusak.mov"), "damaged")
        footage.refresh()
        // The newest first by the date of the file, and nothing counts as read.
        #expect(try names() == ["suara.wav", "IMG_2207.MOV", "DJI_0071.MP4", "C0412.MP4"])
        #expect(try waiting().count == 4 && footage.places.map(\.done) == [0] && store.search(FootageFilter()).isEmpty)
        #expect(try names(FootageFilter(words: "C0412")) == ["C0412.MP4"] && names(FootageFilter(words: "dji")) == ["DJI_0071.MP4"] && names(FootageFilter(words: "elephants")).isEmpty)
        #expect(try names(FootageFilter(words: "2207", kind: .video)) == ["IMG_2207.MOV"] && names(FootageFilter(kind: .audio)) == ["suara.wav"])
        #expect(try names(FootageFilter(without: "dji 0071")).count == 3 && names(FootageFilter(from: Date(timeIntervalSince1970: 1.7e9 + 1.5 * 86400))).count == 2)
        // What cannot be known of them leaves them out.
        for filter in [FootageFilter(speech: false), FootageFilter(kept: true), FootageFilter(kept: false), FootageFilter(lines: 1080), FootageFilter(single: true)] { #expect(try names(filter).isEmpty) }
        try footage.tag([id("C0412.MP4")], ["liburan"])
        #expect(try names(FootageFilter(tag: "liburan")) == ["C0412.MP4"] && names(FootageFilter(words: "liburan")) == ["C0412.MP4"])
        let hit = try #require(try await footage.find(FootageFilter(words: "C0412"), in: Project()).first)
        #expect(hit.unread && hit.range == Span(start: 0, end: 4) && hit.why == ["Name or tag"])
        // The agent asks for moments, and these have none.
        let editor = Editor(), answer = try #require(try await FootageTools.call("search_footage", ["words": "C0412"], editor, footage))
        #expect(!answer.text.contains("C0412.MP4"))
    }

    @Test func readFilesComeFirstInASearchByMeaning() throws {
        for i in 0..<70 { try put("a\(i).mov") }
        for name in ["pantai 1.mov", "pantai 2.mov"] { try put(name) }
        try scan()
        for i in 0..<70 { try read("a\(i).mov", axis: i % 5) }
        let beach: [Float] = (0..<FootageModel.size).map { $0 == 3 ? 1 : 0 }
        let hits = try store.search(FootageFilter(words: "pantai"), vectors: [beach], unread: true)
        #expect(hits.count == 62 && hits.prefix(60).allSatisfy { !$0.unread } && Set(hits.suffix(2).map(\.file.name)) == ["pantai 1.mov", "pantai 2.mov"])
        #expect(try store.search(FootageFilter(words: "pantai"), vectors: [beach]).count == 60 && store.search(FootageFilter(without: "mobil"), without: [beach], unread: true).count == 60)
    }

    @Test func aPictureAndFactsComeBeforeTheFileIsRead() async throws {
        try FileManager.default.copyItem(at: design.appending(path: "dusk.jpg"), to: base.appending(path: "raw/dusk.jpg"))
        try film(base.appending(path: "raw/film.mov"))
        try put("junk.mov")
        try scan()
        footage.refresh()
        let hits = Dictionary(uniqueKeysWithValues: try await footage.find(FootageFilter(), in: Project()).map { ($0.file.name, $0) })
        let start = ContinuousClock.now
        for name in ["dusk.jpg", "film.mov"] {
            let hit = try #require(hits[name]), made = await footage.picture(hit), data = try #require(made, "\(name)"), image = try #require(NSBitmapImageRep(data: data)), file = try #require(try store.file(hit.file.id))
            #expect(max(image.pixelsWide, image.pixelsHigh) <= 288 && file.width > 0 && file.height > 0 && file.taken > .distantPast)
        }
        print("TIMING two pictures of files that were not read: \(ContinuousClock.now - start)")
        let film = try #require(try store.file(id("film.mov")))
        #expect(film.width == 320 && film.fps == 24 && abs(film.seconds - 2) < 0.1 && film.profile != nil)
        let junk = await footage.picture(try #require(hits["junk.mov"]))
        #expect(junk == nil && footage.problem == nil)
        // Nobody has read them, and what is read later takes the place of the first look.
        #expect(try waiting().count == 3 && store.rows("SELECT count(*) FROM moment") { $0.int(0) } == [0] && store.rows("SELECT count(*) FROM glimpse") { $0.int(0) } == [2])
        #expect(try names(FootageFilter(rate: 20)) == ["film.mov"])
        try read("film.mov", axis: 1)
        #expect(try store.rows("SELECT count(*) FROM glimpse") { $0.int(0) } == [1] && waiting() == ["dusk.jpg", "junk.mov"])
        // The list on screen is older than the reading.
        let late = await footage.picture(try #require(hits["film.mov"]))
        #expect(late != nil)
        // Changed on disk: another look.
        try Data("other".utf8).write(to: base.appending(path: "raw/dusk.jpg"))
        try scan()
        #expect(try store.glimpse(id("dusk.jpg")) == .none)
        // While the video plays or an export runs, nothing is looked at.
        footage.exporting = { true }
        let photo = try #require(hits["dusk.jpg"]), waits = Task { await footage.picture(photo) }
        try await Task.sleep(for: .milliseconds(150))
        waits.cancel()
        let none = await waits.value
        #expect(try none == nil && store.glimpse(id("dusk.jpg")) == .none)
    }

    @Test func staysFastWithThousandsOfFiles() async throws {
        try store.run("INSERT INTO volume VALUES ('A', 'Drive')")
        try store.run("INSERT INTO folder VALUES ('A', 'raw')")
        let vector = [Float16](repeating: 0.03, count: FootageModel.size).withUnsafeBytes { Data($0) }
        try store.together { for i in 0..<4200 {
            try store.run("INSERT INTO file (volume, path, bytes, date, kind, done, model) VALUES ('A', ?, 1, ?, 'video', ?, ?)", "raw/C\(i).MP4", Double(i), i < 1000 ? 1 : 0, store.model)
            if i < 1000 { let file = store.lastID; for at in 0..<4 { try store.run("INSERT INTO moment (file, start, end, at, vector) VALUES (?, 0, 8, ?, ?)", file, Double(at * 8), vector) } }
        } }
        let clock = ContinuousClock(), all = try clock.measure { _ = try store.search(FootageFilter(), unread: true) }, name = try clock.measure { _ = try store.search(FootageFilter(words: "C4100"), unread: true) }
        let refresh = clock.measure { footage.refresh() }, reading = clock.measure { footage.refresh(reading: true) }, drives = clock.measure { _ = Volume.connected() }
        print("TIMING 4200 files, 1000 of them read: newest \(all), by name \(name), state of the page \(refresh), after each file that is read \(reading), drives \(drives)")
        #expect(all < .seconds(1) && name < .seconds(1) && refresh < .seconds(1))
        #expect(try names(FootageFilter(words: "C4100")) == ["C4100.MP4"])
    }

    private func film(_ url: URL) throws {
        let p = Process()
        (p.executableURL, p.arguments) = (URL(filePath: "/opt/homebrew/bin/ffmpeg"), ["-v", "error", "-f", "lavfi", "-i", "testsrc=s=320x180:r=24:d=2", "-pix_fmt", "yuv420p", url.path])
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    // MARK: Archive

    @Test func foldersTellHowTheyAreAndWhatToDo() async throws {
        for i in 0..<6 { try put("f\(i)/a\(i).mov") }
        try scan("raw/f0")
        footage.refresh()
        #expect(footage.front.shown.map(\.name) == ["f0"] && footage.front.rest.isEmpty)
        try scan("raw/f1")
        footage.refresh()
        #expect(footage.front.shown.map(\.name) == ["f0", "f1"] && footage.front.rest.isEmpty)
        for i in 2..<5 { try scan("raw/f\(i)") }
        for i in 0..<4 { try read("a\(i).mov", axis: i) }
        try store.run("INSERT INTO volume VALUES ('B', 'Arsip SSD')")
        try store.run("INSERT INTO folder VALUES ('B', '')")
        let model = try ready(), footage = Footage(base.appending(path: "home"), download: model)
        footage.exporting = { true }
        defer { UserDefaults.standard.removeObject(forKey: "footagePaused") }
        footage.refresh()
        // Those that need someone come first: the drive that is away, and the one that waits to be read.
        #expect(Set(footage.front.shown.map(\.name)) == ["Arsip SSD", "f4"] && footage.front.rest.map(\.name) == ["f0", "f1", "f2", "f3"])
        footage.filter.folder = footage.places.first { $0.name == "f2" }?.id
        #expect(footage.front.shown.contains { $0.name == "f2" } && footage.front.shown.count == 2 && footage.title == "Newest in f2")

        func standing(_ name: String) throws -> Footage.Standing { footage.standing(try #require(footage.places.first { $0.name == name })) }
        #expect(try standing("Arsip SSD") == .init(warning: "Not connected", text: "Search still works"))
        #expect(try standing("f0") == .init(text: "1 file read") && standing("f4") == .init(text: "0 of 1 file read", step: .go))
        footage.take(.go)
        try await wait { footage.now != nil }
        #expect(try standing("f4").step == .pause)
        footage.take(.pause)
        #expect(footage.paused)
        try await wait { footage.now == nil }
        #expect(try standing("f4").step == .go)
        // Paused from before: one press goes on.
        footage.take(.go)
        #expect(!footage.paused)
        footage.paused = true
        // Without a model the step stands below the row, once.
        self.footage.refresh()
        #expect(self.footage.standing(try #require(self.footage.places.first { $0.name == "f4" })) == .init(text: "1 file, found by name"))
        try store.run("INSERT OR REPLACE INTO support VALUES (?, 1, 0, 'damaged')", id("a0.mov"))
        footage.refresh()
        #expect(try standing("f0") == .init(warning: "1 damaged support file", text: "1 file read", step: .look))
    }

    @Test func ideasComeFromTheLibrary() throws {
        footage.refresh()
        #expect(footage.tries.isEmpty, "nothing to find without footage")
        for name in ["a.mov", "b.mov"] { try put(name) }
        try scan()
        footage.refresh()
        #expect(footage.tries.isEmpty, "a sentence finds nothing without the model")
        try read("a.mov", axis: 1)
        let other = Footage(base.appending(path: "home"), download: try ready())
        other.refresh()
        #expect(other.tries.map(\.name) == ["sunset at the beach", "waves from above", "rain on a window", "rice fields"])
        for tag in ["ombak", "pantai", "kota", "a", "b", "c"] { for name in ["a.mov", "b.mov"].prefix(tag == "pantai" ? 2 : 1) { try store.run("INSERT INTO tag VALUES (?, ?)", id(name), tag) } }
        try store.save("Terbaik", FootageFilter(kind: .video, kept: true))
        footage.refresh()
        #expect(footage.tries.map(\.name) == ["pantai", "a", "b", "c", "Terbaik"], "the tag that is used most comes first")
        footage.show(footage.tries[4].filter)
        #expect(footage.filter.kept == true && footage.narrowed && footage.title == "Kept Moments")
    }

    @Test func saysWhyNothingIsShown() async throws {
        defer { UserDefaults.standard.removeObject(forKey: "footagePaused") }
        for name in ["a.mov", "b.mov"] { try put(name) }
        try FileManager.default.createDirectory(at: base.appending(path: "leer"), withIntermediateDirectories: true)
        try scan("leer")
        footage.refresh()
        #expect(footage.nothing.cure == .look)
        try scan()
        footage.refresh()
        #expect(footage.nothing.cure == .download)
        footage.filter = FootageFilter(words: "gajah", kept: true)
        #expect(footage.nothing.cure == .all && footage.nothing.text.contains("Kept Only"))
        footage.apply(.all)
        #expect(footage.filter == FootageFilter(words: "gajah"))
        footage.filter.kept = true
        footage.filter.words = ""
        #expect(footage.nothing.title == "Nothing kept yet")
        footage.filter = FootageFilter(words: "gajah", kind: .audio, folder: footage.places[0].id)
        #expect(footage.nothing.cure == .clear)
        footage.apply(.clear)
        #expect(footage.filter == FootageFilter(words: "gajah"))
        let other = Footage(base.appending(path: "home"), download: try ready())
        other.refresh()
        other.filter.words = "gajah"
        #expect(other.nothing.cure == .go && other.nothing.text.hasPrefix("2 files are not read yet"))
        footage.findDuplicates()
        try await wait { footage.groups != nil }
        #expect(footage.title == "Duplicates" && footage.nothing.title == "No duplicates found")
        footage.apply(.moments)
        try await wait { footage.groups == nil }
        #expect(footage.groups == nil && footage.searched)
    }

    /// From Home and from the search: with words, and with the cursor in the field.
    @Test func thePageOpensAsAsked() async throws {
        try put("a.mov")
        try scan()
        footage.wantsSearch = true
        footage.filter = FootageFilter(words: "a.mov")
        let window = show(ArchiveHome(footage: footage), 1034, 700)
        try await wait { !footage.wantsSearch && footage.hits.count == 1 && window.firstResponder is NSText }
        #expect(!footage.wantsSearch && footage.hits.map(\.file.name) == ["a.mov"] && window.firstResponder is NSText)
    }

    @Test func aMomentGoesIntoAProject() async throws {
        try put("a.mov")
        try scan()
        try read("a.mov", axis: 1)
        let hit = try #require(try store.search(FootageFilter()).first)
        func card(_ name: String, _ day: Double, _ problem: String? = nil) -> ProjectCard { ProjectCard(file: base.appending(path: name + ".json"), name: name, edited: Date(timeIntervalSince1970: day), problem: problem) }
        let projects = MomentView.recent([card("1", 1), card("2", 2), card("broken", 9, "x"), card("3", 3), card("4", 4), card("5", 5), card("6", 6)])
        #expect(projects.map(\.name) == ["6", "5", "4", "3", "2"])
        var used: [(FootageHit, URL?)] = []
        let app = AppActions(open: { _ in }, create: {}, makeVideo: { _, _ in }, use: { used.append(($0, $1)) }, go: { _ in }, search: {}, show: { _ in })
        let menu = NSHostingMenu(rootView: ProjectChoices(projects: projects) { app.use(hit, $0) })
        menu.update()
        let items = menu.items.filter { !$0.isSeparatorItem }
        #expect(items.map(\.title) == ["6", "5", "4", "3", "2", "New Project"] && items[0].subtitle == "Last used" && items[1].subtitle == nil)
        for item in [items[1], items[5]] { menu.performActionForItem(at: menu.index(of: item)) }
        #expect(used.map(\.1) == [projects[1].file, nil] && used.allSatisfy { $0.0 == hit })
    }

    // MARK: AI

    @Test func acceptsWhatIsInSight() throws {
        for i in 0..<11 { try put("s\(i).mov", day: Double(i)) }
        try scan()
        for i in 0..<11 { try read("s\(i).mov", axis: i); for tag in ["pantai", "ombak"] { try store.run("INSERT INTO suggestion VALUES (?, ?, ?)", id("s\(i).mov"), tag, tag == "pantai" ? 2 : 1) } }
        let intake = footage.intake
        footage.refresh()
        #expect(intake.items.count == 11 && intake.shown.count == 8 && intake.last == nil)
        intake.decide(Set(intake.shown.map(\.id)), accept: true)
        #expect(intake.items.count == 3 && intake.shown.count == 3 && intake.last == "Tagged 8 files")
        intake.decide([intake.items[0].id], only: "ombak", accept: false)
        #expect(intake.last == "Turned down “ombak”. It will not come back." && intake.items[0].tags == ["pantai"])
        // ⌘Z, on the page and as a key.
        let window = show(AIHome(footage: footage), 1034, 640)
        window.contentView?.layoutSubtreeIfNeeded()
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6))
        #expect(window.performKeyEquivalent(with: key) && intake.items[0].tags.count == 2 && intake.last == "Tagged 8 files")
        intake.undo()
        #expect(intake.items.count == 11 && !intake.canUndo)
        intake.showsAll = true
        #expect(intake.shown.count == 11)
    }

    // MARK: Photo

    @Test func aFolderOfPhotosShowsItsBest() throws {
        let photos = PhotoStore(root: base.appending(path: "photos")), folder = base.appending(path: "Ubud")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["rice", "temple", "field", "dusk", "city"] { try FileManager.default.copyItem(at: design.appending(path: name + ".jpg"), to: folder.appending(path: name + ".jpg")) }
        photos.remember(folder)
        let entry = try #require(photos.recent().first)
        var look = PhotoFolderLook(entry, photos)
        #expect(look.here && look.photos.map(\.photo.name) == ["city.jpg", "dusk.jpg", "field.jpg"] && look.state.text == "No edits yet" && look.date == nil)
        let opened = try photos.open(folder)
        func photo(_ name: String) -> Photo { opened.photos.first { $0.name == name + ".jpg" }! }
        func record(_ name: String, _ change: (inout PhotoRecord) -> Void) -> PhotoRecord { var r = PhotoRecord(name: name + ".jpg", bytes: photo(name).bytes); change(&r); return r }
        try photos.write([photo("temple"): record("temple") { $0.edit.exposure = 1 }, photo("rice"): record("rice") { $0.flag = .pick }, photo("city"): record("city") { $0.flag = .reject }], others: [], in: folder)
        look = PhotoFolderLook(entry, photos)
        #expect(look.photos.map(\.photo.name) == ["temple.jpg", "rice.jpg", "dusk.jpg"] && look.photos[0].record?.edit.exposure == 1 && look.state.text == "1 edited" && look.date != nil)
        try FileManager.default.removeItem(at: folder)
        #expect(PhotoFolderLook(entry, photos).state == WorkState(kind: .warn, text: "Not found"))
    }

    // MARK: Pictures

    @discardableResult
    private func show(_ view: some View, _ width: Double, _ height: Double, light: Bool = false) -> NSWindow {
        let host = NSHostingView(rootView: view.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.panel).foregroundStyle(Theme.text).font(.system(size: 13)).tint(Theme.accent))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        (window.appearance, window.isReleasedWhenClosed, window.contentView) = (NSAppearance(named: light ? .aqua : .darkAqua), false, host)
        WindowTests.windows.append(window)
        return window
    }

    /// Both themes, at the smallest window, a usual one and a wide one, without the sidebar.
    private func shots(_ name: String, sizes: [(Double, Double)] = [(1034, 640), (1234, 780), (1634, 960)], then: () async throws -> Void = {}, _ view: () -> some View) async throws {
        for (width, height) in sizes {
            for light in [false, true] {
                let window = show(view(), width, height, light: light)
                try await Task.sleep(for: .milliseconds(900))
                try await then()
                try await Task.sleep(for: .milliseconds(300))
                try WindowTests().save(window.contentView!, "\(name)-\(Int(width))\(light ? "-light" : "")")
                window.contentView = nil
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func renderArchive() async throws {
        defer { UserDefaults.standard.removeObject(forKey: "footagePaused") }
        let one = [(1234.0, 780.0)]
        try await shots("archive-empty") { ArchiveHome(footage: self.footage) }
        for i in 0..<14 { try put("Bali 2026/C04\(10 + i).MP4", day: Double(i)) }
        try scan("raw/Bali 2026")
        for i in 0..<14 { try store.glanced(store.file(id("C04\(10 + i).MP4"))!, i % 5 == 4 ? nil : Data(contentsOf: design.appending(path: ["dusk", "beach", "shore", "wave", "surf"][i % 5] + ".jpg"))) }
        try await shots("archive-names", sizes: one) { ArchiveHome(footage: self.footage) }
        for i in 0..<12 { try read("C04\(10 + i).MP4", axis: i, at: Double(7 + i * 9)) }
        for name in ["pantai", "ombak", "drone", "liburan keluarga"] { try store.run("INSERT INTO tag VALUES (?, ?)", id("C0413.MP4"), name) }
        try store.run("INSERT INTO volume VALUES ('B', 'Arsip SSD')")
        try store.run("INSERT INTO folder VALUES ('B', '')")
        try store.run("INSERT INTO file (volume, path, bytes, date, hash, kind, done, model, taken) VALUES ('B', 'Lombok/C0290.MP4', 1, 0, 'x', 'video', 1, ?, 1.65e9)", store.model)
        try store.run("INSERT INTO moment (file, start, end, at) SELECT id, 0, 9, 9 FROM file WHERE volume = 'B'")
        try store.run("INSERT INTO picture VALUES (?, ?)", store.lastID, Data(contentsOf: design.appending(path: "fall.jpg")))
        try store.save("Terbaik 2026", FootageFilter(kept: true))
        for (i, hit) in try store.search(FootageFilter()).filter({ $0.file.volume != "B" }).prefix(3).enumerated() { try store.mark(hit, i != 1) }
        let footage = Footage(base.appending(path: "home"), download: try ready())
        footage.paused = true
        try await shots("archive-results") { ArchiveHome(footage: footage) }
        footage.filter = FootageFilter(words: "ombak", folder: nil)
        self.footage.filter.words = "ombak"
        try await shots("archive-words", sizes: one) { ArchiveHome(footage: self.footage) }
        self.footage.filter.words = "gajah"
        try await shots("archive-nothing", sizes: one) { ArchiveHome(footage: self.footage) }
        footage.filter = FootageFilter(kept: true)
        try await shots("archive-kept", sizes: one) { ArchiveHome(footage: footage) }
        footage.filter = FootageFilter()
        for i in 0..<4 { try put("Folder \(i)/x\(i).mov"); try scan("raw/Folder \(i)") }
        try await shots("archive-many", then: { footage.findDuplicates() }) { ArchiveHome(footage: footage) }
        try await shots("archive-filters", sizes: [(360, 470)]) { FootageFilters(footage: footage, inProject: false) }
        let hits = try store.search(FootageFilter()), projects = [ProjectCard(file: base.appending(path: "a.json"), name: "Senang di pantai")]
        footage.refresh()
        try await shots("moment-here", sizes: [(640, 600)]) { MomentView(editor: nil, footage: footage, hit: hits.first { $0.file.name == "C0413.MP4" }!, projects: projects) }
        try await shots("moment-away", sizes: [(640, 600)]) { MomentView(editor: nil, footage: footage, hit: hits.first { $0.file.volume == "B" }!, projects: projects) }
        try await shots("moment-in-editor", sizes: [(488, 480)]) { MomentView(editor: Editor(), footage: footage, hit: hits.first { $0.file.name == "C0413.MP4" }!) }
        try await shots("footage-in-editor", sizes: [(460, 560)]) { FootagePanel(editor: Editor(), footage: footage) { SideButton(name: "Footage", active: true) {} } }
        try await shots("footage-in-editor-names", sizes: [(460, 560)]) { FootagePanel(editor: Editor(), footage: self.footage) { SideButton(name: "Footage", active: true) {} } }
        let files = try store.rows("SELECT \(FootageStore.fields) FROM file f WHERE volume <> 'B'") { FootageStore.file($0) }
        try await shots("tidy", sizes: [(680, 600)]) { TidyView(editor: nil, footage: footage, request: .init(files: files, root: "raw")) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func renderAI() async throws {
        let one = [(1234.0, 780.0)]
        let footage = Footage(base.appending(path: "home"), download: try ready())
        footage.exporting = { true }
        try await shots("ai-empty", sizes: one) { AIHome(footage: footage) }
        for i in 0..<12 { try put("C04\(10 + i).MP4", day: Double(i)) }
        try scan()
        for i in 0..<12 {
            try read("C04\(10 + i).MP4", axis: i)
            for (n, tag) in ["laut", "ombak", "matahari terbenam", "bawah laut", "kolam renang"].prefix(i % 5 + 1).enumerated() { try store.run("INSERT INTO suggestion VALUES (?, ?, ?)", id("C04\(10 + i).MP4"), tag, 9 - n) }
        }
        try store.run("INSERT INTO flaw VALUES (?, 'blurred', NULL)", id("C0412.MP4"))
        try store.run("INSERT INTO flaw VALUES (?, 'twin', ?)", id("C0413.MP4"), id("C0415.MP4"))
        try Suggester(store: store).save(TagWord.standard)
        footage.suggests = false
        defer { UserDefaults.standard.removeObject(forKey: "footageSuggests") }
        try await shots("ai-suggestions") { AIHome(footage: footage) }
        try await shots("ai-tall", sizes: [(1034, 1300), (1634, 1300)]) { AIHome(footage: footage) }
        for part in [Intake.Part.marked, .words, .about] {
            footage.intake.part = part
            try await shots("ai-\(part)", sizes: part == .marked ? [(1034, 640)] : one) { AIHome(footage: footage) }
        }
        try await shots("ai-sheet", sizes: [(900, 620)]) { SuggestionSheet(footage: footage) }
        footage.intake.part = .tags
        footage.suggests = true
        footage.intake.showsAll = true
        footage.intake.decide(Set(footage.intake.items.map(\.id)), accept: true)
        try await shots("ai-decided") { AIHome(footage: footage) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func renderPhoto() async throws {
        defer { UserDefaults.standard.removeObject(forKey: "photoLooksTipClosed") }
        let photos = PhotoStore(root: base.appending(path: "photos"))
        try await shots("photo-start") { PhotoHome(desk: PhotoDesk(photos)) }
        let sets = ["Kafe, menu baru": ["coffee", "rain", "street", "city"], "Canggu": ["surf", "shore", "wave", "beach", "dusk"], "Ubud, 28 December": ["rice", "temple", "garden", "field", "fall", "stream", "beach", "dusk"]]
        for (name, pictures) in sets.sorted(by: { $0.key < $1.key }) {
            try FileManager.default.createDirectory(at: base.appending(path: name), withIntermediateDirectories: true)
            for (i, picture) in pictures.enumerated() { try FileManager.default.copyItem(at: design.appending(path: picture + ".jpg"), to: base.appending(path: name + "/DSC0\(2140 + i * 3).jpg")) }
            photos.remember(base.appending(path: name))
        }
        try FileManager.default.createDirectory(at: base.appending(path: "Weg"), withIntermediateDirectories: true)
        photos.remember(base.appending(path: "Weg"))
        try FileManager.default.removeItem(at: base.appending(path: "Weg"))
        let desk = PhotoDesk(photos)
        desk.pressed = { false }
        desk.open(base.appending(path: "Ubud, 28 December"))
        try await wait { !desk.photos.isEmpty }
        for i in [0, 3] { desk.select(desk.photos[i]); desk.flag(.pick) }
        desk.select(desk.photos[1])
        desk.rate(4)
        desk.change("Look") { $0.exposure = 0.4; $0.look = .amber }
        #expect(desk.saveNow())
        try await shots("photo-folders") { PhotoHome(desk: PhotoDesk(photos)) }
        try await shots("photo-open") { PhotoHome(desk: desk) }
        desk.copy()
        desk.selectAll()
        desk.stars = 0
        try await shots("photo-paste", sizes: [(1034, 640)]) { PhotoHome(desk: desk) }
        desk.mark = .edited
        #expect(desk.shown.count == 1)
        desk.mark = .all
        desk.select(desk.photos[1])
        desk.large = true
        try await shots("photo-editor", sizes: [(1034, 640), (1234, 780)]) { PhotoHome(desk: desk) }
        try await shots("photo-export", sizes: [(440, 330)]) { PhotoExportPanel(count: 12) { _ in } }
    }
}
