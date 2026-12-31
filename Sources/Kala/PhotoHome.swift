import SwiftUI

/// The page of KALA Photo: a folder as a grid, or one photo with its settings.
struct PhotoHome: View {
    @Bindable var desk = PhotoDesk.shared
    @State private var asking = false

    var body: some View {
        Group {
            if desk.folder == nil { start }
            else if desk.missing { gone }
            else {
                VStack(spacing: 0) {
                    if desk.large { PhotoBar(desk: desk, export: { asking = true }) } else { PhotoHead(desk: desk, export: { asking = true }) }
                    if desk.photos.isEmpty { nothing(desk.loading ? nil : "No photos in this folder", "photo.on.rectangle.angled") }
                    else if desk.large, let photo = desk.current { PhotoEditor(desk: desk, photo: photo) }
                    else { PhotoGrid(desk: desk) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .dropDestination(for: URL.self) { urls, _ in desk.drop(urls) }
        .overlay(alignment: .topTrailing) { PhotoOutcome(desk: desk).padding(.top, desk.large ? 54 : 72).padding(.trailing, desk.large ? 8 : 24) }
        .onAppear { desk.refresh() }
        .onDisappear { desk.stage.rest() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in desk.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in desk.refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in desk.refresh() }
        .alert("KALA Photo", isPresented: Binding(get: { desk.alert != nil }, set: { if !$0 { desk.alert = nil } })) { Button("OK") {} } message: { Text(desk.alert ?? "") }
        .sheet(isPresented: $asking) {
            PhotoExportPanel(count: desk.targets.count) { settings in
                asking = false
                if let settings, let folder = Self.target() { desk.export(settings, to: folder) }
            }
        }
    }

    private static func target() -> URL? {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories, panel.prompt) = (false, true, true, "Export Here")
        panel.message = "Choose a folder for the finished photos. Files with the same name are kept."
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: Without photos

    private var start: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHead(title: "Photo", about: "Develop RAW and JPEG. Your originals never change.") {
                    if !desk.recent.isEmpty { Button(action: desk.choose) { Label("Open Folder", systemImage: "folder.badge.plus") }.buttonStyle(.main) }
                }
                if desk.recent.isEmpty {
                    EmptyPage(title: "No folders yet", text: "Open a folder with photos, or drop one here.") {
                        FeatureDemo(id: "photos").frame(width: 420, height: 220).clipShape(.rect(cornerRadius: Theme.rCard))
                    } actions: { Button("Open Folder", action: desk.choose).buttonStyle(.main) }
                    .frame(minHeight: 460)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 16)], alignment: .leading, spacing: 20) { ForEach(desk.recent, id: \.path) { PhotoFolderCard(desk: desk, entry: $0) } }
                }
            }
            .padding(24)
        }
    }

    private var gone: some View {
        VStack(spacing: 12) {
            Image(systemName: "externaldrive.badge.xmark").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.dim)
            Text("“\(desk.folder?.lastPathComponent ?? "")” is not available").font(.system(size: 17, weight: .semibold))
            Text("Connect its drive to go on. Your ratings and edits are safe.").foregroundStyle(Theme.dim)
            HStack(spacing: 8) {
                Button("All Folders", action: desk.close).buttonStyle(.quiet)
                Button("Try Again", action: desk.refresh).buttonStyle(.main)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Folders

/// What a card tells of a folder. Reads the disk, so make it off the main thread.
struct PhotoFolderLook {
    var here = false
    var edited = 0
    /// When its ratings and edits were saved last.
    var date: Date?
    /// Photos for the card with their edits: the edited ones, then the picked ones, then the first in the folder.
    var photos: [(photo: Photo, record: PhotoRecord?)] = []

    init() {}
    init(_ entry: PhotoStore.Recent, _ store: PhotoStore) {
        guard let folder = store.find(entry) else { return }
        here = true
        let file = store.file(folder), sheet = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(PhotoSheet.self, from: $0) }
        let records = sheet?.version ?? 0 > PhotoSheet.version ? [] : sheet?.photos ?? []
        edited = records.count { $0.edit != PhotoEdit() }
        date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        func worth(_ r: PhotoRecord) -> Int { r.edit != PhotoEdit() ? 0 : r.flag == .pick ? 1 : r.flag == .reject ? 3 : 2 }
        let keys: Set<URLResourceKey> = [.contentTypeKey, .fileSizeKey, .contentModificationDateKey]
        func photo(_ url: URL) -> Photo? {
            guard let v = try? url.resourceValues(forKeys: keys), let type = v.contentType, let bytes = v.fileSize, bytes > 0, Photo.kinds.contains(where: type.conforms) else { return nil }
            return Photo(url: url, bytes: bytes, changed: v.contentModificationDate ?? .distantPast, raw: type.conforms(to: .rawImage))
        }
        for record in records.sorted(by: { (worth($0), $0.name) < (worth($1), $1.name) }) where photos.count < 3 && worth(record) < 3 { if let made = photo(folder.appending(path: record.name)), made.bytes == record.bytes { photos.append((made, record)) } }
        guard photos.count < 3, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let known = Set(records.map(\.name))
        for name in names.sorted() where photos.count < 3 && !name.hasPrefix(".") && !known.contains(name) { if let made = photo(folder.appending(path: name)) { photos.append((made, nil)) } }
    }

    var state: WorkState { !here ? WorkState(kind: .warn, text: "Not found") : edited > 0 ? WorkState(text: "\(edited) edited") : WorkState(text: "No edits yet") }
}

private struct PhotoFolderCard: View {
    let desk: PhotoDesk
    let entry: PhotoStore.Recent
    @State private var look: PhotoFolderLook?
    @State private var images: [NSImage?] = [nil]

    var body: some View {
        WorkCard(part: .photo, name: entry.url.lastPathComponent, pictures: images, state: look?.state ?? WorkState(text: ""), when: look?.date?.ago() ?? "", marked: false) { desk.open(entry) } menu: {
            Button("Open") { desk.open(entry) }
            Button("Show in Finder") { if let url = desk.store.find(entry) { NSWorkspace.shared.open(url) } }.disabled(look?.here != true)
            Button("Remove from Recent") { desk.forget(entry) }
        }
        .task(id: entry) {
            let store = desk.store, found = await Task.detached(priority: .userInitiated) { PhotoFolderLook(entry, store) }.value
            (look, images) = (found, found.photos.isEmpty ? [nil] : found.photos.map { _ in nil })
            for (i, item) in found.photos.enumerated() {
                guard !Task.isCancelled else { return }
                images[i] = (try? await PhotoThumbs.shared.image(item.photo, item.record)).map { NSImage(cgImage: $0, size: .zero) }
            }
        }
    }
}

/// An icon with a line below it, or a wheel without text.
@MainActor private func nothing(_ text: String?, _ icon: String) -> some View {
    VStack(spacing: 10) {
        if let text { Image(systemName: icon).font(.system(size: 34, weight: .light)); Text(text) } else { ProgressView().controlSize(.small) }
    }
    .foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
}

// MARK: Bar

/// The head of an open folder.
private struct PhotoHead: View {
    @Bindable var desk: PhotoDesk
    let export: () -> Void
    @Environment(\.app) private var app
    /// The tip was closed. It does not come back.
    @AppStorage("photoLooksTipClosed") private var hushed = false

    var body: some View {
        let targets = desk.targets.count, shown = desk.shown.count, records = desk.records.values, picked = records.count { $0.flag == .pick }, edited = records.count { $0.edit != PhotoEdit() }
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                Button(action: desk.close) { Image(systemName: "folder") }.buttonStyle(.quiet).help("All folders").accessibilityLabel("All Folders")
                VStack(alignment: .leading, spacing: 2) {
                    Text(desk.folder?.lastPathComponent ?? "").font(.system(size: 24, weight: .semibold)).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 8) {
                        Text(targets > 1 ? "\(targets) of \(counted(desk.photos.count, "photo")) selected" : shown < desk.photos.count ? "\(shown) of \(counted(desk.photos.count, "photo"))" : "\(counted(shown, "photo")), \(picked) picked, \(edited) edited").monospacedDigit().lineLimit(1)
                        if desk.loading { ProgressView().controlSize(.mini) }
                    }
                    .foregroundStyle(Theme.dim)
                }
                .padding(.leading, 8)
                Spacer(minLength: 4)
                Segments(label: "Show", values: [.all, .pick, .edited], chosen: $desk.mark) { $0.rawValue }.fixedSize()
                PhotoFilterMenu(desk: desk)
                Menu { PhotoFolderCommands(desk: desk) } label: { MenuFace(icon: "ellipsis", kind: .plain) }.faceMenu().help("More").accessibilityLabel("More")
                CopyPaste(desk: desk, targets: targets)
                PhotoExportButton(desk: desk, targets: targets, export: export)
            }
            if !hushed, edited == 1, desk.photos.count > 1 {
                Strip(icon: "wand.and.sparkles") {
                    Text("One photo is edited. Copy its settings to give the others the same look.").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Show How") { app?.show(.named("looks")) }.buttonStyle(.textLink)
                    Button { hushed = true } label: { Image(systemName: "xmark").foregroundStyle(Theme.dim).frame(width: 26, height: 20).contentShape(.rect) }.buttonStyle(.pointing).help("Hide this tip").accessibilityLabel("Hide this tip")
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 8)
    }
}

