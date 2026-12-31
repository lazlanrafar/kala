import SwiftUI

/// The page of KALA Archive: the footage library without an open project. It is made of the parts of `FootagePanel`, and what it shows lives on in `Footage`.
struct ArchiveHome: View {
    @Bindable var footage = Footage.shared
    /// A found moment can go into one of these.
    var projects: [ProjectCard] = []
    @State private var shown: FootageHit?
    @State private var deciding = false
    @State private var naming = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHead(title: "Archive", about: "Find any moment in your footage. Search runs on this Mac.") {
                    if !footage.places.isEmpty {
                        Menu {
                            Button("Find Duplicates") { footage.findDuplicates() }
                            Button(footage.intake.items.isEmpty ? "Suggested Tags…" : "Suggested Tags (\(footage.intake.items.count))…") { deciding = true }
                            Divider()
                            FootageCommands(footage: footage)
                        } label: { MenuFace(icon: "ellipsis", kind: .plain) }.faceMenu().help("More").accessibilityLabel("More")
                        Button { footage.chooseFolders() } label: { Label("Add Folder", systemImage: "folder.badge.plus") }.buttonStyle(.main)
                    }
                }
                if footage.places.isEmpty {
                    FootageNotice(footage: footage)
                    start
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 12) { SearchField(footage: footage, height: 42); KeptOnly(footage: footage) }
                        IdeaRow(footage: footage)
                    }
                    VStack(spacing: 8) {
                        PlaceRow(footage: footage)
                        FootageNotice(footage: footage)
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        ResultHead(footage: footage, naming: $naming, deciding: $deciding)
                        ResultGrid(footage: footage) { shown = $0 }
                    }
                }
            }
            .padding(24)
        }
        .modifier(FootageLife(footage: footage, editor: nil))
        .sheet(item: $footage.tidying) { TidyView(editor: nil, footage: footage, request: $0) }
        .sheet(isPresented: $deciding) { SuggestionSheet(footage: footage) }
        .sheet(item: $shown) { MomentView(editor: nil, footage: footage, hit: $0, projects: projects) }
        .modifier(SaveCollection(footage: footage, naming: $naming))
    }

    private var start: some View {
        EmptyPage(title: "No footage yet", text: "Add the folder you film into, also on an external drive. Kala reads it once and keeps its notes in a hidden .kala folder beside your files.") {
            FeatureDemo(id: "find").frame(width: 420, height: 220).clipShape(.rect(cornerRadius: Theme.rCard))
        } actions: {
            Button("Add Folder") { if footage.chooseFolders(), !footage.download.ready { footage.download.start() } }.buttonStyle(.main)
            if !footage.download.ready { Text("Search by meaning needs one download of \(footage.download.bytes / 1_000_000) MB. It starts when you add a folder.").font(.system(size: 12)).foregroundStyle(Theme.dim) }
        }
        .frame(minHeight: 460)
    }
}

