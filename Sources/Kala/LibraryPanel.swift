import QuickLookThumbnailing
import SwiftUI

struct LibraryPanel: View {
    let editor: Editor
    var memes = MemeStore.shared
    @State var tab = Tab.media
    @State var effects = false
    @State var footage = false
    @State var emoji = false
    var library = Footage.shared

    enum Tab: String, CaseIterable {
        case media = "Media", audio = "Audio", text = "Text", stickers = "Stickers", effects = "Effects"
        case transitions = "Transitions", captions = "Captions", filters = "Filters", adjustment = "Adjustment"
        var icon: String {
            switch self {
            case .media: "play.rectangle"
            case .audio: "music.note"
            case .text: "textformat"
            case .stickers: "face.smiling"
            case .effects: "sparkles"
            case .transitions: "rectangle.2.swap"
            case .captions: "captions.bubble"
            case .filters: "camera.filters"
            case .adjustment: "slider.horizontal.3"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Tab.allCases, id: \.self) { item in
                    Button { tab = item } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.icon).font(.system(size: 15)).frame(height: 18)
                            Text(item.rawValue).font(.system(size: 10.5)).lineLimit(1).fixedSize()
                        }
                        .foregroundStyle(tab == item ? Theme.accent : Theme.text)
                        .padding(.horizontal, 3).frame(maxWidth: 72, maxHeight: .infinity)
                        .contentShape(.rect)
                    }
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .buttonStyle(.pointing)
            .frame(height: 46)
            .background(Theme.header)
            switch tab {
            case .media:
                if footage { FootagePanel(editor: editor, footage: library) { mediaSides } } else { MediaGrid(editor: editor, audio: false) { mediaSides } }
            case .audio:
                if effects {
                    MemePanel(editor: editor, kind: .sound, store: memes) { audioSides }
                } else {
                    MediaGrid(editor: editor, audio: true) { audioSides }
                }
            case .stickers:
                if emoji { EmojiPanel(editor: editor) { stickerSides } } else { MemePanel(editor: editor, kind: .meme, store: memes) { stickerSides } }
            case .text: TextPresets(editor: editor)
            case .filters: FilterGrid(editor: editor)
            case .effects: EffectsPanel(editor: editor)
            case .captions: CaptionsPanel(editor: editor)
            case .transitions: TransitionsPanel(editor: editor)
            case .adjustment: AdjustmentPanel(editor: editor)
            }
        }
        .onChange(of: editor.place, initial: true) {
            switch editor.place {
            case .library(let asked): tab = asked
            case .footage: (tab, footage) = (.media, true)
            default: return
            }
            editor.place = nil
        }
    }

    @ViewBuilder private var mediaSides: some View {
        SideButton(name: "Import", active: !footage) { footage = false }
        SideButton(name: "Footage", active: footage) { footage = true }
    }

    @ViewBuilder private var stickerSides: some View {
        SideButton(name: "Memes", active: !emoji) { emoji = false }
        SideButton(name: "Emoji", active: emoji) { emoji = true }
        if !emoji { Divider().padding(.vertical, 6) }
    }

    @ViewBuilder private var audioSides: some View {
        SideButton(name: "Your audio", active: !effects) { effects = false }
        SideButton(name: "Sound effects", active: effects) { effects = true }
        if effects { Divider().padding(.vertical, 6) }
    }
}

func fileThumbnail(_ url: URL) async -> NSImage? {
    let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 264, height: 182), scale: 2, representationTypes: .thumbnail)
    return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
}

struct MediaGrid<Side: View>: View {
    let editor: Editor
    let audio: Bool
    @ViewBuilder let side: Side
    @State private var missing: Set<UUID> = []
    @State private var search = ""
    @State var shelf = MediaShelf()