/// Which photos are shown, beyond the ones in the row: unmarked, rejected, and by stars.
private struct PhotoFilterMenu: View {
    @Bindable var desk: PhotoDesk
    var body: some View {
        Menu {
            Picker("Show", selection: $desk.mark) { ForEach(PhotoDesk.Mark.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.inline)
            Picker("Stars", selection: $desk.stars) { Text("Any Stars").tag(0); ForEach(1...5, id: \.self) { Text(String(repeating: "★", count: $0) + ($0 < 5 ? " and more" : "")).tag($0) } }.pickerStyle(.inline)
        } label: { MenuFace(icon: "line.3.horizontal.decrease", kind: .plain, on: desk.stars > 0 || [.none, .reject].contains(desk.mark)) }
            .faceMenu().help("Filter by mark or stars").accessibilityLabel("Filter")
    }
}

private struct PhotoFolderCommands: View {
    let desk: PhotoDesk
    var body: some View {
        if !desk.large { Button("Open Photo") { if desk.current == nil { desk.step(0) }; desk.large = true }.disabled(desk.shown.isEmpty) }
        Button("Show in Finder") { if let url = desk.folder { NSWorkspace.shared.open(url) } }
        Divider()
        Button("Open Folder…", action: desk.choose)
        ForEach(desk.recent.filter { $0.path != desk.folder?.path }, id: \.path) { entry in Button(entry.url.lastPathComponent) { desk.open(entry) } }
        Divider()
        Button("All Folders", action: desk.close)
    }
}

/// Paste comes once there is something to paste.
private struct CopyPaste: View {
    @Bindable var desk: PhotoDesk
    let targets: Int
    var body: some View {
        Button(action: desk.copy) { Label("Copy Settings", systemImage: "doc.on.doc") }.buttonStyle(.quiet).fixedSize().disabled(!desk.canCopy).help(desk.canCopy ? "Copy the settings of this photo" : "Select a photo first")
        if desk.hasCopied {
            HStack(spacing: 0) {
                Button(targets > 1 ? "Paste to \(targets)" : "Paste", action: desk.paste).buttonStyle(.quiet).fixedSize().help("Paste settings to the selected photos")
                Menu {
                    Toggle("With White Balance", isOn: $desk.pastesWhite)
                    Toggle("With Crop", isOn: $desk.pastesShape)
                } label: { MenuFace(icon: "chevron.down", kind: .plain) }.faceMenu().help("What is pasted").accessibilityLabel("What is pasted")
            }
            .disabled(targets == 0)
        }
    }
}

/// Export, or how far it is.
private struct PhotoExportButton: View {
    let desk: PhotoDesk
    let targets: Int
    let export: () -> Void
    var body: some View {
        if let progress = desk.progress {
            HStack(spacing: 8) {
                ProgressView(value: Double(progress.done), total: Double(progress.total)).frame(width: 60).accessibilityLabel("Exporting photos")
                Text("\(progress.done) of \(progress.total)").monospacedDigit()
                tool("Cancel Export", "xmark", desk.stopExport)
            }
            .fixedSize()
        } else {
            Button(targets > 1 ? "Export \(targets)" : "Export", action: export).buttonStyle(.main).fixedSize().disabled(targets == 0).help(targets == 0 ? "Select photos first" : "")
        }
    }
}

/// Above one photo.
private struct PhotoBar: View {
    @Bindable var desk: PhotoDesk
    let export: () -> Void

