import SwiftUI

/// Something one can do with Kala, by what one wants and not by the name of a tool. Shown on Home and in the guide, and found by search.
struct Feature: Identifiable, Hashable {
    let id, group, name, does: String
    /// The part, then the name of the tool there, so that one finds it alone the next time.
    let place: String
    /// Other words for it, also Indonesian ones. Only for search.
    let words: String
    /// What it needs once before it works.
    var needs: String?
    let steps: [String]

    static func named(_ id: String) -> Feature { all.first { $0.id == id }! }

    static let all: [Feature] = [
        Feature(id: "video", group: "Start", name: "Make a video", does: "Choose clips. Kala makes a project and puts them on the timeline.", place: "Studio", words: "buat potong video edit cut project", steps: ["Choose your clips.", "Drag the ends of a clip to shorten it.", "Press Export."]),
        Feature(id: "photos", group: "Start", name: "Edit photos", does: "Open a folder. RAW and JPEG get the same sliders.", place: "Photo", words: "foto raw develop edit gambar lightroom", steps: ["Open a folder.", "Pick the good ones with P.", "Move a slider, then copy the settings to the rest."]),
        Feature(id: "find", group: "Start", name: "Find a moment", does: "Describe what you filmed. Kala looks inside your footage.", place: "Archive", words: "cari footage momen klip search", steps: ["Add the folder with your footage.", "Let Kala read it once.", "Type what you remember, such as “sunset at the beach”."]),
        Feature(id: "voice", group: "Sound", name: "Clean up a voice", does: "Less wind and traffic around speech.", place: "Studio, Clean Voice", words: "suara bersih noise berisik angin audio", steps: ["Select a clip where someone speaks.", "Open Audio on the right.", "Turn on Clean Voice. 70% sounds natural."]),
        Feature(id: "beats", group: "Sound", name: "Cut to the beat", does: "Shows the beat of your music. Clips snap to it.", place: "Studio, Show Beats", words: "musik ketukan irama beat suara", steps: ["Select the music.", "Turn on Show beats.", "Drag a clip until it holds at a mark."]),
        Feature(id: "duck", group: "Sound", name: "Lower music under speech", does: "Music goes down while someone talks.", place: "Studio, Audio", words: "musik turun volume suara ducking", steps: ["Select a sound.", "Turn on Lower music while someone speaks."]),
        Feature(id: "captions", group: "Words", name: "Add captions", does: "Writes what is said, word by word.", place: "Studio, Captions", words: "subtitle teks caption takarir suara ucapan", needs: "Speech model, 575 MB", steps: ["Open Captions.", "Press Generate.", "Click a line to correct it."]),
        Feature(id: "tighten", group: "Words", name: "Remove pauses", does: "Finds silences and “eh”, and shows the list first.", place: "Studio, Tighten Speech", words: "jeda diam potong silence filler", needs: "Speech model, 575 MB", steps: ["Open Captions.", "Choose Tighten Speech.", "Uncheck what should stay."]),
        Feature(id: "slow", group: "Picture", name: "Smooth slow motion", does: "Adds new frames, so slow clips do not stutter.", place: "Studio, Speed", words: "lambat gerak speed kecepatan", steps: ["Select a clip.", "Set Speed below 1x.", "Turn on Smooth Slow Motion."]),
        Feature(id: "noise", group: "Picture", name: "Clear up dark footage", does: "Less grain in clips from the evening.", place: "Studio, Reduce Noise", words: "gelap malam grain bintik noise", steps: ["Select a clip.", "Choose Low, Medium or High under Reduce Noise."]),
        Feature(id: "color", group: "Picture", name: "Change the color", does: "Wheels, looks and LUTs, also for camera log.", place: "Studio, Color", words: "warna color grading lut log", steps: ["Select a clip.", "Open Color.", "Start with a look, then turn it down."]),
        Feature(id: "split", group: "Picture", name: "Show clips side by side", does: "Two to four clips in one picture.", place: "Studio, Split Screen", words: "layar bagi dua split screen", steps: ["Put clips above each other.", "Select them together.", "Press Split Screen on the right."]),
        Feature(id: "reverse", group: "Picture", name: "Play it backwards", does: "Reverses a clip with its sound.", place: "Studio, Reverse", words: "mundur balik reverse", steps: ["Select a clip.", "Press Reverse above the timeline."]),
        Feature(id: "looks", group: "Photo", name: "Give photos one look", does: "Copy the settings of one photo to all others.", place: "Photo, Copy Settings", words: "salin preset sama look foto", steps: ["Edit one photo.", "Press Copy Settings.", "Select the others and paste."]),
        Feature(id: "similar", group: "Footage", name: "Find more like this", does: "Shows shots that look like the one you chose.", place: "Archive, Find Similar", words: "mirip serupa similar", steps: ["Open a moment.", "Press Find Similar."]),
        Feature(id: "tags", group: "Footage", name: "Tag your footage", does: "Kala suggests, you decide.", place: "AI, Suggestions", words: "tag label kategori saran", steps: ["Let Kala read your footage.", "Accept or turn down the tags."]),
        Feature(id: "tidy", group: "Footage", name: "Tidy your files", does: "Moves and renames after you agree with the list.", place: "Archive, Tidy Files", words: "rapikan pindah nama file folder", steps: ["Choose a folder in Archive.", "Press Tidy Files.", "Check the list, then confirm."]),
        Feature(id: "agent", group: "Help", name: "Edit with the agent", does: "Say what you want. It edits, you watch.", place: "Studio, Agent", words: "claude ai bantu otomatis agent", needs: "Claude Code", steps: ["Open a project.", "Press Agent.", "Ask, such as “cut the pauses”. Undo takes back all of it."]),
        Feature(id: "versions", group: "Help", name: "Go back to an earlier version", does: "Kala keeps older states of each project.", place: "Studio, Versions", words: "versi lama kembali undo history", steps: ["Press Versions at the top of the editor.", "Choose a time."]),
    ]
}

/// What a feature does, shown instead of told. It fills the space it is given.
struct FeatureDemo: View {
    let id: String
    var body: some View { Theme.demo.overlay { Image(systemName: "sparkles").foregroundStyle(Theme.demoQuiet) }.accessibilityHidden(true) }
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