    var body: some View {
        let used = editor.project.usedParts
        let items = editor.project.media.filter {
            ($0.kind == .audio) == audio && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search))
        }
        let _ = shelf.items = items
        HStack(spacing: 0) {
            VStack(spacing: 2) {
                side
                Spacer()
            }
            .padding(10).frame(width: 128)
            Rectangle().fill(.black.opacity(0.4)).frame(width: 1)
            VStack(spacing: 10) {
                let gone = editor.project.media.filter { missing.contains($0.id) }
                if !gone.isEmpty {
                    HStack {
                        Label("\(gone.count) file\(gone.count == 1 ? " is" : "s are") missing. Moved, or on a drive that is not connected.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Spacer()
                        Button("Find Files…") { Task { await Relinker.run(editor); look() } }
                    }
                }
                HStack {
                    Button { importPanel(editor) } label: {
                        Label { Text("Import") } icon: { Image(systemName: "plus.circle.fill").foregroundStyle(Theme.accent) }
                            .padding(.horizontal, 12).frame(height: 28).background(Theme.control, in: .rect(cornerRadius: 4))
                    }
                    .buttonStyle(.pointing)
                    TextField("Search for file names", text: $search)
                        .textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 28)
                        .background(Theme.control, in: .rect(cornerRadius: 4))
                }
                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: audio ? "music.note" : "film.stack").font(.system(size: 28))
                        Text(search.isEmpty ? "Drop files here or click Import" : "No files match \"\(search)\"")
                    }
                    .foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GeometryReader { box in
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 132), spacing: 12)], alignment: .leading, spacing: 14) {
                                ForEach(items) { MediaCard(editor: editor, media: $0, shelf: shelf, picked: shelf.picks.contains($0.id), used: used[$0.id], missing: missing.contains($0.id)) }
                            }
                            .frame(minHeight: box.size.height, alignment: .top)
                            .background { ShelfGround.View(shelf: shelf) }
                        }
                    }
                }
            }
            .padding(10)
        }
        .contentShape(.rect)
        .task(id: editor.project.media) { look() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in look() }
        .dropDestination(for: URL.self) { urls, _ in
            Task { await editor.importFiles(urls) }
            return true
        }
    }

    /// Off the main thread: a sleeping drive can take seconds to answer.
    private func look() {
        let media = editor.project.media
        Task {
            missing = await Task.detached { Relinker().note(media); return Set(media.filter(Relinker.missing).map(\.id)) }.value
        }
    }
}

private struct MediaCard: View {
    let editor: Editor
    let media: Media
    let shelf: MediaShelf
    let picked: Bool
    /// The parts in the timeline. nil when the file is not used.
    let used: [Span]?
    var missing = false
    @State private var image: NSImage?
    @State private var skimmer: Skimmer?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Theme.control
                .aspectRatio(1.45, contentMode: .fit)
                .overlay {
                    if let image { Image(nsImage: image).resizable().scaledToFit() }
                    else { Image(systemName: media.kind == .audio ? "waveform" : "photo").font(.title2).foregroundStyle(Theme.dim) }
                }
                .overlay { if let skimmer, media.seconds > 0 { SkimView(skimmer: skimmer, seconds: media.seconds) } }
                .overlay(alignment: .bottom) {
                    if let range = LibraryRanges.shared.ranges[media.id] { PartBars(parts: [range], seconds: media.seconds).fill(Theme.color(0xF2D64B)).frame(height: 4).padding(.bottom, 2) }
                }
                .overlay(alignment: .topLeading) { if missing { badge("Missing").foregroundStyle(.orange) } else if used != nil { badge("Added") } }
                .overlay(alignment: .topTrailing) { if media.seconds > 0 { badge(length) } }
                .clipShape(.rect(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(picked ? Theme.accent : .clear, lineWidth: 2) }
            PartBars(parts: used ?? [], seconds: media.seconds).fill(Theme.accent).frame(height: 2)
            Text(media.name).font(.system(size: 11)).foregroundStyle(picked ? Theme.accent : Theme.dim).lineLimit(1).truncationMode(.middle)
        }
        .overlay { MediaSurface.View(media: media, shelf: shelf, picture: image, add: { editor.add(media) }, hover: hover).pointerStyle(.link) }
        .overlay(alignment: .top) {
            Color.clear.aspectRatio(1.45, contentMode: .fit).allowsHitTesting(false).overlay(alignment: .bottomTrailing) {
                Button { editor.add(media) } label: { Image(systemName: "plus.circle.fill").font(.system(size: 18)).symbolRenderingMode(.palette).foregroundStyle(.black, Theme.accent) }
                    .buttonStyle(.pointing).padding(5).opacity(skimmer != nil ? 1 : 0)
                    .accessibilityLabel("Add \(media.name) to timeline")
            }
        }
        .contextMenu {
            MediaMenu(editor: editor, media: media, shelf: shelf, missing: missing)
        }
        .task(id: media.url) { image = await fileThumbnail(media.url) }
        .onDisappear { hover(nil) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityAction { shelf.click(media.id) }
        .accessibilityAction(named: "Add to timeline") { editor.add(media) }
    }

