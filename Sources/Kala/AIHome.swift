import SwiftUI

/// What waits for the user after a scan: suggested tags and marked files. Suggestions are no tags before they are accepted, so search does not know them.
@MainActor @Observable
final class Intake {
    enum Part: String, CaseIterable { case tags = "Suggestions", marked = "Marked Files", words = "Words", about = "Overview" }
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
    @State private var restoring = false

    var body: some View {
        @Bindable var intake = footage.intake
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("KALA AI").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Part", selection: $intake.part) { ForEach(Intake.Part.allCases, id: \.self) { Text(name($0)).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if let problem = footage.problem ?? footage.download.problem {
                HStack {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    if footage.problem != nil { Button("Dismiss", systemImage: "xmark") { footage.problem = nil }.labelStyle(.iconOnly).buttonStyle(.pointing) }
                }
            }
            switch intake.part {
            case .tags, .marked:
                if footage.places.isEmpty { start } else { SuggestionList(footage: footage, marked: intake.part == .marked) }
            case .words: words
            case .about: about
            }
        }
        .padding([.horizontal, .top], 22).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            footage.refresh()
            footage.work()
        }
        .onDisappear { footage.close() }
        .onChange(of: footage.download.ready) { footage.work() }
    }

    private func name(_ part: Intake.Part) -> String {
        let count = part == .tags ? footage.intake.items.count : part == .marked ? footage.intake.marked.count : 0
        return part.rawValue + (count > 0 ? " (\(count))" : "")
    }

    private var start: some View {
        VStack(spacing: 14) {
            Image(systemName: "tag").font(.system(size: 40, weight: .light))
            Text("Add a folder with footage. Kala reads it on this Mac and suggests tags for each file.\nYour files stay as they are.").multilineTextAlignment(.center)
            Button("Add Folder…") { footage.chooseFolders() }.foregroundStyle(Theme.text)
        }
        .foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Words

    private var words: some View {
        @Bindable var intake = footage.intake
        return VStack(alignment: .leading, spacing: 10) {
            Text("Only these words are suggested. Describe in English what to look for, with commas between the words.").foregroundStyle(Theme.dim)
            HStack(spacing: 10) {
                Text("Tag").frame(width: 220, alignment: .leading)
                Text("What to look for")
            }
            .font(.system(size: 10)).foregroundStyle(Theme.dim).padding(.leading, 10).accessibilityHidden(true)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach($intake.words) { $word in
                        HStack(spacing: 10) {
                            field("Tag", $word.name).frame(width: 220)
                            field("What to look for", $word.look)
                            Button("Remove \(word.name)", systemImage: "xmark") { intake.words.removeAll { $0.id == word.id } }.labelStyle(.iconOnly).buttonStyle(.pointing).foregroundStyle(Theme.dim).help("Remove")
                        }
                    }
                }
                .padding(.trailing, 10)
            }
            HStack {
                Button("Add Word", systemImage: "plus") { intake.words.insert(TagWord(name: ""), at: 0) }
                Spacer()
                Button("Restore Standard List…") { restoring = true }
            }
        }
        .onChange(of: intake.words) { intake.saveWords() }
        // With the new list, once the user is done with it.
        .onDisappear { footage.work() }
        .confirmationDialog("Replace your words with the standard list?", isPresented: $restoring) { Button("Restore") { intake.words = TagWord.standard } } message: { Text("Tags you have accepted stay.") }
    }

    private func field(_ name: String, _ text: Binding<String>) -> some View {
        TextField(name, text: text).textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 28).background(Theme.control, in: .rect(cornerRadius: 4))
    }

    // MARK: Overview

    private var about: some View {
        let total = footage.places.reduce(0) { $0 + $1.total }, done = footage.places.reduce(0) { $0 + $1.done }
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                fact("sparkle.magnifyingglass", "Search by meaning", "Describe a moment in Archive, or under Media in a project. The model runs on this Mac. Places and things work well, moods less so.") {
                    if footage.download.ready { Text(total > 0 ? "\(done) of \(total) files read" : "No footage yet").monospacedDigit().foregroundStyle(Theme.dim) } else { ModelDownload(download: footage.download) }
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
        }
    }

    private func fact(_ icon: String, _ title: String, _ text: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 15)).frame(width: 32, height: 32).background(Theme.control, in: .rect(cornerRadius: 7)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 20)
            control().fixedSize()
        }
        .padding(14).background(Theme.header, in: .rect(cornerRadius: 8))
    }
}

private struct ModelDownload: View {
    let download: FootageDownload
    var body: some View {
        if let part = download.progress {
            HStack { ProgressView(value: part).frame(width: 120).accessibilityLabel("Downloading the search model"); Button("Cancel") { download.cancel() } }
        } else {
            Button("Download Search Model (\(download.bytes / 1_000_000) MB)") { download.start() }
        }
    }
}

/// The list to decide in, on the page and in the sheet over a project.
struct SuggestionList: View {
    @Bindable var footage: Footage
    var marked = false
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var intake = footage.intake
        let items = marked ? intake.marked : intake.items
        VStack(alignment: .leading, spacing: 10) {
            if let now = footage.now { HStack(spacing: 8) { ProgressView().controlSize(.small); Text(now).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.dim) } }
            if items.isEmpty { empty } else if marked {
                Text("Only a hint. Nothing is moved or deleted.").foregroundStyle(Theme.dim)
                List(items) { SuggestionRow(footage: footage, item: $0) }.listStyle(.plain).scrollContentBackground(.hidden)
            } else {
                List(items, selection: $intake.selection) { SuggestionRow(footage: footage, item: $0, numbered: intake.selection == [$0.id]).listRowBackground(ground(intake.selection.contains($0.id))) }
                    .listStyle(.plain).scrollContentBackground(.hidden).focused($focused)
                    .onKeyPress(phases: .down) { key in key.modifiers.isDisjoint(with: [.command, .control, .shift]) && intake.press(key.key.character, option: key.modifiers.contains(.option)) ? .handled : .ignored }
                    .onAppear { focused = true }
            }
            if !marked { actions }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Covers the blue of the system.
    private func ground(_ selected: Bool) -> some View { Theme.panel.overlay(selected ? Theme.accent.opacity(0.2) : .clear) }