private struct KeptOnly: View {
    let footage: Footage
    var body: some View {
        let on = footage.filter.kept == true
        Button { footage.filter.kept = on ? nil : true } label: { Label("Kept Only", systemImage: on ? "bookmark.fill" : "bookmark").foregroundStyle(on ? Theme.accent : Theme.text) }
            .buttonStyle(KalaButtonStyle(kind: .quiet, height: 42)).accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Ways to begin

extension Footage {
    /// Searches to try: from the tags and collections of this library. Without any, some that fit most footage, once a search by meaning can find them.
    var tries: [(name: String, filter: FootageFilter)] {
        let own = ideas.compactMap { idea -> (String, FootageFilter)? in
            switch idea {
            case .tag(let name): (name, FootageFilter(words: name))
            case .collection(let name): collections.first { $0.name == name }.map { ($0.name, $0.filter) }
            }
        }
        guard own.isEmpty, download.ready, places.contains(where: { $0.done > 0 }) else { return own }
        return ["sunset at the beach", "waves from above", "rain on a window", "rice fields"].map { ($0, FootageFilter(words: $0)) }
    }
}

private struct IdeaRow: View {
    let footage: Footage
    var body: some View {
        let tries = footage.tries
        if !tries.isEmpty {
            HStack(spacing: 8) {
                Text("Try").font(.system(size: 12)).foregroundStyle(Theme.dim)
                ForEach(tries, id: \.name) { item in Chip(text: item.name) { footage.show(item.filter) } }
            }
        }
    }
}

// MARK: Folders

extension Footage {
    enum Step: String { case pause = "Pause", go = "Continue Reading", look = "Look Again" }
    /// How it is with one folder, and the one thing to do about it.
    struct Standing: Equatable { var warning: String?; var text: String; var step: Step? }

    func standing(_ place: Place) -> Standing {
        func n(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "en_US"))) }
        guard place.url != nil else { return Standing(warning: "Not connected", text: "Search still works") }
        if isScanning { return Standing(text: "Looking for files") }
        let read = place.done + place.failed, trouble = place.support.flatMap { $0.warning ? $0.text : nil }
        var standing = Standing(warning: trouble ?? (place.failed > 0 ? "\(n(place.failed)) could not be read" : nil), text: "", step: place.damaged.isEmpty ? nil : .look)
        if place.total == 0 { (standing.text, standing.step) = ("No footage in it", .look) }
        else if read >= place.total { standing.text = counted(place.total, "file") + " read" }
        // The step for this one stands below, as it is the same for all folders.
        else if !download.ready { standing.text = counted(place.total, "file") + ", found by name" }
        else if now != nil { (standing.text, standing.step) = ("Reading, \(n(read)) of \(counted(place.total, "file"))", .pause) }
        else { (standing.text, standing.step) = ("\(n(read)) of \(counted(place.total, "file")) read", .go) }
        return standing
    }

    func take(_ step: Step) { switch step { case .pause: paused = true; case .go: read(); case .look: rescan() } }

    /// The two folders that are shown at once, and the others: first the one that is searched in, then those that need someone.
    var front: (shown: [Place], rest: [Place]) {
        guard places.count > 2 else { return (places, []) }
        let busy = places.filter { let s = standing($0); return s.warning != nil || s.step != nil }
        var order = busy + places.filter { !busy.contains($0) }
        if let active = order.dropFirst(2).firstIndex(where: { $0.id == filter.folder }) { order.insert(order.remove(at: active), at: 1) }
        return (Array(order.prefix(2)), Array(order.dropFirst(2)))
    }
}

private struct PlaceRow: View {
    let footage: Footage
    @State private var open = false

    var body: some View {
        let (shown, rest) = footage.front
        HStack(spacing: 0) {
            ForEach(shown) { place in
                if place.id != shown.first?.id { Rectangle().fill(Theme.line).frame(width: 1) }
                PlaceCell(footage: footage, place: place)
            }
            if !rest.isEmpty {
                Rectangle().fill(Theme.line).frame(width: 1)
                Button { open = true } label: { HStack(spacing: 5) { Text("\(rest.count) more"); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }.padding(.horizontal, 16).frame(maxHeight: .infinity).contentShape(.rect) }
                    .buttonStyle(.pointing).accessibilityLabel("\(rest.count) more folders")
                    .popover(isPresented: $open, arrowEdge: .bottom) {
                        ScrollView { LazyVStack(spacing: 0) { ForEach(rest) { PlaceCell(footage: footage, place: $0).frame(height: 40) } }.padding(.vertical, 6) }
                            .frame(width: 520, height: min(400, Double(rest.count) * 40 + 12)).font(.system(size: 13)).foregroundStyle(Theme.text)
                    }
            }
        }
        .frame(height: 38).background(Theme.header, in: .rect(cornerRadius: Theme.rPanel)).clipShape(.rect(cornerRadius: Theme.rPanel))
        .accessibilityElement(children: .contain).accessibilityLabel("Folders")
    }
}

private struct PlaceCell: View {
    let footage: Footage
    let place: Footage.Place

    var body: some View {
        let standing = footage.standing(place), active = footage.filter.folder == place.id
        HStack(spacing: 10) {
            Button { footage.filter.folder = active ? nil : place.id } label: {
                HStack(spacing: 7) {
                    Image(systemName: place.url == nil || place.path.isEmpty ? "externaldrive" : active ? "folder.fill" : "folder").padding(.trailing, 3)
                    Text(place.name).fontWeight(.semibold).truncationMode(.middle).layoutPriority(1)
                    if let warning = standing.warning { Label(warning, systemImage: "exclamationmark.triangle").labelStyle(.titleAndIcon).fontWeight(.medium).foregroundStyle(Theme.warn) }
                    Text(standing.text).monospacedDigit().foregroundStyle(Theme.dim)
                    Spacer(minLength: 0)
                }
                .lineLimit(1).foregroundStyle(active ? Theme.accent : Theme.text).frame(maxHeight: .infinity).contentShape(.rect)
            }
            .buttonStyle(.pointing).help((active ? "Click to search in all folders. " : "Click to search only here. ") + place.details).accessibilityAddTraits(active ? .isSelected : [])
            if let step = standing.step { Button(step.rawValue) { footage.take(step) }.buttonStyle(.textLink).fixedSize() }
            Menu {
                if let note = place.support { Text(note.text) }
                Text("On \(place.drive)")
                Divider()
                PlaceCommands(footage: footage, place: place)
            } label: { MenuFace(icon: "ellipsis", kind: .plain, height: 26) }.faceMenu().accessibilityLabel("More for \(place.name)")
        }
        .padding(.leading, 16).padding(.trailing, 6).frame(maxWidth: .infinity).background(active ? Theme.accentPale : .clear)
        .contextMenu { PlaceCommands(footage: footage, place: place) }
    }
}

