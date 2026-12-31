import AVKit
import SwiftUI

/// Search by meaning over the user's own folders, in the Media tab of the editor. The page of KALA Archive is made of the same parts.
struct FootagePanel<Side: View>: View {
    let editor: Editor
    @Bindable var footage: Footage
    @ViewBuilder let side: Side
    @State private var shown: FootageHit?
    @State private var naming = false
    @State private var filtering = false
    @State private var deciding = false

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    side
                    Divider().padding(.vertical, 6)
                    heading("Folders")
                    ForEach(footage.places) { FolderRow(footage: footage, place: $0) }
                    SideButton(name: "+ Add Folder…", active: false) { footage.chooseFolders() }
                    if !footage.collections.isEmpty { heading("Collections").padding(.top, 8) }
                    ForEach(footage.collections, id: \.name) { item in
                        SideButton(name: item.name, active: footage.like == nil && footage.filter == item.filter) { footage.show(item.filter) }
                            .contextMenu { Button("Delete Collection") { footage.remove(collection: item.name) } }
                    }
                    if !footage.intake.items.isEmpty {
                        let count = footage.intake.items.count
                        SideButton(name: "Suggested", active: false) { deciding = true }
                            .overlay(alignment: .trailing) { Text("\(count)").font(.system(size: 10)).monospacedDigit().foregroundStyle(Theme.accent).padding(.trailing, 8).allowsHitTesting(false).accessibilityHidden(true) }
                            .accessibilityLabel("Suggested tags for \(count) files").help("Tags to accept or turn down").padding(.top, 8)
                    }
                    SideButton(name: "Duplicates", active: footage.groups != nil) { footage.groups == nil ? footage.findDuplicates() : footage.search(in: editor.project) }.padding(.top, footage.intake.items.isEmpty ? 8 : 0)
                }
            }
            .padding(10).frame(width: 128)
            Rectangle().fill(Theme.window).frame(width: 1)
            VStack(spacing: 10) {
                bar
                FootageNotice(footage: footage)
                reading
                results
            }
            .padding(10)
        }
        .modifier(FootageLife(footage: footage, editor: editor))
        .sheet(isPresented: $deciding) { SuggestionSheet(footage: footage) }
        .popover(item: $shown) { MomentView(editor: editor, footage: footage, hit: $0) }
        .modifier(SaveCollection(footage: footage, naming: $naming))
    }

    private func heading(_ text: String) -> some View { Text(text).font(.system(size: 10)).foregroundStyle(Theme.dim).padding(.horizontal, 10) }

    private var bar: some View {
        HStack(spacing: 8) {
            SearchField(footage: footage, height: 28)
            Button { filtering.toggle() } label: { Label("Filter", systemImage: footage.narrowed ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
                .buttonStyle(.pointing).fixedSize().foregroundStyle(footage.narrowed ? Theme.accent : Theme.text)
                .popover(isPresented: $filtering, arrowEdge: .bottom) { FootageFilters(footage: footage, inProject: true) }
            Menu {
                Button("Save as Collection…") { naming = true }.disabled(footage.filter.isEmpty || footage.like != nil)
                Divider()
                FootageCommands(footage: footage)
            } label: { MenuFace(icon: "ellipsis", kind: .plain, height: 28) }.faceMenu().accessibilityLabel("More")
        }
    }

    /// How far the reading is, for all folders together.
    @ViewBuilder private var reading: some View {
        let total = footage.places.reduce(0) { $0 + $1.total }, done = footage.places.reduce(0) { $0 + $1.done + $1.failed }
        if footage.download.ready || footage.isScanning {
            if let now = footage.now {
                HStack {
                    ProgressView(value: Double(done), total: Double(max(total, 1))) { Text(total > 0 ? "\(done) of \(total) files. \(now)" : now).lineLimit(1).truncationMode(.middle).monospacedDigit() }
                    Button("Pause") { footage.paused = true }.buttonStyle(.textLink)
                }
            } else if footage.paused, done < total {
                HStack { Text("Paused. \(done) of \(total) files read.").foregroundStyle(Theme.dim); Spacer(); Button("Continue Reading") { footage.paused = false }.buttonStyle(.textLink) }
            }
        }
    }

    @ViewBuilder private var results: some View {
        if let groups = footage.groups, !groups.isEmpty { ScrollView { CopiesList(footage: footage, groups: groups) } }
        else if footage.places.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "folder.badge.plus").font(.system(size: 28))
                Text("Add folders with your raw footage, also on external drives.\nYour files are only read, until you choose to tidy them.\nWhat Kala finds is also kept beside them, in hidden folders named .kala.").multilineTextAlignment(.center)
                Button("Add Folder") { footage.chooseFolders() }.buttonStyle(.main)
            }
            .foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !footage.searched { Color.clear }
        else if footage.groups != nil || footage.hits.isEmpty { NothingFound(footage: footage) }
        else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 168), spacing: 12)], alignment: .leading, spacing: 14) {
                    ForEach(footage.hits) { hit in MomentCard(footage: footage, hit: hit, editor: editor) { shown = hit } }
                }
            }
        }
    }
}