    private var actions: some View {
        let intake = footage.intake, count = intake.selection.count
        return HStack(spacing: 10) {
            Text("↩ accept, ⌫ turn down, 1 to 5 accept one, ⌥1 to ⌥5 turn down one").font(.system(size: 11)).foregroundStyle(Theme.dim).opacity(intake.items.isEmpty ? 0 : 1)
            Spacer()
            Button("Undo") { intake.undo() }.keyboardShortcut("z").disabled(!intake.canUndo)
            Button("Select All") { intake.selection = Set(intake.items.map(\.id)) }.keyboardShortcut("a").disabled(intake.items.isEmpty)
            Button(count > 1 ? "Turn Down \(count) Files" : "Turn Down") { intake.decide(intake.selection, accept: false) }.disabled(count == 0)
            Button(count > 1 ? "Accept \(count) Files" : "Accept") { intake.decide(intake.selection, accept: true) }.disabled(count == 0).tint(Theme.accent)
        }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: marked ? "checkmark.circle" : "tag").font(.system(size: 40, weight: .light))
            if !footage.download.ready {
                Text("Suggestions come from the search model. It runs on this Mac.")
                ModelDownload(download: footage.download)
            } else if !footage.suggests {
                Text("Suggestions after a scan are off.")
                Button("Turn On") { footage.suggests = true }.foregroundStyle(Theme.text)
            } else if footage.paused {
                Text("Reading footage is paused.")
                Button("Go On") { footage.paused = false }.foregroundStyle(Theme.text)
            } else {
                Text(marked ? "No black, blurred or repeated files found" : "No suggestions to decide on.\nNew ones come after the next scan, when something stands out.").multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SuggestionRow: View {
    let footage: Footage
    let item: Intake.Item
    /// Shows the keys of the tags.
    var numbered = false
    @State private var image: NSImage?

    var body: some View {
        let intake = footage.intake, name = item.file.name
        HStack(spacing: 14) {
            Color.black.frame(width: 120, height: 68)
                .overlay { if let image { Image(nsImage: image).resizable().scaledToFit() } else { Image(systemName: item.file.kind == .audio ? "waveform" : "photo").foregroundStyle(Theme.dim) } }
                .clipShape(.rect(cornerRadius: 5)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    ForEach(item.flaws, id: \.self) { Label($0.text, systemImage: "exclamationmark.triangle").labelStyle(.titleAndIcon).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(1) }
                }
                if item.tags.isEmpty { Text(item.file.path).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.head) } else {
                    HStack(spacing: 6) { ForEach(Array(item.tags.enumerated()), id: \.element) { chip($1, $0 + 1) } }
                }
            }
            Spacer(minLength: 0)
            if !item.tags.isEmpty {
                Button("Turn Down All for \(name)", systemImage: "xmark") { intake.decide([item.id], accept: false) }.help("Turn down all")
                Button("Accept All for \(name)", systemImage: "checkmark") { intake.decide([item.id], accept: true) }.foregroundStyle(Theme.accent).help("Accept all")
            }
        }
        .labelStyle(RowIcons()).buttonStyle(.pointing).foregroundStyle(Theme.text)
        .padding(.vertical, 5).help(item.file.path)
        .contextMenu { Button("Show in Finder") { footage.url(item.file).map { NSWorkspace.shared.activateFileViewerSelecting([$0]) } }.disabled(footage.url(item.file) == nil) }
        .task(id: item.moment) { image = item.moment.flatMap { try? footage.open().picture($0) }.flatMap { NSImage(data: $0) } }
    }

    private func chip(_ tag: String, _ number: Int) -> some View {
        HStack(spacing: 0) {
            Button { footage.intake.decide([item.id], only: tag, accept: true) } label: {
                HStack(spacing: 5) {
                    if numbered { Text("\(number)").monospacedDigit().foregroundStyle(Theme.dim) }
                    Text(tag).lineLimit(1)
                }
                .padding(.leading, 10).padding(.trailing, 4).frame(height: 24).contentShape(.rect)
            }
            .help("Accept").accessibilityLabel("Accept tag \(tag)")
            Button { footage.intake.decide([item.id], only: tag, accept: false) } label: { Image(systemName: "xmark").font(.system(size: 9)).foregroundStyle(Theme.dim).frame(width: 22, height: 24).contentShape(.rect) }
                .help("Turn down").accessibilityLabel("Turn down tag \(tag)")
        }
        .background(Theme.control, in: .capsule)
    }

    /// Only the icon, with room to hit it.
    private struct RowIcons: LabelStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.icon.frame(width: 26, height: 26).contentShape(.rect) }
    }
}

/// The same list over an open project.
struct SuggestionSheet: View {
    let footage: Footage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Suggested Tags").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            SuggestionList(footage: footage)
        }
        .padding(20).frame(width: 860, height: 600).background(Theme.panel).foregroundStyle(Theme.text).font(.system(size: 12))
    }
}