    var body: some View {
        let targets = desk.targets.count, shown = desk.shown.count
        HStack(spacing: 8) {
            Segments(label: "View", values: [false, true], chosen: $desk.large, icon: { $0 ? "photo" : "square.grid.2x2" }) { $0 ? "Photo" : "Grid" }.fixedSize()
            Menu { PhotoFolderCommands(desk: desk) } label: { MenuFace(title: desk.folder?.lastPathComponent ?? "", kind: .plain) }.faceMenu().accessibilityLabel("Folder")
            Text(targets > 1 ? "\(targets) selected" : shown == desk.photos.count ? counted(shown, "photo") : "\(shown) of \(desk.photos.count)").foregroundStyle(Theme.dim).monospacedDigit().lineLimit(1)
            if desk.loading { ProgressView().controlSize(.mini) }
            Spacer(minLength: 0)
            Segments(label: "Show", values: [.all, .pick, .edited], chosen: $desk.mark) { $0.rawValue }.fixedSize()
            PhotoFilterMenu(desk: desk)
            Rectangle().fill(Theme.line).frame(width: 1, height: 18)
            CopyPaste(desk: desk, targets: targets)
            PhotoExportButton(desk: desk, targets: targets, export: export)
        }
        .padding(.horizontal, 14).frame(height: 46).background(Theme.header)
    }
}

@MainActor private func tool(_ name: String, _ icon: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: icon).font(.system(size: 13)).foregroundStyle(on ? Theme.accent : Theme.text).frame(width: 26, height: 26).contentShape(.rect) }
        .buttonStyle(.pointing).help(name).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
}

