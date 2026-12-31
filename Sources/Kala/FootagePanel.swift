import AVKit
import SwiftUI

/// Search by meaning over the user's own folders. Part of the Media tab, and without an editor the page of KALA Archive.
struct FootagePanel<Side: View>: View {
    let editor: Editor?
    @Bindable var footage: Footage
    @ViewBuilder let side: Side
    @State private var shown: FootageHit?
    @State private var naming = false
    @State private var filtering = false
    @State private var deciding = false
    @State private var name = ""
    @FocusState private var typing: Bool

    private var page: Bool { editor == nil }
    private var project: Project { editor?.project ?? Project() }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    side
                    if !page { Divider().padding(.vertical, 6) }
                    heading("Folders")
                    ForEach(footage.places) { FolderRow(footage: footage, place: $0, full: page) }
                    SideButton(name: "+ Add Folder…", active: false, action: footage.chooseFolders)
                    if !footage.collections.isEmpty { heading("Collections").padding(.top, 8) }
                    ForEach(footage.collections, id: \.name) { item in
                        SideButton(name: item.name, active: footage.like == nil && footage.filter == item.filter) { footage.filter = item.filter; footage.findSimilar(to: nil) }
                            .contextMenu { Button("Delete Collection") { footage.remove(collection: item.name) } }
                    }
                    if page, let tags = footage.choices["tag"], !tags.isEmpty {
                        heading("Tags").padding(.top, 8)
                        ForEach(tags, id: \.self) { tag in SideButton(name: tag, active: footage.filter.tag == tag) { footage.filter.tag = footage.filter.tag == tag ? nil : tag } }
                    }
                    if !footage.intake.items.isEmpty {
                        let count = footage.intake.items.count
                        SideButton(name: "Suggested", active: false) { deciding = true }
                            .overlay(alignment: .trailing) { Text("\(count)").font(.system(size: 10)).monospacedDigit().foregroundStyle(Theme.accent).padding(.trailing, 8).allowsHitTesting(false).accessibilityHidden(true) }
                            .accessibilityLabel("Suggested tags for \(count) files").help("Tags to accept or turn down").padding(.top, 8)
                    }
                    SideButton(name: "Duplicates", active: footage.groups != nil) { footage.groups == nil ? footage.findDuplicates() : footage.search(in: project) }.padding(.top, footage.intake.items.isEmpty ? 8 : 0)
                }
            }
            .padding(10).frame(width: page ? 210 : 128)
            Rectangle().fill(.black.opacity(0.4)).frame(width: 1)
            VStack(spacing: 10) {
                bar
                status
                results
            }
            .padding(10)
        }
        .onAppear {
            // Asks about a project, and here none is open.
            if let editor { footage.preview = editor.preview } else { footage.filter.used = nil }
            footage.refresh()
            footage.search(in: project)
            footage.work()
        }
        .onDisappear { footage.close() }
        .onChange(of: footage.filter) { footage.search(in: project) }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in footage.refresh(); footage.work() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in footage.refresh() }
        .onChange(of: footage.download.ready) { footage.work(); footage.search(in: project) }
        .contentShape(.rect)
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            folders.forEach(footage.add(folder:))
            return !folders.isEmpty
        }
        .sheet(isPresented: $deciding) { SuggestionSheet(footage: footage) }
        .popover(item: page ? .constant(nil) : $shown) { MomentView(editor: editor, footage: footage, hit: $0) }
        .sheet(item: page ? $shown : .constant(nil)) { MomentView(editor: nil, footage: footage, hit: $0) }
        .alert("Save as Collection", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { do { try footage.save(name, footage.filter) } catch { footage.problem = error.localizedDescription } }.disabled(name.isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: { Text("It fills itself with everything that fits this search.") }
    }

    private func heading(_ text: String) -> some View { Text(text).font(.system(size: 10)).foregroundStyle(Theme.dim).padding(.horizontal, 10) }

    // MARK: Search

    private var bar: some View {
        HStack(spacing: 8) {
            Group {
                if let hit = footage.like?.hit {
                    HStack(spacing: 6) {
                        Label("Similar to \(hit.file.name)" + (hit.file.kind == .image ? "" : ", \(clock(hit.at))"), systemImage: "square.stack.3d.down.right").lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Button("Clear Similar Search", systemImage: "xmark.circle.fill") { footage.findSimilar(to: nil) }.labelStyle(.iconOnly).buttonStyle(.pointing).foregroundStyle(Theme.dim).help("Clear")
                    }
                } else {
                    TextField("Describe a moment: senang di pantai", text: $footage.filter.words).textFieldStyle(.plain).focused($typing)
                        .onChange(of: footage.wantsWords, initial: true) { if footage.wantsWords { (typing, footage.wantsWords) = (true, false) } }
                }
            }
            .padding(.horizontal, 10).frame(height: 28).background(Theme.control, in: .rect(cornerRadius: 4))
            Button { filtering.toggle() } label: { Label("Filter", systemImage: plain ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
                .buttonStyle(.pointing).fixedSize().foregroundStyle(plain ? Theme.text : Theme.accent)
                .popover(isPresented: $filtering, arrowEdge: .bottom) { filters }
            Menu("More", systemImage: "ellipsis") {
                Button("Look for New Files") { footage.rescan() }.disabled(footage.places.isEmpty)
                Toggle("Pause Reading", isOn: $footage.paused)
                Toggle("Also Listen to Speech (slower)", isOn: $footage.listens).disabled(!Captioner.shared.ready)
                Toggle("Suggest Tags After a Scan", isOn: $footage.suggests)
                Divider()
                Button("Save as Collection…") { name = footage.filter.words; naming = true }.disabled(footage.filter.isEmpty || footage.like != nil)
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
            .labelStyle(.iconOnly).menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(.link)
        }
    }

    private var plain: Bool { var f = footage.filter; f.words = ""; f.folder = nil; return f.isEmpty }

    /// A popover, as a menu cannot hold a text field.
    var filters: some View {
        Form {
            TextField("Exclude", text: Binding(get: { footage.filter.without ?? "" }, set: { footage.filter.without = $0.isEmpty ? nil : $0 }), prompt: Text("orang, mobil"))
                .help("What must not be in the picture. Separate with commas.")
            pick("Kind", $footage.filter.kind, [("Video", .video), ("Photo", .image), ("Sound", .audio)])
            pick("Taken", $footage.filter.days, [("Last 7 days", 7), ("Last 30 days", 30), ("Last year", 365)])
            pick("Size", $footage.filter.lines, [("4K and larger", 2160), ("1080p and larger", 1080)])
            pick("Frame rate", $footage.filter.rate, [("50 fps and more (slow motion)", 49), ("100 fps and more", 99)])
            pick("Speech", $footage.filter.speech, [("With speech", true), ("Without speech", false)])
            if !page { pick("In this project", $footage.filter.used, [("Used", true), ("Not used", false)]) }
            pick("Marked", $footage.filter.kept, [("Kept", true), ("Not this", false)])
            pick("Camera", $footage.filter.camera, choices("camera"))
            pick("Colour profile", $footage.filter.profile, choices("profile"))
            pick("Tag", $footage.filter.tag, choices("tag"))
            pick("Copies", $footage.filter.single, [("On one drive only", true)])
            Button("Clear Filters") { footage.filter = FootageFilter(words: footage.filter.words) }.disabled(plain)
        }
        .padding(16).frame(width: 320)
    }

    private func choices(_ column: String) -> [(String, String)] { (footage.choices[column] ?? []).map { ($0, $0) } }

    private func pick<T: Hashable>(_ title: String, _ value: Binding<T?>, _ options: [(String, T)]) -> some View {
        Picker(title, selection: value) {
            Text("All").tag(T?.none)
            ForEach(options, id: \.1) { Text($0.0).tag(T?.some($0.1)) }
        }
        .pickerStyle(.menu).disabled(options.isEmpty)
    }

    // MARK: State

    @ViewBuilder private var status: some View {
        if let problem = footage.problem ?? footage.download.problem {
            HStack(alignment: .top) {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                Spacer()
                if footage.problem != nil { Button("Dismiss", systemImage: "xmark") { footage.problem = nil }.labelStyle(.iconOnly).buttonStyle(.pointing) }
            }
            .padding(8).background(Theme.control, in: .rect(cornerRadius: 4))
        }
        if let part = footage.download.progress {
            HStack {
                ProgressView(value: part) { Text(part < 1 ? "Downloading the search model, \(Int(part * 100))%" : "Preparing the search model").monospacedDigit() }
                Button("Cancel") { footage.download.cancel() }
            }
        } else if !footage.download.ready {
            HStack(alignment: .top) {
                Text("Search by meaning needs a model of \(footage.download.bytes / 1_000_000) MB, once. It then runs on this Mac and sends nothing. Only the agent, when you ask it to look, sees small pictures of found moments. Without the model, only file names, tags and spoken words are searched.").foregroundStyle(Theme.dim)
                Spacer()
                Button("Download") { footage.download.start() }
            }
        } else {
            let total = footage.places.reduce(0) { $0 + $1.total }, done = footage.places.reduce(0) { $0 + $1.done + $1.failed }
            if let now = footage.now {
                HStack {
                    ProgressView(value: Double(done), total: Double(max(total, 1))) { Text(total > 0 ? "\(done) of \(total) files. \(now)" : now).lineLimit(1).truncationMode(.middle).monospacedDigit() }
                    Button("Pause") { footage.paused = true }
                }
            } else if footage.paused, done < total {
                HStack { Text("Paused. \(done) of \(total) files ready.").foregroundStyle(Theme.dim); Spacer(); Button("Go On") { footage.paused = false } }
            }
        }
    }

    @ViewBuilder private var results: some View {
        if let groups = footage.groups {
            if groups.isEmpty { empty("square.on.square", "No duplicates found") } else {
                ScrollView {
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
                                        Button("Show in Finder", systemImage: "magnifyingglass") { footage.url(file).map { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }
                                            .labelStyle(.iconOnly).buttonStyle(.pointing).disabled(footage.url(file) == nil)
                                    }
                                }
                            }
                            .padding(8).background(Theme.control, in: .rect(cornerRadius: 5))
                        }
                    }
                }
            }
        } else if footage.places.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "folder.badge.plus").font(.system(size: 28))
                Text("Add folders with your raw footage, also on external drives.\nYour files are only read, until you choose to tidy them.\nWhat Kala finds is also kept beside them, in hidden folders named .kala.").multilineTextAlignment(.center)
                Button("Add Folder…", action: footage.chooseFolders)
            }
            .foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if footage.hits.isEmpty {
            empty("sparkle.magnifyingglass", footage.filter.isEmpty && footage.like == nil ? "Nothing has been read yet" : "Nothing fits this search")
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: page ? 180 : 128, maximum: page ? 240 : 168), spacing: 12)], alignment: .leading, spacing: 14) {
                    ForEach(footage.hits) { hit in
                        let here = footage.places.contains { $0.volume == hit.file.volume && $0.url != nil }
                        MomentCard(footage: footage, hit: hit, here: here, add: editor.map { editor in { Task { await footage.add(hit, to: editor) } } }, show: { shown = hit })
                            .contextMenu {
                                if let editor {
                                    Button("Add to Timeline") { Task { await footage.add(hit, to: editor) } }
                                    Button("Add to Project") { Task { _ = await footage.import(hit, to: editor) } }
                                }
                                Toggle("Keep", isOn: Binding(get: { hit.kept == true }, set: { footage.mark(hit, $0 ? true : nil) }))
                                Toggle("Not This", isOn: Binding(get: { hit.kept == false }, set: { footage.mark(hit, $0 ? false : nil) }))
                                Button("Find Similar") { footage.findSimilar(to: hit) }.disabled(hit.file.kind == .audio)
                                Button("Show in Finder") { footage.url(hit.file).map { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }.disabled(!here)
                            }
                    }
                }
            }
        }
    }

    private func empty(_ icon: String, _ text: String) -> some View {
        VStack(spacing: 8) { Image(systemName: icon).font(.system(size: 28)); Text(text) }.foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Footage {
    func chooseFolders() {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.allowsMultipleSelection, panel.prompt) = (false, true, true, "Add")
        // The panel gets as wide as this line, so it has to be short.
        panel.message = "Your files stay as they are. Kala keeps its notes in a hidden .kala folder beside them."
        if panel.runModal() == .OK { panel.urls.forEach(add(folder:)) }
    }
}

