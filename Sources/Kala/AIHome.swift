import SwiftUI

/// What waits for the user after a scan: suggested tags and marked files. Suggestions are no tags before they are accepted, so search does not know them.
@MainActor @Observable
final class Intake {
    enum Part: String, CaseIterable { case tags = "Suggestions", marked = "Marked", words = "Words", about = "Settings" }
    struct Item: Identifiable, Hashable {
        var file: FootageFile
        /// The moment in the middle, for its picture.
        var moment: Int?
        var tags: [String] = []
        var flaws: [Flaw] = []
        var id: Int { file.id }
    }
    private struct Decision {
        var accepted: Bool
        var rows: [(file: Int, name: String)]
    }

    /// Newest first.
    private(set) var items: [Item] = []
    private(set) var marked: [Item] = []
    var words: [TagWord] = []
    // Kept here: the page goes away while a project is open.
    var part = Part.tags
    var selection: Set<Int> = []
    /// Shows every file, not only the next ones.
    var showsAll = false
    /// What is in sight. New ones follow as these are decided, so that accepting all is a look and a click.
    var shown: [Item] { showsAll ? items : Array(items.prefix(8)) }
    /// What was decided last, for the line with Undo.
    var last: String? { decisions.last.map { d in
        let files = Set(d.rows.map(\.file)).count, what = d.rows.count == 1 ? "“\(d.rows[0].name)”" : counted(files, "file")
        return d.accepted ? "Tagged \(what)" : "Turned down \(what). It will not come back."
    } }
    private var decisions: [Decision] = []
    var canUndo: Bool { !decisions.isEmpty }
    @ObservationIgnored private unowned let footage: Footage

    init(_ footage: Footage) { self.footage = footage }

    private func attempt(_ work: () throws -> Void) { do { try work() } catch { footage.problem = error.localizedDescription } }

    func reload() {
        attempt {
            let store = try footage.open(), middle = "(SELECT m.id FROM moment m JOIN picture p ON p.moment = m.id JOIN file g ON g.id = m.file WHERE m.file = f.id ORDER BY abs(m.at - g.seconds / 2) LIMIT 1)"
            var flaws: [Int: [Flaw]] = [:], new: [Item] = [], bad: [Item] = []
            // A decision counts for every file with the same hash.
            func undecided(_ table: String) -> String { "NOT EXISTS (SELECT 1 FROM \(table) t JOIN file c ON c.id = t.file WHERE t.name = s.name COLLATE NOCASE AND (c.id = f.id OR c.hash = f.hash))" }
            try store.rows("SELECT x.kind, o.path, \(middle), \(FootageStore.fields) FROM flaw x JOIN file f ON f.id = x.file LEFT JOIN file o ON o.id = x.other WHERE f.gone = 0 ORDER BY f.taken DESC, f.id") { r in
                let file = FootageStore.file(r, 3), flaw = Flaw(kind: Flaw.Kind(rawValue: r.text(0)!) ?? .twin, other: r.text(1).map { ($0 as NSString).lastPathComponent })
                flaws[file.id, default: []].append(flaw)
                if bad.last?.id == file.id { bad[bad.count - 1].flaws.append(flaw) } else { bad.append(Item(file: file, moment: r.int(2) == 0 ? nil : r.int(2), flaws: [flaw])) }
            }
            try store.rows("SELECT s.name, \(middle), \(FootageStore.fields) FROM suggestion s JOIN file f ON f.id = s.file WHERE f.gone = 0 AND \(FootageStore.known) AND \(undecided("tag")) AND \(undecided("declined")) ORDER BY f.taken DESC, f.id, s.score DESC") { r in
                let file = FootageStore.file(r, 2)
                if new.last?.id == file.id { new[new.count - 1].tags.append(r.text(0)!) } else { new.append(Item(file: file, moment: r.int(1) == 0 ? nil : r.int(1), tags: [r.text(0)!], flaws: flaws[file.id] ?? [])) }
            }
            // The next file takes the place of those that are done, so that the keys go on.
            let place = items.firstIndex { selection.contains($0.id) }, left = selection.intersection(new.map(\.id))
            selection = left.isEmpty && !new.isEmpty ? [new[min(place ?? 0, new.count - 1)].id] : left
            (items, marked) = (new, bad)
            if words.isEmpty { words = try Suggester(store: store).words() }
        }
    }