private struct Stars: View {
    let count: Int
    var name = "Rate"
    let set: (Int) -> Void
    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { n in
                Button { set(n) } label: { Image(systemName: n <= count ? "star.fill" : "star").font(.system(size: 12)).foregroundStyle(n <= count ? Theme.warn : Theme.dim).frame(width: 18, height: 24).contentShape(.rect) }
                    .buttonStyle(.pointing).accessibilityLabel("\(name) \(n) \(n == 1 ? "star" : "stars")").accessibilityAddTraits(n == count ? .isSelected : [])
            }
        }
    }
}

/// Pick, reject and stars for the photos that are selected.
private struct RatingBar: View {
    let desk: PhotoDesk
    var body: some View {
        let targets = desk.targets, records = targets.map(desk.record), stars = Set(records.map(\.stars)), flags = Set(records.map(\.flag))
        HStack(spacing: 6) {
            flag("Pick (P)", "flag", .pick, flags == [.pick], Theme.accent)
            flag("Reject (X)", "xmark.circle", .reject, flags == [.reject], Theme.bad)
            Spacer().frame(width: 6)
            Stars(count: stars.count == 1 ? stars.first! : 0) { n in desk.rate(stars == [n] ? 0 : n) }.help("Rate (1 to 5, 0 for none)")
        }
        .disabled(targets.isEmpty)
    }

    private func flag(_ name: String, _ icon: String, _ flag: PhotoRecord.Flag, _ on: Bool, _ color: Color) -> some View {
        Button { desk.flag(flag) } label: { Image(systemName: on ? icon + ".fill" : icon).font(.system(size: 14)).foregroundStyle(on ? color : Theme.text).frame(width: 28, height: 26).contentShape(.rect) }
            .buttonStyle(.pointing).help(name).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Grid

private struct PhotoGrid: View {
    let desk: PhotoDesk
    private static let side = 190.0, gap = 12.0

    var body: some View {
        let shown = desk.shown
        VStack(spacing: 0) {
            GeometryReader { area in
                let count = max(1, Int((area.size.width - 48 + Self.gap) / (Self.side + Self.gap)))
                if shown.isEmpty { nothing("No photos match the filter", "line.3.horizontal.decrease.circle") } else {
                    ScrollViewReader { scroll in
                        ScrollView {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.gap), count: count), spacing: 14) {
                                ForEach(shown) { photo in PhotoCell(desk: desk, photo: photo).id(photo.id) }
                            }
                            .padding(.horizontal, 24).padding(.vertical, 16)
                        }
                        .onChange(of: desk.current) { if let id = desk.current?.id { scroll.scrollTo(id) } }
                        .onAppear { if let id = desk.current?.id { scroll.scrollTo(id, anchor: .center) } }
                    }
                }
                Color.clear.onChange(of: count, initial: true) { desk.columns = count }.allowsHitTesting(false)
            }
            HStack { RatingBar(desk: desk) }.frame(maxWidth: .infinity).frame(height: 40).background(Theme.header)
        }
    }
}

private struct PhotoCell: View {
    let desk: PhotoDesk
    let photo: Photo
    var strip = false

    var body: some View {
        let record = desk.records[photo.url], chosen = desk.selection.contains(photo.url)
        VStack(spacing: 6) {
            PhotoThumb(photo: photo, record: record)
                .aspectRatio(1.5, contentMode: .fit).frame(width: strip ? 93 : nil)
                .opacity(record?.flag == .reject ? 0.35 : 1)
                .overlay(alignment: .topLeading) { if let flag = record?.flag { badge(flag == .pick ? "flag.fill" : "xmark", flag == .pick ? Theme.color(0x3FD3DC) : Theme.color(0xFF7A70)) } }
                .overlay(alignment: .topTrailing) { if !strip, let record, record.edit != PhotoEdit() { badge("slider.horizontal.3", .white) } }
                .clipShape(.rect(cornerRadius: Theme.rPicture))
                .overlay { RoundedRectangle(cornerRadius: Theme.rPicture).strokeBorder(chosen ? Theme.accent : .clear, lineWidth: 2) }
            if !strip {
                HStack(spacing: 6) {
                    Text(photo.name).lineLimit(1).truncationMode(.middle).foregroundStyle(chosen ? Theme.text : Theme.dim)
                    Spacer(minLength: 0)
                    if let stars = record?.stars, stars > 0 { Text(String(repeating: "★", count: stars)).foregroundStyle(Theme.warn).font(.system(size: 10)) }
                }
                .font(.system(size: 11))
            }
        }
        .contentShape(.rect).pointerStyle(.link)
        .gesture(TapGesture(count: 2).onEnded { if !strip { desk.select(photo); desk.large = true } })
        .simultaneousGesture(TapGesture().onEnded { desk.select(photo, adding: NSEvent.modifierFlags.contains(.command), to: NSEvent.modifierFlags.contains(.shift)) })
        .contextMenu {
            Button("Open") { desk.select(photo); desk.large = true }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([photo.url]) }
            Divider()
            Button("Copy Settings") { desk.select(photo); desk.copy() }
            Button("Reset Settings") { if !chosen { desk.select(photo) }; desk.resetEdit() }
        }
        .help(photo.name)
        .accessibilityElement(children: .ignore).accessibilityLabel(spoken(record)).accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { desk.select(photo); if !strip { desk.large = true } }
    }

    private func badge(_ icon: String, _ color: Color) -> some View {
        Image(systemName: icon).font(.system(size: 9, weight: .bold)).foregroundStyle(color).frame(width: 18, height: 18).background(.black.opacity(0.7), in: .rect(cornerRadius: 4)).padding(5)
    }

    private func spoken(_ record: PhotoRecord?) -> String {
        ([photo.name] + [record?.flag.map { $0 == .pick ? "picked" : "rejected" }, record.flatMap { $0.stars > 0 ? "\($0.stars) stars" : nil }, record.flatMap { $0.edit != PhotoEdit() ? "edited" : nil }].compactMap(\.self)).joined(separator: ", ")
    }
}