// MARK: Results

extension Footage {
    /// What the results are, for their head.
    var title: String {
        if groups != nil { return "Duplicates" }
        let place = filter.folder.flatMap { id in places.first { $0.id == id }?.name }.map { " in \($0)" } ?? ""
        if let hit = like?.hit { return "Similar to \(hit.file.name)" + place }
        let words = filter.words.trimmingCharacters(in: .whitespaces)
        return (words.isEmpty ? filter.kept == true ? "Kept Moments" : "Newest" : "“\(words)”") + place
    }
}

private struct ResultHead: View {
    @Bindable var footage: Footage
    @Binding var naming: Bool
    @Binding var deciding: Bool
    @State private var filtering = false

    var body: some View {
        let tags = footage.choices["tag"] ?? [], collection = footage.like == nil ? footage.collections.first { $0.filter == footage.filter }?.name : nil
        HStack(spacing: 6) {
            Text(footage.title).font(.system(size: 17, weight: .semibold)).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if let groups = footage.groups {
                if !groups.isEmpty { Text(counted(groups.count, "group")).foregroundStyle(Theme.dim).padding(.trailing, 6) }
                Button("Back to Moments") { footage.apply(.moments) }.buttonStyle(.quiet)
            } else {
                // The list ends here also when more fits.
                if !footage.hits.isEmpty { Text(footage.hits.count >= 60 ? "First \(footage.hits.count) moments" : counted(footage.hits.count, footage.hits.allSatisfy(\.unread) ? "file" : "moment")).monospacedDigit().foregroundStyle(Theme.dim).padding(.trailing, 6).fixedSize() }
                Menu {
                    ForEach(footage.collections, id: \.name) { item in Toggle(item.name, isOn: Binding(get: { item.name == collection }, set: { footage.show($0 ? item.filter : FootageFilter()) })) }
                    if !footage.collections.isEmpty { Divider() }
                    Button("Save This Search…") { naming = true }.disabled(footage.filter.isEmpty || footage.like != nil)
                    if !footage.collections.isEmpty { Menu("Delete Collection") { ForEach(footage.collections, id: \.name) { item in Button(item.name) { footage.remove(collection: item.name) } } } }
                } label: { MenuFace(title: collection ?? "Collections", icon: "rectangle.stack", kind: .plain, on: collection != nil) }.faceMenu().help("Searches you have saved").accessibilityLabel("Collections")
                if !tags.isEmpty || !footage.intake.items.isEmpty {
                    Menu {
                        ForEach(tags, id: \.self) { tag in Toggle(tag, isOn: Binding(get: { footage.filter.tag == tag }, set: { footage.filter.tag = $0 ? tag : nil })) }
                        Divider()
                        Button("Suggested Tags (\(footage.intake.items.count))…") { deciding = true }.disabled(footage.intake.items.isEmpty)
                    } label: { MenuFace(title: footage.filter.tag ?? "Tags", icon: "tag", kind: .plain, on: footage.filter.tag != nil) }.faceMenu().accessibilityLabel("Tags")
                }
                Button { filtering.toggle() } label: { Label("Filter", systemImage: "line.3.horizontal.decrease").foregroundStyle(footage.narrowed ? Theme.accent : Theme.text) }
                    .buttonStyle(.bare).accessibilityAddTraits(footage.narrowed ? .isSelected : [])
                    .popover(isPresented: $filtering, arrowEdge: .bottom) { FootageFilters(footage: footage, inProject: false) }
            }
        }
        .frame(minHeight: 32)
    }
}

private struct ResultGrid: View {
    let footage: Footage
    let show: (FootageHit) -> Void

    var body: some View {
        if let groups = footage.groups, !groups.isEmpty { CopiesList(footage: footage, groups: groups) }
        else if !footage.searched { Color.clear.frame(height: 260) }
        else if footage.groups != nil || footage.hits.isEmpty { NothingFound(footage: footage) }
        else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], alignment: .leading, spacing: 16) {
                ForEach(footage.hits) { hit in MomentCard(footage: footage, hit: hit) { show(hit) } }
            }
        }
    }
}
