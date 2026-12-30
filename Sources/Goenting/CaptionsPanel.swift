import SwiftUI
import UniformTypeIdentifiers

struct CaptionsPanel: View {
    let editor: Editor
    var captioner = Captioner.shared
    @AppStorage("captionLanguage") private var language = "id"
    @AppStorage("captionStyle") private var style = CaptionStyle.all[0].name
    @AppStorage("captionWords") private var limit = 5
    @State private var selected = false
    @State private var confirm = false
    @State private var plan: SpeechPlan?
    @State private var file: URL?

    private var chosen: CaptionStyle { CaptionStyle.all.first { $0.name == style } ?? CaptionStyle.all[0] }

    var body: some View {
        let sources = Captioner.sources(editor, selected: selected)
        VStack(spacing: 0) {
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
                }
                .padding(14)
            }
            Divider()
            HStack {
                Button("Import SRT…", action: importFile)
                Button("Export SRT…", action: exportFile).disabled(!editor.project.tracks.contains { $0.clips.contains(where: \.caption) })
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .top], 14)
            footer(sources).padding(14)
        }
        .sheet(isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } })) { if let plan { SpeechCutSheet(editor: editor, plan: plan) } }
        .confirmationDialog("Replace captions that you may have changed?", isPresented: $confirm) {
            Button("Replace Captions", role: .destructive) { if let file { load(file) } else { generate() } }
        } message: {
            Text(file == nil ? "\(captioner.edited(editor, selected: selected)) captions were changed by hand or come from an earlier session. New captions replace them. Undo brings them back."
                : "The captions of the file replace all captions in this project. Undo brings them back.")
        }
    }

    @ViewBuilder private func footer(_ sources: [Clip]) -> some View {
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
                        if editor.project.tracks.contains(where: { $0.clips.contains(where: \.caption) }) {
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
        if editor.project.tracks.contains(where: { $0.clips.contains(where: \.caption) }) { confirm = true } else { load(url) }
    }

    private func load(_ url: URL) {
        do {
            // Older subtitle files are often not UTF-8.
            var used = String.Encoding.utf8
            let text = try (try? String(contentsOf: url, usedEncoding: &used)) ?? String(contentsOf: url, encoding: .windowsCP1252), clips = try SRT.clips(text, style: chosen, in: editor.project)
            var failure: (any Error)?
            editor.edit { p in do { try p.replaceCaptions(with: clips) } catch { failure = error } }
            if let failure { throw failure }
        } catch { editor.alert = "The subtitles could not be opened. \(error.localizedDescription)" }
    }

    private func generate() { captioner.generate(editor, selected: selected, language: language, style: chosen, limit: limit) }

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
            .buttonStyle(.plain).foregroundStyle(.black).background(Theme.accent, in: .rect(cornerRadius: 4))
    }
}
