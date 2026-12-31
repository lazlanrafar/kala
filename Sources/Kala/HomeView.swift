import SwiftUI

/// The state of Home and of the list of projects. Lives on while a project is open.
@MainActor @Observable
final class Home {
    @ObservationIgnored let store: ProjectStore
    /// Where version 0.1 kept its only project.
    @ObservationIgnored private let old: URL
    @ObservationIgnored private let root: URL
    @ObservationIgnored private var covers: Task<Void, Never>?
    /// Opened once there is an index, for Home alone: what it asks must not wait for a search.
    @ObservationIgnored private var index: FootageStore?
    @ObservationIgnored private let images = NSCache<NSString, NSImage>()
    private(set) var cards: [ProjectCard]?
    /// Work of all parts, without what was taken off Home. nil until it was read once.
    private(set) var works: [Work]?
    private(set) var glimpse = FootageStore.Glimpse()
    /// Ids of features that were used, as far as the files tell.
    private(set) var used: Set<String> = []
    /// Kept here: the page goes away while a project is open.
    var module = Module.home
    /// The search over all of Kala is open.
    var searching = false
    /// The feature whose card is open.
    var shown: Feature?
    var alert: String?
    // Questions about projects, asked by the window for every page.
    var deleting: [ProjectCard] = []
    var renaming: ProjectCard?
    var restoring: ProjectCard?
    /// What was taken off Home last, to bring it back.
    var removed: Work?

    init(root: URL) {
        self.root = root
        store = ProjectStore(folder: root.appending(path: "projects"))
        old = root.appending(path: "project.json")
        images.countLimit = 60
    }

    /// Reads the list again, then redraws covers that are out of date, one at a time.
    func reload() async {
        covers?.cancel()
        let (store, old, root, known, cards) = (store, old, root, index, self.cards ?? [])
        // While footage is read, there is nothing to continue.
        let reading = Footage.shared.now != nil
        let new = await Task.detached { () -> Reading in
            var new = Reading(index: known)
            do { try store.adopt(old) } catch { new.problem = "The project from the first version could not be moved. It is still at \(old.path). \(error.localizedDescription)" }
            let drives = Drives.now()
            do { new.cards = store.look(try store.list(cards), drives) } catch { new.problem = "The projects could not be listed. \(error.localizedDescription)" }
            let photos = PhotoStore(root: root.appending(path: "photos")), file = root.appending(path: "footage/index.sqlite")
            new.photos = photos.recent().map { Work($0, photos, drives) }
            // Archive tells itself what is wrong with its index.
            if new.index == nil, FileManager.default.fileExists(atPath: file.path) { new.index = try? FootageStore(file) }
            new.glimpse = (try? new.index?.glimpse(Volume.connected())) ?? new.glimpse
            if FileManager.default.fileExists(atPath: root.appending(path: "footage/tidied.json").path) { new.glimpse.features.insert("tidy") }
            return new
        }.value
        index = new.index
        let found = new.cards ?? cards
        if self.cards != found { self.cards = found }
        glimpse = new.glimpse
        if reading { glimpse.waiting = 0 }
        used = found.reduce(into: glimpse.features) { $0.formUnion($1.features) }
        // A project without a clip is not work yet. One that cannot be read may hold some.
        all = found.filter { $0.frames > 0 || $0.problem != nil }.map(Work.init) + new.photos + glimpse.works
        if let problem = new.problem { alert = problem }
        covers = Task { [weak self] in
            for card in found where !Task.isCancelled {
                let date = await Task.detached(priority: .utility) { (try? await store.refreshCover(card)) == true ? .some(store.date(card.cover)) : Date??.none }.value
                if let date, let self, let i = self.cards?.firstIndex(where: { $0.file == card.file }) {
                    self.cards![i].coverDate = date
                    if let j = self.all.firstIndex(where: { $0.place == .project(card) }) { self.all[j] = Work(self.cards![i]) }
                }
            }
        }
    }
    private struct Reading { var index: FootageStore?; var cards: [ProjectCard]?; var photos: [Work] = []; var glimpse = FootageStore.Glimpse(); var problem: String? }

