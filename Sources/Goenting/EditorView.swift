import SwiftUI

enum Theme {
    static let window = color(0x0C0C0D)
    static let panel = color(0x1B1B1D)
    static let header = color(0x262629)
    static let control = color(0x2F2F33)
    static let accent = color(0x00C1CD)
    static let text = color(0xE6E6E8)
    static let dim = color(0x9A9AA0)
    static func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// The CapCut arrangement: library, player and inspector on top, timeline below. The agent is a column on the right.
struct EditorView: View {
    let editor: Editor
    let exporter: Exporter
    let session: AgentSession
    /// Leaves the project for the home page. The button is hidden without it.
    var home: (() -> Void)?
    @AppStorage("libraryWidth") private var library = 600.0
    @AppStorage("inspectorWidth") private var inspector = 390.0
    @AppStorage("timelineHeight") private var timeline = 390.0
    @AppStorage("agentWidth") private var agent = 320.0
    @AppStorage("agentOpen") private var agentOpen = false
    @AppStorage("scopesOpen") private var scopesOpen = false
    @State private var fullPlayer = false
    @State private var places = AgentPlaces()
    /// The least width for library, player and inspector side by side: 420, 380, 300 and two gaps.
    private static let columns = 1112.0

    var body: some View {
        VStack(spacing: 0) {
            TopBar(editor: editor, exporter: exporter, home: home, agentOpen: $agentOpen)
            GeometryReader { area in
                let width = min(max(agent, 270), 480, max(270, area.size.width - 6 - Self.columns))
                HStack(spacing: 0) {
                    if fullPlayer { player } else { panels }
                    if agentOpen {
                        Splitter(axis: .horizontal, value: $agent, current: width, inverted: true)
                        AgentPanel(agent: editor.agent, session: session).modifier(PanelStyle()).frame(width: width).agentPanel("agent", places)
                    }
                }
            }
        }
        .padding([.horizontal, .bottom], 6)
        .background(Theme.window)
        .foregroundStyle(Theme.text)
        .font(.system(size: 12))
        .tint(Theme.accent)
        .overlay { AgentCursor(editor: editor, places: places).allowsHitTesting(false) }
        .coordinateSpace(.named("editor"))
        .frame(minWidth: Self.columns + (agentOpen ? 288 : 12), minHeight: 680)
        .ignoresSafeArea()
        .sheet(isPresented: .constant(exporter.progress != nil)) {
            VStack(spacing: 14) {
                Text("Exporting \(Int((exporter.progress ?? 0) * 100))%").font(.headline).monospacedDigit()
                ProgressView(value: exporter.progress ?? 0).frame(width: 280)
                Button("Cancel", role: .cancel) { exporter.cancel() }.keyboardShortcut(.cancelAction)
            }
            .padding(24)
            .interactiveDismissDisabled()
        }
        .sheet(isPresented: .constant(Reverser.shared.progress != nil)) {
            VStack(spacing: 14) {
                Text("Reversing \(Int((Reverser.shared.progress ?? 0) * 100))%").font(.headline).monospacedDigit()
                ProgressView(value: Reverser.shared.progress ?? 0).frame(width: 280)
                Button("Cancel", role: .cancel) { Reverser.shared.cancel() }.keyboardShortcut(.cancelAction)
            }
            .padding(24)
            .interactiveDismissDisabled()
        }
        .sheet(item: Binding(get: { Footage.shared.tidying }, set: { Footage.shared.tidying = $0 })) { TidyView(editor: editor, footage: .shared, request: $0) }
        .sheet(isPresented: Binding(get: { editor.cropping != nil }, set: { if !$0 { editor.cropping = nil } })) {
            if let clip = editor.cropping.flatMap(editor.project.clip) { CropView(editor: editor, clip: clip) }
        }
        .alert("Goenting", isPresented: Binding(get: { editor.alert != nil }, set: { if !$0 { editor.alert = nil } })) {
            Button("OK") {}
        } message: { Text(editor.alert ?? "") }
    }

    private var panels: some View {
        GeometryReader { area in
            let bottom = min(max(timeline, 180), area.size.height - (scopesOpen ? 400 : 300))
            let right = min(max(inspector, 300), 520, area.size.width - 420 - 392)
            let left = min(max(library, 420), area.size.width - right - 392)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    LibraryPanel(editor: editor).modifier(PanelStyle()).frame(width: left).agentPanel("library", places)
                    Splitter(axis: .horizontal, value: $library, current: left)
                    player
                    Splitter(axis: .horizontal, value: $inspector, current: right, inverted: true)
                    Inspector(editor: editor).modifier(PanelStyle()).frame(width: right).agentPanel("inspector", places)
                }
                Splitter(axis: .vertical, value: $timeline, current: bottom, inverted: true)
                VStack(spacing: 0) {
                    Toolbar(editor: editor)
                    TimelineView(editor: editor, places: places)
                }
                .modifier(PanelStyle())
                .frame(height: bottom)
                .agentPanel("timeline", places)
            }
        }
    }

    private var player: some View {
        GeometryReader { area in
            VStack(spacing: 6) {
                PlayerPanel(editor: editor, full: $fullPlayer).modifier(PanelStyle()).agentPanel("player", places)
                    .overlay(alignment: .topTrailing) {
                        Button { scopesOpen.toggle() } label: {
                            Image(systemName: "waveform.path.ecg.rectangle").font(.system(size: 14))
                                .foregroundStyle(scopesOpen ? Theme.accent : Theme.text).frame(width: 40, height: 46).contentShape(.rect)
                        }
                        .buttonStyle(.plain).help("Video scopes").accessibilityLabel("Video scopes").accessibilityAddTraits(scopesOpen ? .isSelected : [])
                    }
                if scopesOpen {
                    // The player keeps 260 points, or its picture disappears.
                    ScopesView(editor: editor).modifier(PanelStyle()).frame(height: min(220, max(120, area.size.height - 266)))
                }
            }
        }
    }
}

