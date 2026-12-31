import AVFoundation
import SwiftUI

/// Memes or sound effects: the library on this Mac, and online results on request.
struct MemePanel<Side: View>: View {
    let editor: Editor
    let kind: MemeItem.Kind
    let store: MemeStore
    /// Extra entries above the categories.
    @ViewBuilder let side: Side
    @State private var category = "All"
    @State private var search = ""
    @State private var online: [MemeItem] = []
    @State private var searching: Task<Void, Never>?
    @AppStorage("memesFreeOnly") private var freeOnly = false

    var body: some View {
        let mine = store.items.filter { $0.kind == kind }
        let shown = mine.filter { item in
            (category == "All" || (category == "Favorites" ? item.favourite : item.category == category))
                && (!freeOnly || item.licence == .free) && (search.isEmpty || item.matches(search))
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        HStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 2) {
                    side
                    ForEach(categories(mine), id: \.self) { name in SideButton(name: name, active: category == name) { category = name } }
                }
            }
            .padding(10).frame(width: 128)
            Theme.seam.frame(width: 1)
            VStack(spacing: 10) {
                bar
                if let problem = store.problem {
                    HStack(alignment: .top) {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                        Spacer()
                        Button("Dismiss", systemImage: "xmark") { store.problem = nil }.labelStyle(.iconOnly).buttonStyle(.pointing)
                    }
                    .padding(8).background(Theme.control, in: .rect(cornerRadius: 4))
                }
                if shown.isEmpty && online.isEmpty && searching == nil {
                    VStack(spacing: 8) {
                        Image(systemName: kind == .meme ? "face.smiling" : "waveform").font(.system(size: 28))
                        Text(search.isEmpty ? "Nothing here yet. Drop your own files here" : "Nothing in your library. Press Return to search online")
                    }
                    .foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            grid(shown)
                            if searching != nil { ProgressView("Searching online").controlSize(.small).frame(maxWidth: .infinity) }
                            let new = online.filter { item in !store.items.contains { $0.id == item.id } }
                            if !new.isEmpty {
                                Text("Online").fontWeight(.semibold)
                                grid(new)
                                Text("Made using Openverse, not endorsed or certified by it. Check the licence at the source before you publish.")
                                    .font(.system(size: 10)).foregroundStyle(Theme.dim)
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
        .contentShape(.rect)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { !$0.path.hasPrefix(store.folder.path) }
            Task { await store.addFiles(files) }
            return !files.isEmpty
        }
        .onDisappear {
            store.stopSound()
            searching?.cancel()
        }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                TextField(kind == .meme ? "Search memes" : "Search sound effects", text: $search).onSubmit(searchOnline)
                Button("Search online", systemImage: "globe", action: searchOnline).labelStyle(.iconOnly).buttonStyle(.pointing)
                    .foregroundStyle(Theme.accent).disabled(words.isEmpty).opacity(words.isEmpty ? 0.35 : 1).help("Search online (Return)")
            }
            .modifier(FieldStyle(height: 28))
            Toggle("Free to use only", isOn: $freeOnly).toggleStyle(.checkbox).fixedSize()
            Menu("More", systemImage: "ellipsis") {
                Button("Add Your Files…", action: choose)
                Button("Copy Credits for This Project") {
                    let text = store.credits(for: editor.project)
                    if text.isEmpty { store.problem = "This project uses nothing that needs a credit." } else {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                }
                Button("Show Library in Finder") { NSWorkspace.shared.open(store.folder) }
            }
            .labelStyle(.iconOnly).menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(.link)
        }
        .onChange(of: search) { online = [] }
    }

    private var words: String { search.trimmingCharacters(in: .whitespaces) }

    private func categories(_ mine: [MemeItem]) -> [String] {
        ["All", "Favorites"] + Set(mine.map(\.category)).subtracting([MemeStore.own]).sorted() + [MemeStore.own]
    }