// MARK: Shared with the page

extension Footage {
    /// Returns whether a folder was chosen.
    @discardableResult
    func chooseFolders() -> Bool {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.allowsMultipleSelection, panel.prompt) = (false, true, true, "Add")
        // The panel gets as wide as this line, so it has to be short.
        panel.message = "Your files stay as they are. Kala keeps its notes in a hidden .kala folder beside them."
        guard panel.runModal() == .OK else { return false }
        panel.urls.forEach(add(folder:))
        return true
    }

    /// A search from elsewhere, such as a collection or a tag, in place of the one that is there.
    func show(_ filter: FootageFilter) {
        self.filter = filter
        findSimilar(to: nil)
    }

    /// More than words, a folder and the kept ones narrows the search: what is hidden behind Filter.
    var narrowed: Bool { var f = filter; (f.words, f.folder, f.kept) = ("", nil, f.kept == false ? false : nil); return !f.isEmpty }

    func isHere(_ file: FootageFile) -> Bool { places.contains { $0.volume == file.volume && $0.url != nil } }

    /// What can be done when nothing was found.
    enum Cure: String { case all = "Search Everything", clear = "Clear Filters", moments = "Back to Moments", go = "Continue Reading", download = "Download Search Model", look = "Look for New Files" }

    /// Why nothing is shown, and what helps.
    var nothing: (title: String, text: String, cure: Cure?) {
        let total = places.reduce(0) { $0 + $1.total }, unread = places.reduce(0) { $0 + $1.total - $1.done - $1.failed }
        var rest = filter
        (rest.words, rest.kept) = ("", nil)
        if groups != nil { return ("No duplicates found", "Every file that was read is there once.", nil) }
        if isScanning { return ("Looking for files", "They are listed here in a moment.", nil) }
        if total == 0 { return ("No footage in your folders", "Kala lists videos, photos and sounds. Copy some into the folder, then look again.", .look) }
        if like != nil { return ("Nothing looks like this", "Only footage that was read can be compared.", .moments) }
        if filter.kept == true { return filter.words.isEmpty && rest.isEmpty ? ("Nothing kept yet", "Open a moment and press Keep. It is then easy to find again.", .all) : ("Nothing fits", "No kept moment fits. Turn off Kept Only to search everything.", .all) }
        if !rest.isEmpty || filter.kept != nil { return ("Nothing fits", "A filter is on, so not everything is searched.", .clear) }
        if !download.ready { return ("Nothing fits", "Without the search model only names, tags and spoken words are searched.", .download) }
        if unread > 0 { return ("Nothing fits", "\(counted(unread, "file")) \(unread == 1 ? "is" : "are") not read yet. Try fewer or other words, or \(now == nil ? "continue reading" : "wait until Kala has read them").", now == nil ? .go : nil) }
        return ("Nothing fits", "Try fewer or other words.", nil)
    }

    func apply(_ cure: Cure) {
        switch cure {
        case .all: filter.kept = nil
        case .clear: filter = FootageFilter(words: filter.words)
        case .moments: findSimilar(to: nil)
        case .go: read()
        case .download: download.start()
        case .look: rescan()
        }
    }

    /// Goes on with reading, whether the user had paused it or not.
    func read() { if paused { paused = false } else { work() } }
}

