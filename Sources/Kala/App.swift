import SwiftUI

@main
struct KalaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Kala", id: "editor") {
            RootView(delegate: delegate)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1500, height: 940)
        .commands {
            let editor = delegate.editor
            let home = editor.file == nil, exporting = delegate.exporter.target != nil
            // On the page of KALA Photo the Edit menu works on photos.
            let photo = delegate.photo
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
                Button((photo?.undoName ?? editor.undoName).map { "Undo \($0)" } ?? "Undo") { typing?.undo() ?? photo?.undo() ?? editor.undo() }.keyboardShortcut("z")
                Button((photo?.redoName ?? editor.redoName).map { "Redo \($0)" } ?? "Redo") { typing?.redo() ?? photo?.redo() ?? editor.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .pasteboard) {
                Button("Cut") { typed(#selector(NSText.cut(_:))) ? () : editor.cutSelection() }.keyboardShortcut("x")
                Button("Copy") { typed(#selector(NSText.copy(_:))) ? () : photo?.copy() ?? editor.copySelection() }.keyboardShortcut("c")
                Button("Paste") { typed(#selector(NSText.paste(_:))) ? () : photo?.paste() ?? editor.paste() }.keyboardShortcut("v")
                Menu("Paste Attributes") {
                    Button("All") { editor.pasteAttributes(.all) }.keyboardShortcut("v", modifiers: [.command, .option])
                    Divider()
                    ForEach(Attributes.named, id: \.value) { item in Button(item.name) { editor.pasteAttributes(item.value) } }
                }
                .disabled(editor.copied == nil || !editor.canEditSelection)
                Button("Duplicate") { editor.duplicate() }.keyboardShortcut("d").disabled(editor.selection.isEmpty)
                Divider()
                Button("Select All") { typed(#selector(NSText.selectAll(_:))) ? () : photo?.selectAll() ?? editor.selectAll() }.keyboardShortcut("a")
                Button("Select All to the Left") { editor.selectToTheLeft() }.disabled(home)
                Button("Select All to the Right") { editor.selectToTheRight() }.keyboardShortcut("a", modifiers: [.command, .shift]).disabled(home)
            }
            CommandGroup(before: .toolbar) {
                ViewMenu(editor: editor)
                Divider()
            }
            CommandMenu("Clip") {
                Button("Split") { editor.split() }.keyboardShortcut("b").disabled(home)
                Button("Delete Left") { editor.splitAndDelete(.leading) }.disabled(home)
                Button("Delete Right") { editor.splitAndDelete(.trailing) }.disabled(home)
                Button("Delete") { editor.deleteSelection() }.disabled(!editor.canEditSelection)
                Button("Join With Next Clip") { editor.join() }.disabled(!editor.canJoin)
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
            CommandMenu("Timeline") { TimelineMenu(editor: editor) }
            CommandMenu("Playback") { PlaybackMenu(editor: editor) }
        }
    }

    /// While a text field is being edited, undo and the clipboard belong to the text.
    private func typed(_ action: Selector) -> Bool { NSApp.keyWindow?.firstResponder is NSText && NSApp.sendAction(action, to: nil, from: nil) }
    private var typing: UndoManager? { (NSApp.keyWindow?.firstResponder as? NSTextView)?.undoManager }
}

// Keys without Command are not in the menus: a menu would take them from text fields. The Shortcuts popover lists them.

struct ViewMenu: View {
    @Bindable var editor: Editor
    @AppStorage("agentOpen") private var agentOpen = false
    @AppStorage("scopesOpen") private var scopesOpen = false

    var body: some View {
        // It also works while no project is open.
        ThemePicker()
        Divider()
        Group {
            Button("Zoom In") { editor.zoom(by: 1.4) }.keyboardShortcut("+")
            Button("Zoom Out") { editor.zoom(by: 1 / 1.4) }.keyboardShortcut("-")
            Button("Zoom to Fit") { editor.zoomToFit() }.disabled(editor.project.duration == 0)
            Button("Zoom to Selection") { editor.zoomToSelection() }.disabled(editor.selection.isEmpty)
            Button("Back to Last Zoom") { editor.zoomBack() }
            Divider()
            Picker("Track Height", selection: $editor.trackSize) { ForEach(TrackSize.allCases, id: \.self) { Text($0.rawValue) } }
            ForEach([TrackKind.text, .video, .audio], id: \.self) { kind in
                Toggle("Fold \(kind.rawValue.capitalized) Tracks", isOn: Binding(get: { editor.folded.contains(kind) }, set: { _ in editor.fold(kind) }))
            }
            Divider()
            Toggle("Preview Axis", isOn: $editor.skimming)
            Picker("Playhead Stickiness", selection: $editor.stick) { ForEach(Stick.allCases, id: \.self) { Text($0.rawValue) } }
            Toggle("Trackpad Taps", isOn: $editor.haptics)
            Divider()
            Toggle("Follow the Agent", isOn: $editor.followsAgent)
            Toggle("Agent Panel", isOn: $agentOpen)
            Toggle("Video Scopes", isOn: $scopesOpen)
        }
        .disabled(editor.file == nil)
    }
}

struct TimelineMenu: View {
    @Bindable var editor: Editor

    var body: some View {
        Group {
            Picker("Tool", selection: $editor.blade) {
                Text("Select Tool").tag(false)
                Text("Split Tool").tag(true)
            }
            .pickerStyle(.inline).labelsHidden()
            Divider()
            Toggle("Snapping", isOn: $editor.snapping)
            Toggle("Main Track Magnet", isOn: Binding(get: { editor.project.magnet }, set: { _ in editor.toggleMagnet() }))
            Toggle("Linkage", isOn: Binding(get: { editor.project.linked }, set: { _ in editor.toggleLinkage() }))
        }
        .disabled(editor.file == nil)
    }
}

struct PlaybackMenu: View {
    let editor: Editor

    var body: some View {
        let preview = editor.preview
        Group {
            Button(preview.isPlaying ? "Pause" : "Play") { preview.togglePlay() }
            Button("Play Forward") { preview.shuttle(.forward) }
            Button("Play Backward") { preview.shuttle(.back) }
            Divider()
            Button("Previous Frame") { editor.go(to: preview.frame - 1) }
            Button("Next Frame") { editor.go(to: preview.frame + 1) }
            Button("Previous Cut") { editor.jump(.cut, forward: false) }
            Button("Next Cut") { editor.jump(.cut, forward: true) }
            Button("Previous Marker") { editor.jump(.marker, forward: false) }
            Button("Next Marker") { editor.jump(.marker, forward: true) }
            Divider()
            Button("Go to Start") { editor.go(to: 0) }
            Button("Go to End") { editor.go(to: editor.project.duration) }
        }
        .disabled(editor.project.duration == 0)
    }
}

/// The home page, or the editor while a project is open.
private struct RootView: View {
    let delegate: AppDelegate

    var body: some View {
        if delegate.editor.file == nil {
            HomeView(home: delegate.home, exporter: delegate.exporter).environment(\.app, delegate.actions)
                .frame(minWidth: 1100, minHeight: 680)
        } else {
            EditorView(editor: delegate.editor, exporter: delegate.exporter, session: delegate.session, home: delegate.goHome, origin: delegate.home.module)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let editor = Editor()
    let exporter = Exporter()
    private(set) lazy var session = AgentSession(editor: editor)
    let home = Home(root: ProjectStore.root)
    /// While its page is shown.
    var photo: PhotoDesk? { editor.file == nil && home.module == .photo ? .shared : nil }

    func newProject() {
        guard closeProject() else { return }
        do { editor.open(try home.store.create()) } catch { home.alert = "The project could not be created. \(error.localizedDescription)" }
    }

    func goHome() { closeProject() }

    private(set) lazy var actions = AppActions(open: { [unowned self] in editor.open($0) }, create: { [unowned self] in newProject() }, makeVideo: { [unowned self] in makeVideo($0, $1) }, use: { [unowned self] in use($0, in: $1) },
                                               go: { [unowned self] in home.module = $0 }, search: { [unowned self] in home.searching = true }, show: { [unowned self] in home.shown = $0 })

    /// A project with these files on its timeline. shortcut: `feature` is not opened in the editor yet
    func makeVideo(_ files: [URL], _ feature: Feature? = nil) {
        newProject()
        guard let file = editor.file else { return }
        Task {
            let media = await editor.importFiles(files)
            if editor.file == file, !media.isEmpty { editor.add(media) }
        }
    }

    /// A found moment at the end of a project.
    func use(_ hit: FootageHit, in project: URL?) {
        if let project { guard closeProject() else { return }; editor.open(project) } else { newProject() }
        guard let file = editor.file else { return }
        Task { if editor.file == file { await Footage.shared.add(hit, to: editor) } }
    }

    /// Saves and closes. When saving fails the project stays open, so nothing is lost.
    @discardableResult
    private func closeProject() -> Bool {
        session.stop()
        Reverser.shared.cancel()
        VoiceRecorder.shared.stop(editor)
        editor.finishTyping?()
        guard editor.saveNow() else { return false }
        editor.close()
        return true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Appearance.chosen.apply()
        guard !home.store.claim() else { return }
        let alert = NSAlert()
        alert.messageText = "Kala is already open"
        alert.informativeText = "Another copy of the app is using your projects. Close that one first, so that the two do not save over each other."
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        exit(0)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before a project is open: undo could still bring a clip back.
        if ProcessInfo.processInfo.environment["KALA_PROJECT"] == nil {
            try? home.store.sweep(Reverser.shared.copies.folder)
            editor.preview.voice.clean()
            editor.preview.pictures.clean()
        }
        Task { await session.link.resume() }
        Footage.shared.exporting = { [exporter] in exporter.target != nil }
        if let path = ProcessInfo.processInfo.environment["KALA_PROJECT"] { editor.open(URL(filePath: path)) }
        PhotoDesk.shared.clip = { [editor] in editor.copied?.clips.first { $0.mediaID != nil && !$0.audioOnly || $0.adjustment } }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .scrollWheel]) { [editor, weak self] event in
            MainActor.assumeIsolated {
                editor.usedAt = .now
                if event.type == .scrollWheel { return false }
                if event.type == .keyDown { return self?.photo.map { $0.handle(event, in: NSApp.keyWindow) } ?? Self.handle(event, editor, in: NSApp.keyWindow) }
                editor.press += 1
                PhotoDesk.shared.press += 1
                return false
            } ? nil : event
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard exporter.confirmQuit(), PhotoDesk.shared.confirmQuit() else { return stay(sender) }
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
    static func handle(_ event: NSEvent, _ editor: Editor, in window: NSWindow?) -> Bool {
        guard editor.file != nil, window?.attachedSheet == nil, window?.sheetParent == nil, !(window is NSPanel) else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? "", shift = event.modifierFlags.contains(.shift)
        // A menu item has one key, and Zoom In shows the plus sign.
        if key == "=", event.modifierFlags.intersection([.command, .option, .control]) == .command {
            editor.zoom(by: 1.4)
            return true
        }
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control]), !(window?.firstResponder is NSText) else { return false }
        // The timeline lets go of snapping while N is held during a drag.
        if key == "n", editor.canvas?.isDragging == true { return false }
        // Held down, these would flicker or run away.
        if event.isARepeat, " npsmzxcabt[]`".contains(key) || editor.nudgeSwaps && [43, 47].contains(event.keyCode) { return true }
        if editor.libraryKey(key) { return true }
        let preview = editor.preview, step = shift ? 5 : 1
        switch (event.keyCode, key) {
        case (49, _): preview.togglePlay()
        case (51, _), (117, _): editor.deleteSelection()
        case (123, _): editor.go(to: preview.frame - step)
        case (124, _): editor.go(to: preview.frame + step)
        case (126, _): editor.jump(step == 1 ? .cut : .marker, forward: false)
        case (125, _): editor.jump(step == 1 ? .cut : .marker, forward: true)
        case (43, _): editor.nudge(-step)
        case (47, _): editor.nudge(step)
        case (_, "j"): preview.shuttle(.back)
        case (_, "k"): preview.shuttle(.stop)
        case (_, "l"): preview.shuttle(.forward)
        case (_, "m"): markPlayhead(editor)
        case (115, _): editor.go(to: 0)
        case (119, _): editor.go(to: editor.project.duration)
        case (_, "q"): editor.splitAndDelete(.leading)
        case (_, "w"): editor.splitAndDelete(.trailing)
        case (_, "a"): editor.blade = false
        case (_, "b"): editor.blade = true
        case (_, "n"): editor.snapping.toggle()
        case (_, "p"): editor.toggleMagnet()
        case (_, "`"): editor.toggleLinkage()
        case (_, "s"): editor.skimming.toggle()
        case (_, "["): editor.selectToTheLeft()
        case (_, "]"): editor.selectToTheRight()
        case (_, "z"): shift ? editor.zoomToFit() : editor.zoomToSelection()
        case (_, "x"): editor.zoomBack()
        case (_, "c"): editor.playheadToPointer()
        case (_, "t"): shift ? editor.foldAll() : editor.toggleCompact()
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

/// The keys, for the Shortcuts popover.
struct ShortcutList: View {
    private typealias Section = (name: String, rows: [(name: String, keys: String)])
    private static let columns: [[Section]] = [
        [("Play", [("Play or pause", "Space"), ("Play backward, stop, forward", "J K L"), ("Previous or next frame", "← →"), ("Five frames", "⇧← ⇧→"), ("Previous or next cut", "↑ ↓"),
                   ("Previous or next marker", "⇧↑ ⇧↓"), ("Start or end", "Home End"), ("Playhead to the pointer", "C"), ("Add or name marker", "M")]),
         ("View", [("Zoom in or out", "⌘+ ⌘−"), ("Zoom with the pointer", "⌘ scroll or pinch"), ("Zoom to fit", "⇧Z"), ("Zoom to selection", "Z"), ("Back to the last zoom", "X"), ("Compact tracks", "T"), ("Fold or open all groups", "⇧T"), ("Preview axis", "S")]),
         ("Project", [("Import", "⌘I"), ("Export", "⌘E"), ("Undo or redo", "⌘Z ⇧⌘Z")])],
        [("Cut", [("Select tool", "A"), ("Split tool", "B"), ("Split at the playhead", "⌘B"), ("Delete left or right of the playhead", "Q W"), ("Delete", "⌫"),
                  ("Move a cut (roll)", "⌘ drag on the cut"), ("Change the part shown (slip)", "⌥⌘ drag"), ("Detach audio", "⇧⌘S")]),
         ("Clips", [("Select all", "⌘A"), ("Select all to the left or right", "[ ]"), ("Cut, copy, paste", "⌘X ⌘C ⌘V"), ("Paste all attributes", "⌥⌘V"), ("Duplicate", "⌘D"), ("Drag a copy", "⌥ drag"),
                    ("Move by 1 or 5 frames", ", .  or  ⇧, ⇧."), ("Swap with the next on the main track", ", .")]),
         ("Timeline", [("Snapping", "N"), ("Drag without snapping", "Hold N"), ("Move the playhead slowly", "⌘ drag"), ("Main track magnet", "P"), ("Linkage", "` (backtick)")])],
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 36) {
            ForEach(Self.columns.indices, id: \.self) { column in
                Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 7) {
                    ForEach(Self.columns[column], id: \.name) { section in
                        Text(section.name).fontWeight(.semibold).padding(.top, section.name == Self.columns[column][0].name ? 0 : 8).accessibilityAddTraits(.isHeader)
                        ForEach(section.rows, id: \.name) { row in
                            GridRow { Text(row.name); Text(row.keys).foregroundStyle(Theme.dim) }
                        }
                    }
                }
            }
        }
        .padding(16)
    }
}
