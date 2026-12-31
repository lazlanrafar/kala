import AppKit
import SwiftUI
import Testing
@testable import Kala

/// The guide, the search over all of Kala, and the ways into a feature.
@MainActor
struct GuideTests {
    let draw = WindowTests()

    /// A view drawn off screen, in one of the themes.
    func shot(_ view: some View, _ size: CGSize, light: Bool = false, wait: Int = 150) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).foregroundStyle(Theme.text).font(.system(size: 13)).tint(Theme.accent))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        (window.isReleasedWhenClosed, window.contentView) = (false, host)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(wait))
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }
    func colors(_ image: NSBitmapImageRep) -> Set<Int> {
        var found: Set<Int> = []
        for x in stride(from: 0, to: image.pixelsWide, by: 3) { for y in stride(from: 0, to: image.pixelsHigh, by: 3) {
            var c = [0, 0, 0, 0]
            image.getPixel(&c, atX: x, y: y)
            found.insert(c[0] / 8 * 65536 + c[1] / 8 * 256 + c[2] / 8)
        } }
        return found
    }
    func render(_ image: NSBitmapImageRep, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["KALA_RENDER"] else { return }
        try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: name + ".png"))
    }

    // MARK: Features

    @Test func everyFeatureHasAPicture() async throws {
        #expect(Feature.all.count == 19 && Set(Feature.all.map(\.id)).count == 19)
        // What is on photos looks the same in both themes, apart from its own parts.
        let photos: Set = ["photos", "captions", "noise", "color", "tags", "split"]
        for feature in Feature.all {
            for size in [CGSize(width: 58, height: 34), CGSize(width: 260, height: 100), CGSize(width: 520, height: 330)] {
                let dark = try await shot(FeatureDemo(id: feature.id), size, wait: 0), light = try await shot(FeatureDemo(id: feature.id), size, light: true, wait: 0)
                #expect(colors(dark).count > 2 && colors(light).count > 2, "\(feature.id) at \(size) is empty")
                if !photos.contains(feature.id) { #expect(colors(dark) != colors(light), "\(feature.id) at \(size) is the same in both themes") }
            }
        }
        let time = ContinuousClock().measure { for look in [Pictures.Look.plain, .dull, .warm] { for name in ["dusk", "rice", "shore", "street", "city", "wave"] { _ = Pictures.image(name, side: 150, look) } } }
        print("TIMING 18 small pictures: \(time)")
        for name in ["beach", "city", "coffee", "dusk", "field", "garden", "rice", "shore", "street", "surf", "temple", "wave"] {
            #expect(Pictures.image(name, side: 100)?.width == 520)
            #expect((Pictures.image(name, side: 500)?.width ?? 0) > 600)
        }
    }

    @Test func wordsFindAFeature() {
        func found(_ text: String) -> [String] { Feature.matching(text).map(\.id) }
        #expect(found("suara bersih") == ["voice"])
        #expect(found("noise") == ["voice", "noise"])
        #expect(found("subtitle") == ["captions"])
        #expect(found("  Bersih SUARA ") == ["voice"], "in any order and case")
        #expect(found("clean voice").first == "voice" && found("warna") == ["color"])
        #expect(found("qwertz").isEmpty)
        #expect(found("").count == Feature.all.count)
    }

    // MARK: Search

    func card(_ name: String, _ hours: Double, problem: String? = nil) -> ProjectCard { ProjectCard(file: URL(filePath: "/tmp/\(name).json"), name: name, edited: .now - hours * 3600, problem: problem) }

    @Test func groupsOfTheSearch() {
        let cards = [card("Senang di pantai", 3), card("Kopi pagi", 1), card("Ubud", 30), card("Rusak", 0, problem: "no")]
        let folders: [(PhotoStore.Recent, Date?)] = [(.init(path: "/tmp/Ubud, 28 December"), .now - 7200), (.init(path: "/tmp/Canggu"), nil)]
        func names(_ text: String) -> [String] { Find.groups(text, cards, folders).map(\.name) }
        func ids(_ text: String, _ group: Int) -> [String] { Find.groups(text, cards, folders)[group].finds.map { ($0.id as NSString).lastPathComponent } }
        #expect(names("") == ["Recent", "What Kala can do"])
        #expect(ids("", 0) == ["Kopi pagi.json", "Ubud, 28 December", "Senang di pantai.json"], "all parts together, the latest first")
        #expect(ids("", 1) == ["find", "voice", "captions"])
        #expect(ids("ubud", 0) == ["Ubud, 28 December", "Ubud.json"] && names("ubud") == ["Work", "Footage"])
        #expect(names("suara bersih") == ["What Kala can do", "Footage"] && ids("suara bersih", 0) == ["voice"])
        #expect(names("qwertz") == ["Footage"] && Find.groups(" qwertz ", cards, folders)[0].finds == [.footage("qwertz")])
        #expect(!names("rusak").contains("Work"), "a broken project cannot be opened")
        let many = (0..<200).map { card("Trip \($0)", Double($0)) }
        #expect(Find.groups("trip", many, []).first?.finds.count == 4)
        #expect(ContinuousClock().measure { _ = Find.groups("trip 19", many, []) } < .milliseconds(200))
    }

    // MARK: Places

    @Test func aFeatureOpensItsPlace() async throws {
        defer { try? FileManager.default.removeItem(at: draw.folder) }
        let p = try draw.project(), editor = Editor(file: draw.folder.appending(path: "place.json"))
        editor.edit { $0 = p }
        let main = p.tracks[p.mainIndex].clips[0].id, sound = p.tracks.last!.clips[0].id, before = editor.project, undo = editor.undoName
        for (id, clip, place) in [
            ("voice", main, .inspector("Audio")), ("duck", main, .inspector("Audio")), ("beats", sound, .inspector("Audio")), ("slow", main, .inspector("Speed")), ("noise", main, .inspector("Video")), ("color", main, .inspector("Color")),
            ("reverse", main, nil), ("split", nil, nil), ("captions", nil, .library(.captions)), ("tighten", nil, .library(.captions)), ("agent", nil, .agent), ("versions", nil, .versions),
        ] as [(String, UUID?, Feature.Spot?)] {
            (editor.selection, editor.place) = ([], nil)
            editor.show(Feature.named(id))
            #expect(editor.selection == Set([clip].compactMap { $0 }) && editor.place == place, "\(id)")
        }
        // What is selected already and fits stays.
        let other = p.tracks[p.mainIndex].clips[2].id
        editor.selection = [other]
        editor.show(Feature.named("voice"))
        #expect(editor.selection == [other])
        #expect(editor.project == before && editor.undoName == undo, "nothing in the project changes")
        // A view takes the place over once.
        let size = CGSize(width: 420, height: 500), side = CGSize(width: 320, height: 500)
        editor.place = .library(.captions)
        let library = try await shot(LibraryPanel(editor: editor), size)
        #expect(editor.place == nil)
        #expect(try await library.tiffRepresentation == shot(LibraryPanel(editor: editor, tab: .captions), size).tiffRepresentation)
        editor.place = .inspector("Speed")
        let speed = try await shot(Inspector(editor: editor), side)
        #expect(editor.place == nil)
        #expect(try await speed.tiffRepresentation == shot(Inspector(editor: editor, tab: "Speed"), side).tiffRepresentation)
        editor.close()
    }

    @Test func choosingClipsMakesAProject() async throws {
        defer { try? FileManager.default.removeItem(at: draw.folder) }
        let app = AppDelegate(root: draw.folder), store = app.home.store
        let video = try draw.file("clip.mp4", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=30:d=2", "-f", "lavfi", "-i", "sine=d=2", "-pix_fmt", "yuv420p", "-shortest")
        var actions = app.actions
        actions.pick = { [] }
        actions.chooseClips(Feature.named("voice"))
        #expect(app.editor.file == nil)
        #expect(try store.list().isEmpty, "a cancel leaves nothing")
        app.home.shown = Feature.named("slow")
        await app.makeVideo([video], Feature.named("slow"))?.value
        let clips = app.editor.project.tracks[app.editor.project.mainIndex].clips, first = try #require(app.editor.file)
        #expect(clips.count == 1 && app.editor.selection == Set(clips.map(\.id)) && app.editor.place == .inspector("Speed") && app.home.shown == nil)
        #expect(app.actions.project()?.file == first && app.actions.project()?.open == true)

        // In the open project, to a page, and back to the project worked on last.
        app.actions.lead(Feature.named("captions"), first)
        #expect(app.editor.file == first && app.editor.place == .library(.captions))
        app.actions.find("sunset")
        #expect(app.editor.file == first && app.editor.place == .footage && Footage.shared.filter.words == "sunset", "the project stays open")
        Footage.shared.filter = FootageFilter()
        app.actions.lead(Feature.named("find"), nil)
        #expect(app.editor.file == nil && app.home.module == .archive && Footage.shared.typing)
        for height in [42.0, 32] {
            Footage.shared.typing = true
            _ = try await shot(SearchField(footage: .shared, height: height), CGSize(width: 900, height: 500))
            #expect(!Footage.shared.typing, "the field took the keyboard")
        }
        await app.home.reload()
        #expect(app.actions.project()?.file == first && app.actions.project()?.open == false)
        let junk = store.folder.appending(path: "junk.json")
        try Data("junk".utf8).write(to: junk)
        app.actions.open(junk)
        #expect(app.editor.file == nil && app.home.alert != nil)
        #expect(try Data(contentsOf: junk) == Data("junk".utf8))
        app.actions.lead(Feature.named("versions"), first)
        #expect(app.editor.file == first && app.editor.place == .versions)
        app.goHome()
    }

    /// Files are dropped on the timeline through the words over it, and only its two buttons are in the way.
    @Test func theEmptyTimelineTakesDrops() async throws {
        defer { try? FileManager.default.removeItem(at: draw.folder) }
        try FileManager.default.createDirectory(at: draw.folder, withIntermediateDirectories: true)
        let editor = Editor(file: draw.folder.appending(path: "empty.json")), view = draw.window(editor, 1300, 800)
        try await Task.sleep(for: .milliseconds(300))
        func covered() throws -> Int {
            let canvas = try #require(editor.canvas), middle = canvas.convert(CGPoint(x: canvas.bounds.midX + TimelineLayout.header / 2, y: 0), to: nil)
            let ground = canvas.convert(canvas.bounds, to: nil)
            return stride(from: ground.minY + 1, to: ground.maxY, by: 1).count { !(view.hitTest(CGPoint(x: middle.x - 30, y: $0)) is TimelineCanvas) }
        }
        let start = try covered()
        #expect((20...40).contains(start), "a button, and not the line above it: \(start)")
        editor.edit { $0.place(Clip(text: TextStyle(string: "a"), duration: 60), on: nil) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(try covered() == 0, "gone with the first clip")
    }

    // MARK: Pictures

    /// Draws everything when KALA_RENDER names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func renderGuide() async throws {
        let root = draw.folder, home = Home(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: home.store.folder, withIntermediateDirectories: true)
        for (i, name) in ["Senang di pantai", "Kopi pagi, episode 4", "Jakarta malam"].enumerated() {
            let file = home.store.folder.appending(path: "\(i).json")
            var p = Project(name: name)
            p.place(Clip(text: TextStyle(string: name), duration: 200), on: nil)
            try JSONEncoder().encode(p).write(to: file)
            try home.store.setDate(.now - Double(i) * 40000, file)
            _ = try await home.store.refreshCover(home.store.card(file))
        }
        await home.reload()
        let photos = PhotoStore(root: root.appending(path: "photos"))
        for name in ["Canggu, surf", "Ubud, 28 December"] { photos.remember(root.appending(path: name)) }
        let app = AppActions(open: { _ in }, create: {}, makeVideo: { _, _ in }, use: { _, _ in }, go: { _ in }, search: {}, show: { _ in }, lead: { _, _ in }, find: { _ in }, project: { ("Senang di pantai", root, false) })
        for light in [false, true] {
            let end = light ? "-light" : ""
            for (name, w, h) in [("large", 520.0, 330.0), ("wide", 520, 210), ("card", 222, 84), ("small", 58, 34)] {
                let across = w > 300 ? 4 : 5
                let sheet = LazyVGrid(columns: Array(repeating: GridItem(.fixed(w), spacing: 10), count: across), spacing: 10) { ForEach(Feature.all) { FeatureDemo(id: $0.id).frame(width: w, height: h) } }.background(Theme.header)
                try render(await shot(sheet, CGSize(width: (w + 10) * Double(across), height: (h + 10) * (19 / Double(across)).rounded(.up)), light: light), "demos-\(name)\(end)")
            }
            home.module = .guide
            for width in [1100.0, 1300, 1700] { try render(await shot(HomeView(home: home).environment(\.app, app), CGSize(width: width, height: width == 1100 ? 680 : 900), light: light, wait: 400), "guide-\(Int(width))\(end)") }
            for (name, text) in [("start", ""), ("results", "kopi"), ("features", "suara"), ("nothing", "qwertz")] {
                let page = HomeView(home: home).overlay { SearchPanel(store: home.store, cards: home.cards!, photos: photos, text: text) {} }.environment(\.app, app)
                try render(await shot(page, CGSize(width: 1100, height: 680), light: light, wait: 500), "search-\(name)\(end)")
            }
            for text in ["musik", "qwertz"] { try render(await shot(GuideHome(home: home, text: text).background(Theme.panel).environment(\.app, app), CGSize(width: 1034, height: 640), light: light), "guide-\(text)\(end)") }
            for id in ["voice", "captions", "video", "agent"] { try render(await shot(FeatureCard(feature: Feature.named(id)).background(Theme.header).environment(\.app, app), CGSize(width: 520, height: 540), light: light), "card-\(id)\(end)") }
            try render(await shot(ShortcutList().background(Theme.header), CGSize(width: 1080, height: 540), light: light), "keys\(end)")
            print("SIZE keys \(NSHostingView(rootView: ShortcutList()).fittingSize)")
            let editor = Editor(file: root.appending(path: "empty.json"))
            for size in [CGSize(width: 1124, height: 680), CGSize(width: 1500, height: 940)] {
                try render(await shot(EditorView(editor: editor, exporter: Exporter(), session: AgentSession(editor: editor), home: {}).environment(\.app, app), size, light: light, wait: 600), "empty-\(Int(size.width))\(end)")
            }
        }
    }
}

extension TypingTests {
@MainActor
struct SearchKeyTests {
    /// Also right after a project was opened, when nothing has been saved yet.
    @Test func theVersionsOpenWithTheEditor() async throws {
        let keys = InspectorTests(), folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), editor = Editor(file: folder.appending(path: "a.json"))
        defer { keys.window.close(); try? FileManager.default.removeItem(at: folder) }
        editor.show(Feature.named("versions"))
        keys.window.setContentSize(CGSize(width: 1300, height: 800))
        _ = try await keys.show(EditorView(editor: editor, exporter: Exporter(), session: AgentSession(editor: editor), home: {}))
        for _ in 0..<100 where keys.window.childWindows?.isEmpty != false { try await Task.sleep(for: .milliseconds(20)) }
        #expect(editor.place == nil && keys.window.childWindows?.count == 1)
        keys.window.childWindows?.forEach { $0.close() }
    }

    /// Opened and closed again and again over one page, as in the app.
    @Test func theSearchIsUsedByKeys() async throws {
        let keys = InspectorTests(), window = keys.window, root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), home = Home(root: root)
        defer { window.close(); try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: home.store.folder, withIntermediateDirectories: true)
        for (i, name) in ["a", "b"].enumerated() {
            let file = home.store.folder.appending(path: name + ".json")
            try JSONEncoder().encode(Project(name: "Trip " + name)).write(to: file)
            try home.store.setDate(.now - Double(i) * 60, file)
        }
        await home.reload()
        var log: [String] = []
        let app = AppActions(open: { log.append("open " + $0.lastPathComponent) }, create: {}, makeVideo: { _, _ in }, use: { _, _ in }, go: { _ in }, search: {}, show: { log.append("show " + $0.id) }, lead: { _, _ in },
                             find: { log.append("find " + $0) }, project: { nil })
        _ = try await keys.show(Theme.panel.frame(width: 700, height: 600).modifier(AppLayers(home: home)).environment(\.app, app))
        func wait(_ done: () -> Bool) async throws { for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(20)) } }
        func search(_ text: String = "") async throws {
            log = []
            home.searching = true
            try await wait { window.firstResponder is NSTextView }
            #expect(window.firstResponder is NSTextView, "the field has the keyboard at once")
            for letter in text { try await keys.key(0, String(letter)) }
            #expect((window.firstResponder as? NSTextView)?.string == text && log.isEmpty, "letters are typed")
        }
        func close(_ expected: [String]) async throws {
            try await wait { !home.searching }
            #expect(!home.searching && log == expected)
            try await wait { !(window.firstResponder is NSTextView) }
        }
        func arrow(_ up: Bool) async throws { try await keys.key(up ? 126 : 125, up ? "\u{F700}" : "\u{F701}", [.numericPad, .function]) }

        try await search()
        try await arrow(false)
        try await keys.key(36, "\r")
        try await close(["open b.json"])
        try await search()
        try await arrow(true)
        try await keys.key(36, "\r")
        try await close(["show captions"])
        try await search("faq")
        try await keys.key(36, "\r")
        try await close(["find faq"])
        try await search("trip")
        #expect(window.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!))
        try await close(["find trip"])
        try await search()
        try await keys.key(53, "\u{1B}")
        try await close([])
    }
}
}
