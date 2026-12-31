import SwiftUI

/// The state of the home page.
@MainActor @Observable
final class Home {
    @ObservationIgnored let store: ProjectStore
    /// Where version 0.1 kept its only project.
    @ObservationIgnored private let old: URL
    @ObservationIgnored private var covers: Task<Void, Never>?
    private(set) var cards: [ProjectCard]?
    /// Kept here: the page goes away while a project is open.
    var module = Module.home
    var alert: String?

    init(root: URL) {
        store = ProjectStore(folder: root.appending(path: "projects"))
        old = root.appending(path: "project.json")
    }

    /// Reads the list again, then redraws covers that are out of date, one at a time.
    func reload() async {
        covers?.cancel()
        let store = store, old = old
        let (list, problem) = await Task.detached { () -> ([ProjectCard]?, String?) in
            var problem: String?
            do { try store.adopt(old) } catch { problem = "The project from the first version could not be moved. It is still at \(old.path). \(error.localizedDescription)" }
            do { return (try store.list(), problem) } catch { return (nil, "The projects could not be listed. \(error.localizedDescription)") }
        }.value
        cards = list ?? cards ?? []
        if let problem { alert = problem }
        let found = cards ?? []
        covers = Task { [weak self] in
            for card in found where !Task.isCancelled {
                let new = await Task.detached(priority: .utility) { (try? await store.refreshCover(card)) == true ? store.card(card.file) : nil }.value
                if let new, let self, let i = self.cards?.firstIndex(where: { $0.file == card.file }) { self.cards![i] = new }
            }
        }
    }

    /// Runs a change to the files, shows what went wrong, and reads the list again.
    func change(_ work: @escaping (ProjectStore) throws -> Void) {
        do { try work(store) } catch { alert = error.localizedDescription }
        Task { await reload() }
    }
}

/// The pages beside the sidebar: Home for all of Kala, then its apps. Only Studio exists so far.
enum Module: String, CaseIterable {
    case home = "Home", studio = "Studio", photo = "Photo", archive = "Archive", ai = "AI"

    var icon: String {
        switch self {
        case .home: "house"
        case .studio: "film"
        case .photo: "camera"
        case .archive: "archivebox"
        case .ai: "sparkles"
        }
    }
    var about: String {
        switch self {
        case .home: ""
        case .studio: "Video editing"
        case .photo: "Photo editing and RAW processing"
        case .archive: "Media library and asset management"
        case .ai: "Smart search, tagging and automation"
        }
    }
}

struct HomeView: View {
    let home: Home
    /// An export goes on when its project is closed.
    var exporter: Exporter?
    let open: (URL) -> Void
    let create: () -> Void
    @AppStorage("homeSort") private var sort = ProjectSort.edited
    @AppStorage("homeList") private var asList = false
    @State private var search = ""
    @State private var selection: Set<URL> = []
    @State private var deleting: [ProjectCard] = []
    @State private var renaming: ProjectCard?
    @State private var newName = ""
    @FocusState private var focus: URL?