    // MARK: Decisions

    private static func change(_ store: FootageStore, _ decision: Decision, undo: Bool = false) throws {
        let table = decision.accepted ? "tag" : "declined", same = "(SELECT id FROM file WHERE id = ?1 OR hash = (SELECT hash FROM file WHERE id = ?1))"
        try store.together {
            for row in decision.rows { try store.run(undo ? "DELETE FROM \(table) WHERE file IN \(same) AND name = ?2" : "INSERT OR IGNORE INTO \(table) SELECT id, ?2 FROM file WHERE id IN \(same)", row.file, row.name) }
        }
    }

    /// Accepts or turns down all suggestions of these files, or only `name`.
    func decide(_ files: Set<Int>, only name: String? = nil, accept: Bool) {
        let rows = items.filter { files.contains($0.id) }.flatMap { item in item.tags.filter { name == nil || $0 == name }.map { (file: item.id, name: $0) } }
        guard !rows.isEmpty else { return }
        attempt {
            let decision = Decision(accepted: accept, rows: rows)
            try Self.change(try footage.open(), decision)
            decisions.append(decision)
        }
        footage.refresh()
        footage.work()
    }

    func undo() {
        guard let last = decisions.popLast() else { return }
        attempt { try Self.change(try footage.open(), last, undo: true) }
        footage.refresh()
        footage.work()
        selection = Set(last.rows.map(\.file)).intersection(items.map(\.id))
    }

    /// Keys of the list. The place of a tag in the row is its number.
    func press(_ key: Character, option: Bool) -> Bool {
        switch key {
        case "\r": decide(selection, accept: true)
        case "\u{7F}", "\u{8}", "\u{F728}": decide(selection, accept: false)
        case "1"..."5":
            guard selection.count == 1, let item = items.first(where: { selection.contains($0.id) }), let place = key.wholeNumberValue, item.tags.indices.contains(place - 1) else { return false }
            decide([item.id], only: item.tags[place - 1], accept: !option)
        default: return false
        }
        return true
    }

    // MARK: Words

    func saveWords() { attempt { try Suggester(store: try footage.open()).save(words) } }
}

/// The page of KALA AI.
struct AIHome: View {
    @Bindable var footage = Footage.shared
    @Environment(\.app) private var app
    @State private var restoring = false