struct NothingFound: View {
    let footage: Footage
    var body: some View {
        let nothing = footage.nothing
        VStack(spacing: 12) {
            Image(systemName: footage.groups == nil ? "magnifyingglass" : "square.on.square").font(.system(size: 28)).foregroundStyle(Theme.dim).accessibilityHidden(true)
            Text(nothing.title).font(.system(size: 17, weight: .semibold))
            Text(nothing.text).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 420)
            if let cure = nothing.cure { Button(cure.rawValue) { footage.apply(cure) }.buttonStyle(.quiet) }
        }
        .frame(maxWidth: .infinity, minHeight: 260, maxHeight: .infinity)
    }
}

/// Keeps what is shown up to date while it is on screen, and takes folders that are dropped on it.
struct FootageLife: ViewModifier {
    let footage: Footage
    /// nil on the page, where no project is open.
    let editor: Editor?

    func body(content: Content) -> some View {
        content
            .onAppear {
                // Asks about a project, and here none is open.
                if let editor { footage.preview = editor.preview } else { footage.filter.used = nil }
                footage.refresh()
                search()
                footage.work()
            }
            .onDisappear { footage.close() }
            .onChange(of: footage.filter) { search() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in footage.refresh(); footage.work() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in footage.refresh() }
            .onChange(of: footage.download.ready) { footage.work(); search() }
            .contentShape(.rect)
            .dropDestination(for: URL.self) { urls, _ in
                let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                folders.forEach(footage.add(folder:))
                return !folders.isEmpty
            }
    }

    private func search() { footage.search(in: editor?.project ?? Project()) }
}

/// The words of a search, or the moment that others are compared with.
struct SearchField: View {
    @Bindable var footage: Footage
    var height = 32.0
    @FocusState private var focused: Bool

    var body: some View {
        let large = height > 40
        HStack(spacing: 8) {
            if large { Image(systemName: "magnifyingglass").font(.system(size: 16)) }
            if let hit = footage.like?.hit {
                Label("Similar to \(hit.file.name)" + (hit.file.kind == .image ? "" : ", \(clock(hit.at))"), systemImage: "square.stack.3d.down.right").lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                clear("Clear Similar Search") { footage.findSimilar(to: nil) }
            } else {
                TextField("Describe a moment", text: $footage.filter.words, prompt: Text(large ? "Describe a moment, such as “senang di pantai”" : "Describe a moment: senang di pantai").foregroundStyle(Theme.dim)).focused($focused)
                if !footage.filter.words.isEmpty { clear("Clear Search") { footage.filter.words = "" } }
            }
        }
        .font(.system(size: large ? 15 : 13)).modifier(FieldStyle(focused: focused, height: height))
        .contentShape(.rect).onTapGesture { focused = true }
        .onChange(of: footage.wantsSearch, initial: true) {
            guard large, footage.wantsSearch else { return }
            footage.wantsSearch = false
            // A field that has only just come cannot take the cursor yet.
            Task { focused = true }
        }
    }

    private func clear(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(name, systemImage: "xmark.circle.fill", action: action).labelStyle(.iconOnly).buttonStyle(.pointing).foregroundStyle(Theme.dim).help("Clear")
    }
}

/// What can be done with the folders as a whole, for a menu.
struct FootageCommands: View {
    @Bindable var footage: Footage
    var body: some View {
        Button("Look for New Files") { footage.rescan() }.disabled(footage.places.isEmpty)
        Toggle("Pause Reading", isOn: $footage.paused)
        Toggle("Also Listen to Speech (slower)", isOn: $footage.listens).disabled(!Captioner.shared.ready)
        Toggle("Suggest Tags After a Scan", isOn: $footage.suggests)
        Divider()
        Menu("Tidy Files") {
            ForEach(footage.places.filter { $0.url != nil }) { place in Button(place.name + "…") { footage.startTidying(place) } }
        }
        .disabled(!footage.places.contains { $0.url != nil })
        Divider()
        Text("Your files are never deleted, and only move when you confirm it")
        Text("Hidden folders named .kala hold what was found, for your other Macs")
        Text("Footage the agent looks at goes to Claude as small pictures")
    }
}