    /// Runs a change to the files, shows what went wrong, and reads the list again.
    func change(_ work: @escaping (ProjectStore) throws -> Void) {
        do { try work(store) } catch { alert = error.localizedDescription }
        Task { await reload() }
    }

    // MARK: Work

    private var all: [Work] = [] { didSet { sift() } }
    private func sift() {
        let hidden = hidden, new = all.filter { hidden[$0.id].map { [date = $0.date] in date ?? .distantPast > $0 } ?? true }
        if works != new { works = new }
    }

    /// What was taken off Home, with the date the work had then: it comes back when it is worked on again.
    private var hidden: [String: Date] {
        get { (try? JSONDecoder().decode([String: Date].self, from: Data(contentsOf: root.appending(path: "home.json")))) ?? [:] }
        set {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            do { try JSONEncoder().encode(newValue).write(to: root.appending(path: "home.json"), options: .atomic) } catch { alert = error.localizedDescription }
        }
    }

    func remove(_ work: Work) {
        hidden[work.id] = work.date ?? .distantPast
        removed = work
        sift()
    }

    func bringBack() {
        guard let work = removed else { return }
        hidden[work.id] = nil
        removed = nil
        sift()
    }

    /// Opens a piece of work in its own place.
    func open(_ work: Work, _ app: AppActions?) {
        switch work.place {
        case .project(let card): open(card, app)
        case .folder(let folder):
            // It may be open already, with things to undo.
            if PhotoDesk.shared.folder?.path != folder.path { PhotoDesk.shared.open(folder) }
            app?.go(.photo)
        case .kept: archive(FootageFilter(kept: true), app)
        case .collection(let filter): archive(filter, app)
        case .footage(let folder, _): archive(FootageFilter(folder: folder), app)
        }
    }
    private func archive(_ filter: FootageFilter, _ app: AppActions?) {
        Footage.shared.show(filter)
        app?.go(.archive)
    }

    func open(_ card: ProjectCard, _ app: AppActions?) {
        do {
            _ = try store.read(card.file)
            app?.open(card.file)
        } catch {
            alert = "\"\(card.name)\" cannot be read, so it was not opened or changed. The file is at \(card.file.path)."
        }
    }

    // MARK: Pictures

    /// Those that were shown a moment ago, so that a page that comes back does not flicker.
    func ready(_ picture: Work.Picture, _ size: Int) -> NSImage? { images.object(forKey: "\(picture) \(size)" as NSString) }
    func image(_ picture: Work.Picture, _ size: Int) async -> NSImage? {
        if let image = ready(picture, size) { return image }
        let index = index
        guard let image = await Task.detached(operation: { Work.image(picture, size, index) }).value else { return nil }
        images.setObject(image, forKey: "\(picture) \(size)" as NSString)
        return image
    }
}

/// The pages beside the sidebar: Home for all of Kala, its apps, and the guide at the bottom.
enum Module: String, CaseIterable {
    case home = "Home", studio = "Studio", photo = "Photo", archive = "Archive", ai = "AI", guide = "Guide"

    var icon: String {
        switch self {
        case .home: "house"
        case .studio: "film"
        case .photo: "camera"
        case .archive: "archivebox"
        case .ai: "sparkles"
        case .guide: "book"
        }
    }
}