    /// Only on request: the sources limit how often they may be asked.
    private func searchOnline() {
        guard !words.isEmpty else { return }
        searching?.cancel()
        searching = Task {
            let found = await store.search(words, kind, freeOnly: freeOnly)
            guard !Task.isCancelled else { return }
            online = found
            if found.isEmpty, store.problem == nil { store.problem = "Nothing new found online for \"\(words)\"." }
            searching = nil
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = kind == .sound ? [.audio] : [.image, .movie]
        guard panel.runModal() == .OK else { return }
        Task { await store.addFiles(panel.urls) }
    }

    @ViewBuilder private func grid(_ items: [MemeItem]) -> some View {
        let columns = kind == .meme ? GridItem(.adaptive(minimum: 104, maximum: 132), spacing: 12) : GridItem(.adaptive(minimum: 200), spacing: 8)
        LazyVGrid(columns: [columns], alignment: .leading, spacing: kind == .meme ? 14 : 8) {
            ForEach(items) { item in
                Group { if kind == .meme { MemeCard(store: store, item: item) { add(item) } } else { SoundRow(store: store, item: item) { add(item) } } }
                    .modifier(MemeActions(editor: editor, store: store, item: item) { add(item) })
            }
        }
    }

    private func add(_ item: MemeItem) { Task { await store.add(item, to: editor) } }
}

struct SideButton: View {
    let name: String
    let active: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(name).lineLimit(1).foregroundStyle(active ? Theme.accent : Theme.text).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).frame(height: 28).background(active ? Theme.control : .clear, in: .rect(cornerRadius: 4)).contentShape(.rect)
        }
        .buttonStyle(.pointing)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Double-click, drag, menu and VoiceOver actions that memes and sounds share.
private struct MemeActions: ViewModifier {
    let editor: Editor
    let store: MemeStore
    let item: MemeItem
    let add: () -> Void

    func body(content: Content) -> some View {
        let url = store.url(item), used = url.map { url in editor.project.media.contains { $0.url == url } } ?? false
        content
            .pointerStyle(.link)
            .onTapGesture(count: 2, perform: add)
            .modifier(FileDrag(url: url))
            .help([item.title, item.author.map { "by \($0)" }, item.terms, item.licence.name].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n"))
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Add to timeline", add)
            .contextMenu {
                Button("Add to Timeline", action: add)
                if url != nil {
                    Button(item.favourite ? "Remove from Favorites" : "Add to Favorites") { store.update(item.id) { $0.favourite.toggle() } }
                } else {
                    Button("Save to Library") { Task { do { _ = try await store.fetch(item) } catch { store.problem = error.localizedDescription } } }
                }
                if let page = item.page { Button("Open Source Page") { NSWorkspace.shared.open(page) } }
                if let url { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                if url != nil, item.category == MemeStore.own {
                    Picker("Rights", selection: Binding(get: { item.licence }, set: { new in store.update(item.id) { $0.licence = new } })) {
                        ForEach(Licence.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                }
                if url != nil {
                    Divider()
                    Button("Move to Trash") { store.remove(item) }.disabled(used).help(used ? "This project uses it" : "Other projects may use it")
                }
            }
    }
}

/// Only files that are on this Mac can be dragged to the timeline.
private struct FileDrag: ViewModifier {
    let url: URL?
    func body(content: Content) -> some View {
        if let url { content.onDrag { NSItemProvider(object: url as NSURL) } } else { content }
    }
}

private struct LicenceMark: View {
    let licence: Licence
    var body: some View {
        let (icon, color): (String, Color) = switch licence {
        case .free: ("checkmark.circle.fill", Theme.pair(0x4CC38A, 0x1C7A3F))
        case .credit: ("person.crop.circle.fill", Theme.pair(0x6AA9F0, 0x2468B4))
        case .unclear: ("questionmark.circle.fill", Theme.pair(0xE5A13A, 0x955800))
        }
        HStack(spacing: 3) {
            Image(systemName: icon).foregroundStyle(color)
            Text(licence.name).foregroundStyle(Theme.dim)
        }
        .font(.system(size: 9.5)).lineLimit(1)
    }
}

private struct PlusButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: "plus.circle.fill").font(.system(size: 18)).symbolRenderingMode(.palette).foregroundStyle(Theme.onAccent, Theme.accent) }
            .buttonStyle(.pointing).accessibilityLabel("Add \(title) to timeline")
    }
}