/// What can be done with one folder, for a menu.
struct PlaceCommands: View {
    let footage: Footage
    let place: Footage.Place
    var body: some View {
        if let url = place.url {
            Button("Show in Finder") { NSWorkspace.shared.open(url) }
            Button("Tidy Files…") { footage.startTidying(place) }
        }
        Toggle("Write Support Files", isOn: Binding(get: { place.writes }, set: { footage.write($0, for: place) }))
        Button("Remove from Library") { footage.remove(place) }
    }
}

struct SaveCollection: ViewModifier {
    let footage: Footage
    @Binding var naming: Bool
    @State private var name = ""
    func body(content: Content) -> some View {
        content.onChange(of: naming) { if naming { name = footage.filter.words } }
            .alert("Save as Collection", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Save") { do { try footage.save(name, footage.filter) } catch { footage.problem = error.localizedDescription } }.disabled(name.isEmpty)
                Button("Cancel", role: .cancel) {}
            } message: { Text("It fills itself with everything that fits this search.") }
    }
}

/// A popover, as a menu cannot hold a text field.
struct FootageFilters: View {
    @Bindable var footage: Footage
    let inProject: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                LabeledContent("Exclude") {
                    TextField("Exclude", text: Binding(get: { footage.filter.without ?? "" }, set: { footage.filter.without = $0.isEmpty ? nil : $0 }), prompt: Text("orang, mobil").foregroundStyle(Theme.dim))
                        .labelsHidden().modifier(FieldStyle(height: 28)).help("What must not be in the picture. Separate with commas.")
                }
                pick("Kind", $footage.filter.kind, [("Video", .video), ("Photo", .image), ("Sound", .audio)])
                pick("Taken", $footage.filter.days, [("Last 7 days", 7), ("Last 30 days", 30), ("Last year", 365)])
                pick("Size", $footage.filter.lines, [("4K and larger", 2160), ("1080p and larger", 1080)])
                pick("Frame rate", $footage.filter.rate, [("50 fps and more (slow motion)", 49), ("100 fps and more", 99)])
                pick("Speech", $footage.filter.speech, [("With speech", true), ("Without speech", false)])
                if inProject { pick("In this project", $footage.filter.used, [("Used", true), ("Not used", false)]) }
                pick("Marked", $footage.filter.kept, [("Kept", true), ("Not this", false)])
                pick("Camera", $footage.filter.camera, choices("camera"))
                pick("Color profile", $footage.filter.profile, choices("profile"))
                pick("Tag", $footage.filter.tag, choices("tag"))
                pick("Copies", $footage.filter.single, [("On one drive only", true)])
            }
            .formStyle(.columns)
            Button("Clear Filters") { footage.apply(.clear) }.buttonStyle(.quiet).disabled(!footage.narrowed && footage.filter.kept == nil && footage.filter.folder == nil).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(16).frame(width: 360).font(.system(size: 13)).foregroundStyle(Theme.text)
    }

    private func choices(_ column: String) -> [(String, String)] { (footage.choices[column] ?? []).map { ($0, $0) } }

    private func pick<T: Hashable>(_ title: String, _ value: Binding<T?>, _ options: [(String, T)]) -> some View {
        Choice(name: title, value: value, options: [("All", T?.none)] + options.map { ($0.0, T?.some($0.1)) }).disabled(options.isEmpty)
    }
}

/// What went wrong, and the search model while it is not there.
struct FootageNotice: View {
    let footage: Footage

