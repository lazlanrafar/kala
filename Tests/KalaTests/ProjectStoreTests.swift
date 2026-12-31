import AppKit
import SwiftUI
import Testing
@testable import Kala

@MainActor
final class ProjectStoreTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString)")
    let bin: URL
    let store: ProjectStore
    let files = FileManager.default

    init() throws {
        let bin = root.appending(path: "bin")
        self.bin = bin
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        store = ProjectStore(folder: root.appending(path: "projects")) {
            try FileManager.default.moveItem(at: $0, to: bin.appending(path: $0.lastPathComponent))
        }
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func add(_ name: String, _ text: String? = "hello", seconds: Int = 2) throws -> URL {
        var p = Project(name: name)
        if let text { p.place(Clip(text: TextStyle(string: text), start: 0, duration: seconds * 30), on: nil) }
        try files.createDirectory(at: store.folder, withIntermediateDirectories: true)
        let file = store.folder.appending(path: UUID().uuidString + ".json")
        try JSONEncoder().encode(p).write(to: file)
        return file
    }
    func names() throws -> [String] { try store.list().map(\.name).sorted() }

    @Test func createsWithFreeNames() throws {
        #expect(try store.list().isEmpty)
        let day = DateComponents(calendar: .current, year: 2026, month: 4, day: 14).date!
        let made = try (0..<3).map { _ in try store.create(on: day) }
        #expect(Set(made).count == 3)
        #expect(try names() == ["0414", "0414 (1)", "0414 (2)"])
        try store.rename(made[0], to: "Bali")
        let again = try store.create(on: day)
        #expect(again != made[0] && store.card(again).name == "0414", "a free name never reuses a taken file")
        #expect(store.card(made[0]).name == "Bali")
    }

    @Test func aNewProjectHasNoVersionsOfADeletedOne() throws {
        let first = try store.create(), e = Editor(file: first)
        for name in ["one", "two"] {
            e.edit { $0.name = name }
            e.saveNow()
        }
        e.close()
        #expect(!Version.all(of: first).isEmpty)
        try store.delete(first)
        #expect(Version.all(of: try store.create()).isEmpty)
    }

    @Test func oneCopyOfTheAppAtATime() {
        #expect(store.claim())
        #expect(!store.claim(), "a second copy")
        #expect(ProjectStore(folder: root.appending(path: "other")).claim())
    }

    @Test func listSortAndSearch() throws {
        let a = try add("alpha", seconds: 5), b = try add("Beta 10", seconds: 90), c = try add("beta 2", String(repeating: "long ", count: 200))
        for (i, file) in [b, c, a].enumerated() { try store.setDate(Date(timeIntervalSince1970: Double(i)), file) }
        let cards = try store.list()
        func order(_ sort: ProjectSort, _ search: String = "") -> [String] { sort.arrange(cards, search: search).map(\.name) }
        #expect(order(.edited) == ["alpha", "beta 2", "Beta 10"])
        #expect(order(.name) == ["alpha", "beta 2", "Beta 10"])
        #expect(order(.duration) == ["Beta 10", "alpha", "beta 2"])
        #expect(order(.size).first == "beta 2")
        #expect(order(.name, "BETA") == ["beta 2", "Beta 10"])
        #expect(cards.first { $0.file == b }?.seconds == 90)
    }

    @Test func renameKeepsEverythingElse() throws {
        let file = try add("old")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        json["fromTheFuture"] = 7
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let before = try store.read(file), date = Date(timeIntervalSince1970: 1000)
        try store.setDate(date, file)
        try store.rename(file, to: "  new / name ")
        try store.rename(file, to: "   ")
        var after = try store.read(file)
        #expect(after.name == "new / name" && store.card(file).edited == date)
        after.name = before.name
        #expect(after == before)
        #expect((try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any])["fromTheFuture"] as? Int == 7)
    }

    @Test func duplicateAndTrash() throws {
        let file = try add("film")
        try Data("cover".utf8).write(to: ProjectStore.cover(file))
        let copy = try store.duplicate(file)
        try store.duplicate(file)
        #expect(try names() == ["film", "film copy", "film copy (1)"])
        #expect(try store.read(copy).tracks == store.read(file).tracks && store.card(copy).coverDate != nil)
        try store.delete(file)
        #expect(try names() == ["film copy", "film copy (1)"])
        #expect(try files.contentsOfDirectory(atPath: bin.path).count == 2, "project and cover")
        #expect(throws: (any Error).self) { try self.store.delete(file) }
    }

    @Test func brokenFilesShowAndStay() async throws {
        try add("fine")
        let file = store.folder.appending(path: "broken.json"), junk = Data("{\"name\": 3".utf8)
        try junk.write(to: file)
        let card = try #require(try store.list().first { $0.file == file })
        #expect(card.problem != nil && card.name == "broken")
        #expect(throws: (any Error).self) { try self.store.rename(file, to: "x") }
        #expect(try await store.refreshCover(card) == false)
        #expect(try Data(contentsOf: file) == junk)
        #expect(try store.list().count == 2)
        // Readable, but without the main track that everything counts on.
        try Data(#"{"name":"x","tracks":[]}"#.utf8).write(to: file)
        let project = try store.read(file)
        #expect(project.tracks[project.mainIndex].clips.isEmpty)
    }

    @Test func adoptsTheFirstVersionOnce() throws {
        let old = root.appending(path: "project.json"), project = Project(name: "a/b")
        try store.adopt(old)
        try JSONEncoder().encode(project).write(to: old)
        try files.createDirectory(at: store.folder, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: store.folder.appending(path: "a-b.json"))
        try store.adopt(old)
        #expect(!files.fileExists(atPath: old.path))
        #expect(try store.read(store.folder.appending(path: "a-b (1).json")) == project)
        #expect(try Data(contentsOf: store.folder.appending(path: "a-b.json")) == Data("mine".utf8))

        // A file where the folder should be makes the move fail.
        let blocked = ProjectStore(folder: root.appending(path: "blocked"))
        try Data().write(to: blocked.folder)
        try JSONEncoder().encode(project).write(to: old)
        #expect(throws: (any Error).self) { try blocked.adopt(old) }
        #expect(try JSONDecoder().decode(Project.self, from: Data(contentsOf: old)) == project)
    }

    @Test func coverFollowsTheProject() async throws {
        let file = try add("cover", "HELLO")
        #expect(try await store.refreshCover(store.card(file)))
        #expect(NSImage(contentsOf: ProjectStore.cover(file))?.size.width == 960)
        #expect(try await store.refreshCover(store.card(file)) == false, "up to date")
        let small = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 270, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try #require(small.representation(using: .jpeg, properties: [:])).write(to: ProjectStore.cover(file))
        #expect(try await store.refreshCover(store.card(file)), "a cover of an earlier version is drawn again")
        #expect(NSImage(contentsOf: ProjectStore.cover(file))?.size.width == 960)
        try JSONEncoder().encode(Project(name: "cover")).write(to: file)
        try store.setDate(.now + 5, file)
        #expect(try await store.refreshCover(store.card(file)))
        #expect(store.card(file).coverDate == nil, "an emptied project loses its cover")
    }

    /// The first picture that is bright and shows something, else the brightest of those tried.
    @Test func coverIsNotTheDarkStart() async throws {
        func cover(_ name: String, _ filter: String) async throws -> (light: Double, detail: Double, color: NSColor) {
            let video = root.appending(path: name + ".mp4"), ffmpeg = Process()
            ffmpeg.executableURL = URL(filePath: "/opt/homebrew/bin/ffmpeg")
            ffmpeg.arguments = ["-v", "error", "-f", "lavfi", "-i", filter, "-pix_fmt", "yuv420p", video.path]
            try ffmpeg.run()
            ffmpeg.waitUntilExit()
            var p = Project(name: name, media: [Media(url: video, kind: .video, seconds: 10, fps: 30, width: 320, height: 180)])
            p.place(Clip(mediaID: p.media[0].id, duration: 300), on: p.tracks[0].id)
            try files.createDirectory(at: store.folder, withIntermediateDirectories: true)
            let file = store.folder.appending(path: name + ".json")
            try JSONEncoder().encode(p).write(to: file)
            // A cover from before, as dark as they were. Only a newer project gets another one.
            try Data("dark".utf8).write(to: ProjectStore.cover(file))
            try store.setDate(.now + 5, ProjectStore.cover(file))
            #expect(try await store.refreshCover(store.card(file)) == false)
            try store.setDate(.now + 10, file)
            #expect(try await store.refreshCover(store.card(file)))
            let image = try #require(NSBitmapImageRep(data: Data(contentsOf: ProjectStore.cover(file)))), look = ProjectStore.look(image.cgImage!)
            return (look.light, look.detail, image.colorAt(x: 240, y: 135)!)
        }
        let size = "s=320x180:r=30:d=10"
        // Dark until 2 s: the frame at 10% is black, the one at 25% is fine.
        let fade = try await cover("fade", "testsrc2=\(size),fade=in:st=1.5:d=0.5")
        #expect(fade.light > 0.3 && fade.detail > 0.1, "\(fade)")
        // Never more than plain colours: grey from 4 s is the brightest.
        let night = try await cover("night", "color=0x101010:\(size),drawbox=color=0x707070:t=fill:enable='between(t,4,6)'")
        #expect(night.light > 0.35 && night.detail < 0.01, "\(night)")
    }

    @Test func twoHundredProjectsListQuickly() throws {
        var p = Project(name: "big")
        for i in 0..<100 { p.place(Clip(text: TextStyle(string: "\(i)"), start: i * 30, duration: 30), on: nil) }
        try files.createDirectory(at: store.folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(p)
        for i in 0..<200 { try data.write(to: store.folder.appending(path: "\(i).json")) }
        var count = 0
        let time = try ContinuousClock().measure { count = try store.list().count }
        #expect(count == 200)
        print("TIMING list of 200 projects with 100 clips, \(data.count / 1000) kB each: \(time)")
        #expect(time < .seconds(5))
    }

    @Test func pagesRender() async throws {
        let folder = ProcessInfo.processInfo.environment["HOME_SHOTS"].map { URL(filePath: $0) } ?? root
        for (name, count, module) in [("home", 0, Module.home), ("empty", 0, .studio), ("full", 9, .studio), ("photo", 0, .photo), ("archive", 0, .archive), ("ai", 0, .ai), ("guide", 0, .guide)] {
            let home = Home(root: root.appending(path: name))
            home.module = module
            if count > 0 {
                try files.createDirectory(at: home.store.folder, withIntermediateDirectories: true)
                for i in 0..<count {
                    var p = Project(name: ["Senang di pantai", "Jakarta malam", "0414", "0414 (1)"][i % 4] + (i > 3 ? " \(i)" : ""), ratio: i % 3 == 2 ? .vertical : .wide)
                    p.place(Clip(text: TextStyle(string: "act \(i + 1)", font: "BradleyHandITCTT-Bold", size: 300, color: "#F2D64B"), duration: 400 * (i + 1)), on: nil)
                    if i != 4 { try JSONEncoder().encode(p).write(to: home.store.folder.appending(path: "\(i).json")) }
                }
                try Data("junk".utf8).write(to: home.store.folder.appending(path: "Rusak.json"))
            }
            await home.reload()
            for _ in 0..<300 where home.cards!.contains(where: { $0.problem == nil && $0.coverDate == nil }) { try await Task.sleep(for: .milliseconds(20)) }
            #expect(home.cards?.count == count && home.alert == nil)
            let view = NSHostingView(rootView: HomeView(home: home))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1300, height: 820), styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            for (theme, look) in [("", NSAppearance.Name.darkAqua), ("-light", .aqua)] {
                window.appearance = NSAppearance(named: look)
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(400))
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: folder.appending(path: "home-\(name)\(theme).png"))
            }
        }
    }
}