    var body: some View {
        @Bindable var intake = footage.intake
        let count = intake.items.count, shown = intake.shown.count
        VStack(alignment: .leading, spacing: 24) {
            PageHead(title: "AI", about: count > 0 ? "\(counted(count, "file")) \(count == 1 ? "has" : "have") suggested tags. Nothing is tagged before you accept it." : "Kala suggests tags after it reads new footage.") {
                Segments(label: "Part", values: Intake.Part.allCases, chosen: $intake.part) { $0 == .marked && !intake.marked.isEmpty ? "Marked (\(intake.marked.count))" : $0.rawValue }.fixedSize()
                if intake.part == .tags, count > 0 { Button("Accept All \(shown) Shown") { intake.decide(Set(intake.shown.map(\.id)), accept: true) }.buttonStyle(.main).fixedSize() }
                else if intake.part == .tags, !footage.places.isEmpty { Button { footage.chooseFolders() } label: { Label("Add Folder", systemImage: "folder.badge.plus") }.buttonStyle(.quiet).fixedSize() }
            }
            if let problem = footage.problem ?? footage.download.problem {
                Strip(icon: "exclamationmark.triangle", color: Theme.warn) {
                    Text(problem).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    if footage.problem != nil { Button("Dismiss", systemImage: "xmark") { footage.problem = nil }.labelStyle(.iconOnly).buttonStyle(.pointing).foregroundStyle(Theme.dim) }
                }
            }
            switch intake.part {
            case .tags, .marked: SuggestionList(footage: footage, marked: intake.part == .marked) { if intake.part == .tags { elsewhere.padding(.top, 24) } }
            case .words: words
            case .about: about
            }
        }
        .padding([.horizontal, .top], 24).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            footage.refresh()
            footage.work()
        }
        .onDisappear { footage.close() }
        .onChange(of: footage.download.ready) { footage.work() }
    }

    private var elsewhere: some View {
        let all = ["find", "similar", "captions", "tighten", "voice", "agent"].map(Feature.named)
        func row(_ features: ArraySlice<Feature>) -> some View { HStack(spacing: 12) { ForEach(features) { feature in TaskCard(feature: feature) { app?.show(feature) } } } }
        return VStack(alignment: .leading, spacing: 12) {
            Text("AI elsewhere in Kala").font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                row(all[...]).frame(minWidth: 1100)
                VStack(spacing: 12) { row(all[..<3]); row(all[3...]) }
            }
        }
    }

    // MARK: Words

    private var words: some View {
        @Bindable var intake = footage.intake
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Only these words are suggested. Describe in English what to look for, with commas between the words.").foregroundStyle(Theme.dim)
                Spacer(minLength: 12)
                Button("Restore Standard List…") { restoring = true }.buttonStyle(.bare)
                Button { intake.words.insert(TagWord(name: ""), at: 0) } label: { Label("Add Word", systemImage: "plus") }.buttonStyle(.main)
            }
            HStack(spacing: 10) {
                Text("Tag").frame(width: 220, alignment: .leading)
                Text("What to look for")
            }
            .font(.system(size: 12)).foregroundStyle(Theme.dim).padding(.leading, 10).accessibilityHidden(true)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach($intake.words) { $word in
                        HStack(spacing: 10) {
                            TextField("Tag", text: $word.name).modifier(FieldStyle()).frame(width: 220)
                            TextField("What to look for", text: $word.look).modifier(FieldStyle())
                            Button { intake.words.removeAll { $0.id == word.id } } label: { Image(systemName: "xmark").foregroundStyle(Theme.dim).frame(width: 32, height: 32).contentShape(.rect) }.buttonStyle(.pointing).help("Remove").accessibilityLabel("Remove \(word.name)")
                        }
                    }
                }
                .padding(.trailing, 10)
            }
        }
        .onChange(of: intake.words) { intake.saveWords() }
        // With the new list, once the user is done with it.
        .onDisappear { footage.work() }
        .confirmationDialog("Replace your words with the standard list?", isPresented: $restoring) { Button("Restore") { intake.words = TagWord.standard } } message: { Text("Tags you have accepted stay.") }
    }

    // MARK: Settings

    private var about: some View {
        let total = footage.places.reduce(0) { $0 + $1.total }, done = footage.places.reduce(0) { $0 + $1.done }
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                fact("sparkle.magnifyingglass", "Search by meaning", "Describe a moment in Archive, or under Media in a project. The model runs on this Mac. Places and things work well, moods less so.") {
                    if footage.download.ready { Text(total > 0 ? "\(done) of \(counted(total, "file")) read" : "No footage yet").monospacedDigit().foregroundStyle(Theme.dim) } else { ModelDownload(download: footage.download) }
                }
                fact("waveform", "Spoken words", "Finds what is said in your footage. Reading takes longer. Whisper runs on this Mac.") {
                    Toggle("Listen to speech", isOn: $footage.listens).disabled(!Captioner.shared.ready).help(Captioner.shared.ready ? "" : "Install speech recognition under Captions first")
                }
                fact("tag", "Tag suggestions", "After a scan, Kala suggests tags and marks files that are black, very blurred or nearly the same. You decide about the tags. Many files get none, and some suggestions are wrong.") {
                    Toggle("Suggest after a scan", isOn: $footage.suggests)
                }
                fact("bubble.left.and.text.bubble.right", "Agent", "Edits the open project when you ask, through Claude Code. Your request and what the agent reads of the project go to Anthropic.") { EmptyView() }
                fact("eye", "Pictures for the agent", "The agent sees pictures only when you allow it, separately for each project. Change it at the top of the agent panel.") { EmptyView() }
            }
            .toggleStyle(.switch).controlSize(.small)
        }
    }

    private func fact(_ icon: String, _ title: String, _ text: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 15)).frame(width: 32, height: 32).background(Theme.control, in: .rect(cornerRadius: 7)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.semibold)
                Text(text).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 20)
            control().fixedSize()
        }
        .padding(16).background(Theme.header, in: .rect(cornerRadius: Theme.rPanel))
    }
}