    var body: some View {
        let download = footage.download
        if let problem = footage.problem ?? download.problem {
            Strip(icon: "exclamationmark.triangle", color: Theme.warn) {
                Text(problem).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                if footage.problem != nil { Button("Dismiss", systemImage: "xmark") { footage.problem = nil }.labelStyle(.iconOnly).buttonStyle(.pointing).foregroundStyle(Theme.dim) }
            }
        }
        if let part = download.progress {
            Strip(icon: "arrow.down.circle") {
                Text(part < 1 ? "Downloading the search model, \(Int(part * 100))%" : "Preparing the search model").monospacedDigit().lineLimit(1)
                ProgressView(value: part).labelsHidden().accessibilityLabel("Downloading the search model")
                Button("Cancel") { download.cancel() }.buttonStyle(.textLink)
            }
        } else if !download.ready, !footage.places.isEmpty {
            Strip(icon: "arrow.down.circle") {
                Text("Search by meaning needs one download of \(download.bytes / 1_000_000) MB. Until then files are found by name, tag and spoken words.").fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Button("Download") { download.start() }.buttonStyle(.textLink)
            }
            .help("The model runs on this Mac and sends nothing. Only the agent, when you ask it to look, sees small pictures of found moments.")
        }
    }
}

struct CopiesList: View {
    let footage: Footage
    let groups: [(same: Bool, files: [FootageFile])]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Text("Only a list. Nothing is deleted here: a copy on another drive may be your backup.").foregroundStyle(Theme.dim)
            ForEach(groups, id: \.files) { group in
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.same ? "The same file" : "Look alike").fontWeight(.semibold)
                    ForEach(group.files) { file in
                        HStack {
                            Text(file.path).lineLimit(1).truncationMode(.head)
                            Spacer()
                            Text(footage.drives[file.volume] ?? "").foregroundStyle(Theme.dim)
                            Button("Show in Finder", systemImage: "folder") { footage.reveal(file) }.labelStyle(.iconOnly).buttonStyle(.pointing).disabled(!footage.isHere(file)).help("Show in Finder")
                        }
                    }
                }
                .padding(12).background(Theme.header, in: .rect(cornerRadius: Theme.rPanel))
            }
        }
    }
}

extension Footage { func reveal(_ file: FootageFile) { url(file).map { NSWorkspace.shared.activateFileViewerSelecting([$0]) } } }

private struct FolderRow: View {
    let footage: Footage
    let place: Footage.Place

    var body: some View {
        let active = footage.filter.folder == place.id
        VStack(alignment: .leading, spacing: 1) {
            SideButton(name: place.name, active: active) { footage.filter.folder = active ? nil : place.id }
            if place.url == nil || place.done < place.total { line(place.url == nil ? "Not connected" : "\(place.done) of \(place.total) read", place.url == nil) }
            if let note = place.support, note.warning { line(note.text, true) }
        }
        .help(place.details).accessibilityHint(place.details)
        .contextMenu { PlaceCommands(footage: footage, place: place) }
    }

    private func line(_ text: String, _ warning: Bool) -> some View {
        Text(text).font(.system(size: 10)).monospacedDigit().foregroundStyle(warning ? Theme.warn : Theme.dim).padding(.horizontal, 10).fixedSize(horizontal: false, vertical: true)
    }
}

extension Footage.Place {
    /// All that is known of it, for the help tag.
    var details: String {
        var text = "\(done) of \(counted(total, "file")) read"
        if failed > 0 { text += ", \(failed) could not be read" }
        if url == nil { text += ". Connect “\(drive)” to use them" }
        if let note = support { text += ". " + note.text }
        let bad = damaged + newer
        if !bad.isEmpty { text += ": " + bad.prefix(5).joined(separator: ", ") }
        return text
    }

    /// How it is with the files in `.kala`. nil when there is nothing to say yet.
    var support: (text: String, warning: Bool)? {
        let wanted = done - card
        guard url != nil else { return nil }
        if !newer.isEmpty { return ("\(newer.count) support file\(newer.count == 1 ? "" : "s") from a newer Kala", true) }
        if !damaged.isEmpty { return ("\(damaged.count) damaged support file\(damaged.count == 1 ? "" : "s")", true) }
        if readOnly { return (done > 0 && written >= wanted ? "Read-only, all support files there" : "Read-only, no support files written", written < wanted || done == 0) }
        if !writes { return ("Support files off", false) }
        if done == 0 { return nil }
        if wanted == 0 { return ("Camera card, no support files", false) }
        return (written >= wanted ? "Support files written" : "Support files for \(written) of \(wanted)", false)
    }
}

