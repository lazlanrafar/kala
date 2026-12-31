import SwiftUI
import UniformTypeIdentifiers

struct CaptionsPanel: View {
    let editor: Editor
    var captioner = Captioner.shared
    @AppStorage("captionLanguage") private var language = "id"
    @AppStorage("captionStyle") private var style = CaptionStyle.all[0].name
    @AppStorage("captionWords") private var limit = 5
    @AppStorage("captionHighlight") private var highlight = false
    @AppStorage("captionHighlightColor") private var highlightColor = TextStyle.highlighted
    @State private var selected = false
    @State private var confirm = false
    @State private var plan: SpeechPlan?
    @State private var file: URL?
    /// Language and style, instead of the list of captions.
    @State private var setup = false

    private var chosen: CaptionStyle {
        var chosen = CaptionStyle.all.first { $0.name == style } ?? CaptionStyle.all[0]
        if highlight { chosen.text.highlight = highlightColor }
        return chosen
    }

    var body: some View {
        let sources = Captioner.sources(editor, selected: selected), captions = editor.project.captions
        VStack(spacing: 0) {
            if !captions.isEmpty {
                Picker("Show", selection: $setup) {
                    Text("Captions (\(captions.count))").tag(false)
                    Text("Language and style").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.vertical, 10)
                Divider()
            }
            if setup || captions.isEmpty { settings } else { CaptionList(editor: editor, captions: captions) }
            Divider()
            HStack {
                Button("Import SRT…", action: importFile)
                Button("Export SRT…", action: exportFile).disabled(captions.isEmpty)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], 14)
            footer(sources, captions).padding(14)
        }
        .sheet(isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } })) { if let plan { SpeechCutSheet(editor: editor, plan: plan) } }
        .confirmationDialog("Replace captions that you may have changed?", isPresented: $confirm) {
            Button("Replace Captions", role: .destructive) { if let file { load(file) } else { generate() } }
        } message: {
            Text(file == nil ? "\(captioner.edited(editor, selected: selected)) captions were changed by hand or come from an earlier session. New captions replace them. Undo brings them back."
                : "The captions of the file replace all captions in this project. Undo brings them back.")
        }
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                row("Language") {
                    Picker("Language", selection: $language) {
                        Text("Indonesian").tag("id")
                        Text("English").tag("en")
                        Text("Automatic").tag("auto")
                    }
                }
                row("Listen to") {
                    Picker("Listen to", selection: $selected) {
                        Text("Main track").tag(false)
                        Text("Selected clips").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                row("Words") {
                    HStack {
                        Text("Up to \(limit) per caption").monospacedDigit()
                        Stepper("Words per caption", value: $limit, in: 1...10)
                    }
                }
                Text("Style")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 132), spacing: 12)], alignment: .leading, spacing: 14) {
                    ForEach(CaptionStyle.all) { item in
                        Card(name: item.name, active: item.name == chosen.name, action: { style = item.name }) { TextSample(style: item.text) }
                    }
                }
                HStack {
                    Toggle("Highlight the current word", isOn: $highlight)
                    if highlight {
                        ColorPicker("Highlight color", selection: Binding(get: { Color(textHex: highlightColor) }, set: { highlightColor = $0.textHex }), supportsOpacity: false).labelsHidden()
                    }
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder private func footer(_ sources: [Clip], _ captions: [Clip]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let problem = captioner.problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            if let result = captioner.result { Text(result).foregroundStyle(Theme.dim) }
            switch captioner.phase {
            case .downloading(let part): progress("Downloading speech model", part)
            case .working(let step, let part): progress(step, part)
            case .idle:
                if !Captioner.installed {
                    Text("Captions need whisper.cpp. Open Terminal, run this command, then come back:")
                    Text("brew install whisper-cpp").font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                } else if !captioner.ready {
                    Text("Captions need a speech model. It is downloaded once and then works offline. Your audio stays on this Mac.").foregroundStyle(Theme.dim)
                    main("Download model (575 MB)") { captioner.download() }
                } else {
                    if sources.isEmpty {
                        Text(selected ? "Select clips with sound on the timeline." : "The main track has no sound to listen to. For a voice over, select its clips.").foregroundStyle(Theme.dim)
                    }
                    HStack {
                        main("Generate") { file = nil; if captioner.edited(editor, selected: selected) > 0 { confirm = true } else { generate() } }.disabled(sources.isEmpty)
                        Button("Tighten speech…") { captioner.tighten(editor, selected: selected, language: language) { plan = $0 } }
                            .disabled(sources.isEmpty).help("Removes pauses, filler words and repeated takes, after you have seen the list")
                        if !captions.isEmpty {
                            Button("Apply style to all captions") { captioner.restyle(editor, chosen) }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let srt = UTType(filenameExtension: "srt") ?? .plainText

    private func exportFile() {
        let panel = NSSavePanel()
        (panel.allowedContentTypes, panel.nameFieldStringValue) = ([Self.srt], editor.project.name)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try SRT.text(editor.project).write(to: url, atomically: true, encoding: .utf8) } catch { editor.alert = "The subtitles could not be saved. \(error.localizedDescription)" }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.srt]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = url
        // All old captions go, so all of them count here.
        if !editor.project.captions.isEmpty { confirm = true } else { load(url) }
    }

    private func load(_ url: URL) {
        do {
            // Older subtitle files are often not UTF-8.
            var used = String.Encoding.utf8
            let text = try (try? String(contentsOf: url, usedEncoding: &used)) ?? String(contentsOf: url, encoding: .windowsCP1252), clips = try SRT.clips(text, style: chosen, in: editor.project)
            var failure: (any Error)?
            editor.edit { p in do { try p.replaceCaptions(with: clips) } catch { failure = error } }
            if let failure { throw failure }
            setup = false
        } catch { editor.alert = "The subtitles could not be opened. \(error.localizedDescription)" }
    }

    private func generate() {
        setup = false
        captioner.generate(editor, selected: selected, language: language, style: chosen, limit: limit)
    }

    private func row(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            Text(name).frame(width: 76, alignment: .leading)
            content().labelsHidden().fixedSize()
        }
    }

    private func progress(_ name: String, _ part: Double?) -> some View {
        HStack {
            ProgressView(value: part) { Text(part.map { "\(name), \(Int($0 * 100))%" } ?? name).monospacedDigit() }
            Button("Cancel") { captioner.cancel() }
        }
    }

    private func main(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(name).fontWeight(.semibold).padding(.horizontal, 14).frame(height: 28) }
            .buttonStyle(.pointing).foregroundStyle(.black).background(Theme.accent, in: .rect(cornerRadius: 4))
    }
}

extension Project {
    /// In the order of the timeline.
    var captions: [Clip] { tracks.flatMap(\.clips).filter(\.caption).sorted { $0.start < $1.start } }
}

/// All captions as rows. A click selects one and goes there, a click on the selected one edits its text.
struct CaptionList: View {
    let editor: Editor
    let captions: [Clip]
    /// The row at the playhead.
    @State private var current: UUID?
    @State private var editing: UUID?
    /// The user looks at another part of the list, so playback leaves it there.
    @State private var scrolled = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let selection = editor.selection, rate = editor.project.rate
        ScrollViewReader { list in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(captions) { CaptionRow(editor: editor, clip: $0, rate: rate, here: $0.id == current, selected: selection.contains($0.id), editing: $editing) }
                }
                .padding(6)
            }
            .onScrollPhaseChange { _, phase in if phase == .tracking || phase == .interacting || phase == .decelerating { scrolled = true } }
            .background { CaptionFollower(editor: editor, captions: captions, current: $current) }
            .onAppear { if let current { list.scrollTo(current, anchor: .center) } }
            .onChange(of: current) { if editor.preview.isPlaying { follow(list) } }
            .onChange(of: editor.preview.isPlaying) { if editor.preview.isPlaying { scrolled = false; follow(list) } }
        }
    }

    private func follow(_ list: ScrollViewProxy) {
        guard !scrolled, editing == nil, let current else { return }
        withAnimation(still ? nil : .easeOut(duration: 0.2)) { list.scrollTo(current, anchor: .center) }
    }
}