private struct FolderRow: View {
    let footage: Footage
    let place: Footage.Place
    /// Says how it is with the folder also when nothing is wrong.
    let full: Bool

    var body: some View {
        let active = footage.filter.folder == place.id
        VStack(alignment: .leading, spacing: 1) {
            SideButton(name: place.name, active: active) { footage.filter.folder = active ? nil : place.id }
            if full || place.url == nil || place.done < place.total {
                line(place.url == nil ? "Not connected" : place.done < place.total ? "\(place.done) of \(place.total) ready" + (full && footage.now != nil ? ", reading" : "") : "\(place.total) file\(place.total == 1 ? "" : "s") ready", place.url == nil)
            }
            if full, place.failed > 0 { line("\(place.failed) could not be read", true) }
            if let note = place.support, full || note.warning { line(note.text, note.warning) }
            if full, !place.path.isEmpty { line("On \(place.drive)", false) }
        }
        .padding(.bottom, full ? 6 : 0)
        .help(state).accessibilityHint(state)
        .contextMenu {
            if let url = place.url {
                Button("Show in Finder") { NSWorkspace.shared.open(url) }
                Button("Tidy Files…") { footage.startTidying(place) }
            }
            Toggle("Write Support Files", isOn: Binding(get: { place.writes }, set: { footage.write($0, for: place) }))
            Button("Remove from Library") { footage.remove(place) }
        }
    }