@MainActor private func copies(_ hit: FootageHit, _ footage: Footage) -> String? {
    if !hit.copies.isEmpty { return "Also on " + hit.copies.map { footage.drives[$0] ?? "an unknown drive" }.formatted(.list(type: .and).locale(Locale(identifier: "en"))) }
    return hit.single ? "On one drive only" : nil
}

private func clock(_ t: Double) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }

struct MomentCard: View {
    let footage: Footage
    let hit: FootageHit
    /// nil on the page, where the cards are large and no project is open.
    var editor: Editor?
    let show: () -> Void
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        // Asking the file itself could wake a sleeping drive.
        let here = footage.isHere(hit.file), large = editor == nil
        Button(action: show) {
            VStack(alignment: .leading, spacing: large ? 7 : 4) {
                Theme.control.aspectRatio(1.6, contentMode: .fit)
                    .overlay { if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: large ? .fill : .fit) } else { Image(systemName: hit.file.kind == .audio ? "waveform" : hit.file.kind == .image ? "photo" : "film").font(.title2).foregroundStyle(Theme.dim) } }
                    .opacity(hit.kept == false ? 0.5 : 1)
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: -6) {
                            if let kept = hit.kept { badge(Image(systemName: kept ? "bookmark.fill" : "xmark").foregroundStyle(kept ? Theme.color(0x3FD3DC) : Theme.color(0xFFB04A))) }
                            if !here, !large { badge(Text(footage.drives[hit.file.volume] ?? "Drive").foregroundStyle(Theme.color(0xFFB04A))) }
                        }
                    }
                    .overlay(alignment: .bottomTrailing) { if hit.file.kind != .image, !hit.unread || hit.file.seconds > 0 { badge(Text(clock(hit.unread ? hit.file.seconds : hit.at)).monospacedDigit()) } }
                    .overlay(alignment: .bottomLeading) { if !hit.why.isEmpty { badge(Text(hit.why.joined(separator: ", "))).padding(.trailing, 44) } }
                    .clipShape(.rect(cornerRadius: Theme.rPicture))
                    .overlay { if hovering { RoundedRectangle(cornerRadius: Theme.rPicture).strokeBorder(Theme.accent, lineWidth: 2) } }
                HStack(spacing: 4) {
                    Text(hit.file.name).truncationMode(.middle)
                    if large, let note = here ? hit.unread ? "not read yet" : nil : "not connected" { Text("· " + note).layoutPriority(1) }
                }
                .font(.system(size: large ? 12 : 11)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.pointing)
        .overlay(alignment: .topTrailing) {
            if let editor { Button { Task { await footage.add(hit, to: editor) } } label: { Image(systemName: "plus.circle.fill").font(.system(size: 18)).symbolRenderingMode(.palette).foregroundStyle(.black, Theme.color(0x00C1CD)) }
                .buttonStyle(.pointing).padding(5).opacity(hovering && here ? 1 : 0).disabled(!here).accessibilityLabel("Add \(hit.file.name) to timeline") }
        }
        .onHover { hovering = $0 }
        .help([hit.file.path, footage.drives[hit.file.volume], hit.unread ? "Not read yet, found by its name" : nil, copies(hit, footage)].compactMap(\.self).joined(separator: "\n"))
        .accessibilityLabel(spoken(here))
        .contextMenu {
            if let editor {
                Button("Add to Timeline") { Task { await footage.add(hit, to: editor) } }
                Button("Add to Project") { Task { _ = await footage.import(hit, to: editor) } }
            }
            Group {
                Toggle("Keep", isOn: Binding(get: { hit.kept == true }, set: { footage.mark(hit, $0 ? true : nil) }))
                Toggle("Not This", isOn: Binding(get: { hit.kept == false }, set: { footage.mark(hit, $0 ? false : nil) }))
                Button("Find Similar") { footage.findSimilar(to: hit) }.disabled(hit.file.kind == .audio)
            }
            .disabled(hit.unread)
            Button("Show in Finder") { footage.reveal(hit.file) }.disabled(!here)
        }
        .task(id: hit.id) { image = await footage.picture(hit).flatMap { NSImage(data: $0) } }
    }

    private func spoken(_ here: Bool) -> String {
        var parts = [hit.file.name, clock(hit.at)] + hit.why
        if let kept = hit.kept { parts.append(kept ? "kept" : "turned down") }
        if hit.unread { parts.append("not read yet") }
        if !here { parts.append("drive not connected") }
        return (parts + [copies(hit, footage)].compactMap(\.self)).joined(separator: ", ")
    }

    private func badge(_ content: some View) -> some View {
        content.foregroundStyle(.white).font(.system(size: 11, weight: .medium)).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.7), in: .rect(cornerRadius: 4)).padding(6)
    }
}