private struct ModelDownload: View {
    let download: FootageDownload
    var body: some View {
        if let part = download.progress {
            HStack { ProgressView(value: part).frame(width: 120).accessibilityLabel("Downloading the search model"); Button("Cancel") { download.cancel() }.buttonStyle(.textLink) }
        } else {
            Button("Download Search Model (\(download.bytes / 1_000_000) MB)") { download.start() }.buttonStyle(.quiet)
        }
    }
}

/// The list to decide in, on the page and in the sheet over a project. `after` stands below it and scrolls with it.
struct SuggestionList<After: View>: View {
    @Bindable var footage: Footage
    var marked = false
    @ViewBuilder let after: After
    @FocusState private var focused: Bool
    @Environment(\.app) private var app

    var body: some View {
        @Bindable var intake = footage.intake
        let items = marked ? intake.marked : intake.shown
        VStack(alignment: .leading, spacing: 10) {
            if let now = footage.now { HStack(spacing: 8) { ProgressView().controlSize(.small); Text(now).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.dim) } }
            if items.isEmpty { ScrollView { empty.frame(minHeight: 300); after } } else if marked {
                Text("Only a hint. Nothing is moved or deleted.").foregroundStyle(Theme.dim)
                List { ForEach(items) { row($0) } }.listStyle(.plain).scrollContentBackground(.hidden)
            } else {
                List(selection: $intake.selection) {
                    ForEach(items) { row($0, numbered: intake.selection == [$0.id]).listRowBackground(ground(intake.selection.contains($0.id))) }
                    Group {
                        if items.count < intake.items.count { Button("Show All \(counted(intake.items.count, "File"))") { intake.showsAll = true }.buttonStyle(.textLink).padding(.top, 12) }
                        after
                    }
                    .listRowSeparator(.hidden).listRowInsets(.init()).listRowBackground(Theme.panel).selectionDisabled()
                }
                .listStyle(.plain).scrollContentBackground(.hidden).focused($focused)
                .onKeyPress(phases: .down) { key in key.modifiers.isDisjoint(with: [.command, .control, .shift]) && intake.press(key.key.character, option: key.modifiers.contains(.option)) ? .handled : .ignored }
                .onAppear { focused = true }
            }
            if !marked, !intake.items.isEmpty || intake.canUndo { actions }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(_ item: Intake.Item, numbered: Bool = false) -> some View {
        SuggestionRow(footage: footage, item: item, numbered: numbered).listRowInsets(.init()).listRowSeparatorTint(Theme.line).alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }

    /// Covers the blue of the system.
    private func ground(_ selected: Bool) -> some View { selected ? Theme.accentPale : Theme.panel }

    private var actions: some View {
        let intake = footage.intake, count = intake.selection.count
        return HStack(spacing: 8) {
            Text("↩ accept, ⌫ turn down, 1 to 5 accept one, ⌥1 to ⌥5 turn down one").font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1).opacity(intake.items.isEmpty ? 0 : 1)
            Spacer(minLength: 12)
            if let last = intake.last { Text(last).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle) }
            Button("Undo") { intake.undo() }.buttonStyle(.bare).keyboardShortcut("z").disabled(!intake.canUndo)
            Button("Select All") { intake.selection = Set(intake.shown.map(\.id)) }.buttonStyle(.bare).keyboardShortcut("a").disabled(intake.items.isEmpty)
            if count > 1 {
                Button("Turn Down \(count) Files") { intake.decide(intake.selection, accept: false) }.buttonStyle(.bare)
                Button("Accept \(count) Files") { intake.decide(intake.selection, accept: true) }.buttonStyle(.quiet)
            }
        }
    }

    private var empty: some View {
        // What keeps new suggestions from coming, or that there is nothing left to do.
        let (title, text, name, act): (String, String, String?, () -> Void) =
            footage.places.isEmpty ? ("No footage yet", "Add a folder with footage. Kala reads it on this Mac and suggests tags for each file. Your files stay as they are.", "Add Folder", { footage.chooseFolders() })
            : !footage.download.ready ? ("The search model is missing", "Suggestions come from the search model. It runs on this Mac.", nil, {})
            : !footage.suggests ? ("Suggestions are off", "Kala reads new footage, but suggests no tags for it.", "Turn On", { footage.suggests = true })
            : footage.paused ? ("Reading is paused", "New suggestions come after your footage is read.", "Continue Reading", { footage.paused = false })
            : marked ? ("Nothing marked", "No black, blurred or repeated files were found.", nil, {})
            : ("All decided", "New suggestions come after the next folder is read.", app == nil ? nil : "Search by Tag in Archive", { app?.go(.archive) })
        return VStack(spacing: 12) {
            Image(systemName: title == "All decided" || title == "Nothing marked" ? "checkmark" : "tag").font(.system(size: 28)).foregroundStyle(Theme.dim).accessibilityHidden(true)
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(text).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 420)
            if let name { Button(name, action: act).buttonStyle(KalaButtonStyle(kind: footage.places.isEmpty ? .main : .quiet)) } else if !footage.download.ready { ModelDownload(download: footage.download) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
extension SuggestionList where After == EmptyView {
    init(footage: Footage, marked: Bool = false) { self.init(footage: footage, marked: marked) { EmptyView() } }
}

private struct SuggestionRow: View {
    let footage: Footage
    let item: Intake.Item
    /// Shows the keys of the tags.
    var numbered = false
    @State private var image: NSImage?

    var body: some View {
        let intake = footage.intake, name = item.file.name
        HStack(spacing: 16) {
            Theme.control.frame(width: 112, height: 63)
                .overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } else { Image(systemName: item.file.kind == .audio ? "waveform" : "photo").foregroundStyle(Theme.dim) } }
                .clipShape(.rect(cornerRadius: Theme.rPicture)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).truncationMode(.middle)
                ForEach(item.flaws, id: \.self) { Label($0.text, systemImage: "exclamationmark.triangle").labelStyle(.titleAndIcon).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.warn) }
            }
            .lineLimit(1).frame(width: item.tags.isEmpty ? 320 : 170, alignment: .leading)
            if item.tags.isEmpty {
                Text(item.file.path).font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
                Button("Show in Finder") { footage.reveal(item.file) }.buttonStyle(.bare).disabled(!footage.isHere(item.file))
            } else {
                Lines(gap: 8) { ForEach(Array(item.tags.enumerated()), id: \.element) { chip($1, $0 + 1) } }.frame(maxWidth: .infinity, alignment: .leading)
                Button("Turn Down") { intake.decide([item.id], accept: false) }.buttonStyle(.bare).fixedSize().help("Turn down all tags of this file").accessibilityLabel("Turn down all for \(name)")
                Button { intake.decide([item.id], accept: true) } label: { Label("Accept", systemImage: "checkmark") }.buttonStyle(.quiet).fixedSize().help("Accept all tags of this file").accessibilityLabel("Accept all for \(name)")
            }
        }
        .foregroundStyle(Theme.text).padding(.vertical, 9).help(item.file.path)
        .contextMenu { Button("Show in Finder") { footage.reveal(item.file) }.disabled(!footage.isHere(item.file)) }
        .task(id: item.moment) {
            guard let moment = item.moment, let store = try? footage.open() else { return image = nil }
            image = await Task.detached { try? store.picture(moment) }.value.flatMap { NSImage(data: $0) }
        }
    }

    private func chip(_ tag: String, _ number: Int) -> some View {
        HStack(spacing: 0) {
            Button { footage.intake.decide([item.id], only: tag, accept: true) } label: {
                HStack(spacing: 5) {
                    if numbered { Text("\(number)").monospacedDigit().foregroundStyle(Theme.dim) }
                    Text(tag).lineLimit(1)
                }
                .padding(.leading, 12).padding(.trailing, 4).frame(height: 27).contentShape(.rect)
            }
            .help("Accept").accessibilityLabel("Accept tag \(tag)")
            Button { footage.intake.decide([item.id], only: tag, accept: false) } label: { Image(systemName: "xmark").font(.system(size: 9)).foregroundStyle(Theme.dim).frame(width: 26, height: 27).contentShape(.rect) }
                .help("Turn down").accessibilityLabel("Turn down tag \(tag)")
        }
        .buttonStyle(.pointing).background(Theme.control, in: .capsule)
    }
}

/// The same list over an open project.
struct SuggestionSheet: View {
    let footage: Footage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Suggested Tags").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
            }
            SuggestionList(footage: footage)
        }
        .padding(24).frame(width: 900, height: 620).sheetStyle()
    }
}
