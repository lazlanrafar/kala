import AppKit
import SwiftUI
import Testing
@testable import Goenting

extension TypingTests {
@MainActor
struct InspectorTests {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 760), styleMask: [.borderless], backing: .buffered, defer: true)

    func mouse(_ type: NSEvent.EventType, _ view: NSView, _ x: Double, _ flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.mouseEvent(with: type, location: view.convert(CGPoint(x: view.bounds.midX + x, y: view.bounds.midY), to: nil), modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        default: view.mouseUp(with: event)
        }
    }

    /// SwiftUI only answers keys in a window on screen. This one cannot be seen.
    func show(_ view: some View, blur: Bool = true) async throws -> NSView {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        if blur { window.makeFirstResponder(nil) }
        // On a busy Mac the field takes the keyboard later.
        for _ in 0..<100 where !blur && !(window.firstResponder is NSTextView) { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(50))
        return host
    }

    func fields(_ view: NSView) -> [Scrub.Area] { view.subviews.flatMap(fields) + [view].compactMap { $0 as? Scrub.Area } }

    func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) async throws {
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
        try await Task.sleep(for: .milliseconds(60))
    }

    @Observable final class Box { var value = 33.37; var sets = 0; var mixed = false }

    @Test func aNumberIsDraggedTypedAndStepped() async throws {
        let box = Box()
        struct One: View { let box: Box; var body: some View { NumberBox(label: "%", value: Binding(get: { box.value }, set: { box.value = $0; box.sets += 1 }), mixed: box.mixed).frame(width: 90) } }
        let host = try await show(One(box: box)), area = try #require(fields(host).first)
        defer { window.close() }
        mouse(.leftMouseDown, area, 0)
        mouse(.leftMouseDragged, area, 2)
        #expect(box.sets == 0)
        mouse(.leftMouseDragged, area, 3)
        mouse(.leftMouseDragged, area, 13)
        #expect(abs(box.value - 43.37) < 1e-9)
        mouse(.leftMouseDragged, area, 15, .shift)
        #expect(abs(box.value - 63.37) < 1e-9)
        mouse(.leftMouseDragged, area, 5, .command)
        #expect(abs(box.value - 62.37) < 1e-9)
        mouse(.leftMouseUp, area, 5)
        try await Task.sleep(for: .milliseconds(60))
        #expect(!(window.firstResponder is NSTextView), "a drag does not start typing")
        box.sets = 0
        mouse(.leftMouseDown, area, 0)
        mouse(.leftMouseUp, area, 0)
        try await Task.sleep(for: .milliseconds(100))
        let text = try #require(window.firstResponder as? NSTextView)
        #expect(text.selectedRange().length == text.string.count && !text.string.isEmpty && fields(host).isEmpty)
        #expect(box.sets == 0 && box.value != 62.4, "entering a field does not round its number")
        try await key(126, "\u{F700}", [.function, .numericPad])
        #expect(abs(box.value - 63.37) < 1e-9 && text.string.hasPrefix("63"))
        try await key(125, "\u{F701}", [.function, .numericPad, .shift])
        #expect(abs(box.value - 53.37) < 1e-9 && text.string.hasPrefix("53"))
        text.selectAll(nil)
        try await key(0, "8")
        try await key(36, "\r")
        #expect(box.value == 8)
        // An empty field is no number, and a dash takes a new one.
        text.selectAll(nil)
        try await key(51, "\u{7f}")
        window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(60))
        #expect(box.value == 8)
        box.mixed = true
        try await Task.sleep(for: .milliseconds(60))
        mouse(.leftMouseDown, try #require(fields(host).first), 0)
        mouse(.leftMouseUp, try #require(fields(host).first), 0)
        try await Task.sleep(for: .milliseconds(100))
        #expect((window.firstResponder as? NSTextView)?.string == "")
        try await key(0, "8")
        try await key(36, "\r")
        #expect(box.sets > 0 && box.value == 8)
    }

    @Test func aTypedTimeJumpsOnReturn() async throws {
        let preview = Preview()
        var p = Project()
        p.place(Clip(text: TextStyle(), duration: 100), on: nil)
        preview.sync(p)
        defer { window.close() }
        for (text, stop, frame) in [("+7", (UInt16(36), "\r"), 27), ("2", (36, "\r"), 60), ("50", (53, "\u{1b}"), 20)] {
            preview.seek(20)
            _ = try await show(Timecode(preview: preview, duration: 100, rate: .r30, typed: "00:00:00:20"), blur: false)
            let field = try #require(window.firstResponder as? NSTextView)
            #expect(field.selectedRange().length == 11)
            for letter in text { try await key(0, String(letter)) }
            try await key(stop.0, stop.1)
            #expect(preview.frame == frame, "\(text)")
            #expect(!(window.firstResponder is NSTextView))
        }
        _ = try await show(Timecode(preview: preview, duration: 100, rate: .r30, typed: "00:00:00:20"), blur: false)
        try await key(0, "x")
        try await key(36, "\r")
        for _ in 0..<50 where (window.firstResponder as? NSTextView)?.string != "x" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(preview.frame == 20 && (window.firstResponder as? NSTextView)?.string == "x", "no time: the field stays")
    }

    @Test func severalClipsShareTabsAndTakeTheSameValue() async throws {
        let editor = Editor(file: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/project.json"))
        defer { window.close() }
        let video = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 10, width: 1920, height: 1080, hasAudio: true), photo = Media(url: URL(filePath: "/p.png"), kind: .image, width: 800, height: 800), song = Media(url: URL(filePath: "/a.m4a"), kind: .audio, seconds: 9, hasAudio: true)
        editor.edit { p in
            p.media = [video, photo, song]
            p.place(Clip(mediaID: video.id, duration: 100, scale: 0.5, x: 10), on: p.tracks[0].id)
            p.place(Clip(mediaID: photo.id, start: 100, duration: 50, scale: 2), on: p.tracks[0].id)
            p.place(Clip(text: TextStyle(), duration: 50), on: nil)
            p.place(Clip(mediaID: song.id, duration: 50), on: nil)
        }
        let clips = editor.project.tracks.flatMap(\.clips), text = clips[0], film = clips[1], still = clips[2], sound = clips[3], inspector = Inspector(editor: editor)
        #expect(inspector.tabs(for: [film]) == ["Video", "Audio", "Speed", "Animation", "Color"])
        #expect(inspector.tabs(for: [film, still]) == ["Video", "Animation", "Color"])
        #expect(inspector.tabs(for: [sound, film]) == ["Audio", "Speed"] && inspector.tabs(for: [film, text]) == ["Animation"] && inspector.tabs(for: [text, sound]).isEmpty)
        #expect([film, still].differ(\.scale) && ![film, still].differ(\.opacity))
        editor.selection = [film.id, still.id]
        #expect(editor.chosen.map(\.id) == [film.id, still.id])
        let host = try await show(Inspector(editor: editor)), areas = fields(host).sorted { $0.convert($0.bounds.origin, to: nil).y > $1.convert($1.bounds.origin, to: nil).y }
        // The first box is Scale. Both clips get the value that the first one is dragged to.
        mouse(.leftMouseDown, areas[0], 0)
        for x in [3.0, 13, 23] { mouse(.leftMouseDragged, areas[0], x) }
        mouse(.leftMouseUp, areas[0], 23)
        #expect(editor.chosen.allSatisfy { abs($0.scale - 0.7) < 1e-9 } && editor.project.clip(film.id)!.x == 10)
        editor.undo()
        #expect(editor.project.clip(still.id)!.scale == 2)
        editor.updateTrack(editor.project.tracks[editor.project.mainIndex].id) { $0.locked = true }
        try await Task.sleep(for: .milliseconds(100))
        mouse(.leftMouseDown, areas[0], 0)
        for x in [3.0, 13] { mouse(.leftMouseDragged, areas[0], x) }
        mouse(.leftMouseUp, areas[0], 13)
        #expect(editor.project.clip(film.id)!.scale == 0.5 && editor.chosen.count == 2)
    }
}
}