private struct PhotoThumb: View {
    let photo: Photo
    let record: PhotoRecord?
    @State private var image: CGImage?
    @State private var failed = false
    private struct Key: Equatable { let photo: Photo; let edit: PhotoEdit? }

    var body: some View {
        Theme.control.overlay {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else if failed { VStack(spacing: 5) { Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warn); Text("Cannot be opened").font(.system(size: 10)).foregroundStyle(Theme.dim).multilineTextAlignment(.center) } }
        }
        .task(id: Key(photo: photo, edit: record?.edit)) {
            if let ready = PhotoThumbs.shared.ready(photo, record) { return image = ready }
            // A slider on its way would ask for one picture after the other.
            if image != nil { do { try await Task.sleep(for: .milliseconds(400)) } catch { return } }
            // Developing takes longer than reading what the camera stored, so that comes first.
            else if record.map({ $0.edit != PhotoEdit() }) ?? false { image = try? await PhotoThumbs.shared.image(photo, nil) }
            if Task.isCancelled { return }
            do { (image, failed) = (try await PhotoThumbs.shared.image(photo, record), false) } catch is CancellationError {} catch { failed = true }
        }
    }
}

// MARK: One photo

private struct PhotoEditor: View {
    let desk: PhotoDesk
    let photo: Photo

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                PhotoCanvas(desk: desk, photo: photo)
                footer
                strip
            }
            Rectangle().fill(Theme.window).frame(width: 1)
            PhotoInspector(desk: desk, photo: photo).frame(width: 312)
        }
    }

    private var footer: some View {
        let shown = desk.stage.shown.flatMap { $0.url == photo.url ? $0 : nil }
        return ZStack {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(photo.name).fontWeight(.medium)
                    Text(shown?.facts ?? "").font(.system(size: 10)).foregroundStyle(Theme.dim)
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                RatingBar(desk: desk).fixedSize()
                HStack(spacing: 4) {
                    tool("Before (B)", "square.split.2x1", on: desk.before) { desk.before.toggle() }.disabled(desk.cropping || desk.edit == desk.edit.shape)
                    tool("Full Size (Z)", desk.spot == nil ? "plus.magnifyingglass" : "minus.magnifyingglass", on: desk.spot != nil) { desk.spot = desk.spot == nil ? CGPoint(x: 0.5, y: 0.5) : nil }.disabled(desk.cropping)
                }
                .disabled(shown?.base == nil).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14).frame(height: 44).background(Theme.header)
    }

    private var strip: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) { ForEach(desk.shown) { PhotoCell(desk: desk, photo: $0, strip: true).id($0.id) } }.padding(.horizontal, 10)
            }
            .scrollIndicators(.never)
            .onAppear { scroll.scrollTo(photo.id, anchor: .center) }
            .onChange(of: photo) { withAnimation(.easeOut(duration: 0.15)) { scroll.scrollTo(photo.id, anchor: .center) } }
        }
        .frame(height: 78)
    }
}

struct PhotoCanvas: View {
    let desk: PhotoDesk
    let photo: Photo
    @Environment(\.displayScale) private var density
    @State private var from: CGPoint?