/// A view of its own, with plain values: only then the list draws no more rows than fit, and only those that change.
private struct CaptionRow: View {
    let editor: Editor
    let clip: Clip
    let rate: FrameRate
    let here, selected: Bool
    @Binding var editing: UUID?

    var body: some View {
        // One view in both states, or the lazy list would have to look into every row.
        ZStack {
            if editing == clip.id {
                line { CaptionField(editor: editor, clip: clip) { if editing == clip.id { editing = nil } } }
            } else {
                Button { selected && editor.selection.count == 1 ? edit() : select() } label: {
                    line { Text(clip.text?.string ?? "").lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
                }
                .buttonStyle(.pointing).accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityAction(named: "Edit text", edit)
                .accessibilityAction(named: "Delete") { editor.edit { $0.remove([clip.id]) } }
            }
        }
        // All rows are equally high, so the list knows where row 1200 is without drawing the ones before.
        .frame(height: 40)
    }

    private func line(@ViewBuilder _ text: () -> some View) -> some View {
        let problems = CaptionProblem.allCases.filter { $0.found(in: clip, rate) }.map(\.hint).joined(separator: "\n")
        return HStack(spacing: 10) {
            Text(timecode(clip.start, rate)).font(.system(size: 11)).monospacedDigit().foregroundStyle(here ? Theme.accent : Theme.dim)
            text()
            if !problems.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(.orange).frame(width: 20, height: 20)
                    .help(problems).accessibilityLabel(problems)
            }
        }
        .padding(.leading, 12).padding(.trailing, 6).frame(maxHeight: .infinity)
        .background(selected ? Theme.control : .clear, in: .rect(cornerRadius: 5))
        .overlay(alignment: .leading) { if here { Capsule().fill(Theme.accent).frame(width: 3, height: 24).padding(.leading, 3) } }
        .contentShape(.rect)
    }

