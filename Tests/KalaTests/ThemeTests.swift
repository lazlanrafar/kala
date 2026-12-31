import AppKit
import SwiftUI
import Testing
@testable import Kala

@Suite(.serialized) @MainActor struct ThemeTests {
    private static let looks = [NSAppearance(named: .darkAqua)!, NSAppearance(named: .aqua)!]

    private func hex(_ color: Color, _ look: NSAppearance) -> UInt32 {
        var c = NSColor.black
        look.performAsCurrentDrawingAppearance { c = NSColor(color).usingColorSpace(.sRGB)! }
        return [c.redComponent, c.greenComponent, c.blueComponent].reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
    }

    /// WCAG 2.
    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func light(_ c: UInt32) -> Double {
            let v = [16, 8, 0].map { (s: UInt32) in Double(c >> s & 255) / 255 }.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
        }
        let (low, high) = (min(light(a), light(b)), max(light(a), light(b)))
        return (high + 0.05) / (low + 0.05)
    }

    @Test func everythingCanBeRead() {
        #expect(contrast(0, 0xFFFFFF) == 21)
        let grounds = [("window", Theme.window), ("panel", Theme.panel), ("header", Theme.header), ("control", Theme.control)]
        for (theme, look) in zip(["dark", "light"], Self.looks) {
            func check(_ name: String, _ color: Color, _ grounds: [(String, Color)], _ least: Double) {
                for (ground, back) in grounds { let c = contrast(hex(color, look), hex(back, look)); #expect(c >= least, "\(name) on \(ground), \(theme): \(c)") }
            }
            for (name, color) in [("text", Theme.text), ("dim", Theme.dim), ("accent", Theme.accent), ("warn", Theme.warn), ("bad", Theme.bad)] { check(name, color, grounds, 4.5) }
            check("text", Theme.text, [("hover", Theme.hover), ("raised", Theme.raised)], 4.5)
            check("good", Theme.good, [("panel", Theme.panel), ("header", Theme.header)], 4.5)
            check("the label of the main button", Theme.onAccent, [("accent", Theme.accent), ("hover", Theme.accentHover), ("warn", Theme.warn), ("dim", Theme.dim)], 4.5)
            check("edge", Theme.edge, Array(grounds[1...2]), 3)
            check("accent on what stands on pictures", Theme.bright, [("stage", Theme.stage), ("black", .black)], 4.5)
        }
    }

    @Test func theDarkThemeIsTheOldOne() {
        for (color, old) in [(Theme.window, 0x0C0C0D), (Theme.panel, 0x1B1B1D), (Theme.header, 0x262629), (Theme.control, 0x2F2F33), (Theme.accent, 0x00C1CD), (Theme.text, 0xE6E6E8), (Theme.dim, 0x9A9AA0)] as [(Color, UInt32)] {
            #expect(hex(color, Self.looks[0]) == old)
            #expect(hex(color, Self.looks[1]) != old)
        }
        for look in Self.looks { #expect(hex(Theme.stage, look) == 0x1B1B1D && hex(Theme.bright, look) == 0x00C1CD) }
    }

    /// Grounds, lanes and clips of a timeline in a window that changes its theme.
    @Test func theTimelineTakesTheColoursOfTheTheme() throws {
        let editor = Editor(file: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json"))
        editor.edit { $0.place(Clip(text: TextStyle(string: ""), duration: 100), on: nil) }
        let view = TimelineCanvas(editor: editor), window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = Self.looks[0]
        view.frame = CGRect(x: 0, y: 0, width: 600, height: 300)
        window.contentView = view
        let l = TimelineLayout(project: editor.project, zoom: editor.zoom, offset: view.offset, size: view.bounds.size), text = l.trackRect(0), main = l.trackRect(1)
        func colours() throws -> [UInt32] {
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds)), scale = Double(image.pixelsWide) / view.bounds.width
            view.cacheDisplay(in: view.bounds, to: image)
            // Below the tracks, both kinds of lanes, and a clip.
            return try [CGPoint(x: 500, y: 296), CGPoint(x: 560, y: text.midY), CGPoint(x: 560, y: main.midY), CGPoint(x: l.x(50), y: text.midY)].map {
                // The plain numbers: the picture is sRGB, but this says something else about its colours.
                let c = try #require(image.colorAt(x: Int($0.x * scale), y: Int($0.y * scale)))
                return [c.redComponent, c.greenComponent, c.blueComponent].reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
            }
        }
        func near(_ a: [UInt32], _ b: [UInt32]) -> Bool { zip(a, b).allSatisfy { a, b in [16, 8, 0].allSatisfy { abs(Int(a >> $0 & 255) - Int(b >> $0 & 255)) <= 2 } } }
        let dark = try colours()
        #expect(near(dark, [0x1B1B1D, 0x222225, 0x29292D, 0x9A4B3A]), "\(dark.map { String($0, radix: 16) })")
        window.appearance = Self.looks[1]
        let light = try colours()
        #expect(near(light, [0xFFFFFF, 0xF3F3F5, 0xE7E7EB, 0x9A4B3A]), "\(light.map { String($0, radix: 16) })")
        window.appearance = Self.looks[0]
        #expect(try colours() == dark)
    }

    @Test func thePicturesAreWrittenInBothThemes() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = NSHostingView(rootView: Theme.panel.frame(width: 20, height: 20)), window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        try WindowTests().save(host, "x", to: folder)
        #expect(window.appearance == nil)
        for (name, light) in [("x", false), ("x-light", true)] {
            let image = try #require(NSBitmapImageRep(data: Data(contentsOf: folder.appending(path: name + ".png"))))
            #expect(try (#require(image.colorAt(x: 10, y: 10)).brightnessComponent > 0.9) == light)
        }
    }

    /// The styled buttons of dialogs still answer Return and Escape.
    @Test func theMainButtonAnswersReturn() async throws {
        var pressed: [String] = []
        let host = NSHostingView(rootView: HStack {
            Button("Cancel", role: .cancel) { pressed.append("cancel") }.keyboardShortcut(.cancelAction).buttonStyle(.quiet)
            Button("Done") { pressed.append("done") }.keyboardShortcut(.defaultAction).buttonStyle(.main)
        }.frame(width: 300, height: 80))
        let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: 300, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        for (key, code) in [("\r", 36), ("\u{1b}", 53)] as [(String, UInt16)] {
            _ = window.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
        }
        #expect(pressed == ["done", "cancel"])
    }

    /// Sheets and popovers that no other test draws, when KALA_RENDER names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func render() async throws {
        let films = WindowTests(), editor = Editor(file: films.folder.appending(path: "p.json"))
        defer { try? FileManager.default.removeItem(at: films.folder) }
        var p = try films.project()
        p.tracks[p.mainIndex].clips[2].start += 20
        editor.edit { $0 = p }
        editor.saveNow()
        for (i, agent) in [false, true, false].enumerated() { try Version.keep(Data("{}".utf8), of: editor.file!, agent: agent, now: .now - Double(i) * 700) }
        func word(_ text: String, _ at: Double) -> Word { Word(text: text, start: at, end: at + 0.4, piece: 0) }
        let words = ["kita", "pergi", "ke", "pasar", "kita", "pergi", "ke", "pasar", "eee,", "baru"].enumerated().map { word($1, Double($0) * 0.5) }
        let plan = SpeechPlan(words: words, pieces: [Piece(clip: UUID(), url: p.media[0].url, from: 0, length: 9, at: 0, start: 0, duration: 270, speed: 1)], envelope: Envelope((0..<9 * 16000).map { Int16(8000 * sin(Double($0) / 12)) }), rate: .r30)
        func shot(_ view: some View, _ name: String, _ width: Double, _ height: Double) async throws {
            // Sheets and popovers have the ground of the system.
            let host = NSHostingView(rootView: view.frame(width: width, height: height, alignment: .top).background(Color(nsColor: .windowBackgroundColor)).foregroundStyle(Theme.text).font(.system(size: 12)).accentTint())
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            WindowTests.windows.append(window)
            try await Task.sleep(for: .milliseconds(500))
            try films.save(host, name)
        }
        try await shot(SpeechCutSheet(editor: editor, plan: plan), "sheet-speech", 460, 330)
        try await shot(VersionList(editor: editor), "sheet-versions", 380, 240)
        try await shot(FindingList(editor: editor, findings: editor.project.findings()), "sheet-checks", 480, 320)
        try await shot(CaptureView(capture: ReferenceCapture(source: nil)), "sheet-capture", 640, 500)
        try await shot(ExportPanel(editor: editor) { _ in }, "sheet-export", 460, 420)
        try await shot(CropView(editor: editor, clip: p.tracks[p.mainIndex].clips[0]), "sheet-crop", 720, 640)
        editor.edit { p in p.place(Clip(mediaID: p.media[1].id, start: 200, duration: 90), on: nil, newTrackAt: 0); p.tracks[0].hidden = true; p.tracks[p.mainIndex].hidden = true }
        try await shot(TimelineView(editor: editor, places: AgentPlaces()), "timeline-hidden", 1000, 380)
        editor.fold(.video)
        try await shot(TimelineView(editor: editor, places: AgentPlaces()), "timeline-folded", 1000, 380)
    }
}
