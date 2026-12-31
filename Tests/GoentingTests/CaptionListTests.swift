import AppKit
import SwiftUI
import Testing
@testable import Goenting

extension TypingTests {
    /// Clicks, types and scrolls in the real list. The window only claims to be key, so the user's front app keeps the keyboard.
    @Suite(.serialized) @MainActor
    final class CaptionListTests {
        private final class KeyWindow: NSWindow {
            override var isKeyWindow: Bool { true }
            override var canBecomeKey: Bool { true }
        }
        let editor = Editor()
        private let window = KeyWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        isolated deinit { window.orderOut(nil) }
        var ids: [UUID] { editor.project.captions.map(\.id) }

        /// `count` captions of one second, on two tracks and with a title that is none.
        private func open(_ count: Int) async throws -> NSScrollView {
            var tracks = [Track(kind: .text), Track(kind: .text), Track(kind: .video, isMain: true)]
            for i in 0..<count { tracks[i % 2].clips.append(Clip(text: TextStyle(string: "caption \(i)"), start: i * 30, duration: 30, caption: true)) }
            tracks[0].clips.append(Clip(text: TextStyle(string: "a title"), start: count * 30, duration: 30))
            editor.edit { $0.tracks = tracks }
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: CaptionsPanel(editor: editor).modifier(PanelStyle()).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).environment(\.colorScheme, .dark))
            // Buttons in a scroll view only take clicks in a window that is on. This one is far outside every screen, and clear.
            window.alphaValue = 0
            window.setFrameOrigin(CGPoint(x: -20000, y: -20000))
            window.orderBack(nil)
            try await wait()
            func scroller(_ view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(scroller).first }
            return try #require(scroller(window.contentView!))
        }
        private func wait(_ milliseconds: Int = 120) async throws { try await Task.sleep(for: .milliseconds(milliseconds)); window.contentView?.layoutSubtreeIfNeeded() }

        private func click(_ list: NSScrollView, row: Int) async throws {
            let place = list.documentView!.convert(CGPoint(x: 200, y: 6 + 40 * Double(row) + 20), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                // The gestures of SwiftUI look at the button between the events.
                try await wait(40)
            }
            try await wait()
        }
        private func type(_ text: String, _ code: UInt16 = 0) async throws {
            window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
            try await wait(60)
        }
        private func save(_ name: String) throws {
            guard let folder = ProcessInfo.processInfo.environment["GOENTING_RENDER"], let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: name + ".png"))
        }

        @Test func closingTheProjectKeepsWhatIsBeingTyped() async throws {
            let list = try await open(3)
            for _ in 0..<2 { try await click(list, row: 1) }
            (window.firstResponder as? NSTextView)?.selectAll(nil)
            try await type("z")
            #expect(editor.project.captions[1].text?.string == "caption 1")
            editor.finishTyping?()
            #expect(editor.project.captions[1].text?.string == "z")
        }

        @Test func clickGoesThereAndASecondClickEdits() async throws {
            let list = try await open(8)
            #expect(ids.count == 8 && editor.project.captions.map { $0.text!.string }.prefix(3) == ["caption 0", "caption 1", "caption 2"])
            try await click(list, row: 2)
            #expect(editor.selection == [ids[2]] && editor.preview.frame == 60 && !(window.firstResponder is NSText))
            try await click(list, row: 2)
            let field = try #require(window.firstResponder as? NSTextView)
            #expect(field.string == "caption 2")
            field.selectAll(nil)
            for c in ["n", "e", "w"] { try await type(c) }
            #expect(editor.project.captions[2].text?.string == "caption 2", "nothing changes while typing")
            try save("captions-editing")
            try await type("\r", 36)
            #expect(editor.project.captions[2].text?.string == "new" && !(window.firstResponder is NSText))
            editor.undo()
            #expect(editor.project.captions[2].text?.string == "caption 2", "one step for the row")
            editor.redo()

            try await click(list, row: 2)
            try await type("x")
            try await type("\u{1b}", 53)
            #expect(editor.project.captions[2].text?.string == "new" && !(window.firstResponder is NSText), "Escape changes nothing")

            // Another row takes over: what was typed is kept.
            try await click(list, row: 2)
            try await type("x")
            try await click(list, row: 4)
            #expect(editor.project.captions[2].text?.string.contains("x") == true && editor.selection == [ids[4]] && editor.preview.frame == 120)
            try await click(list, row: 4)
            (window.firstResponder as? NSTextView)?.selectAll(nil)
            try await type(" ")
            try await type("\r", 36)
            #expect(editor.project.captions[4].text?.string == "caption 4", "a caption is not emptied")

            editor.edit { for t in $0.tracks.indices { $0.tracks[t].locked = true } }
            try await click(list, row: 4)
            #expect(!(window.firstResponder is NSText), "a locked track is not edited")
        }

        @Test func followsThePlaybackUntilTheUserScrolls() async throws {
            let list = try await open(1500), preview = editor.preview
            func top() -> Double { list.contentView.bounds.minY }
            func shows(_ row: Int) -> Bool { list.contentView.bounds.contains(CGPoint(x: 100, y: 6 + 40 * Double(row) + 20)) }
            #expect(abs(list.documentView!.frame.height - 60012) < 1)
            preview.seek(1200 * 30)
            try await wait()
            #expect(top() == 0, "only playback moves the list")
            preview.player.isMuted = true
            preview.togglePlay()
            try await wait(400)
            #expect(preview.isPlaying && shows(1200), "\(top())")
            try save("captions-long")
            let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 4000, wheel2: 0, wheel3: 0)!
            list.scrollWheel(with: NSEvent(cgEvent: wheel)!)
            try await wait(300)
            let place = top()
            #expect(!shows(1200))
            preview.seek(1210 * 30)
            try await wait(300)
            #expect(top() == place, "the list stays where the user put it")
            preview.togglePlay()
            try await wait()
            preview.togglePlay()
            try await wait(400)
            #expect(shows(1210), "a new start follows again")
            preview.togglePlay()

            // The playhead alone, inside one caption, then edits of the project.
            let clock = ContinuousClock()
            var frame = 0
            let still = clock.measure { for i in 0..<29 { preview.seek(1210 * 30 + i); window.contentView?.layoutSubtreeIfNeeded(); frame = i } }
            let across = clock.measure { for i in 0..<29 { preview.seek(1210 * 30 + i * 30); window.contentView?.layoutSubtreeIfNeeded() } }
            let edits = clock.measure { for i in 0..<29 { editor.edit("drag:x") { $0.tracks[0].clips[3].x = Double(i) }; window.contentView?.layoutSubtreeIfNeeded() } }
            window.contentView = nil
            let bare = clock.measure { for i in 0..<29 { editor.edit("drag:y") { $0.tracks[0].clips[3].x = Double(-i) } } }
            print("TIMING 1500 captions, per step: edit without the list \(bare / 29), playhead \(still / 29), into another caption \(across / 29), edit \(edits / 29)")
            #expect(frame == 28 && still / 29 < .milliseconds(8) && (edits - bare) / 29 < .milliseconds(30))
        }

        @Test func findsTheRowAndTheProblems() {
            let captions = [Clip(text: TextStyle(string: "one"), start: 10, duration: 20, caption: true), Clip(text: TextStyle(string: "two"), start: 40, duration: 20, caption: true)]
            #expect([0, 10, 29, 30, 40, 60].map { CaptionFollower.row(captions, at: $0) } == [nil, captions[0].id, captions[0].id, nil, captions[1].id, nil])
            func problems(_ text: String, _ frames: Int) -> [CaptionProblem] { CaptionProblem.allCases.filter { $0.found(in: Clip(text: TextStyle(string: text), duration: frames, caption: true), .r30) } }
            #expect(problems("hello there", 30).isEmpty && problems("hello there, you", 20) == [.fast] && problems("hi", 211) == [.stays] && problems("a\nb\nc", 60) == [.long])
        }

        @Test(.enabled(if: ProcessInfo.processInfo.environment["GOENTING_RENDER"] != nil)) func renders() async throws {
            let list = try await open(9)
            editor.edit { p in
                p.tracks[0].clips[1].text!.string = "This caption has far more words than anyone can read in one second,\nand it runs over two lines"
                p.tracks[1].clips[0].text!.string = "Senang banget akhirnya\nsampai di Labuan Bajo"
            }
            try await click(list, row: 1)
            editor.preview.seek(100)
            try await wait()
            try save("captions-list")
        }
    }
}