    var body: some View {
        GeometryReader { area in
            let shown = desk.stage.shown.flatMap { $0.url == photo.url ? $0 : nil }, record = desk.record(photo), room = CGSize(width: max(1, area.size.width - 32), height: max(1, area.size.height - 32))
            ZStack {
                Theme.color(0x111113)
                if let shown, let image = shown.image {
                    if desk.cropping, shown.whole {
                        CropFrame(crop: Binding(get: { desk.edit.crop ?? Crop() }, set: { new in desk.change("Crop", key: "crop") { $0.crop = new == Crop() ? nil : new } }),
                                  shape: desk.shape.map { $0 * Double(image.height) / Double(image.width) }, lines: true) { picture(image) }
                            .aspectRatio(CGSize(width: image.width, height: image.height), contentMode: .fit).frame(width: room.width, height: room.height)
                            .accessibilityHidden(true) // Ratio and Straighten are in the inspector
                    } else if shown.part {
                        picture(image).frame(width: Double(image.width) / density, height: Double(image.height) / density)
                            .pointerStyle(from == nil ? .grabIdle : .grabActive)
                            .gesture(DragGesture(minimumDistance: 2).onChanged { pan($0.translation, shown, image) }.onEnded { _ in from = nil })
                            .onTapGesture { desk.spot = nil }
                    } else {
                        let fit = min(room.width / Double(image.width), room.height / Double(image.height)), size = CGSize(width: Double(image.width) * fit, height: Double(image.height) * fit)
                        picture(image).frame(width: size.width, height: size.height).contentShape(.rect).pointerStyle(shown.base == nil ? nil : .zoomIn)
                            .onTapGesture { place in if shown.base != nil { desk.spot = CGPoint(x: place.x / size.width, y: place.y / size.height) } }
                    }
                } else if let small = PhotoThumbs.shared.ready(photo, record) ?? PhotoThumbs.shared.ready(photo, nil) {
                    picture(small).scaledToFit().frame(width: room.width, height: room.height)
                } else if shown == nil { ProgressView().controlSize(.small) }
                if let problem = shown?.problem { note(problem).frame(maxHeight: .infinity, alignment: .top).padding(16) }
                if desk.before { note("Before", icon: nil).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(16) }
            }
            .onChange(of: PhotoStage.Wish(photo: photo, edit: desk.before ? record.edit.shape : record.edit, decoder: record.decoder,
                                          room: CGSize(width: (desk.spot == nil ? room : area.size).width * density, height: (desk.spot == nil ? room : area.size).height * density), whole: desk.cropping, spot: desk.spot), initial: true) { desk.stage.show($1) }
        }
        .clipped()
        .accessibilityElement(children: .contain).accessibilityLabel(photo.name)
    }

    private func picture(_ image: CGImage) -> Image { Image(decorative: image, scale: density).resizable().interpolation(.high) }

    private func pan(_ by: CGSize, _ shown: PhotoStage.Shown, _ image: CGImage) {
        // Never further than the edge, or the way back would seem dead.
        let halfX = Double(image.width) / shown.size.width / 2, halfY = Double(image.height) / shown.size.height / 2
        func inside(_ p: CGPoint) -> CGPoint { CGPoint(x: min(max(p.x, halfX), max(halfX, 1 - halfX)), y: min(max(p.y, halfY), max(halfY, 1 - halfY))) }
        if from == nil { from = desk.spot.map(inside) }
        guard let from else { return }
        desk.spot = inside(CGPoint(x: from.x - by.width * density / shown.size.width, y: from.y - by.height * density / shown.size.height))
    }

    private func note(_ text: String, icon: String? = "exclamationmark.triangle.fill") -> some View {
        HStack(spacing: 6) { if let icon { Image(systemName: icon).foregroundStyle(Theme.color(0xFFB04A)) }; Text(text).foregroundStyle(.white) }
            .padding(.horizontal, 10).padding(.vertical, 6).background(.black.opacity(0.7), in: .rect(cornerRadius: 5))
    }
}

// MARK: Settings

struct PhotoInspector: View {
    let desk: PhotoDesk
    let photo: Photo
    @State var tab = "Adjust"

