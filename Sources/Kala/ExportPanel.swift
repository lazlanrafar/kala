import SwiftUI

struct ExportChoice {
    var preset: ExportPreset
    var format: ExportFormat
    var loudness: Bool
}

/// Asks how to export. `done` gets nil when the user cancels.
struct ExportPanel: View {
    let editor: Editor
    let done: (ExportChoice?) -> Void
    @State private var preset: ExportPreset
    @State private var h264 = false
    /// Names of files on the timeline that cannot be read. nil until that is known.
    @State private var missing: [String]?
    @AppStorage("exportLoudness") private var loudness = true

    init(editor: Editor, done: @escaping (ExportChoice?) -> Void) {
        (self.editor, self.done) = (editor, done)
        _preset = State(initialValue: editor.project.ratio == .vertical ? .vertical : .youtube)
    }

    var body: some View {
        let project = editor.project, size = project.ratio.size, warnings = preset.warnings(project)
        VStack(alignment: .leading, spacing: 16) {
            Text("Export").font(.headline)
            Form {
                Picker("For", selection: $preset) { ForEach(ExportPreset.allCases) { Text($0.name).tag($0) } }
                if preset == .youtube { Toggle("H.264 for older players (8-bit)", isOn: $h264) }
                Toggle("Set loudness for online video (-14 LUFS)", isOn: $loudness).disabled(preset == .master)
                DuckingToggle(editor: editor)
                LabeledContent("Picture", value: "\(Int(size.width * preset.scale)) x \(Int(size.height * preset.scale)), \(project.rate.rawValue) fps, \(codec)")
                LabeledContent("Length", value: timecode(project.duration, project.rate))
                LabeledContent("Size, about", value: Int64(preset.bytes(project)).formatted(.byteCount(style: .file)))
            }
            .formStyle(.columns)
            if preset == .master { Text("For finishing in another app. Sound is written as it is in the timeline.").foregroundStyle(Theme.dim) }
            if let missing, !missing.isEmpty {
                Label("Export needs these files, but cannot read them: " + missing.joined(separator: ", "), systemImage: "xmark.octagon.fill").foregroundStyle(Theme.bad)
            }
            ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { done(nil) }.keyboardShortcut(.cancelAction).buttonStyle(.quiet)
                Button("Export…") { done(ExportChoice(preset: preset, format: format, loudness: loudness)) }.keyboardShortcut(.defaultAction).buttonStyle(.main)
                    .disabled(missing?.isEmpty != true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 460).accentTint()
        .task { missing = (try? await Cut(Timing(project), known: [:]))?.missing ?? [] }
    }

    private var format: ExportFormat { preset == .youtube && h264 ? .h264 : preset.format }
    private var codec: String { preset == .master ? "ProRes 422 HQ" : format == .hevc10 ? "HEVC 10-bit" : "H.264" }
}

/// Belongs wherever sound is set: export, and the audio part of the inspector.
struct DuckingToggle: View {
    let editor: Editor
    var body: some View {
        Toggle("Lower music while someone speaks", isOn: Binding(get: { editor.project.ducking }, set: { on in editor.edit { $0.ducking = on } }))
    }
}