    var body: some View {
        let shown = sort.arrange(home.cards ?? [], search: search)
        VStack(spacing: 0) {
            topBar
            HStack(spacing: 6) {
                sidebar
                VStack(alignment: .leading, spacing: 22) {
                    switch home.module {
                    case .home: apps
                    case .studio:
                        createButton
                        bar(shown)
                        content(shown)
                    default: comingSoon
                    }
                }
                .padding([.horizontal, .top], 22)
                .modifier(PanelStyle())
            }
        }
        .padding([.horizontal, .bottom], 6)
        .background(Theme.window)
        .overlay(alignment: .topTrailing) { if let exporter { ExportOutcome(exporter: exporter).padding(.top, 40).padding(.trailing, 6) } }
        .foregroundStyle(Theme.text)
        .font(.system(size: 12))
        .tint(Theme.accent)
        .ignoresSafeArea()
        .task { await home.reload() }
        .onChange(of: home.cards) { selection.formIntersection((home.cards ?? []).map(\.file)) }
        .confirmationDialog(deleting.count == 1 ? "Move \"\(deleting[0].name)\" to the Trash?" : "Move \(deleting.count) projects to the Trash?",
                            isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            Button("Move to Trash", role: .destructive) {
                let files = deleting.map(\.file)
                home.change { store in try files.forEach(store.delete) }
                selection = []
            }
        } message: { Text("Only the project is deleted. Your source videos, photos and audio are not touched.") }
        .alert("Rename project", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { card in
            TextField("Name", text: $newName)
            Button("Rename") { home.change { [newName] in try $0.rename(card.file, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Kala", isPresented: Binding(get: { home.alert != nil }, set: { if !$0 { home.alert = nil } })) {
            Button("OK") {}
        } message: { Text(home.alert ?? "") }
    }

    /// The same bar as in the editor. The window buttons are on its left.
    private var topBar: some View {
        ZStack {
            Text("Kala").font(.system(size: 13, weight: .semibold)).allowsHitTesting(false)
            if let exporter { ExportStatus(exporter: exporter).frame(maxWidth: .infinity, alignment: .trailing) }
        }
        .frame(maxWidth: .infinity).frame(height: 38)
        .background { TitleBar() }
    }

    private var sidebar: some View {
        VStack(spacing: 4) {
            ForEach(Module.allCases, id: \.self) { module in
                Button { home.module = module } label: {
                    VStack(spacing: 4) {
                        Image(systemName: module.icon).font(.system(size: 15)).frame(height: 18)
                        Text(module.rawValue).font(.system(size: 10.5))
                    }
                    .foregroundStyle(home.module == module ? Theme.accent : Theme.text)
                    .frame(width: 50, height: 46)
                    .background(home.module == module ? Theme.header : .clear, in: .rect(cornerRadius: 6))
                    .contentShape(.rect)
                }
                .buttonStyle(.pointing).accessibilityAddTraits(home.module == module ? .isSelected : [])
            }
            Spacer()
        }
    }

    private var apps: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Apps").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: 4)) {
                ForEach(Module.allCases.dropFirst(), id: \.self) { module in
                    Button { home.module = module } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                Image(systemName: module.icon).font(.system(size: 15)).frame(width: 32, height: 32).background(Theme.control, in: .rect(cornerRadius: 7))
                                Text("KALA \(module.rawValue)").font(.system(size: 14, weight: .semibold))
                            }
                            Text(module.about).foregroundStyle(Theme.dim).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            pill(module == .studio ? "Open" : "Coming soon").frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        .padding(14).frame(height: 144)
                        .background(Theme.header, in: .rect(cornerRadius: 8)).contentShape(.rect)
                    }
                    .buttonStyle(.pointing)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func pill(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .medium)).padding(.horizontal, 10).frame(height: 22).background(Theme.control, in: .capsule)
    }

    private var comingSoon: some View {
        VStack(spacing: 10) {
            Image(systemName: home.module.icon).font(.system(size: 40, weight: .light)).foregroundStyle(Theme.dim).padding(.bottom, 4)
            Text("KALA \(home.module.rawValue)").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(home.module.about).foregroundStyle(Theme.dim)
            pill("Coming soon")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var createButton: some View {
        Button(action: create) {
            HStack(spacing: 14) {
                Image(systemName: "plus").font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                    .frame(width: 26, height: 26).background(.white, in: .rect(cornerRadius: 6))
                Text("Create project").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity).frame(height: 104)
            .background(LinearGradient(colors: [0x0E8C96, 0x3D2A78, 0x15152E, 0x2B3FA8].map(Theme.color), startPoint: .bottomLeading, endPoint: .topTrailing))
            .clipShape(.rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.pointing)
    }

    private func bar(_ shown: [ProjectCard]) -> some View {
        HStack(spacing: 10) {
            if selection.isEmpty {
                Text("Projects (\(shown.count))").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                TextField("Search projects", text: $search).textFieldStyle(.plain).padding(.horizontal, 10).frame(width: 200, height: 28)
                    .background(Theme.control, in: .rect(cornerRadius: 5))
                Picker("Sort by", selection: $sort) { ForEach(ProjectSort.allCases, id: \.self) { Text($0.rawValue) } }
                    .labelsHidden().fixedSize().help("Sort by")
                Picker("View", selection: $asList) {
                    Image(systemName: "square.grid.2x2").accessibilityLabel("Grid").tag(false)
                    Image(systemName: "list.bullet").accessibilityLabel("List").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            } else {
                Text("\(selection.count) selected").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Cancel") { selection = [] }.keyboardShortcut(.cancelAction)
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = shown.filter { selection.contains($0.file) } }
            }
        }
        .frame(height: 30)
    }

    @ViewBuilder private func content(_ shown: [ProjectCard]) -> some View {
        if home.cards == nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if shown.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: search.isEmpty ? "timeline.selection" : "magnifyingglass").font(.system(size: 40, weight: .light))
                Text(search.isEmpty ? "Projects are saved automatically. Start with your first video." : "No projects match \"\(search)\"")
            }
            .foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                if asList {
                    LazyVStack(spacing: 4) { ForEach(shown) { item($0, shown) } }.padding(3)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 178, maximum: 230), spacing: 18)], alignment: .leading, spacing: 22) {
                        ForEach(shown) { item($0, shown) }
                    }
                    .padding(3)
                }
            }
            .contentMargins(.bottom, 24)
        }
    }

    private func item(_ card: ProjectCard, _ shown: [ProjectCard]) -> some View {
        ProjectItem(card: card, asList: asList, selected: selection.contains(card.file), selecting: !selection.isEmpty,
                    toggle: { selection.formSymmetricDifference([card.file]) }, menu: menu(card, shown))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(focus == card.file ? Theme.accent : .clear, lineWidth: 2) }
            .contentShape(.rect)
            .pointerStyle(.link)
            .onTapGesture {
                if NSEvent.modifierFlags.contains(.command) || !selection.isEmpty { selection.formSymmetricDifference([card.file]) } else { tryOpen(card) }
            }
            .contextMenu { menu(card, shown) }
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: card.file)
            .onKeyPress(.return) { tryOpen(card); return .handled }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                guard let i = shown.firstIndex(of: card) else { return .ignored }
                let next = i + (press.key == .rightArrow ? 1 : -1)
                if shown.indices.contains(next) { focus = shown[next].file }
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(card.name), \(card.problem ?? "\(card.lengthText), last edited \(card.dayText), \(card.sizeText)")")
            .accessibilityAddTraits(selection.contains(card.file) ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { tryOpen(card) }
            .accessibilityActions { menu(card, shown) }
    }

    @ViewBuilder private func menu(_ card: ProjectCard, _ shown: [ProjectCard]) -> some View {
        Button("Open") { tryOpen(card) }.disabled(card.problem != nil)
        Button("Rename…") { newName = card.name; renaming = card }.disabled(card.problem != nil)
        Button("Duplicate") { home.change { try $0.duplicate(card.file) } }.disabled(card.problem != nil)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([card.file]) }
        Button(selection.contains(card.file) ? "Deselect" : "Select") { selection.formSymmetricDifference([card.file]) }
        Divider()
        Button("Delete…", role: .destructive) {
            deleting = selection.contains(card.file) ? shown.filter { selection.contains($0.file) } : [card]
        }
    }

    private func tryOpen(_ card: ProjectCard) {
        do {
            _ = try home.store.read(card.file)
            open(card.file)
        } catch {
            home.alert = "\"\(card.name)\" cannot be read, so it was not opened or changed. The file is at \(card.file.path)."
        }
    }
}