    var body: some View {
        let base = desk.stage.shown.flatMap { $0.url == photo.url ? $0.base : nil }, now = desk.cropping ? "Crop" : tab
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                ForEach(["Adjust", "Color", "Crop"], id: \.self) { name in
                    Button(name) { if name == "Crop" { desk.cropping = true } else { tab = name; desk.cropping = false } }
                        .foregroundStyle(name == now ? Theme.accent : Theme.text).accessibilityAddTraits(name == now ? .isSelected : [])
                }
                Spacer(minLength: 0)
                Button("Reset All") { desk.change("Reset") { $0 = PhotoEdit() } }.font(.system(size: 12)).foregroundStyle(Theme.dim).disabled(desk.edit == PhotoEdit()).opacity(desk.edit == PhotoEdit() ? 0.4 : 1)
            }
            .buttonStyle(.pointing).font(.system(size: 13)).padding(.horizontal, 16).frame(height: 40)
            Rectangle().fill(Theme.window).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if desk.selection.count > 1 { Text("Changes apply to \(photo.name) only. Copy and paste them to the \(desk.selection.count) selected photos.").foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
                    switch now {
                    case "Color": color
                    case "Crop": crop(base)
                    default: adjust(base ?? PhotoBase(size: .zero))
                    }
                }
                .padding(16)
            }
            .disabled(base == nil)
        }
    }

    private static let share = Units(factor: 100, digits: 0)

    @ViewBuilder private func adjust(_ base: PhotoBase) -> some View {
        if let lost = base.lost {
            Label("This photo was finished with RAW version \(lost), which this macOS does not have. It can look a little different.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
        }
        Text("Light").fontWeight(.semibold)
        row("Exposure", \.exposure, -5...5, Units(digits: 2))
        row("Contrast", \.contrast, -1...1, Self.share)
        row("Highlights", \.highlights, -1...1, Self.share)
        row("Shadows", \.shadows, -1...1, Self.share)
        Divider()
        Text("White balance").fontWeight(.semibold)
        white("Temp", \.temperature, 2000...12000, base)
        white("Tint", \.tint, -150...150, base)
        Divider()
        Text("Detail").fontWeight(.semibold)
        detail("Sharpness", \.sharpness, base.sharpness)
        detail("Noise", \.noise, base.noise)
    }

    private func row(_ name: String, _ path: WritableKeyPath<PhotoEdit, Double>, _ range: ClosedRange<Double>, _ units: Units) -> some View {
        ValueRow(name, Binding(get: { desk.edit[keyPath: path] }, set: { new in desk.change(name, key: name) { $0[keyPath: path] = new } }).finite, range, reset: 0, units: units)
    }

    private func white(_ name: String, _ path: WritableKeyPath<PhotoEdit.White, Double>, _ range: ClosedRange<Double>, _ base: PhotoBase) -> some View {
        ValueRow(name, Binding(get: { (desk.edit.white ?? base.white)[keyPath: path] }, set: { new in
            desk.change("White Balance", key: name) { edit in
                var white = edit.white ?? base.white
                white[keyPath: path] = new
                edit.white = white == base.white ? nil : white
            }
        }).finite, range, reset: base.white[keyPath: path], units: Units(digits: 0))
    }

    private func detail(_ name: String, _ path: WritableKeyPath<PhotoEdit, Double?>, _ base: Double) -> some View {
        ValueRow(name, Binding(get: { desk.edit[keyPath: path] ?? base }, set: { new in desk.change(name, key: name) { $0[keyPath: path] = new == base ? nil : new } }).finite, 0...1, reset: base, units: Self.share)
    }

    @ViewBuilder private var color: some View {
        let edit = desk.edit
        HStack {
            Text("Look").fontWeight(.semibold)
            Spacer()
            if desk.clip() != nil { Button("Paste Clip Color", action: desk.pasteClip).buttonStyle(.pointing).foregroundStyle(Theme.accent).help("Use the colors of the clip you copied in Studio") }
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 12) {
            ForEach(FilterGrid.looks, id: \.0) { look, name, colors in
                Card(name: name, active: edit.look == look, action: { desk.change("Look") { $0.look = look } }) {
                    LinearGradient(colors: colors.map(Theme.color), startPoint: .bottomLeading, endPoint: .topTrailing)
                }
            }
        }
        Divider()
        HStack {
            Text("Primaries").fontWeight(.semibold)
            Spacer()
            Button("Reset") { desk.change("Color") { $0.grade = ColorGrade() } }.buttonStyle(.pointing).foregroundStyle(Theme.dim).disabled(edit.grade == ColorGrade()).accessibilityLabel("Reset primaries")
        }
        if let lut = edit.grade.lut, (try? CubeFile.cached(lut)) == nil {
            Label("The LUT \(lut.lastPathComponent) cannot be read, so it is not used.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
        }
        GradeControls(grades: [edit.grade], change: { key, change in desk.change("Color", key: key) { change(&$0.grade) } },
                      setLUT: { url in desk.change("LUT") { $0.grade.lut = url; if url == nil { $0.grade.lutAmount = 1 } } }) { desk.alert = $0 }
    }

    private static let shapes: [(String, Double)] = [("1:1", 1), ("3:2", 1.5), ("2:3", 2.0 / 3), ("4:3", 4.0 / 3), ("3:4", 0.75), ("4:5", 0.8), ("16:9", 16.0 / 9), ("9:16", 9.0 / 16)]

    @ViewBuilder private func crop(_ base: PhotoBase?) -> some View {
        let edit = desk.edit, size = PhotoFile.size(base?.size ?? .zero, edit), aspect = (base?.size).map { $0.width / $0.height } ?? 1
        Text("Crop").fontWeight(.semibold)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ratio("Free", nil, aspect)
            ratio("Original", aspect, aspect)
            ForEach(Self.shapes, id: \.0) { ratio($0.0, $0.1, aspect) }
        }
        ValueRow("Straighten", Binding(get: { edit.angle }, set: { new in desk.change("Straighten", key: "angle") { $0.angle = new } }).finite, -45...45, reset: 0, units: Units(digits: 1), unit: "°")
        if base != nil { Text(verbatim: "\(Int(size.width.rounded())) x \(Int(size.height.rounded())) pixels").foregroundStyle(Theme.dim).monospacedDigit() }
        HStack {
            Button("Reset") { desk.shape = nil; desk.change("Crop") { ($0.crop, $0.angle) = (nil, 0) } }.buttonStyle(.bare).disabled(edit.shape == PhotoEdit())
            Spacer()
            Button("Done") { desk.cropping = false }.buttonStyle(.quiet)
        }
    }

    private func ratio(_ name: String, _ shape: Double?, _ aspect: Double) -> some View {
        Button {
            desk.shape = shape
            if let shape { desk.change("Crop") { let new = Crop(shape: shape / aspect); $0.crop = new == Crop() ? nil : new } }
        } label: {
            Text(name).frame(maxWidth: .infinity).frame(height: 28).background(Theme.control, in: .rect(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(desk.shape == shape ? Theme.accent : .clear, lineWidth: 1.5) }.contentShape(.rect)
        }
        .buttonStyle(.pointing).accessibilityLabel("Ratio \(name)").accessibilityAddTraits(desk.shape == shape ? .isSelected : [])
    }
}

// MARK: Export

/// Asks how to export. `done` gets nil when the user cancels.
struct PhotoExportPanel: View {
    let count: Int
    let done: (PhotoExport?) -> Void
    @AppStorage("photoFormat") private var format = PhotoExport.Format.jpeg
    @AppStorage("photoQuality") private var quality = 0.9
    @AppStorage("photoEdge") private var edge = 0
    @AppStorage("photoWide") private var wide = false
    /// Not kept: a photo that is posted should not tell where it was taken by accident.
    @State private var location = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(count == 1 ? "Export Photo" : "Export \(count) Photos").font(.system(size: 17, weight: .semibold))
            Form {
                Choice(name: "Format", value: $format, options: PhotoExport.Format.allCases.map { ($0.rawValue, $0) })
                if format != .tiff {
                    LabeledContent("Quality") {
                        HStack {
                            Slider(value: $quality, in: 0.3...1).accessibilityLabel("Quality")
                            Text("\(Int((quality * 100).rounded()))").monospacedDigit().frame(width: 28, alignment: .trailing)
                        }
                    }
                }
                Choice(name: "Longest side", value: $edge, options: [("Original", 0)] + [3840, 2560, 2048, 1920, 1280, 1080].map { ("\($0) pixels", $0) })
                Choice(name: "Color", value: $wide, options: [("sRGB, for the web", false), ("Display P3", true)])
                Toggle("Include location", isOn: $location)
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { done(nil) }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                Button("Export…") { done(PhotoExport(format: format, quality: quality, edge: edge == 0 ? nil : edge, wide: wide, location: location)) }.buttonStyle(.main).keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 440).sheetStyle()
    }
}

