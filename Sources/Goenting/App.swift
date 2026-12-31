import SwiftUI

@main
struct GoentingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Goenting", id: "editor") {
            RootView(delegate: delegate)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1500, height: 940)
        .commands {
            let editor = delegate.editor
            let home = editor.file == nil, exporting = delegate.exporter.target != nil
            CommandGroup(replacing: .newItem) {
                Button("New Project") { delegate.newProject() }.keyboardShortcut("n")
                Divider()
                Button("Import…") { importPanel(editor) }.keyboardShortcut("i").disabled(home)
                Button("Export…") { delegate.exporter.start(editor) }.keyboardShortcut("e").disabled(editor.project.duration == 0 || exporting)
            }
            CommandGroup(replacing: .saveItem) {
                Button(home ? "Close Window" : "Close Project") { home ? NSApp.keyWindow?.performClose(nil) : delegate.goHome() }
                    .keyboardShortcut("w")
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { typing?.undo() ?? editor.undo() }.keyboardShortcut("z")
                Button("Redo") { typing?.redo() ?? editor.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .pasteboard) {
                Button("Cut") { typed(#selector(NSText.cut(_:))) ? () : editor.cutSelection() }.keyboardShortcut("x")
                Button("Copy") { typed(#selector(NSText.copy(_:))) ? () : editor.copySelection() }.keyboardShortcut("c")
                Button("Paste") { typed(#selector(NSText.paste(_:))) ? () : editor.paste() }.keyboardShortcut("v")
                Menu("Paste Attributes") {
                    Button("All") { editor.pasteAttributes(.all) }.keyboardShortcut("v", modifiers: [.command, .option])
                    Divider()
                    ForEach(Attributes.named, id: \.value) { item in Button(item.name) { editor.pasteAttributes(item.value) } }
                }
                .disabled(editor.copied == nil || !editor.canEditSelection)
                Button("Duplicate") { editor.duplicate() }.keyboardShortcut("d").disabled(editor.selection.isEmpty)
                Divider()
                Button("Select All") { typed(#selector(NSText.selectAll(_:))) ? () : editor.selectAll() }.keyboardShortcut("a")
                Button("Select All to the Right") { editor.selectToTheRight() }.keyboardShortcut("a", modifiers: [.command, .shift]).disabled(home)
            }
            CommandMenu("Clip") {
                Button("Split") { editor.split() }.keyboardShortcut("b").disabled(home)
                Button("Delete Left") { editor.splitAndDelete(.leading) }.disabled(home)
                Button("Delete Right") { editor.splitAndDelete(.trailing) }.disabled(home)
                Button("Delete") { editor.deleteSelection() }.disabled(!editor.canEditSelection)
                Divider()
                Button("Freeze Frame") { editor.freeze() }.disabled(!editor.canFreeze)
                Button("Reverse") { Reverser.shared.start(editor) }.disabled(!editor.free.contains { editor.project.reversal(of: $0) != nil })
                Button("Crop…") { editor.cropping = editor.croppable?.id }.disabled(editor.croppable == nil)
                Button("Add Adjustment Layer") { editor.addAdjustment() }.disabled(home)
                Divider()
                Button("Detach Audio") { editor.detachSound() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!editor.project.canDetach(editor.selection))
                Button("Reattach Audio") { editor.attachSound() }.disabled(!editor.project.canAttach(editor.selection))
                Divider()
                Button("Add Marker") { markPlayhead(editor) }.disabled(editor.project.duration == 0)
            }
        }
    }

    /// While a text field is being edited, undo and the clipboard belong to the text.
    private func typed(_ action: Selector) -> Bool { NSApp.keyWindow?.firstResponder is NSText && NSApp.sendAction(action, to: nil, from: nil) }
    private var typing: UndoManager? { (NSApp.keyWindow?.firstResponder as? NSTextView)?.undoManager }
}

/// The home page, or the editor while a project is open.
private struct RootView: View {
    let delegate: AppDelegate

    var body: some View {
        if delegate.editor.file == nil {
            HomeView(home: delegate.home, exporter: delegate.exporter, open: delegate.editor.open, create: delegate.newProject)
                .frame(minWidth: 1100, minHeight: 680)
        } else {
            EditorView(editor: delegate.editor, exporter: delegate.exporter, session: delegate.session, home: delegate.goHome)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let editor = Editor()
    let exporter = Exporter()
    private(set) lazy var session = AgentSession(editor: editor)
    let home = Home(root: ProjectStore.root)

    func newProject() {
        guard closeProject() else { return }
        do { editor.open(try home.store.create()) } catch { home.alert = "The project could not be created. \(error.localizedDescription)" }
    }

    func goHome() { closeProject() }

    /// Saves and closes. When saving fails the project stays open, so nothing is lost.
    @discardableResult
    private func closeProject() -> Bool {
        session.stop()
        Reverser.shared.cancel()
        VoiceRecorder.shared.stop(editor)
        guard editor.saveNow() else { return false }
        editor.close()
        return true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !home.store.claim() else { return }
        let alert = NSAlert()
        alert.messageText = "Goenting is already open"
        alert.informativeText = "Another copy of the app is using your projects. Close that one first, so that the two do not save over each other."
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        exit(0)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before a project is open: undo could still bring a clip back.
        if ProcessInfo.processInfo.environment["GOENTING_PROJECT"] == nil { try? home.store.sweep(Reverser.shared.folder) }
        Footage.shared.exporting = { [exporter] in exporter.target != nil }
        if let path = ProcessInfo.processInfo.environment["GOENTING_PROJECT"] { editor.open(URL(filePath: path)) }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [editor] event in
            MainActor.assumeIsolated { Self.handle(event, editor) } ? nil : event
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard exporter.confirmQuit() else { return stay(sender) }
        guard !closeProject() else {
            guard exporter.target != nil else { return .terminateNow }
            Task { await exporter.stop(); sender.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
        let alert = NSAlert()
        alert.messageText = "The project could not be saved"
        alert.informativeText = "\(editor.alert ?? "") If you quit now, your latest changes are lost."
        editor.alert = nil
        alert.addButton(withTitle: "Go Back")
        alert.addButton(withTitle: "Quit Without Saving")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateNow }
        return stay(sender)
    }

    /// Closing the window asks to quit too, so it may be gone.
    private func stay(_ sender: NSApplication) -> NSApplication.TerminateReply {
        sender.windows.first { $0.identifier?.rawValue == "editor" }?.makeKeyAndOrderFront(nil)
        return .terminateCancel
    }

    /// Single-key shortcuts. Menus cannot own these, they would swallow typing in text fields.
    private static func handle(_ event: NSEvent, _ editor: Editor) -> Bool {
        let window = NSApp.keyWindow
        guard editor.file != nil, event.modifierFlags.isDisjoint(with: [.command, .option, .control]),
              !(window?.firstResponder is NSText), window?.attachedSheet == nil, !(window is NSPanel) else { return false }
        if let key = event.charactersIgnoringModifiers?.lowercased(), editor.libraryKey(key) { return true }
        let preview = editor.preview, step = event.modifierFlags.contains(.shift) ? 10 : 1
        switch (event.keyCode, event.charactersIgnoringModifiers?.lowercased()) {
        case (49, _): preview.togglePlay()
        case (51, _), (117, _): editor.deleteSelection()
        case (123, _): preview.seek(max(0, preview.frame - step))
        case (124, _): preview.seek(min(editor.project.duration, preview.frame + step))
        case (126, _): editor.jump(step == 1 ? .cut : .marker, forward: false)
        case (125, _): editor.jump(step == 1 ? .cut : .marker, forward: true)
        case (43, _): editor.nudge(-step)
        case (47, _): editor.nudge(step)
        case (_, "j"): preview.shuttle(.back)
        case (_, "k"): preview.shuttle(.stop)
        case (_, "l"): preview.shuttle(.forward)
        case (_, "m"): markPlayhead(editor)
        case (115, _): preview.seek(0)
        case (119, _): preview.seek(editor.project.duration)
        case (_, "q"): editor.splitAndDelete(.leading)
        case (_, "w"): editor.splitAndDelete(.trailing)
        default: return false
        }
        return true
    }
}

/// M adds a marker. On a marker it asks for the name.
@MainActor
func markPlayhead(_ editor: Editor) {
    if let (marker, new) = editor.mark(), !new { nameMarker(marker, editor) }
}

@MainActor
func nameMarker(_ marker: Marker, _ editor: Editor) {
    let alert = NSAlert(), field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    alert.messageText = "Marker at \(timecode(marker.frame, editor.project.rate))"
    field.stringValue = marker.name
    field.placeholderString = "Name"
    field.setAccessibilityLabel("Marker name")
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    for title in ["Save", "Cancel", "Delete Marker"] { alert.addButton(withTitle: title) }
    switch alert.runModal() {
    case .alertFirstButtonReturn: editor.name(marker.id, field.stringValue)
    case .alertThirdButtonReturn: editor.remove(marker: marker.id)
    default: break
    }
}

@MainActor
func importPanel(_ editor: Editor) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes = [.movie, .audio, .image]
    guard panel.runModal() == .OK else { return }
    Task { await editor.importFiles(panel.urls) }
}
