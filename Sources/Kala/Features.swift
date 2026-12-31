import SwiftUI

/// Something one can do with Kala, by what one wants and not by the name of a tool. Shown on Home and in the guide, and found by search.
struct Feature: Identifiable, Hashable {
    let id, group, name, does: String
    /// The part, then the name of the tool there, so that one finds it alone the next time.
    let place: String
    /// Other words for it, also Indonesian ones. Only for search.
    let words: String
    /// What it needs once before it works.
    var needs: Need?
    let steps: [String]
    let spot: Spot

    /// Where it is, for the button that leads there. All but the first two are in the editor.
    enum Spot: Hashable { case clips, page(Module), library(LibraryPanel.Tab), footage, inspector(String), timeline, agent, versions }

    static func named(_ id: String) -> Feature { all.first { $0.id == id }! }
    static func matching(_ text: String) -> [Feature] { all.filter { "\($0.name) \($0.place) \($0.words) \($0.does)".holds(text) } }

    static let all: [Feature] = [
        Feature(id: "video", group: "Start", name: "Make a video", does: "Choose clips. Kala makes a project and puts them on the timeline.", place: "Studio", words: "buat potong video edit cut project", steps: ["Choose your clips.", "Drag the ends of a clip to shorten it.", "Press Export."], spot: .clips),
        Feature(id: "photos", group: "Start", name: "Edit photos", does: "Open a folder. RAW and JPEG get the same sliders.", place: "Photo", words: "foto raw develop edit gambar lightroom", steps: ["Open a folder.", "Pick the good ones with P.", "Move a slider, then copy the settings to the rest."], spot: .page(.photo)),
        Feature(id: "find", group: "Start", name: "Find a moment", does: "Describe what you filmed. Kala looks inside your footage.", place: "Archive", words: "cari footage momen klip search", needs: .search, steps: ["Add the folder with your footage.", "Let Kala read it once.", "Type what you remember, such as “sunset at the beach”."], spot: .page(.archive)),
        Feature(id: "voice", group: "Sound", name: "Clean up a voice", does: "Less wind and traffic around speech.", place: "Studio, Clean Voice", words: "suara bersih noise berisik angin audio", steps: ["Select a clip where someone speaks.", "Open Audio on the right.", "Turn on Clean Voice. 70% sounds natural."], spot: .inspector("Audio")),
        Feature(id: "beats", group: "Sound", name: "Cut to the beat", does: "Shows the beat of your music. Clips snap to it.", place: "Studio, Show Beats", words: "musik ketukan irama beat suara", steps: ["Select the music.", "Turn on Show beats on the right.", "Drag a clip until it holds at a mark."], spot: .inspector("Audio")),
        Feature(id: "duck", group: "Sound", name: "Lower music under speech", does: "Music goes down while someone talks.", place: "Studio, Audio", words: "musik turun volume suara ducking", steps: ["Select a sound.", "Open Audio on the right.", "Turn on Lower music while someone speaks."], spot: .inspector("Audio")),
        Feature(id: "captions", group: "Words", name: "Add captions", does: "Writes what is said, word by word.", place: "Studio, Captions", words: "subtitle teks caption takarir suara ucapan", needs: .speech, steps: ["Open Captions.", "Press Generate.", "Click a line to correct it."], spot: .library(.captions)),
        Feature(id: "tighten", group: "Words", name: "Remove pauses", does: "Finds silences and “eh”, and shows the list first.", place: "Studio, Tighten Speech", words: "jeda diam potong silence filler", needs: .speech, steps: ["Open Captions.", "Press Tighten speech.", "Choose what else goes, then press Cut."], spot: .library(.captions)),
        Feature(id: "slow", group: "Picture", name: "Smooth slow motion", does: "Adds new frames, so slow clips do not stutter.", place: "Studio, Speed", words: "lambat gerak speed kecepatan", steps: ["Select a clip.", "Open Speed and set it below 1x.", "Turn on Smooth Slow Motion."], spot: .inspector("Speed")),
        Feature(id: "noise", group: "Picture", name: "Clear up dark footage", does: "Less grain in clips from the evening.", place: "Studio, Reduce Noise", words: "gelap malam grain bintik noise", steps: ["Select a clip.", "Open Video on the right.", "Choose Low, Medium or High under Reduce Noise."], spot: .inspector("Video")),
        Feature(id: "color", group: "Picture", name: "Change the color", does: "Wheels, looks and LUTs, also for camera log.", place: "Studio, Color", words: "warna color grading lut log", steps: ["Select a clip.", "Open Color on the right and drag a wheel.", "For a finished look, open Filters on the left."], spot: .inspector("Color")),
        Feature(id: "split", group: "Picture", name: "Show clips side by side", does: "Two to four clips in one picture.", place: "Studio, Split Screen", words: "layar bagi dua split screen", steps: ["Put clips above each other.", "Select them together.", "Right-click one and choose Split Screen."], spot: .timeline),
        Feature(id: "reverse", group: "Picture", name: "Play it backwards", does: "Reverses a clip with its sound.", place: "Studio, Reverse", words: "mundur balik reverse", steps: ["Select a clip.", "Press Reverse above the timeline."], spot: .timeline),
        Feature(id: "looks", group: "Photo", name: "Give photos one look", does: "Copy the settings of one photo to all others.", place: "Photo, Copy Settings", words: "salin preset sama look foto", steps: ["Edit one photo.", "Press Copy Settings.", "Select the others and press Paste Settings."], spot: .page(.photo)),
        Feature(id: "similar", group: "Footage", name: "Find more like this", does: "Shows shots that look like the one you chose.", place: "Archive, Find Similar", words: "mirip serupa similar", needs: .search, steps: ["Search for a moment.", "Open it and press Find Similar."], spot: .page(.archive)),
        Feature(id: "tags", group: "Footage", name: "Tag your footage", does: "Kala suggests, you decide.", place: "AI, Suggestions", words: "tag label kategori saran", needs: .search, steps: ["Let Kala read your footage.", "Accept or turn down the tags."], spot: .page(.ai)),
        Feature(id: "tidy", group: "Footage", name: "Tidy your files", does: "Moves and renames after you agree with the list.", place: "Archive, Tidy Files", words: "rapikan pindah nama file folder", steps: ["Press the three dots beside a folder in Archive.", "Choose Tidy Files.", "Check the list, then confirm."], spot: .page(.archive)),
        Feature(id: "agent", group: "Help", name: "Edit with the agent", does: "Say what you want. It edits, you watch.", place: "Studio, Agent", words: "claude ai bantu otomatis agent", needs: .claude, steps: ["Open a project.", "Press Agent at the top.", "Ask, such as “cut the pauses”. Undo takes back all of it."], spot: .agent),
        Feature(id: "versions", group: "Help", name: "Go back to an earlier version", does: "Kala keeps older states of each project.", place: "Studio, Earlier Versions", words: "versi lama kembali undo history", steps: ["Click Auto saved at the top of the editor.", "Find the time and press Restore."], spot: .versions),
    ]
}

