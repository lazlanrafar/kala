import SwiftUI

/// The page of KALA Studio: all projects.
struct StudioHome: View {
    let home: Home
    @Environment(\.app) private var app
    @AppStorage("homeSort") private var sort = ProjectSort.edited
    @AppStorage("homeList") private var asList = false
    @State private var search = ""
    @State var selection: Set<URL> = []
    @FocusState private var focus: URL?
    @FocusState private var searching: Bool
    private static let columns = 6

    var body: some View {
        let shown = sort.arrange(home.cards ?? [], search: search)
        VStack(alignment: .leading, spacing: 24) {
            PageHead(title: "Studio", about: "Edit videos. Projects save themselves.") { actions(shown) }.padding([.horizontal, .top], 24)
            if home.cards == nil {
                Bones(buttons: false).padding(.horizontal, 24)
                Spacer(minLength: 0)
            } else if home.cards!.isEmpty {
                EmptyPage(title: "No videos yet", text: "Choose your clips first. Kala makes the project and puts them on the timeline.") {
                    FeatureDemo(id: "video").frame(width: 420, height: 190).clipShape(.rect(cornerRadius: Theme.rCard))
                } actions: {}
            } else if shown.isEmpty {
                Text("No project has that name.").foregroundStyle(Theme.dim).padding(.horizontal, 24).frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    Group {
                        if asList { LazyVStack(spacing: 0) { ForEach(shown) { item($0, shown) } } }
                        else { LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: Self.columns), alignment: .leading, spacing: 16) { ForEach(shown) { item($0, shown) } } }
                    }
                    // Room for the ring around the focus.
                    .padding(.horizontal, 24).padding(.vertical, 4)
                }
                .contentMargins(.bottom, 24, for: .scrollContent)
            }
        }
        .onChange(of: home.cards) { selection.formIntersection((home.cards ?? []).map(\.file)) }
    }

    @ViewBuilder private func actions(_ shown: [ProjectCard]) -> some View {
        if !selection.isEmpty {
            Text("\(selection.count) selected").fontWeight(.semibold).monospacedDigit()
            Button("Cancel") { selection = [] }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
            Button { delete(shown) } label: { Label("Delete", systemImage: "trash") }.buttonStyle(.quiet)
        } else {
            if home.cards?.isEmpty == false {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                    TextField("Search projects", text: $search).focused($searching).foregroundStyle(search.isEmpty ? Theme.dim : Theme.text)
                }
                .modifier(FieldStyle(focused: searching)).frame(minWidth: 120, maxWidth: 220).layoutPriority(-1)
                Menu { Picker("Sort", selection: $sort) { ForEach(ProjectSort.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.inline).labelsHidden() } label: {
                    HStack(spacing: 8) { Text("Sort").foregroundStyle(Theme.dim); Text(sort.rawValue); Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)) }
                        .padding(.horizontal, 10).frame(height: 32).background(Theme.control, in: .rect(cornerRadius: Theme.rControl)).contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(.link).accessibilityLabel("Sort projects").accessibilityValue(sort.rawValue)
                ViewChoice(asList: $asList)
            }
            Button("Empty Project") { app?.create() }.buttonStyle(.quiet).fixedSize()
            Button { app?.chooseClips() } label: { Label("Make a Video", systemImage: "plus") }.buttonStyle(.main).fixedSize()
        }
    }

    private func delete(_ shown: [ProjectCard]) { home.deleting = shown.filter { selection.contains($0.file) } }
    private func toggle(_ card: ProjectCard) { selection.formSymmetricDifference([card.file]) }

    private func item(_ card: ProjectCard, _ shown: [ProjectCard]) -> some View {
        let chosen = selection.contains(card.file)
        return Selectable(on: chosen, selecting: !selection.isEmpty, asList: asList, name: card.name, toggle: { toggle(card) }) {
            WorkTile(home: home, work: Work(card), marked: false, asList: asList, selected: chosen) {
                focus = card.file
                if NSEvent.modifierFlags.contains(.command) || !selection.isEmpty { toggle(card) } else { home.open(card, app) }
            } menu: {
                ProjectMenu(home: home, card: card)
                Button(chosen ? "Deselect" : "Select") { toggle(card) }
                Divider()
                Button("Delete…", role: .destructive) { chosen ? delete(shown) : (home.deleting = [card]) }
            }
        }
        .overlay { if focus == card.file { RoundedRectangle(cornerRadius: Theme.rPanel).strokeBorder(Theme.accent, lineWidth: 2).padding(-4) } }
        .focusable().focusEffectDisabled().focused($focus, equals: card.file)
        .onKeyPress(.return) { home.open(card, app); return .handled }
        // The key sends 7F, and `.delete` is 08.
        .onKeyPress(keys: ["\u{7F}", .delete, .deleteForward]) { _ in chosen ? delete(shown) : (home.deleting = [card]); return .handled }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            guard let i = shown.firstIndex(of: card) else { return .ignored }
            let row = asList ? 1 : Self.columns, next = i + (press.key == .rightArrow ? 1 : press.key == .leftArrow ? -1 : press.key == .downArrow ? row : -row)
            if shown.indices.contains(next) { focus = shown[next].file }
            return .handled
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// What can be done with a project, on Home and in Studio.
struct ProjectMenu: View {
    let home: Home
    let card: ProjectCard
    @Environment(\.app) private var app

    var body: some View {
        Button("Open") { home.open(card, app) }.disabled(card.problem != nil)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([card.file]) }
        Button("Rename…") { home.renaming = card }.disabled(card.problem != nil)
        Button("Duplicate") { home.change { try $0.duplicate(card.file) } }.disabled(card.problem != nil)
        if card.versions { Button("Versions…") { home.restoring = card }.disabled(card.problem != nil) }
    }
}

/// A box to choose a card with, there while the pointer is on it or others are chosen.
private struct Selectable<Card: View>: View {
    let on, selecting, asList: Bool
    let name: String
    let toggle: () -> Void
    @ViewBuilder let card: Card
    @State private var hovering = false

    var body: some View {
        card
            .overlay(alignment: asList ? .leading : .topLeading) {
                Button(action: toggle) {
                    Image(systemName: on ? "checkmark.square.fill" : "square").font(.system(size: 16)).foregroundStyle(on ? AnyShapeStyle(Theme.onAccent) : AnyShapeStyle(.white), Theme.accent)
                        .frame(width: 22, height: 22).background(.black.opacity(0.7), in: .rect(cornerRadius: 4)).contentShape(.rect)
                }
                .buttonStyle(.pointing).padding(asList ? 12 : 6).opacity(hovering || selecting ? 1 : 0).accessibilityLabel("Select \(name)").accessibilityAddTraits(on ? .isSelected : [])
            }
            .onHover { hovering = $0 }
    }
}