    private func hover(_ part: Double?) {
        let ranges = LibraryRanges.shared
        guard let part else {
            skimmer?.stop()
            skimmer = nil
            if ranges.pointer?.media == media.id { ranges.pointer = nil }
            return
        }
        ranges.pointer = (media.id, part * media.seconds)
        let now = skimmer ?? Skimmer(media)
        if skimmer == nil { skimmer = now }
        now.show(part * media.seconds)
    }

    private var length: String {
        let s = max(1, Int(media.seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).monospacedDigit().padding(.horizontal, 4).padding(.vertical, 1)
            .background(.black.opacity(0.6), in: .rect(cornerRadius: 3)).padding(4)
    }
}

/// Its own view, so that it is only worked out when it opens.
private struct MediaMenu: View {
    let editor: Editor
    let media: Media
    let shelf: MediaShelf
    let missing: Bool
    var body: some View {
        let files = shelf.targets(media)
        Button(files.count > 1 ? "Add \(files.count) Files to Timeline" : "Add to Timeline") { editor.add(files) }
        if missing { Button("Find Missing Files…") { Task { await Relinker.run(editor) } } }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files.map(\.url)) }
        let unused = editor.unused(files)
        Button(files.count > 1 ? "Remove \(unused.count) Unused File\(unused.count == 1 ? "" : "s") from Project" : "Remove from Project") { editor.remove(files) }.disabled(unused.isEmpty)
    }
}

/// The picture, line and time under the pointer. Its own view, so that a move draws nothing else again.
private struct SkimView: View {
    let skimmer: Skimmer
    let seconds: Double
    var body: some View {
        GeometryReader { box in
            if let image = skimmer.image { Theme.control; Image(nsImage: image).resizable().scaledToFit().frame(width: box.size.width, height: box.size.height) }
            Rectangle().fill(.white).frame(width: 1).shadow(color: .black, radius: 1).offset(x: min(skimmer.seconds / seconds * box.size.width, box.size.width - 1))
            Text(String(format: "%02d:%04.1f", Int(skimmer.seconds) / 60, (skimmer.seconds * 10).rounded(.down).truncatingRemainder(dividingBy: 600) / 10))
                .font(.system(size: 10)).monospacedDigit().padding(.horizontal, 4).padding(.vertical, 1)
                .background(.black.opacity(0.6), in: .rect(cornerRadius: 3)).padding(.leading, 4).padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .accessibilityHidden(true)
    }
}

private struct TextPresets: View {
    let editor: Editor
    private let presets = [
        ("Default", TextStyle()),
        ("Outlined", TextStyle(string: "Outlined", font: "Dosis-Bold", size: 88, outline: 0.07)),
        ("Handwritten", TextStyle(string: "handwritten", font: "ReenieBeanie", size: 90, color: "#F2D64B")),
        ("Handwritten white", TextStyle(string: "handwritten", font: "ReenieBeanie", size: 90)),
        ("Pen", TextStyle(string: "tapi... gimana?", font: "NanumPen-Regular", size: 84)),
        ("Marker", TextStyle(string: "film making", font: "CoveredByYourGrace", size: 80)),
        ("Chapter", TextStyle(string: "act 1", font: "CaveatRoman-Bold", size: 80)),
        ("Serif title", TextStyle(string: "The End", font: "Didot-Bold", size: 150)),
        ("Subtitle", TextStyle(string: "subtitle", font: "Helvetica", size: 34)),
    ]

