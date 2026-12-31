import SwiftUI

/// The first page: what one worked on last in all parts of Kala, what waits for a decision, and ways to begin. The more work there is, the less room the ways to begin take.
struct HomePage: View {
    let home: Home
    @Environment(\.app) private var app
    @AppStorage("homePart") private var part = ""
    @AppStorage("homeWorkList") private var asList = false
    @State var dropping = false
    @State private var dropped: Dropped?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let works = home.works {
                    switch works.count {
                    case 0:
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Edit video, develop photos, find any moment you filmed.").font(.system(size: 24, weight: .semibold)).accessibilityAddTraits(.isHeader)
                            Text("Start with one of these, or drop files anywhere in this window.").foregroundStyle(Theme.dim)
                        }
                        StartCards(height: 330, start: start, hasFootage: home.glimpse.places > 0)
                        NeedsList(home: home)
                        tasks(104)
                    case 1..<5:
                        recent(works)
                        NeedsList(home: home)
                        StartCards(height: 150, start: start, hasFootage: home.glimpse.places > 0)
                        tasks()
                    default:
                        startRow
                        NeedsList(home: home)
                        recent(works)
                        tasks()
                    }
                } else { Bones(buttons: true) }
            }
            .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 32).frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .bottom) { if home.removed != nil { Toast(home: home).padding(.bottom, 24) } }
        .overlay { if dropping { DropSign() } }
        .contentShape(.rect)
        .dropDestination(for: URL.self) { urls, _ in take(Dropped(urls), all: urls) } isTargeted: { dropping = $0 }
        .confirmationDialog(dropped?.question ?? "", isPresented: Binding(get: { dropped != nil }, set: { if !$0 { dropped = nil } }), presenting: dropped) { files in
            Button("Open in Photo") { PhotoDesk.shared.drop(files.folders + files.photos); app?.go(.photo) }
            Button("Add to Archive") { files.places.forEach(Footage.shared.add(folder:)); app?.go(.archive) }
            if !files.clips.isEmpty { Button("Make a Video") { app?.makeVideo(files.clips, nil) } }
        } message: { files in
            Text("Photo develops the pictures. Archive finds moments in the footage" + (files.folders.isEmpty ? ", and takes the whole folder they are in." : "."))
        }
    }

    private func take(_ files: Dropped, all: [URL]) -> Bool {
        if files.isEmpty { return false }
        if files.isVideo { app?.makeVideo(all.filter { files.clips.contains($0) || files.photos.contains($0) }, nil) } else { dropped = files }
        return true
    }

    // MARK: Begin

    private func start(_ id: String) {
        switch id {
        case "video": app?.chooseClips()
        case "photos":
            if PhotoDesk.shared.ask() { app?.go(.photo) }
        default: find()
        }
    }

    private func find() {
        let footage = Footage.shared
        app?.go(.archive)
        if home.glimpse.places == 0 { footage.chooseFolders(); return }
        // The search field is not there while similar moments are shown.
        if footage.like != nil { footage.findSimilar(to: nil) }
        footage.typing = true
    }

    private var startRow: some View {
        HStack(spacing: 8) {
            Button { app?.chooseClips() } label: { Label("Make a Video", systemImage: "plus") }.buttonStyle(KalaButtonStyle(kind: .main, height: 38))
            Button { app?.go(.photo) } label: { Label("Edit Photos", systemImage: Module.photo.icon) }.buttonStyle(KalaButtonStyle(kind: .quiet, height: 38))
            Button(action: find) { Label("Find a Moment", systemImage: "magnifyingglass") }.buttonStyle(KalaButtonStyle(kind: .quiet, height: 38))
            Spacer(minLength: 16)
            Text("Drop videos, photos or a folder anywhere to start").font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
        }
    }

    // MARK: Continue

    private func recent(_ works: [Work]) -> some View {
        let chosen = Part(rawValue: part), shown = works.shown(chosen), few = works.count < 5 && !asList && chosen == nil
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Text("Continue").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                if chosen == nil || chosen == .studio, works.count(where: { chosen == nil || $0.part == chosen }) > shown.count {
                    Button { app?.go(.studio) } label: { MoreLabel(text: "All projects") }.buttonStyle(.textLink)
                }
                Spacer(minLength: 0)
                Segments(label: "Show", values: [""] + Part.allCases.map(\.rawValue), chosen: $part) { $0.isEmpty ? "All" : $0 }
                ViewChoice(asList: $asList)
            }
            if shown.isEmpty {
                Text("Nothing in \(part) yet.").foregroundStyle(Theme.dim).padding(.vertical, 24)
            } else if asList {
                VStack(spacing: 0) { ForEach(shown) { tile($0) } }
            } else {
                WorkGrid(few: few) { ForEach(shown) { work in tile(work, large: work.id == shown[0].id, title: work.id == shown[0].id && !few ? 17 : 13) } }
            }
        }
    }

    private func tile(_ work: Work, large: Bool = false, title: Double = 13) -> some View {
        WorkTile(home: home, work: work, asList: asList, large: large, title: title) { home.open(work, app) } menu: {
            switch work.place {
            case .project(let card): ProjectMenu(home: home, card: card)
            case .folder(let folder):
                Button("Open") { home.open(work, app) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
            case .footage(_, let folder):
                Button("Open") { home.open(work, app) }
                Button("Show in Finder") { if let folder { NSWorkspace.shared.activateFileViewerSelecting([folder]) } }.disabled(folder == nil)
            case .kept, .collection: Button("Open") { home.open(work, app) }
            }
            Divider()
            Button("Remove from Home") { home.remove(work) }
            if case .project(let card) = work.place { Button("Delete…", role: .destructive) { home.deleting = [card] } }
        }
    }

    // MARK: Features

    /// Those of which a project or the index would tell that they were used.
    private static let known: Set = ["voice", "captions", "slow", "tags", "agent", "noise", "reverse", "tidy"]
    private static let order = ["voice", "captions", "slow", "looks", "tags", "agent", "noise", "beats", "tighten", "similar", "duck", "color", "reverse", "tidy"]
    /// Six features not used yet. `sure` when that is known of all of them.
    static func tasks(used: Set<String>) -> (ids: [String], sure: Bool) {
        let new = order.filter { !used.contains($0) }, sure = new.filter(known.contains)
        return sure.count < 6 ? (Array(new.prefix(6)), false) : (Array(sure.prefix(6)), true)
    }

    private func tasks(_ height: Double = 84) -> some View {
        // Somebody new has tried nothing, so to say it would only sound like a reproach.
        let full = (home.works?.count ?? 0) >= 5, best = Self.tasks(used: home.used), ids = full ? best.ids : Array(Self.order.filter { !home.used.contains($0) }.prefix(6))
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(full && best.sure ? "Not tried yet" : "More you can do").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { app?.go(.guide) } label: { MoreLabel(text: "All features") }.buttonStyle(.textLink)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 6), spacing: 12) { ForEach(ids, id: \.self) { id in TaskCard(feature: .named(id), height: height) { app?.show(.named(id)) } } }
        }
    }
}