private struct ProjectItem<Actions: View>: View {
    let card: ProjectCard
    let asList: Bool
    let selected: Bool
    let selecting: Bool
    let toggle: () -> Void
    let menu: Actions
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        Group {
            if asList {
                HStack(spacing: 14) {
                    checkbox.opacity(hovering || selecting ? 1 : 0)
                    cover.frame(width: 80, height: 50).clipShape(.rect(cornerRadius: 4))
                    title.frame(maxWidth: .infinity, alignment: .leading)
                    Text(card.problem == nil ? card.lengthText : "").frame(width: 70, alignment: .trailing)
                    Text(card.dayText).frame(width: 150, alignment: .trailing)
                    Text(card.sizeText).frame(width: 70, alignment: .trailing)
                    more
                }
                .foregroundStyle(Theme.dim).monospacedDigit()
                .padding(.horizontal, 10).frame(height: 62)
                .background(selected || hovering ? Theme.control : Theme.header, in: .rect(cornerRadius: 8))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    cover.aspectRatio(1.6, contentMode: .fit)
                        .overlay(alignment: .bottomTrailing) {
                            if card.problem == nil {
                                Text(card.lengthText).font(.system(size: 11)).monospacedDigit().padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(.black.opacity(0.6), in: .rect(cornerRadius: 3)).padding(6)
                            }
                        }
                        .overlay(alignment: .topLeading) { checkbox.padding(6).opacity(hovering || selecting ? 1 : 0) }
                        .overlay(alignment: .topTrailing) { more.padding(4).opacity(hovering ? 1 : 0) }
                        .clipShape(.rect(cornerRadius: 6))
                    title
                    Text("\(card.dayText)  ·  \(card.sizeText)").font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1)
                }
                .padding(6)
                .background(selected ? Theme.control : .clear, in: .rect(cornerRadius: 8))
            }
        }
        .onHover { hovering = $0 }
        .help(card.name)
        .task(id: card.coverDate) {
            let cover = card.cover
            image = card.coverDate == nil ? nil : await Task.detached { NSImage(contentsOf: cover) }.value
        }
    }

    private var title: some View {
        Text(card.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
    }

    private var cover: some View {
        Theme.control.overlay {
            if card.problem != nil {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.title3).foregroundStyle(.yellow)
                    if !asList { Text(card.problem!).font(.system(size: 11)).multilineTextAlignment(.center) }
                }
                .padding(8)
            } else if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
            } else {
                Image(systemName: "film").font(.title2).foregroundStyle(Theme.dim)
            }
        }
    }

    private var checkbox: some View {
        Button(action: toggle) {
            Image(systemName: selected ? "checkmark.square.fill" : "square").font(.system(size: 16))
                .foregroundStyle(selected ? Theme.accent : .white).background(.black.opacity(0.35), in: .rect(cornerRadius: 3))
        }
        .buttonStyle(.pointing)
    }

    private var more: some View {
        Menu { menu } label: { Image(systemName: "ellipsis").frame(width: 24, height: 20).background(.black.opacity(0.55), in: .rect(cornerRadius: 4)) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(.link)
    }
}

private extension ProjectCard {
    var lengthText: String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond(padMinuteToLength: 2)))
    }
    var dayText: String { edited.formatted(date: .abbreviated, time: .shortened) }
    var sizeText: String { bytes.formatted(.byteCount(style: .file)) }
}
