import AppKit
import SwiftUI
import Testing
@testable import Kala

/// The whole editor window, drawn off screen.
@MainActor
struct WindowTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    func file(_ name: String, _ arguments: String...) throws -> URL {
        let url = folder.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let run = Process()
        run.executableURL = URL(filePath: "/opt/homebrew/bin/ffmpeg")
        run.arguments = ["-y", "-v", "error"] + arguments + [url.path]
        try run.run()
        run.waitUntilExit()
        return url
    }

    /// A video, a photo, a sound and a file that is gone, on five tracks.
    func project() throws -> Project {
        let video = try file("Holiday in Labuan Bajo, second day at the beach with everyone, take 04 final.mp4", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=30:d=20", "-f", "lavfi", "-i", "sine=f=300:d=20", "-pix_fmt", "yuv420p", "-shortest")
        let photo = try file("photo.png", "-f", "lavfi", "-i", "mandelbrot=s=800x1200", "-frames:v", "1"), sound = try file("song.m4a", "-f", "lavfi", "-i", "sine=f=200:d=30")
        var p = Project(name: "Trip")
        p.media = [Media(url: video, kind: .video, seconds: 20, fps: 30, width: 640, height: 360, hasAudio: true), Media(url: photo, kind: .image, width: 800, height: 1200),
                   Media(url: sound, kind: .audio, seconds: 30, hasAudio: true), Media(url: folder.appending(path: "gone.mp4"), kind: .video, seconds: 9, width: 1920, height: 1080)]
        let main = p.tracks[0].id
        p.place(Clip(mediaID: p.media[0].id, duration: 150, effects: [Effect(kind: .punchIn), Effect(kind: .scribble)]), on: main)
        p.place(Clip(mediaID: p.media[3].id, start: 150, duration: 60), on: main)
        p.place(Clip(mediaID: p.media[0].id, start: 210, duration: 200, sourceIn: 150), on: main)
        p.place(Clip(mediaID: p.media[1].id, start: 30, duration: 90), on: nil)
        p.place(Clip(text: TextStyle(string: "a long line of text that\nruns over two lines"), start: 10, duration: 80), on: nil)
        p.place(Clip(mediaID: p.media[2].id, start: 0, duration: 400), on: nil)
        p.markers = [Marker(frame: 60, name: "Act 1")]
        return p
    }

    func window(_ editor: Editor, _ width: Double, _ height: Double = 800) -> NSView {
        let view = NSHostingView(rootView: EditorView(editor: editor, exporter: Exporter(), session: AgentSession(editor: editor), home: {}))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutSubtreeIfNeeded()
        Self.windows.append(window)
        return view
    }
    static var windows: [NSWindow] = []

    @Test func numberFieldsKeepTheOldValueWhenItIsNoNumber() throws {
        var value = 3.0
        let field = Binding(get: { value }, set: { value = $0 }).finite
        for text in ["nan", "NaN", "∞", "-∞"] {
            // What the fields read from this text.
            let read = try? FloatingPointFormatStyle<Double>().precision(.fractionLength(2)).grouping(.never).parseStrategy.parse(text)
            if let read { field.wrappedValue = read }
            #expect(value == 3, "\(text)")
        }
        field.wrappedValue = .infinity
        #expect(value == 3)
        field.wrappedValue = 5
        #expect(value == 5)
    }

    /// Writes the view in both themes, as `name` and `name-light`. All pictures of the interface that a person looks at are made here.
    func save(_ view: NSView, _ name: String, to folder: URL? = nil) throws {
        let owner: any NSAppearanceCustomization = view.window ?? view, old = owner.appearance
        defer { owner.appearance = old }
        for (theme, look) in [("", NSAppearance.Name.darkAqua), ("-light", .aqua)] {
            owner.appearance = NSAppearance(named: look)
            // SwiftUI draws again in the next turn of the run loop.
            RunLoop.main.run(until: .now + 0.2)
            view.layoutSubtreeIfNeeded()
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: (folder ?? URL(filePath: ProcessInfo.processInfo.environment["KALA_RENDER"]!)).appending(path: name + theme + ".png"))
        }
    }

    @Test func aDoubleClickOnTheBarZoomsTheWindow() throws {
        final class Zoomed: NSWindow {
            var count = 0
            override func performZoom(_ sender: Any?) { count += 1 }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), editor = Editor(file: root.appending(path: "a.json"))
        let home = AnyView(HomeView(home: Home(root: root)))
        for (page, places) in [(home, [500.0, 1000]), (AnyView(EditorView(editor: editor, exporter: Exporter(), session: AgentSession(editor: editor), home: {})), [750, 500])] {
            let window = Zoomed(contentRect: CGRect(x: 0, y: 0, width: 1500, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
            (window.isReleasedWhenClosed, window.contentView) = (false, NSHostingView(rootView: page))
            window.contentView?.layoutSubtreeIfNeeded()
            // On both sides of the search on Home, and on the title of the editor and beside it.
            for x in places {
                let place = CGPoint(x: x, y: 781)
                window.contentView?.hitTest(place)?.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: place, modifierFlags: [], timestamp: 0,
                                                                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)))
            }
            #expect(window.count == 2)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func renderPanels() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let p = try project(), editor = Editor(file: folder.appending(path: "panels.json"))
        editor.edit { $0 = p }
        let main = p.tracks[p.mainIndex].clips[0].id, text = p.tracks[0].clips[0].id, sound = p.tracks.last!.clips[0].id
        func shot(_ view: some View, _ name: String, _ width: Double, _ height: Double) async throws {
            let host = NSHostingView(rootView: view.modifier(PanelStyle()).foregroundStyle(Theme.text).font(.system(size: 12)).accentTint())
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.contentView = host
            Self.windows.append(window)
            try await Task.sleep(for: .milliseconds(700))
            try save(host, name)
        }
        let memes = MemeStore(folder: folder.appending(path: "memes")) { _ in throw MemeError("offline") }
        for (state, selection, locked) in [("none", [], false), ("clip", [main], false), ("locked", [main], true)] as [(String, Set<UUID>, Bool)] {
            editor.edit { p in for t in p.tracks.indices { p.tracks[t].locked = locked } }
            editor.selection = selection
            for tab in LibraryPanel.Tab.allCases where state == "none" || [.effects, .filters].contains(tab) {
                try await shot(LibraryPanel(editor: editor, memes: memes, tab: tab), "library-\(tab.rawValue)-\(state)", 420, 560)
            }
        }
        editor.edit { p in for t in p.tracks.indices { p.tracks[t].locked = false } }
        editor.beats.states[p.media(p.clip(sound)!.mediaID)!.url] = .found([])
        editor.edit { $0.update(sound) { $0.beats = Beats(shift: 0.1) } }
        for (kind, id, tabs) in [("video", main, ["Video", "Audio", "Speed", "Animation", "Color"]), ("text", text, ["Text", "Animation"]), ("sound", sound, ["Audio", "Speed"])] {
            editor.selection = [id]
            if kind == "video" { editor.edit { $0.update(id) { $0.volume = 2; MotionPreset.driftIn.apply(to: &$0, size: CGSize(width: 1920, height: 1080), canvas: CGSize(width: 1920, height: 1080), rate: .r30) } } }
            for tab in tabs { try await shot(Inspector(editor: editor, tab: tab), "inspector-\(kind)-\(tab)", 300, 760) }
        }
        editor.edit { p in p.update(main) { $0.keys = [Key(t: 0), Key(t: 1, scale: 2)]; $0.colorKeys = [ColorKey(t: 0), ColorKey(t: 2)]; $0.corners = 0.3 } }
        editor.selection = [main]
        for tab in ["Video", "Animation", "Color"] { try await shot(Inspector(editor: editor, tab: tab), "inspector-keys-\(tab)", 300, 760) }
        try await shot(LibraryPanel(editor: editor, memes: memes, tab: .stickers, emoji: true), "library-emoji", 420, 560)
        let raw = (1...30).map { FootageFile(id: $0, volume: "v", path: "Footage/Bali 2026/C\(1000 + $0).MP4", taken: Date(timeIntervalSince1970: 1.78e9 + Double($0) * 20000)) }
        let wishes = raw.map { (file: $0, folder: "Footage/Bali 2026/Pantai", name: String?.some("ombak"), problem: String?.none) }
        try await shot(TidyView(editor: editor, footage: Footage(folder.appending(path: "home")), request: .init(files: raw, root: "Footage", plan: TidyPlan(wishes, numbered: true))), "tidy", 680, 600)
        try await shot(CropView(editor: editor, clip: p.tracks[p.mainIndex].clips[0]), "crop", 720, 640)
        editor.selection = [main, p.tracks[p.mainIndex].clips[2].id]
        try await shot(Inspector(editor: editor), "inspector-several", 300, 760)
        editor.edit { p in let c = p.tracks[p.mainIndex].clips[2].id; p.update(c) { $0.transition = Transition(kind: .dissolve, sound: true) } }
        editor.selection = [p.tracks[p.mainIndex].clips[2].id]
        try await shot(LibraryPanel(editor: editor, memes: memes, tab: .transitions), "library-crossing", 420, 560)
        editor.selection = Set(p.tracks[p.mainIndex].clips.map(\.id))
        for tab in ["Video", "Audio", "Speed", "Animation"] { try await shot(Inspector(editor: editor, tab: tab), "inspector-several-\(tab)", 300, 760) }
        try await shot(PlayerPanel(editor: editor, full: .constant(false)), "player-several", 392, 420)
        for (name, id, change) in [("motion", main, { MotionPreset.driftIn.apply(to: &$0, size: CGSize(width: 1920, height: 1080), canvas: CGSize(width: 1920, height: 1080), rate: .r30) }), ("turned", p.tracks[1].clips[0].id, { $0.scale = 0.4; $0.rotation = 30; $0.x = 300 }), ("text", text, { _ in })] as [(String, UUID, (inout Clip) -> Void)] {
            editor.edit { $0.update(id) { $0.effects = []; $0.keys = []; change(&$0) } }
            editor.preview.seek(editor.project.clip(id)!.start)
            editor.selection = [id]
            try await shot(PlayerPanel(editor: editor, full: .constant(false)), "player-\(name)", name == "motion" ? 392 : 700, 420)
        }
        try await shot(PlayerPanel(editor: editor, full: .constant(false), zoom: 1), "player-zoomed", 392, 420)
        try await shot(ExportPanel(editor: editor) { _ in }, "export", 460, 420)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func render() async throws {
        defer { try? FileManager.default.removeItem(at: folder); for key in ["agentOpen", "scopesOpen"] { UserDefaults.standard.removeObject(forKey: key) } }
        let p = try project()
        func clip(_ kind: TrackKind, main: Bool = false) -> UUID { p.tracks.first { $0.kind == kind && $0.isMain == main }!.clips[0].id }
        for width in [1124.0, 1500] where ProcessInfo.processInfo.environment["KALA_WIDTH"].map({ Double($0) == width }) ?? true {
            for (name, change) in [
                ("empty", { _ in }),
                ("none", { $0.edit { $0 = p } }),
                ("video", { $0.edit { $0 = p }; $0.selection = [clip(.video, main: true)] }),
                ("photo", { $0.edit { $0 = p }; $0.selection = [clip(.video)] }),
                ("text", { $0.edit { $0 = p }; $0.selection = [clip(.text)]; $0.preview.seek(40) }),
                ("audio", { $0.edit { $0 = p }; $0.selection = [clip(.audio)] }),
                ("several", { $0.edit { $0 = p }; $0.selection = [clip(.audio), clip(.text)] }),
                ("missing", { $0.edit { $0 = p }; $0.selection = [p.tracks[p.mainIndex].clips[1].id] }),
                ("locked", { $0.edit { $0 = p; for t in $0.tracks.indices { $0.tracks[t].locked = true } }; $0.selection = [clip(.video, main: true)] }),
                ("vertical", { $0.edit { $0 = p; $0.ratio = .vertical; $0.name = "Holiday in Labuan Bajo, second day at the beach with everyone, version 4 for TikTok and Reels" }; $0.selection = [clip(.text)] }),
                ("tools", { editor in
                    editor.edit { $0 = p; $0.freeze(clip(.video, main: true), at: 30, for: 60) }
                    editor.edit { p in for c in p.tracks[p.mainIndex].clips.indices { p.tracks[p.mainIndex].clips[c].transition = Transition(kind: .push, seconds: 1) } }
                    editor.addAdjustment()
                    editor.selection = [clip(.video, main: true)]
                    editor.edit { $0.update(clip(.video, main: true)) { $0.keys = [Key(t: 0.1), Key(t: 0.5, scale: 2), Key(t: 0.9)]; $0.colorKeys = [ColorKey(t: 0.2), ColorKey(t: 0.7)]; $0.corners = 0.4 } }
                }),
                ("open", { $0.edit { $0 = p }; $0.selection = [clip(.video, main: true)] }),
            ] as [(String, (Editor) -> Void)] {
                for key in ["agentOpen", "scopesOpen"] { UserDefaults.standard.set(name == "open", forKey: key) }
                let editor = Editor(file: folder.appending(path: "\(name).json"))
                change(editor)
                editor.saveNow()
                let view = window(editor, name == "open" ? max(width, 1400) : width, width == 1124 ? 680 : 940)
                try await Task.sleep(for: .milliseconds(500))
                try save(view, "\(name)-\(Int(width))")
                // The first drawing asks for thumbnails and waveforms.
                try await Task.sleep(for: .milliseconds(1000))
                try save(view, "\(name)-\(Int(width))")
            }
        }
    }
}
