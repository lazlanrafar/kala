import SwiftUI

/// What can lie over every page and over the editor: the search, the card of a feature and the list of keys.
struct AppLayers: ViewModifier {
    @Bindable var home: Home

    func body(content: Content) -> some View {
        content
            .overlay { if home.searching { SearchPanel(store: home.store, cards: home.cards ?? []) { home.searching = false }.modifier(Look()).ignoresSafeArea() } }
            .sheet(item: $home.shown) { FeatureCard(feature: $0).modifier(Look()).presentationBackground(Theme.header) }
            .sheet(isPresented: $home.showsKeys) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Shortcuts").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader).padding([.horizontal, .top], 16)
                    ShortcutList()
                    Button("Close") { home.showsKeys = false }.buttonStyle(.quiet).keyboardShortcut(.cancelAction).frame(maxWidth: .infinity, alignment: .trailing).padding([.horizontal, .bottom], 16)
                }
                .modifier(Look()).presentationBackground(Theme.header)
            }
    }

    private struct Look: ViewModifier {
        func body(content: Content) -> some View { content.font(.system(size: 13)).foregroundStyle(Theme.text).tint(Theme.accent) }
    }
}

/// Something the search leads to.
enum Find: Identifiable, Hashable {
    case project(ProjectCard), folder(PhotoStore.Recent, Date?), feature(Feature), footage(String)

    var id: String {
        switch self {
        case .project(let card): card.file.path
        case .folder(let folder, _): folder.path
        case .feature(let feature): feature.id
        case .footage: "footage"
        }
    }
    private var date: Date { switch self { case .project(let card): card.edited; case .folder(_, let date): date ?? .distantPast; default: .distantPast } }

    /// Work first, then what Kala can do, and footage last. Without words: what was worked on last, and three features to begin with.
    static func groups(_ text: String, _ cards: [ProjectCard], _ folders: [(PhotoStore.Recent, Date?)]) -> [(name: String, finds: [Find])] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let work = (cards.filter { $0.problem == nil && "\($0.name) Studio".holds(text) }.map(Find.project) + folders.filter { "\($0.0.url.lastPathComponent) Photo".holds(text) }.map(Find.folder)).sorted { $0.date > $1.date }
        let features = text.isEmpty ? ["find", "voice", "captions"].map(Feature.named) : Feature.matching(text)
        return [(text.isEmpty ? "Recent" : "Work", Array(work.prefix(text.isEmpty ? 3 : 4))), ("What Kala can do", features.prefix(5).map(Find.feature)), ("Footage", text.isEmpty ? [] : [.footage(text)])].filter { !$0.1.isEmpty }
    }
}