    private func select() {
        // A text field keeps the keyboard until it is told otherwise, and Delete would go there.
        NSApp.keyWindow?.makeFirstResponder(nil)
        editing = nil
        editor.selection = [clip.id]
        editor.go(to: clip.start)
    }

    private func edit() {
        select()
        if editor.free.contains(where: { $0.id == clip.id }) { editing = clip.id }
    }
}

/// The text of one row while it is edited. Whatever ends that keeps the text, except Escape.
private struct CaptionField: View {
    let editor: Editor
    let clip: Clip
    let done: () -> Void
    @State private var draft: String
    @State private var cancelled = false
    @FocusState private var typing: Bool

    init(editor: Editor, clip: Clip, done: @escaping () -> Void) {
        (self.editor, self.clip, self.done) = (editor, clip, done)
        _draft = State(initialValue: clip.text?.string ?? "")
    }

    var body: some View {
        TextField("Caption", text: $draft, axis: .vertical).textFieldStyle(.plain).lineLimit(1...2).focused($typing)
            .padding(.horizontal, 6).padding(.vertical, 3).background(Theme.window, in: .rect(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.accent) }
            .onSubmit(done)
            .onExitCommand { cancelled = true; done() }
            .onAppear {
                typing = true
                editor.finishTyping = keep
            }
            .onChange(of: typing) { if !typing { done() } }
            .onDisappear {
                editor.finishTyping = nil
                keep()
            }
    }

    private func keep() {
        // A caption without text would stay behind unseen. Delete is for that.
        guard !cancelled, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        editor.edit { [draft] in $0.update(clip.id) { $0.text?.string = draft } }
    }
}

/// Follows the playhead in a view of its own: it moves 60 times a second, the row under it changes once in a while.
struct CaptionFollower: View {
    let editor: Editor
    let captions: [Clip]
    @Binding var current: UUID?

    var body: some View {
        let now = Self.row(captions, at: editor.preview.frame)
        Color.clear.onChange(of: now, initial: true) { current = now }
    }

    /// The last caption that has begun, while it is on screen.
    static func row(_ captions: [Clip], at frame: Int) -> UUID? {
        var low = 0, high = captions.count
        while low < high { let middle = (low + high) / 2; if captions[middle].start <= frame { low = middle + 1 } else { high = middle } }
        return low > 0 && frame < captions[low - 1].end ? captions[low - 1].id : nil
    }
}