/// A feature as a small card.
struct TaskCard: View {
    let feature: Feature
    var height = 84.0
    var chosen = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                FeatureDemo(id: feature.id).frame(maxWidth: .infinity).frame(height: height).clipped()
                VStack(alignment: .leading, spacing: 1) {
                    Text(feature.name).font(.system(size: 14, weight: .semibold))
                    Text(feature.place).font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                .lineLimit(1).padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(hovering ? Theme.control : Theme.header, in: .rect(cornerRadius: Theme.rPanel)).clipShape(.rect(cornerRadius: Theme.rPanel))
            .overlay { if chosen { RoundedRectangle(cornerRadius: Theme.rPanel).strokeBorder(Theme.accent, lineWidth: 2) } }
            .contentShape(.rect)
        }
        .buttonStyle(.pointing).onHover { hovering = $0 }.help(feature.does).accessibilityHint(feature.does).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

extension Feature {
    /// Installed once, outside of a project.
    enum Need: Hashable {
        case speech, search, claude

        var name: String {
            switch self {
            case .speech: "Speech model, \((Captioner.files.map(\.bytes).reduce(0, +) + 500_000) / 1_000_000) MB"
            case .search: "Search model, \(FootageDownload.files.map(\.bytes).reduce(0, +) / 1_000_000) MB"
            case .claude: "Claude Code"
            }
        }
        /// Where one gets it.
        var source: String { switch self { case .speech: "Captions shows how to get it."; case .search: "Download it in Archive."; case .claude: "Get it from claude.com/claude-code." } }
        @MainActor var installed: Bool {
            switch self {
            case .speech: Captioner.installed && Captioner.shared.ready
            case .search: Footage.shared.download.ready
            case .claude: AgentSession.find() != nil
            }
        }
    }
}

extension String {
    /// Whether every word of `text` is in here, in any order.
    func holds(_ text: String) -> Bool { text.split(whereSeparator: \.isWhitespace).allSatisfy { localizedStandardContains($0) } }
}

/// What a feature needs once, and whether it is there.
struct NeedLine: View {
    let need: Feature.Need

    var body: some View {
        let there = need.installed
        VStack(alignment: .leading, spacing: 2) {
            Text(need.name)
            Label(there ? "Installed" : "Not installed yet. \(need.source)", systemImage: there ? "checkmark" : "arrow.down.circle").foregroundStyle(there ? Theme.good : Theme.dim)
        }
        .font(.system(size: 12)).accessibilityElement(children: .combine)
    }
}

/// The way to a feature: one main button, and for the editor the project that is open or was open last.
struct FeatureButtons: View {
    let feature: Feature
    @Environment(\.app) private var app

    var body: some View {
        let project = app?.project()
        switch feature.spot {
        case .clips: Button("Make a Video") { app?.chooseClips() }.buttonStyle(.main)
        case .page(let module): Button("Open \(module.rawValue)") { app?.lead(feature, nil) }.buttonStyle(.main)
        default:
            if let project, project.open { Button("Show It Here") { app?.lead(feature, project.file) }.buttonStyle(.main) }
            // A new project has no earlier versions.
            else if let project, feature.spot == .versions { open(project).buttonStyle(.main) }
            else {
                if let project { open(project).buttonStyle(.quiet) }
                Button("Try It on a Clip") { app?.chooseClips(feature) }.buttonStyle(.main).help("Choose clips for a new project").layoutPriority(1)
            }
        }
    }

    private func open(_ project: AppActions.Recent) -> some View {
        Button { app?.lead(feature, project.file) } label: { Text("Open “\(project.name)”").truncationMode(.middle) }.help("Open the project you worked on last")
    }
}

/// A feature as a sheet: what it does, how, and the way there.
struct FeatureCard: View {
    let feature: Feature
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FeatureDemo(id: feature.id).frame(height: 210)
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(feature.name).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text(feature.does).foregroundStyle(Theme.dim)
                }
                VStack(alignment: .leading, spacing: 5) { ForEach(Array(feature.steps.enumerated()), id: \.offset) { Text("\($0 + 1).  \($1)") } }
                Text(feature.place).font(.system(size: 12)).foregroundStyle(Theme.dim)
                if let need = feature.needs { NeedLine(need: need) }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Close") { dismiss() }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                    FeatureButtons(feature: feature)
                }
                .padding(.top, 8)
            }
            .padding(24)
        }
        .frame(width: 520).fixedSize(horizontal: false, vertical: true)
    }
}