private struct MoreLabel: View {
    let text: String
    var body: some View { HStack(spacing: 5) { Text(text); Image(systemName: "arrow.right").font(.system(size: 11, weight: .medium)) } }
}

/// Grid or list.
struct ViewChoice: View {
    @Binding var asList: Bool
    var body: some View { Segments(label: "View", values: [false, true], chosen: $asList, icon: { $0 ? "list.bullet" : "square.grid.2x2" }) { $0 ? "List" : "Grid" } }
}

/// A piece of work with its pictures, which are read when it comes into sight.
struct WorkTile<Actions: View>: View {
    let home: Home
    let work: Work
    var marked = true
    var asList = false
    var large = false
    var title = 13.0
    var selected = false
    let open: () -> Void
    @ViewBuilder let menu: Actions
    @State private var images: [NSImage?] = []
    private struct Key: Hashable { let pictures: [Work.Picture]; let large: Bool }

    var body: some View {
        let size = large ? 960 : 480
        WorkCard(part: work.part, name: work.name, pictures: images.isEmpty ? work.pictures.map { home.ready($0, size) } : images, state: work.state, when: work.when, length: work.length, played: work.played,
                 marked: marked, asList: asList, large: large, title: title, selected: selected, open: open) { menu }
            .task(id: Key(pictures: work.pictures, large: large)) {
                var new: [NSImage?] = []
                for picture in work.pictures { new.append(await home.image(picture, size)) }
                if !Task.isCancelled { images = new }
            }
    }
}

/// Six columns, of which the first card takes two, over two rows. With `few`, one row of cards with the first twice as wide.
private struct WorkGrid: Layout {
    let few: Bool
    private static let gap = 16.0

    private func places(_ width: Double, _ subviews: Subviews) -> [CGRect] {
        let columns = few ? 5 : 6, unit = max(1, (width - Self.gap * Double(columns - 1)) / Double(columns))
        // All small cards are as high as each other. The first card has no height of its own.
        let height = subviews.count > 1 ? subviews[1].sizeThatFits(ProposedViewSize(width: unit, height: nil)).height : unit / 1.6 + 40
        let rows = few ? 1 : 2
        var result = [CGRect(x: 0, y: 0, width: unit * 2 + Self.gap, height: height * Double(rows) + Self.gap * Double(rows - 1))], cell = 0
        while result.count < subviews.count {
            let (row, column) = (cell / columns, cell % columns)
            if row >= rows || column >= 2 { result.append(CGRect(x: Double(column) * (unit + Self.gap), y: Double(row) * (height + Self.gap), width: unit, height: height)) }
            cell += 1
        }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: subviews.isEmpty ? 0 : places(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(bounds.width, subviews)) { view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size)) }
    }
}

/// What waits for the user. Nothing when nothing does.
private struct NeedsList: View {
    let home: Home
    @Environment(\.app) private var app

    var body: some View {
        let needs = needs
        if !needs.isEmpty { NeedsRow(needs: needs).accessibilityElement(children: .contain).accessibilityLabel("Waiting for you") }
    }