/// SwiftUI's own VideoPlayer crashes in an app that is built with SwiftPM.
private struct PlayerBox: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }
}

/// One moment, playing, with what is known of the file.
struct MomentView: View {
    /// nil on the page: there it is larger, and the moment goes into a project that is chosen here.
    let editor: Editor?
    let footage: Footage
    let hit: FootageHit
    /// The projects it can go into.
    var projects: [ProjectCard] = []
    @State private var file: FootageFile?
    @State private var url: URL?
    @State private var image: NSImage?
    @State private var player: AVPlayer?
    @State private var tags: [String] = []
    @State private var tag = ""
    @State private var kept: Bool?
    @FocusState private var tagging: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.app) private var app

    /// The one used last and up to four others.
    static func recent(_ projects: [ProjectCard]) -> [ProjectCard] { Array(projects.filter { $0.problem == nil }.sorted { $0.edited > $1.edited }.prefix(5)) }

    var body: some View {
        let large = editor == nil, drive = footage.drives[hit.file.volume] ?? "unknown"
        VStack(alignment: .leading, spacing: 0) {
            Color.black.frame(width: large ? 640 : 488, height: large ? 360 : 274)
                .overlay { if let player { PlayerBox(player: player) } else if let image { Image(nsImage: image).resizable().scaledToFit() } else { Image(systemName: hit.file.kind == .audio ? "waveform" : "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.5)) } }
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(hit.file.name).font(.system(size: 17, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(facts(file ?? hit.file, drive)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    if !hit.why.isEmpty { Text(hit.why.joined(separator: ", ")).foregroundStyle(Theme.dim).lineLimit(2) }
                }
                if url == nil, file != nil { Label("Connect “\(drive)” to use this file", systemImage: "exclamationmark.triangle").fontWeight(.medium).foregroundStyle(Theme.warn) }
                Lines(gap: 8) {
                    ForEach(tags, id: \.self) { name in
                        HStack(spacing: 0) {
                            Text(name).lineLimit(1).padding(.leading, 12)
                            Button { change(name, remove: true) } label: { Image(systemName: "xmark").font(.system(size: 9)).foregroundStyle(Theme.dim).frame(width: 26, height: 27).contentShape(.rect) }.buttonStyle(.pointing).help("Remove").accessibilityLabel("Remove tag \(name)")
                        }
                        .background(Theme.control, in: .capsule)
                    }
                    TextField("Add tag", text: $tag, prompt: Text("Add tag").foregroundStyle(Theme.dim)).focused($tagging).onSubmit { change(tag); tag = "" }.modifier(FieldStyle(focused: tagging, height: 27)).frame(width: 120)
                }
                buttons(large, drive).padding(.top, 6)
            }
            .padding(large ? 24 : 16)
        }
        .frame(width: large ? 640 : 488).sheetStyle()
        .onAppear {
            kept = hit.kept
            tags = (try? footage.open().tags(hit.file.id)) ?? []
            (url, file) = (footage.url(hit.file), hit.file)
            guard let url, hit.file.kind != .image else { return }
            let item = AVPlayerItem(url: url)
            item.forwardPlaybackEndTime = CMTime(seconds: hit.range.end, preferredTimescale: 600)
            player = AVPlayer(playerItem: item)
            player?.seek(to: CMTime(seconds: hit.range.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            player?.play()
        }
        .task {
            image = await footage.picture(hit).flatMap { NSImage(data: $0) }
            // The facts of a file that was not read yet come with its picture.
            if hit.unread { file = (try? footage.open().file(hit.file.id)) ?? file }
        }
        .onDisappear { player?.pause() }
    }

    private func buttons(_ large: Bool, _ drive: String) -> some View {
        HStack(spacing: 8) {
            Group {
                mark("Keep", kept == true ? "Kept" : "Keep", "bookmark", true).help("Puts this moment higher in every search")
                mark("Not This", "Not This", "xmark", false).help("Puts this moment last in every search")
                if large { Button { footage.findSimilar(to: hit); dismiss() } label: { Label("Find Similar", systemImage: "photo.on.rectangle") }.disabled(hit.file.kind == .audio) }
            }
            .disabled(hit.unread).help(hit.unread ? "After Kala has read this file" : "")
            if large { Button { footage.reveal(hit.file) } label: { Image(systemName: "folder") }.disabled(url == nil).help("Show in Finder").accessibilityLabel("Show in Finder") }
            Spacer(minLength: 0)
            if let editor {
                Group {
                    Button("Add to Project") { Task { _ = await footage.import(hit, to: editor); dismiss() } }
                    Button("Add to Timeline") { Task { await footage.add(hit, to: editor); dismiss() } }.buttonStyle(.main).keyboardShortcut(.defaultAction)
                }
                .disabled(url == nil)
            } else {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Menu { ProjectChoices(projects: Self.recent(projects)) { target in dismiss(); app?.use(hit, target) } } label: { MenuFace(title: "Use in Project", kind: .main) }
                    .faceMenu().disabled(url == nil).help(url == nil ? "Connect “\(drive)” to use this file" : "Puts this moment at the end of a project")
            }
        }
        .buttonStyle(.quiet)
    }

    private func mark(_ name: String, _ title: String, _ icon: String, _ value: Bool) -> some View {
        Button { kept = kept == value ? nil : value; footage.mark(hit, kept) } label: { Label(title, systemImage: kept == value ? (value ? "bookmark.fill" : icon) : icon).foregroundStyle(kept == value ? Theme.accent : Theme.text) }
            .accessibilityLabel(name).accessibilityAddTraits(kept == value ? .isSelected : [])
    }

    private func facts(_ f: FootageFile, _ drive: String) -> String {
        var parts = f.taken.timeIntervalSince1970 > 0 ? [f.taken.formatted(date: .abbreviated, time: .shortened)] : []
        if f.width > 0 { parts.append("\(f.width) x \(f.height)") }
        if f.fps > 0 { parts.append(f.fps.formatted(.number.precision(.fractionLength(0...2))) + " fps") }
        parts += [f.camera, f.profile, drive, copies(hit, footage)].compactMap { $0 }
        return parts.joined(separator: ", ")
    }

    private func change(_ name: String, remove: Bool = false) {
        do { try footage.tag([hit.file.id], [name], remove: remove); tags = try footage.open().tags(hit.file.id) } catch { footage.problem = error.localizedDescription }
    }
}

/// The projects a moment can go into, the last one first, and a new one.
struct ProjectChoices: View {
    let projects: [ProjectCard]
    /// nil is a new project.
    let choose: (URL?) -> Void
    var body: some View {
        ForEach(projects) { card in Button { choose(card.file) } label: { Image(systemName: "film"); Text(card.name); if card == projects.first { Text("Last used") } } }
        if !projects.isEmpty { Divider() }
        Button("New Project", systemImage: "plus") { choose(nil) }
    }
}