/// How the export ended.
private struct PhotoOutcome: View {
    let desk: PhotoDesk

    var body: some View {
        if let outcome = desk.outcome {
            let fine = outcome.failed.isEmpty
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: fine ? "checkmark" : "exclamationmark.triangle").font(.system(size: 14, weight: .semibold)).foregroundStyle(fine ? Theme.good : Theme.warn)
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(outcome.files.count) \(outcome.files.count == 1 ? "photo" : "photos") exported" + (outcome.stopped ? ", then stopped" : "")).font(.system(size: 13, weight: .semibold))
                    if !fine { Text(outcome.failed.prefix(4).joined(separator: "\n") + (outcome.failed.count > 4 ? "\nand \(outcome.failed.count - 4) more" : "")).foregroundStyle(Theme.dim).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    if !outcome.files.isEmpty { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(outcome.files); desk.outcome = nil }.buttonStyle(.textLink).padding(.top, 2) }
                }
                Spacer(minLength: 0)
                tool("Close", "xmark") { desk.outcome = nil }
            }
            .padding(12).frame(width: 320).background(Theme.header, in: .rect(cornerRadius: 8)).overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line) }.shadow(color: .black.opacity(0.3), radius: 12, y: 4)
            .task(id: outcome.files) { if fine { try? await Task.sleep(for: .seconds(15)); if !Task.isCancelled { desk.outcome = nil } } }
        }
    }
}