/// Search over work, features and footage, over the page that is shown.
struct SearchPanel: View {
    let store: ProjectStore
    /// Shown until the list has been read again.
    @State var cards: [ProjectCard]
    var photos = PhotoStore(root: ProjectStore.root.appending(path: "photos"))
    @State var text = ""
    let close: () -> Void
    @State private var folders: [(PhotoStore.Recent, Date?)] = []
    @State private var at = 0
    @FocusState private var typing: Bool
    @Environment(\.app) private var app
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let groups = groups, chosen = chosen
        ZStack(alignment: .top) {
            Color.black.opacity(scheme == .dark ? 0.6 : 0.4).contentShape(.rect).onTapGesture(perform: close).accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(Theme.dim)
                    TextField("Search", text: $text, prompt: Text("Try “voice”, “suara bersih” or “ubud”").foregroundStyle(Theme.dim)).textFieldStyle(.plain).font(.system(size: 15)).focused($typing)
                        .onKeyPress(keys: [.downArrow, .upArrow]) { press in
                            let count = self.groups.flatMap(\.finds).count
                            at = (at + (press.key == .downArrow ? 1 : count - 1)) % count
                            return .handled
                        }
                        .onSubmit { if let chosen = self.chosen { open(chosen) } }
                }
                .padding(.horizontal, 12).frame(height: 44)
                Rectangle().fill(Theme.line).frame(height: 1)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.name) { group in
                        Text(group.name).font(.system(size: 12)).foregroundStyle(Theme.dim).padding(.horizontal, 10).padding(.top, 9).padding(.bottom, 3).accessibilityAddTraits(.isHeader)
                        ForEach(group.finds) { find in FindRow(find: find, chosen: chosen == find) { open(find) } }
                    }
                }
                .padding(6)
            }
            .frame(width: 620).background(Theme.header, in: .rect(cornerRadius: Theme.rCard)).clipShape(.rect(cornerRadius: Theme.rCard))
            .overlay { RoundedRectangle(cornerRadius: Theme.rCard).strokeBorder(Theme.text.opacity(0.08)) }.shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.2), radius: 20, y: 12)
            .padding(.top, 6).accessibilityElement(children: .contain).accessibilityLabel("Search").accessibilityAddTraits(.isModal)
        }
        .onExitCommand(perform: close)
        .onChange(of: text) { at = 0 }
        .onAppear { typing = true }
        .task {
            let (store, photos) = (store, photos)
            let (list, recent) = await Task.detached { (try? store.list(), photos.recent().map { ($0, store.date(photos.file($0.url))) }) }.value
            if let list { cards = list }
            folders = recent
        }
    }

    private var groups: [(name: String, finds: [Find])] { Find.groups(text, cards, folders) }
    /// Asked again when Return is pressed: the field may still hold on to what was chosen before.
    private var chosen: Find? { let all = groups.flatMap(\.finds); return all.indices.contains(at) ? all[at] : all.last }

    private func open(_ find: Find) {
        close()
        switch find {
        case .project(let card): app?.open(card.file)
        case .folder(let folder, _): PhotoDesk.shared.open(folder); app?.go(.photo)
        case .feature(let feature): app?.show(feature)
        case .footage(let words): app?.find(words)
        }
    }
}

private struct FindRow: View {
    let find: Find
    let chosen: Bool
    let action: () -> Void
    @State private var cover: NSImage?
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Theme.control.overlay { picture }.frame(width: 44, height: 28).clipShape(.rect(cornerRadius: 4)).accessibilityHidden(true)
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                if case .footage = find { Text("⌘↩").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.dim).padding(.horizontal, 5).padding(.vertical, 1).background(Theme.text.opacity(0.09), in: .rect(cornerRadius: 4)) }
                else { Text(about).font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1).layoutPriority(1) }
            }
            .padding(.horizontal, 10).frame(height: 42).background(chosen || hovering ? Theme.accentPale : .clear, in: .rect(cornerRadius: Theme.rControl)).contentShape(.rect)
        }
        .buttonStyle(.pointing).onHover { hovering = $0 }.accessibilityAddTraits(chosen ? .isSelected : [])
        .keyboardShortcut(isFootage ? KeyboardShortcut(.return, modifiers: .command) : nil)
        .task(id: find) {
            guard case .project(let card) = find, card.coverDate != nil else { return cover = nil }
            cover = await Task.detached { NSImage(contentsOf: card.cover) }.value
        }
    }

    private var isFootage: Bool { if case .footage = find { true } else { false } }
    private var name: String {
        switch find {
        case .project(let card): card.name
        case .folder(let folder, _): folder.url.lastPathComponent
        case .feature(let feature): feature.name
        case .footage(let words): "Search your footage for “\(words)”"
        }
    }
    private var about: String {
        switch find {
        case .project(let card): "Studio, \(card.edited.ago())"
        case .folder(_, let date): date.map { "Photo, \($0.ago())" } ?? "Photo"
        case .feature(let feature): feature.place
        case .footage: ""
        }
    }
    @ViewBuilder private var picture: some View {
        switch find {
        case .project: if let cover { Image(nsImage: cover).resizable().scaledToFill() } else { icon(Module.studio) }
        case .folder: icon(Module.photo)
        case .feature(let feature): FeatureDemo(id: feature.id)
        case .footage: icon(Module.archive)
        }
    }
    private func icon(_ module: Module) -> some View { Image(systemName: module.icon).font(.system(size: 13)).foregroundStyle(Theme.dim) }
}