private struct MemeCard: View {
    let store: MemeStore
    let item: MemeItem
    let add: () -> Void
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        let url = store.url(item)
        VStack(alignment: .leading, spacing: 4) {
            Theme.control
                .aspectRatio(1.45, contentMode: .fit)
                .overlay {
                    if let image { Image(nsImage: image).resizable().scaledToFit() }
                    else { Image(systemName: item.category == "Moving" ? "film" : "photo").font(.title2).foregroundStyle(Theme.dim) }
                }
                .overlay { if hovering, item.seconds != nil, let url { LoopingVideo(url: url).allowsHitTesting(false) } }
                .overlay(alignment: .topTrailing) {
                    if let seconds = item.seconds { Text(clock(seconds)).foregroundStyle(.white).font(.system(size: 10)).monospacedDigit().padding(.horizontal, 4).padding(.vertical, 1).background(.black.opacity(0.6), in: .rect(cornerRadius: 3)).padding(4) }
                }
                .overlay(alignment: .bottomTrailing) { PlusButton(title: item.title, action: add).padding(5).opacity(hovering ? 1 : 0) }
                .overlay(alignment: .topLeading) { if url != nil { Heart(store: store, item: item, onPicture: true).padding(5).opacity(hovering || item.favourite ? 1 : 0) } }
                .clipShape(.rect(cornerRadius: 5))
            Text(item.title).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1)
            LicenceMark(licence: item.licence)
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .task(id: url) { image = if let url { await fileThumbnail(url) } else { await store.thumbnail(item) } }
    }
}

private struct SoundRow: View {
    let store: MemeStore
    let item: MemeItem
    let add: () -> Void
    @State private var hovering = false

    var body: some View {
        let playing = store.playing == item.id
        HStack(spacing: 8) {
            Button { store.togglePlay(item) } label: {
                Image(systemName: playing ? "stop.fill" : hovering ? "play.fill" : "waveform").font(.system(size: 14))
                    .foregroundStyle(playing ? Theme.bright : .white).frame(width: 38, height: 38).background(Theme.color(0x1D4478), in: .rect(cornerRadius: 4))
            }
            .buttonStyle(.pointing).accessibilityLabel(playing ? "Stop \(item.title)" : "Play \(item.title)")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).lineLimit(1)
                HStack(spacing: 6) {
                    if let seconds = item.seconds { Text(clock(seconds)).monospacedDigit().font(.system(size: 9.5)).foregroundStyle(Theme.dim) }
                    LicenceMark(licence: item.licence)
                }
            }
            Spacer(minLength: 0)
            if item.file != nil, hovering || item.favourite { Heart(store: store, item: item) }
            if hovering { PlusButton(title: item.title, action: add) }
        }
        .padding(5)
        .background(hovering || playing ? Theme.control : Theme.header, in: .rect(cornerRadius: 5))
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture { store.togglePlay(item) }
    }
}

private struct Heart: View {
    let store: MemeStore
    let item: MemeItem
    var onPicture = false
    var body: some View {
        let (full, empty) = onPicture ? (Theme.color(0xF0616D), .white) : (Theme.pair(0xF0616D, 0xC0342A), Theme.pair(0xFFFFFF, 0x1E1E21))
        Button { store.update(item.id) { $0.favourite.toggle() } } label: {
            Image(systemName: item.favourite ? "heart.fill" : "heart").font(.system(size: 12)).foregroundStyle(item.favourite ? full : empty).shadow(radius: onPicture ? 2 : 0)
        }
        .buttonStyle(.pointing).accessibilityLabel(item.favourite ? "Remove from favorites" : "Add to favorites")
    }
}

private func clock(_ seconds: Double) -> String { seconds < 10 ? String(format: "%.1fs", seconds) : String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }

/// Plays a meme without sound while the pointer is over it.
private struct LoopingVideo: NSViewRepresentable {
    let url: URL
    func makeCoordinator() -> AVQueuePlayer { AVQueuePlayer() }
    func makeNSView(context: Context) -> NSView {
        let player = context.coordinator, view = NSView(), layer = AVPlayerLayer(player: player)
        player.isMuted = true
        // The layer keeps the looper alive for as long as it plays.
        layer.setValue(AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url)), forKey: "looper")
        view.layer = layer
        view.wantsLayer = true
        player.play()
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView, coordinator: AVQueuePlayer) { coordinator.pause() }
}