    private func line(_ text: String, _ warning: Bool) -> some View {
        Text(text).font(.system(size: 10)).monospacedDigit().foregroundStyle(warning ? .orange : Theme.dim).padding(.horizontal, 10).fixedSize(horizontal: false, vertical: true)
    }

    private var state: String {
        var text = "\(place.done) of \(place.total) files ready"
        if place.failed > 0 { text += ", \(place.failed) could not be read" }
        if place.url == nil { text += ". Connect “\(place.drive)” to use them" }
        if let note = place.support { text += ". " + note.text }
        let bad = place.damaged + place.newer
        if !bad.isEmpty { text += ": " + bad.prefix(5).joined(separator: ", ") }
        return text
    }
}

extension Footage.Place {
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

private func clock(_ t: Double) -> String { String(format: "%02d:%02d", Int(t) / 60, Int(t) % 60) }

private struct MomentCard: View {
    let footage: Footage
    let hit: FootageHit
    /// The drive is connected. Asking the file itself could wake a sleeping drive.
    let here: Bool
    /// nil when no project is open.
    let add: (() -> Void)?
    let show: () -> Void
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        Button(action: show) {
            VStack(alignment: .leading, spacing: 4) {
                Theme.control.aspectRatio(1.6, contentMode: .fit)
                    .overlay { if let image { Image(nsImage: image).resizable().scaledToFit() } else { Image(systemName: hit.file.kind == .audio ? "waveform" : "photo").font(.title2).foregroundStyle(Theme.dim) } }
                    .overlay(alignment: .topTrailing) {
                        HStack(spacing: -4) {
                            if let kept = hit.kept { badge(Image(systemName: kept ? "checkmark" : "xmark")).foregroundStyle(kept ? Theme.accent : .orange) }
                            if hit.file.kind != .image { badge(clock(hit.at)) }
                        }
                    }
                    .opacity(hit.kept == false ? 0.5 : 1)
                    .overlay(alignment: .topLeading) { if !here { badge(footage.drives[hit.file.volume] ?? "Drive").foregroundStyle(.orange) } }
                    .overlay(alignment: .bottomLeading) { if !hit.why.isEmpty { badge(hit.why.joined(separator: ", ")) } }
                    .clipShape(.rect(cornerRadius: 5))
                Text(hit.file.name).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.pointing)
        .overlay(alignment: .bottomTrailing) {
            if let add { Button(action: add) { Image(systemName: "plus.circle.fill").font(.system(size: 18)).symbolRenderingMode(.palette).foregroundStyle(.black, Theme.accent) }
                .buttonStyle(.pointing).padding(.bottom, 24).padding(.trailing, 5).opacity(hovering && here ? 1 : 0).disabled(!here).accessibilityLabel("Add \(hit.file.name) to timeline") }
        }
        .onHover { hovering = $0 }
        .help([hit.file.path, footage.drives[hit.file.volume], copies(hit, footage)].compactMap(\.self).joined(separator: "\n"))
        .accessibilityLabel(spoken(here))
        .task(id: hit.id) { image = (try? footage.open().picture(hit.id)).flatMap { NSImage(data: $0) } }
    }