    var body: some View {
        CardGrid {
            ForEach(presets, id: \.0) { name, style in
                Card(name: name, action: { editor.addText(style) }) {
                    TextSample(style: style)
                }
                .onDrag { LibraryCard.text(style).provider }
            }
        }
    }
}

/// A text style drawn as it will look in the video.
struct TextSample: View {
    let style: TextStyle
    var body: some View {
        if let image = style.image {
            Image(nsImage: { let rep = NSCIImageRep(ciImage: image), out = NSImage(size: rep.size); out.addRepresentation(rep); return out }())
                .resizable().scaledToFit().frame(maxHeight: style.size * 0.55).padding(4).accessibilityHidden(true)
        }
    }
}

/// Emoji are text, so they move, fade and take keyframes like any title.
private struct EmojiPanel<Side: View>: View {
    let editor: Editor
    @ViewBuilder let side: Side
    @State private var own = ""
    private static var all: [String] { "😂 🤣 😭 😱 😎 🤔 🤯 🥲 😡 🥶 🥵 😴 🤡 💀 👻 👀 👍 👎 👏 🙏 💪 🤝 👉 👈 👇 👆 ❤️ 💔 💯 🔥 ✨ 💥 ⚡️ ⭐️ 🎉 🎬 🎵 📸 📍 💰 💡 ❓ ❗️ ✅ ❌ ⚠️ ➡️ ⬅️ ⬆️ ⬇️ 🔴 🟡 🚀 ✈️ 🏝️ 🌊 🌅 🍜 ☕️ 🏆".split(separator: " ").map(String.init) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 2) { side; Spacer() }.padding(10).frame(width: 128)
            Rectangle().fill(.black.opacity(0.4)).frame(width: 1)
            VStack(spacing: 10) {
                TextField("Type or paste any emoji, then press Return", text: $own).textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 28)
                    .background(Theme.control, in: .rect(cornerRadius: 4)).onSubmit { if !own.isEmpty { add(own); own = "" } }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 8)], spacing: 8) {
                        ForEach(Self.all, id: \.self) { emoji in
                            Button { add(emoji) } label: { Text(emoji).font(.system(size: 30)).frame(maxWidth: .infinity).frame(height: 48).background(Theme.control, in: .rect(cornerRadius: 5)) }
                                .buttonStyle(.pointing).accessibilityLabel("Add \(emoji)")
                                .onDrag { LibraryCard.text(style(emoji)).provider }
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    private func style(_ emoji: String) -> TextStyle { TextStyle(string: emoji, size: 260) }
    private func add(_ emoji: String) { editor.addText(style(emoji)) }
}

private struct AdjustmentPanel: View {
    let editor: Editor
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 14) {
            Card(name: "Adjustment layer", action: editor.addAdjustment) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 26)).foregroundStyle(Theme.dim)
            }
            .frame(width: 132)
            .onDrag { LibraryCard.adjustment.provider }
            Text("A layer over all pictures, at the playhead or where you drop it. Its color, filter and effects apply to everything under it. Text stays as it is.")
                .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14) }
    }
}

struct FilterGrid: View {
    let editor: Editor
    static let looks: [(Look, String, [UInt32])] = [
        (.none, "None", [0x3A3A3E, 0x8C8C92]), (.tealOrange, "Teal Orange", [0x0B2F38, 0xD98A4A]), (.faded, "Faded", [0x4A4A46, 0xCFC8B8]),
        (.night, "Night Blue", [0x05102E, 0x3F6FC0]), (.amber, "Amber", [0x2A1204, 0xE0A040]), (.mono, "Mono", [0x111111, 0xD8D8D8]),
    ]

    var body: some View {
        let visual = !editor.pictures.isEmpty
        VStack(spacing: 0) {
            if !visual { Text(editor.pictureHint("a filter") + ". Or drag it onto one").foregroundStyle(Theme.dim).padding(.top, 14) }
            CardGrid {
                ForEach(Self.looks, id: \.0) { look, name, colors in
                    Card(name: name, active: visual && editor.selected?.look == look, action: { editor.updateSelection("look") { $0.look = look } }) {
                        LinearGradient(colors: colors.map(Theme.color), startPoint: .bottomLeading, endPoint: .topTrailing)
                    }
                    .disabled(!visual)
                    .onDrag { LibraryCard.filter(look).provider }
                }
            }
        }
    }
}

extension Editor {
    /// The selected video and image clips that can be changed.
    var pictures: [Clip] { free.filter(isPicture) }
    /// What to do first when `pictures` is empty.
    func pictureHint(_ use: String) -> String {
        selection.isEmpty || !free.isEmpty ? "Select a video or image clip to use \(use)" : "This track is locked. Unlock it in the timeline to use \(use)"
    }
}

struct CardGrid<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 132), spacing: 12)], alignment: .leading, spacing: 14) { content }.padding(14)
        }
    }
}

struct Card<Content: View>: View {
    let name: String
    var active = false
    let action: () -> Void
    @ViewBuilder let content: Content
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Theme.control.aspectRatio(1.45, contentMode: .fit).overlay { content }.clipShape(.rect(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(active ? Theme.accent : .clear, lineWidth: 2) }
                Text(name).font(.system(size: 11)).foregroundStyle(active ? Theme.accent : Theme.dim).lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.pointing)
        .accessibilityLabel(name)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

extension Color {
    /// "#RRGGBB", as stored in TextStyle.
    init(textHex: String) { self = Theme.color(UInt32(textHex.dropFirst(), radix: 16) ?? 0xFFFFFF) }

    var textHex: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "#FFFFFF" }
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }
}
