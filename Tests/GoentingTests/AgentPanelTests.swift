import AppKit
import SwiftUI
import Testing
@testable import Goenting

/// Tests with a window that claims to be key take turns: two of them would share the typing.
@Suite(.serialized) enum KeyWindowTests {}

extension KeyWindowTests {
    /// Types into the real message field. The window only claims to be key, so the user's front app keeps the keyboard.
    @MainActor
    struct AgentPanelTests {
        private final class KeyWindow: NSWindow {
            override var isKeyWindow: Bool { true }
            override var canBecomeKey: Bool { true }
        }

        @Test func returnSendsAndKeepsTheTextWhileBusy() async throws {
            let editor = Editor(), window = KeyWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: AgentPanel(agent: editor.agent, session: AgentSession(editor: editor)))
            window.contentView?.layoutSubtreeIfNeeded()
            func field(_ view: NSView) -> NSTextField? { view as? NSTextField ?? view.subviews.lazy.compactMap(field).first }
            let input = try #require(field(window.contentView!))
            window.makeFirstResponder(input)
            func type(_ text: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) async throws {
                window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
                try await Task.sleep(for: .milliseconds(80))
            }
            try await type("a")
            try await type("b")
            let height = input.frame.height
            try await type("\r", 36, .shift)
            try await type("c")
            #expect(input.stringValue == "ab\nc" && input.frame.height > height, "Shift-Return adds a line and the field grows")
            editor.agent.status = .working
            try await Task.sleep(for: .milliseconds(80))
            try await type("\r", 36)
            #expect(input.stringValue == "ab\nc", "nothing is sent or lost while the agent works")
            editor.agent.status = .idle
            try await Task.sleep(for: .milliseconds(80))
            try await type("\r", 36)
            #expect(input.stringValue == "", "Return sends and empties the field")
        }
    }
}