    private func spoken(_ here: Bool) -> String {
        ([hit.file.name, clock(hit.at)] + hit.why + (hit.kept.map { [$0 ? "kept" : "turned down"] } ?? []) + (here ? [] : ["drive not connected"]) + [copies(hit, footage)].compactMap(\.self)).joined(separator: ", ")
    }

    private func badge(_ text: String) -> some View { badge(Text(text)) }
    private func badge(_ content: some View) -> some View {
        content.font(.system(size: 10)).monospacedDigit().lineLimit(1).padding(.horizontal, 4).padding(.vertical, 1).background(.black.opacity(0.6), in: .rect(cornerRadius: 3)).padding(4)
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
    /// Without one the view is larger and offers no project.
    let editor: Editor?
    let footage: Footage
    let hit: FootageHit
    @State private var player: AVPlayer?
    @State private var tags: [String] = []
    @State private var tag = ""
    @State private var kept: Bool?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let url = footage.url(hit.file), drive = footage.drives[hit.file.volume] ?? "unknown"
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if let player { PlayerBox(player: player) }
                else if let data = try? footage.open().picture(hit.id), let image = NSImage(data: data) { Image(nsImage: image).resizable().scaledToFit() }
                else { Theme.control }
            }
            .frame(width: editor == nil ? 800 : 440, height: editor == nil ? 450 : 250).background(.black).clipShape(.rect(cornerRadius: 5))
            Text(hit.file.name).fontWeight(.semibold)
            Text(facts(drive)).foregroundStyle(.secondary).font(.system(size: 11))
            if !hit.why.isEmpty { Text(hit.why.joined(separator: ", ")).font(.system(size: 11)) }
            if url == nil { Label("Connect the drive “\(drive)” to play or use this file.", systemImage: "externaldrive.badge.xmark").foregroundStyle(.orange) }
            HStack {
                ForEach(tags, id: \.self) { name in
                    Button { change(name, remove: true) } label: { Label(name, systemImage: "xmark").labelStyle(.titleAndIcon) }.controlSize(.small).accessibilityLabel("Remove tag \(name)")
                }
                TextField("Add tag", text: $tag).onSubmit { change(tag); tag = "" }.frame(width: 120)
            }
            HStack {
                if let editor {
                    Group {
                        Button("Add to Timeline") { Task { await footage.add(hit, to: editor); dismiss() } }.keyboardShortcut(.defaultAction)
                        Button("Add to Project") { Task { _ = await footage.import(hit, to: editor); dismiss() } }
                    }
                    .disabled(url == nil)
                } else {
                    Button("Show in Finder") { url.map { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }.disabled(url == nil)
                }
                Spacer()
                mark("Keep", "checkmark", true).help("Puts this moment higher in every search")
                mark("Not This", "xmark", false).help("Puts this moment last in every search")
                if editor == nil { Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
        }
        .padding(16).frame(width: editor == nil ? 832 : 472)
        .onAppear {
            kept = hit.kept
            tags = (try? footage.open().tags(hit.file.id)) ?? []
            guard let url, hit.file.kind != .image else { return }
            let item = AVPlayerItem(url: url)
            item.forwardPlaybackEndTime = CMTime(seconds: hit.range.end, preferredTimescale: 600)
            player = AVPlayer(playerItem: item)
            player?.seek(to: CMTime(seconds: hit.range.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            player?.play()
        }
        .onDisappear { player?.pause() }
    }

    private func mark(_ name: String, _ icon: String, _ value: Bool) -> some View {
        Toggle(isOn: Binding(get: { kept == value }, set: { kept = $0 ? value : nil; footage.mark(hit, kept) })) { Label(name, systemImage: icon) }.toggleStyle(.button)
    }

    private func facts(_ drive: String) -> String {
        let f = hit.file
        var parts = [f.taken.formatted(date: .abbreviated, time: .shortened)]
        if f.width > 0 { parts.append("\(f.width) x \(f.height)") }
        if f.fps > 0 { parts.append(f.fps.formatted(.number.precision(.fractionLength(0...2))) + " fps") }
        parts += [f.camera, f.profile, drive, copies(hit, footage)].compactMap { $0 }
        return parts.joined(separator: "  ·  ")
    }

    private func change(_ name: String, remove: Bool = false) {
        do { try footage.tag([hit.file.id], [name], remove: remove); tags = try footage.open().tags(hit.file.id) } catch { footage.problem = error.localizedDescription }
    }
}