    private var needs: [NeedsRow.Need] {
        var needs: [NeedsRow.Need] = []
        let (tagged, waiting) = (home.glimpse.tagged, home.glimpse.waiting), missing = (home.cards ?? []).filter { $0.missing > 0 }.sorted { $0.edited > $1.edited }
        if tagged > 0 { needs.append(.init(id: "tags", icon: "tag", text: tagged == 1 ? "**1 file** has suggested tags" : "**\(tagged.formatted()) files** have suggested tags", action: "Review") { Footage.shared.intake.part = .tags; app?.go(.ai) }) }
        if waiting > 0 { needs.append(.init(id: "waiting", icon: Module.archive.icon, text: "**\(Work.count(waiting, "file"))** not read yet", action: "Continue Reading") { app?.go(.archive); Footage.shared.paused = false }) }
        if let first = missing.first {
            needs.append(missing.count == 1 ? .init(id: "missing", icon: "exclamationmark.triangle", text: "**\(first.name)** is missing \(Work.count(first.missing, "file"))", action: "Find Files") { home.open(first, app) }
                : .init(id: "missing", icon: "exclamationmark.triangle", text: "**\(missing.count) projects** are missing files", action: "Show") { app?.go(.studio) })
        }
        return needs
    }
}

/// The three ways to begin, each with a picture of what it does.
private struct StartCards: View {
    let height: Double
    let start: (String) -> Void
    let hasFootage: Bool

    var body: some View {
        // 1.35 to 1 to 1.
        GeometryReader { area in
            let unit = (area.size.width - 32) / 3.35
            HStack(spacing: 16) {
                StartCard(id: "video", action: "Choose Clips", height: height, main: true, start: start).frame(width: unit * 1.35)
                StartCard(id: "photos", action: "Open Folder", height: height, start: start).frame(width: unit)
                StartCard(id: "find", action: hasFootage ? "Search" : "Add Folder", height: height, start: start).frame(width: unit)
            }
        }
        .frame(height: height + StartCard.foot)
    }
}

private struct StartCard: View {
    static let foot = 96.0
    let id, action: String
    let height: Double
    var main = false
    let start: (String) -> Void
    @State private var hovering = false

    var body: some View {
        let feature = Feature.named(id)
        VStack(spacing: 0) {
            FeatureDemo(id: id).frame(maxWidth: .infinity).frame(height: height).clipped()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(feature.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    Text(feature.does).foregroundStyle(Theme.dim).lineLimit(3)
                }
                .padding(.top, 14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Button(action) { start(id) }.buttonStyle(main ? .main : .quiet).fixedSize()
            }
            .padding(.horizontal, 16).frame(height: Self.foot)
        }
        .background(hovering ? Theme.control : Theme.header).clipShape(.rect(cornerRadius: Theme.rCard)).contentShape(.rect)
        // The whole card is one button. The one in it says what it does and is there for the keyboard and VoiceOver.
        .onTapGesture { start(id) }.pointerStyle(.link).onHover { hovering = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel(feature.name)
    }
}

/// Grey parts in the place of cards, when reading them takes longer than a moment.
struct Bones: View {
    /// With the row of buttons of Home.
    let buttons: Bool
    @State private var late = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if late {
                if buttons { HStack(spacing: 8) { ForEach([150.0, 130, 150], id: \.self) { bone.frame(width: $0, height: 38) } } }
                Grid(horizontalSpacing: 16, verticalSpacing: 16) { ForEach(0..<3, id: \.self) { _ in GridRow { ForEach(0..<6, id: \.self) { _ in card } } } }
            }
        }
        .accessibilityElement().accessibilityLabel("Loading your work")
        .task { try? await Task.sleep(for: .milliseconds(400)); late = true }
    }
    private var bone: some View { RoundedRectangle(cornerRadius: Theme.rPicture).fill(Theme.control) }
    private var card: some View {
        VStack(alignment: .leading, spacing: 8) { bone.aspectRatio(1.6, contentMode: .fit); bone.frame(height: 12).padding(.trailing, 40); bone.frame(height: 10).padding(.trailing, 70) }
    }
}

/// Shown while files are held over the page.
private struct DropSign: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.and.arrow.down").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.accent)
            Text("Drop to start").font(.system(size: 17, weight: .semibold))
            Text("Videos and sounds become a video. For photos and folders you choose.").foregroundStyle(Theme.dim)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.panel.opacity(0.96))
        .overlay { RoundedRectangle(cornerRadius: Theme.rCard).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6])).padding(12) }
        .allowsHitTesting(false)
    }
}

/// Says what was taken off Home, for six seconds, with the way back.
private struct Toast: View {
    let home: Home

    var body: some View {
        HStack(spacing: 16) {
            Text("Removed from Home. Your files stay.")
            Button("Undo") { home.bringBack() }.buttonStyle(.textLink)
        }
        .padding(.horizontal, 14).frame(height: 38).background(Theme.hover, in: .rect(cornerRadius: Theme.rPanel)).shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .task(id: home.removed) {
            AccessibilityNotification.Announcement("Removed from Home. Your files stay.").post()
            do { try await Task.sleep(for: .seconds(6)); home.removed = nil } catch {}
        }
    }
}