struct HomeView: View {
    @Bindable var home: Home
    /// An export goes on when its project is closed.
    var exporter: Exporter?
    @State private var newName = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar
            HStack(spacing: 0) {
                sidebar
                Group {
                    switch home.module {
                    case .home: HomePage(home: home)
                    case .studio: StudioHome(home: home)
                    case .photo: PhotoHome()
                    case .archive: ArchiveHome(projects: home.cards ?? [])
                    case .ai: AIHome()
                    case .guide: GuideHome()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.panel).clipShape(.rect(topLeadingRadius: Theme.rPanel))
            }
        }
        .background(Theme.window)
        .overlay { if home.searching { SearchPanel { home.searching = false } } }
        .overlay(alignment: .topTrailing) { if let exporter { ExportOutcome(exporter: exporter).padding(.top, 40).padding(.trailing, 6) } }
        .foregroundStyle(Theme.text)
        .font(.system(size: 13))
        .tint(Theme.accent)
        .ignoresSafeArea()
        // Again whenever a page comes up that shows the list, for work in the other parts changes it.
        .task(id: home.module) { if home.cards == nil || [.home, .studio].contains(home.module) { await home.reload() } }
        .onChange(of: exporter?.target) { if exporter?.target == nil { Task { await home.reload() } } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in Task { await home.reload() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in Task { await home.reload() } }
        .confirmationDialog(home.deleting.count == 1 ? "Move \"\(home.deleting[0].name)\" to the Trash?" : "Move \(home.deleting.count) projects to the Trash?",
                            isPresented: Binding(get: { !home.deleting.isEmpty }, set: { if !$0 { home.deleting = [] } })) {
            Button("Move to Trash", role: .destructive) {
                let files = home.deleting.map(\.file)
                home.change { store in try files.forEach(store.delete) }
            }
        } message: { Text("Only the project is deleted. Your source videos, photos and audio are not touched.") }
        .alert("Rename project", isPresented: Binding(get: { home.renaming != nil }, set: { if !$0 { home.renaming = nil } }), presenting: home.renaming) { card in
            TextField("Name", text: $newName)
            Button("Rename") { home.change { [newName] in try $0.rename(card.file, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: home.renaming) { if let card = home.renaming { newName = card.name } }
        .sheet(item: $home.restoring) { card in
            VStack(alignment: .trailing, spacing: 0) {
                VersionList(file: card.file, about: "The project of now is kept as a version too.") { version in home.change { try $0.restore(version, card.file) } }
                Button("Close") { home.restoring = nil }.buttonStyle(.quiet).keyboardShortcut(.cancelAction).padding([.horizontal, .bottom], 16)
            }
        }
        .alert("Kala", isPresented: Binding(get: { home.alert != nil }, set: { if !$0 { home.alert = nil } })) {
            Button("OK") {}
        } message: { Text(home.alert ?? "") }
    }

    /// The window buttons are on its left, the search in its middle.
    private var topBar: some View {
        ZStack {
            Button { home.searching = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text("Search work, footage and features").frame(maxWidth: .infinity, alignment: .leading)
                    Text("⌘K").font(.system(size: 11, weight: .medium)).padding(.horizontal, 5).padding(.vertical, 1).background(Theme.text.opacity(0.09), in: .rect(cornerRadius: 4))
                }
                .foregroundStyle(Theme.dim).padding(.horizontal, 10).frame(width: 440, height: 28).background(Theme.header, in: .rect(cornerRadius: Theme.rControl)).contentShape(.rect)
            }
            .buttonStyle(.pointing)
            HStack(spacing: 8) {
                if let exporter { ExportStatus(exporter: exporter) }
                Menu { ThemePicker().pickerStyle(.inline).labelsHidden() } label: { Image(systemName: "sun.max").frame(width: 32, height: 28).contentShape(.rect) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(.link).help("Theme").accessibilityLabel("Theme")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: 40)
        .background { TitleBar() }
    }

    /// Only the icon of the current page has a tile, in the inverse of the bar. The tile is as high as the buttons in the first row of a page and stands on one line with them.
    private var sidebar: some View {
        VStack(spacing: 10) {
            ForEach(Module.allCases.dropLast(), id: \.self, content: item)
            Spacer()
            item(.guide)
        }
        .padding(.top, 24).padding(.bottom, 14).frame(width: 66)
    }

    private func item(_ module: Module) -> some View { SideItem(module: module, current: home.module == module) { home.module = module } }
}

private struct SideItem: View {
    let module: Module
    let current: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: module.icon).font(.system(size: 16)).foregroundStyle(current ? Theme.window : Theme.text)
                    .frame(width: 38, height: 38).background(current ? Theme.text : hovering ? Theme.header : .clear, in: .rect(cornerRadius: 10))
                Text(module.rawValue).font(.system(size: 11, weight: current ? .semibold : .regular)).frame(height: 14)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.pointing).onHover { hovering = $0 }.accessibilityAddTraits(current ? .isSelected : [])
    }
}