extension Editor {
    /// The selected clips that can be changed: those on tracks that are not locked.
    var free: [Clip] { project.tracks.filter { !$0.locked }.flatMap(\.clips).filter { selection.contains($0.id) } }
}

struct PanelStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.panel).clipShape(.rect(cornerRadius: 6))
    }
}

/// The gap between two panels, dragged to resize them.
private struct Splitter: View {
    let axis: Axis
    @Binding var value: Double
    let current: Double
    var inverted = false
    @State private var origin: Double?

    var body: some View {
        Color.clear
            .frame(width: axis == .horizontal ? 6 : nil, height: axis == .vertical ? 6 : nil)
            .contentShape(.rect)
            .pointerStyle(axis == .horizontal ? .columnResize : .rowResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    if origin == nil { origin = current }
                    let moved = axis == .horizontal ? drag.translation.width : drag.translation.height
                    value = origin! + (inverted ? -moved : moved)
                }
                .onEnded { _ in origin = nil })
    }
}

private struct TopBar: View {
    let editor: Editor
    let exporter: Exporter
    let home: (() -> Void)?
    @Binding var agentOpen: Bool
    @State private var showVersions = false
    @State private var showShortcuts = false

    private let shortcuts = [
        ("Play or pause", "Space"), ("Split", "⌘B"), ("Delete left", "Q"), ("Delete right", "W"), ("Delete", "⌫"),
        ("Undo", "⌘Z"), ("Redo", "⇧⌘Z"), ("Previous or next frame", "← →"), ("Ten frames", "⇧← ⇧→"),
        ("Back a second, stop, play or 2x", "J K L"), ("Previous or next cut", "↑ ↓"), ("Previous or next marker", "⇧↑ ⇧↓"), ("Add or name marker", "M"),
        ("Nudge clips by 1 or 10 frames", ", .  or  ⇧, ⇧."), ("Cut, copy, paste", "⌘X ⌘C ⌘V"), ("Paste all attributes", "⌥⌘V"), ("Duplicate", "⌘D"),
        ("Select all, or all to the right", "⌘A  ⇧⌘A"), ("Detach audio", "⇧⌘S"), ("Move a cut (roll)", "⌘ drag on the cut"), ("Change the part shown (slip)", "⌥ drag"),
        ("Zoom timeline", "⌘ scroll or pinch"), ("Import", "⌘I"), ("Export", "⌘E"),
    ]

    var body: some View {
        ZStack {
            Text(editor.project.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle).padding(.horizontal, 300)
            HStack(spacing: 8) {
                if let home {
                    Button(action: home) { Label("Home", systemImage: "house").padding(.horizontal, 10).frame(height: 24).contentShape(.rect) }
                        .background(Theme.control, in: .rect(cornerRadius: 4))
                }
                if let saved = editor.savedAt {
                    Button { showVersions = true } label: {
                        Text("Auto saved: \(saved.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)))")
                            .foregroundStyle(Theme.dim).monospacedDigit().contentShape(.rect)
                    }
                    .help("Earlier versions")
                    .popover(isPresented: $showVersions, arrowEdge: .bottom) { VersionList(editor: editor) }
                }
                Spacer()
                Button { agentOpen.toggle() } label: { Label("Agent", systemImage: "sparkles").padding(.horizontal, 10).frame(height: 24).contentShape(.rect) }
                    .foregroundStyle(agentOpen ? Theme.accent : Theme.text)
                    .background(Theme.control, in: .rect(cornerRadius: 4))
                    .help(agentOpen ? "Close the agent" : "Open the agent").accessibilityAddTraits(agentOpen ? .isSelected : [])
                Button { showShortcuts = true } label: { Label("Shortcuts", systemImage: "keyboard").padding(.horizontal, 10).frame(height: 24) }
                    .background(Theme.control, in: .rect(cornerRadius: 4))
                    .popover(isPresented: $showShortcuts, arrowEdge: .bottom) {
                        Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 7) {
                            ForEach(shortcuts, id: \.0) { row in
                                GridRow { Text(row.0); Text(row.1).foregroundStyle(.secondary) }
                            }
                        }
                        .padding(16)
                    }
                Button { exporter.start(editor) } label: { Label("Export", systemImage: "square.and.arrow.up").fontWeight(.semibold).padding(.horizontal, 12).frame(height: 24) }
                    .foregroundStyle(.black)
                    .background(Theme.accent, in: .rect(cornerRadius: 4))
                    .opacity(editor.project.duration == 0 ? 0.4 : 1)
                    .disabled(editor.project.duration == 0)
            }
            .buttonStyle(.plain)
            .padding(.leading, 76)
        }
        .frame(height: 38)
        .contentShape(.rect)
        .gesture(WindowDragGesture())
    }
}
