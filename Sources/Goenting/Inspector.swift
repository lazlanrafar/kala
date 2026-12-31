import SwiftUI

struct Inspector: View {
    let editor: Editor
    @State var tab = "Video"

    var body: some View {
        if let clip = editor.selected {
            let tabs = tabs(for: clip), shown = tabs.contains(tab) ? tab : tabs[0], locked = editor.free.isEmpty
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { name in
                        Button(name) { tab = name }.lineLimit(1).fixedSize().foregroundStyle(name == shown ? Theme.accent : Theme.text)
                            .accessibilityAddTraits(name == shown ? .isSelected : [])
                        Spacer(minLength: 10).frame(maxWidth: 24)
                    }
                    Spacer(minLength: 0)
                }
                .buttonStyle(.plain).font(.system(size: 13)).padding(.horizontal, 16).frame(height: 46).background(Theme.header)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if locked { Label("This track is locked. Unlock it in the timeline to change the clip.", systemImage: "lock.fill").foregroundStyle(Theme.dim) }
                        content(shown, clip).disabled(locked)
                        if shown == "Audio" {
                            Divider()
                            Text("Whole project").fontWeight(.semibold)
                            DuckingToggle(editor: editor)
                        }
                    }
                    .padding(16)
                }
            }
            .id(clip.id)
        } else {
            VStack(spacing: 0) {
                Text(visuals.isEmpty ? "Details" : "Color").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).frame(height: 46).background(Theme.header)
                if editor.selection.isEmpty { details } else if let first = visuals.first {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(editor.free.isEmpty ? "These tracks are locked. Unlock them in the timeline to change the clips." : "\(visuals.count) clips selected. Changes apply to all of them.").foregroundStyle(Theme.dim)
                            ColorPanel(editor: editor, clip: editor.atPlayhead(first)).disabled(editor.free.isEmpty)
                        }
                        .padding(16)
                    }
                } else {
                    Text("\(editor.selection.count) clips selected").foregroundStyle(Theme.dim).frame(maxHeight: .infinity)
                }
            }
        }
    }

    /// The selected clips in timeline order, when all of them are video or images. Empty otherwise.
    private var visuals: [Clip] {
        let clips = editor.project.tracks.flatMap(\.clips).filter { editor.selection.contains($0.id) }
        return clips.allSatisfy { ($0.mediaID != nil || $0.adjustment) && editor.project.trackKind(for: $0) == .video } ? clips : []
    }

    private func tabs(for clip: Clip) -> [String] {
        if clip.text != nil { return ["Text", "Animation"] }
        if clip.audioOnly { return ["Audio", "Speed"] }
        if clip.adjustment { return ["Color", "Blend"] }
        if clip.frozen { return ["Video", "Animation", "Color"] }
        guard let media = editor.project.media(clip.mediaID) else { return ["Video"] }
        switch media.kind {
        case .audio: return ["Audio", "Speed"]
        case .image: return ["Video", "Animation", "Color"]
        case .video: return ["Video"] + (media.hasAudio ? ["Audio"] : []) + ["Speed", "Animation", "Color"]
        }
    }

    @ViewBuilder private func content(_ tab: String, _ clip: Clip) -> some View {
        switch tab {
        case "Text":
            TextSection(editor: editor, style: clip.text ?? TextStyle())
            Divider()
            transform(editor.atPlayhead(clip))
        case "Audio":
            ValueRow("Volume", bind("volume", clip.volume) { $0.volume = $1 }, 0...4, reset: 1, units: Units(factor: 100), unit: "%")
            Text("100% is the original level. Now " + (clip.volume > 0 ? String(format: "%+.1f dB.", 20 * log10(clip.volume)) : "silent.")).foregroundStyle(Theme.dim)
            FadeRows(editor: editor, clip: clip)
        case "Speed":
            SpeedSection(editor: editor, clip: clip)
        case "Animation": AnimationSection(editor: editor, clip: clip)
        case "Color": ColorPanel(editor: editor, clip: editor.atPlayhead(clip))
        case "Blend": blend(clip)
        default: transform(editor.atPlayhead(clip))
        }
    }

    @ViewBuilder private func transform(_ clip: Clip) -> some View {
        HStack {
            Text("Transform").fontWeight(.semibold)
            Spacer()
            KeyframeButtons(editor: editor, clip: clip, row: .place)
            Button("Reset transform", systemImage: "arrow.counterclockwise") {
                editor.updateSelection("reset") { $0.scale = 1; $0.x = 0; $0.y = 0; $0.rotation = 0; $0.mirrored = false; $0.keys = [] }
            }
            .labelStyle(.iconOnly).buttonStyle(.plain)
        }
        ValueRow("Scale", bind("scale", clip.scale) { $0.scale = $1 }, 0.01...4, reset: 1, units: Units(factor: 100), unit: "%")
        HStack {
            Text("Position").frame(width: 76, alignment: .leading)
            NumberBox(label: "X", value: bind("x", clip.x) { $0.x = $1 }).accessibilityLabel("Position X")
            NumberBox(label: "Y", value: bind("y", clip.y) { $0.y = $1 }).accessibilityLabel("Position Y")
        }
        HStack {
            Text("Rotate").frame(width: 76, alignment: .leading)
            NumberBox(label: "°", value: bind("rotation", clip.rotation) { $0.rotation = $1.truncatingRemainder(dividingBy: 360) }).accessibilityLabel("Rotate")
            Spacer()
        }
        HStack(spacing: 0) {
            align("Left", "align.horizontal.left", clip, x: -1)
            align("Centre horizontally", "align.horizontal.center", clip, x: 0)
            align("Right", "align.horizontal.right", clip, x: 1)
            align("Top", "align.vertical.top", clip, y: 1)
            align("Centre vertically", "align.vertical.center", clip, y: 0)
            align("Bottom", "align.vertical.bottom", clip, y: -1)
        }
        .frame(height: 30).background(Theme.control, in: .rect(cornerRadius: 4))
        if clip.mediaID != nil {
            HStack(spacing: 10) {
                ValueRow("Corners", bind("corners", clip.corners) { $0.corners = $1 }, 0...1, reset: 0, units: Units(factor: 100), unit: "%")
                Button("Circle", systemImage: "circle") { circle() }.labelStyle(.iconOnly).buttonStyle(.plain).help("Crop to a circle")
            }
        }
        Divider()
        blend(clip)
    }

    /// The middle of the picture, as a circle.
    private func circle() {
        let media = Dictionary(editor.project.media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        editor.updateSelection("circle") { clip in
            guard let m = clip.mediaID.flatMap({ media[$0] }), m.width > 0, m.height > 0 else { return }
            let side = max(0, 1 - m.height / m.width) / 2, edge = max(0, 1 - m.width / m.height) / 2
            (clip.crop, clip.corners) = (side + edge > 0 ? Crop(left: side, top: edge, right: side, bottom: edge) : nil, 1)
        }
    }

    @ViewBuilder private func blend(_ clip: Clip) -> some View {
        Text("Blend").fontWeight(.semibold)
        ValueRow("Opacity", bind("opacity", clip.opacity) { $0.opacity = $1 }, 0...1, reset: 1, units: Units(factor: 100), unit: "%")
    }

    private func align(_ name: String, _ icon: String, _ clip: Clip, x: Double? = nil, y: Double? = nil) -> some View {
        Button(name, systemImage: icon) {
            guard let box = shownSize(of: clip, in: editor.project) else { return }
            let canvas = editor.project.ratio.size
            editor.updateSelection("align") {
                if let x { $0.x = x * (canvas.width - box.width) / 2 }
                if let y { $0.y = y * (canvas.height - box.height) / 2 }
            }
        }
        .labelStyle(.iconOnly).buttonStyle(.plain).frame(maxWidth: .infinity).help(name)
    }

    private func bind(_ key: String, _ value: Double, _ set: @escaping (inout Clip, Double) -> Void) -> Binding<Double> {
        Binding(get: { value }, set: { new in editor.updateSelection(key) { set(&$0, new) } })
    }

    private var details: some View {
        let size = editor.project.ratio.size
        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 14) {
            GridRow {
                Text("Name:").foregroundStyle(Theme.dim)
                TextField("Project name", text: Binding(get: { editor.project.name }, set: { n in editor.edit("name") { $0.name = n } })).textFieldStyle(.plain)
            }
            row("Ratio:", editor.project.ratio.rawValue)
            row("Resolution:", "\(Int(size.width)) x \(Int(size.height))")
            row("Color space:", "Rec. 709 SDR")
            GridRow {
                Text("Frame rate:").foregroundStyle(Theme.dim)
                Picker("Frame rate", selection: Binding(get: { editor.project.rate }, set: { r in editor.edit { $0.setRate(r) } })) {
                    ForEach(FrameRate.allCases, id: \.self) { Text("\($0.rawValue) fps").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            row("Import material:", "Keep in original place")
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow { Text(name).foregroundStyle(Theme.dim); Text(value) }
    }
}

/// The diamond that sets a keyframe at the playhead, and arrows to the ones beside it.
struct KeyframeButtons: View {
    let editor: Editor
    let clip: Clip
    let row: KeyRow

    var body: some View {
        // While playing the playhead runs, and a click would hit another frame.
        let playing = editor.preview.isPlaying, into = playing ? -1 : editor.preview.frame - clip.start
        let frames = clip.keyFrames(row, editor.project.rate), here = frames.contains(into)
        HStack(spacing: 2) {
            if !frames.isEmpty { step("Previous keyframe", "chevron.left", frames.last { $0 < into }) }
            Button(here ? "Remove keyframe" : "Add keyframe", systemImage: here ? "diamond.fill" : "diamond") { editor.toggleKey(clip, row) }
                .foregroundStyle(here ? Theme.accent : Theme.text).disabled(!(0..<clip.duration).contains(into)).help(here ? "Remove the keyframe at the playhead" : "Add a keyframe at the playhead")
            if !frames.isEmpty { step("Next keyframe", "chevron.right", frames.first { $0 > into }) }
        }
        .labelStyle(.iconOnly).buttonStyle(.plain)
    }

    private func step(_ name: String, _ icon: String, _ frame: Int?) -> some View {
        Button(name, systemImage: icon) { if let frame { editor.preview.seek(clip.start + frame) } }.disabled(frame == nil).opacity(frame == nil ? 0.3 : 1)
    }
}

struct EasePicker: View {
    let name: String
    @Binding var ease: Motion.Ease
    var body: some View {
        Picker(name, selection: $ease) {
            Text("Even").tag(Motion.Ease.linear)
            Text("Slow down").tag(Motion.Ease.easeOut)
            Text("Slow start and end").tag(Motion.Ease.easeInOut)
        }
    }
}

struct ValueRow: View {
    let name: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let reset: Double
    let units: Units
    let unit: String
    /// Called with true when a drag of the slider starts and false when it ends.
    let dragging: (Bool) -> Void

    init(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, reset: Double, units: Units, unit: String = "", dragging: @escaping (Bool) -> Void = { _ in }) {
        self.dragging = dragging
        self.name = name; _value = value; self.range = range; self.reset = reset; self.units = units; self.unit = unit
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(name).frame(width: 76, alignment: .leading)
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { value = $0 }), in: range, onEditingChanged: dragging).controlSize(.small)
                .accessibilityLabel(name)
            NumberBox(label: unit, value: Binding(get: { units.shown(value) }, set: { value = min(max(units.stored($0), range.lowerBound), range.upperBound) }), digits: units.digits)
                .frame(width: 72).accessibilityLabel(name)
            Button("Reset \(name)", systemImage: "arrow.counterclockwise") { value = reset }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.dim).opacity(value == reset ? 0.3 : 1).disabled(value == reset)
        }
    }
}

extension Binding<Double> {
    /// For number fields. They also read "nan" and "∞", which no value of a project can be: the old one stays.
    var finite: Binding { Binding(get: { wrappedValue }, set: { if $0.isFinite { wrappedValue = $0 } }) }
}

private struct NumberBox: View {
    let label: String
    @Binding var value: Double
    /// Fixed decimals, or up to one when nil.
    var digits: Int?
    var body: some View {
        HStack(spacing: 4) {
            TextField(label, value: $value.finite, format: .number.precision(.fractionLength(digits.map { $0...$0 } ?? 0...1)).grouping(.never)).textFieldStyle(.plain).multilineTextAlignment(.center)
            if !label.isEmpty { Text(label).foregroundStyle(Theme.dim) }
        }
        .padding(.horizontal, 8).frame(height: 24).background(Theme.control, in: .rect(cornerRadius: 4))
    }
}

/// Moves from the clip's own place to an end place, fades, and words one by one.
private struct AnimationSection: View {
    let editor: Editor
    let clip: Clip

    var body: some View {
        let length = editor.project.rate.time(clip.duration).seconds, chosen = MotionPreset.of(clip)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
            ForEach(MotionPreset.allCases, id: \.self) { preset in
                Button { apply(preset) } label: {
                    Text(preset.rawValue).frame(maxWidth: .infinity).frame(height: 30).contentShape(.rect)
                        .background(Theme.control, in: .rect(cornerRadius: 4))
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(preset == chosen ? Theme.accent : .clear, lineWidth: 1.5) }
                }
                .buttonStyle(.plain).accessibilityAddTraits(preset == chosen ? .isSelected : [])
            }
        }
        if !clip.keys.isEmpty {
            Divider()
            Text("\(clip.keys.count) keyframe\(clip.keys.count == 1 ? "" : "s")").fontWeight(.semibold)
            EasePicker(name: "Between them", ease: Binding(get: { clip.keys[0].ease }, set: { ease in editor.updateSelection("key-ease") { for k in $0.keys.indices { $0.keys[k].ease = ease } } }))
            Text("Move the playhead, then drag the clip in the player or change its values. The diamond beside Transform adds and removes keyframes. A move above replaces them.").foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Button("Remove All Keyframes") { let shown = editor.atPlayhead(clip); editor.edit { $0.update(clip.id) { $0 = shown; $0.keys = [] } } }
        } else if let motion = clip.motion {
            Divider()
            Text("End of the move").fontWeight(.semibold)
            ValueRow("Scale", end(\.scale), 0.01...4, reset: clip.scale, units: Units(factor: 100), unit: "%")
            HStack {
                Text("Position").frame(width: 76, alignment: .leading)
                NumberBox(label: "X", value: end(\.x)).accessibilityLabel("End position X")
                NumberBox(label: "Y", value: end(\.y)).accessibilityLabel("End position Y")
            }
            HStack {
                Text("Rotate").frame(width: 76, alignment: .leading)
                NumberBox(label: "°", value: end(\.rotation)).accessibilityLabel("End rotation")
                Spacer()
            }
            ValueRow("Opacity", end(\.opacity), 0...1, reset: clip.opacity, units: Units(factor: 100), unit: "%")
            ValueRow("Seconds", end(\.seconds), 0...max(length, 0.1), reset: 0, units: Units(factor: 1), unit: "s")
            Text(motion.seconds == 0 ? "0 seconds means the whole clip." : "The clip rests at its end place after this.").foregroundStyle(Theme.dim)
            EasePicker(name: "Easing", ease: Binding(get: { motion.ease }, set: { ease in editor.updateSelection("ease") { $0.motion?.ease = ease } }))
            Text("The start is the clip's own place. Both boxes can be dragged in the player.").foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
        Divider()
        FadeRows(editor: editor, clip: clip)
        if clip.text != nil {
            ValueRow("Words over", Binding(get: { clip.wordsOver }, set: { v in editor.updateSelection("words") { $0.wordsOver = v } }), 0...max(length, 0.1), reset: 0, units: Units(factor: 1), unit: "s")
            Text("Words appear one by one over this time. 0 shows all at once.").foregroundStyle(Theme.dim)
        }
    }

    private func apply(_ preset: MotionPreset) {
        let ids = editor.selection
        editor.edit { p in
            for id in ids {
                guard let size = p.clip(id).flatMap({ baseSize(of: $0, in: p) }) else { continue }
                let (canvas, rate) = (p.ratio.size, p.rate)
                p.update(id) { preset.apply(to: &$0, size: size, canvas: canvas, rate: rate) }
            }
        }
    }

    private func end(_ path: WritableKeyPath<Motion, Double>) -> Binding<Double> {
        Binding(get: { clip.motion?[keyPath: path] ?? 0 }, set: { v in editor.updateSelection("motion-\(path)") { $0.motion?[keyPath: path] = v } })
    }
}

/// Fades of sound and picture in seconds. One drag of a slider is one undo step.
private struct FadeRows: View {
    let editor: Editor
    let clip: Clip
    @State private var drag = UUID()

    var body: some View {
        let longest = max(min(editor.project.rate.time(clip.duration).seconds, 5), 0.1)
        ValueRow("Fade in", bind(\.fadeIn, \.fadeOut), 0...longest, reset: 0, units: Units(digits: 2), unit: "s") { if $0 { drag = UUID() } }
        ValueRow("Fade out", bind(\.fadeOut, \.fadeIn), 0...longest, reset: 0, units: Units(digits: 2), unit: "s") { if $0 { drag = UUID() } }
    }

    private func bind(_ path: WritableKeyPath<Clip, Int>, _ other: WritableKeyPath<Clip, Int>) -> Binding<Double> {
        let rate = editor.project.rate
        return Binding(get: { Double(clip[keyPath: path]) / rate.fps }, set: { seconds in
            // The two fades never overlap.
            editor.updateSelection("drag:fade-\(path)-\(drag)") { $0[keyPath: path] = min(rate.frame(seconds), $0.duration - $0[keyPath: other]) }
        })
    }
}

/// Applied on release: every speed change rebuilds the timeline and rounds the clip to whole frames.
private struct SpeedSection: View {
    let editor: Editor
    let clip: Clip
    @State private var draft: Double?

    var body: some View {
        let speed = draft ?? clip.speed
        HStack(spacing: 10) {
            Text("Speed").frame(width: 76, alignment: .leading)
            Slider(value: Binding(get: { log10(speed) }, set: { draft = (pow(10, $0) * 10).rounded() / 10 }), in: -1...1) { editing in
                if !editing, let draft { commit(draft) }
            }
            .controlSize(.small).accessibilityLabel("Speed")
            NumberBox(label: "x", value: Binding(get: { speed }, set: commit)).frame(width: 72).accessibilityLabel("Speed")
        }
        HStack {
            Text("Duration").frame(width: 76, alignment: .leading)
            Text(timecode(max(1, Int((Double(clip.sourceLength) / speed).rounded())), editor.project.rate)).monospacedDigit().foregroundStyle(Theme.dim)
        }
    }

    private func commit(_ speed: Double) {
        draft = nil
        if speed != clip.speed { editor.edit { $0.setSpeed(clip.id, speed) } }
    }
}

private struct TextSection: View {
    let editor: Editor
    let style: TextStyle

    var body: some View {
        TextEditor(text: bind(\.string)).font(.system(size: 13)).scrollContentBackground(.hidden).padding(6).frame(height: 84)
            .background(Theme.control, in: .rect(cornerRadius: 4)).accessibilityLabel("Text")
        Picker("Font", selection: bind(\.font)) {
            ForEach(Fonts.all, id: \.id) { Text($0.name).tag($0.id) }
            // A font set by the agent need not be in the list.
            if !Fonts.all.contains(where: { $0.id == style.font }) { Text(style.font).tag(style.font) }
        }
        ValueRow("Size", bind(\.size), 10...400, reset: 90, units: Units())
        color("Color", \.color)
        ValueRow("Outline", bind(\.outline), 0...0.3, reset: 0, units: Units(factor: 100), unit: "%")
        if style.outline > 0 { color("Outline color", \.outlineColor) }
    }

    private func color(_ name: String, _ path: WritableKeyPath<TextStyle, String>) -> some View {
        ColorPicker(name, selection: Binding(get: { Color(textHex: style[keyPath: path]) }, set: { bind(path).wrappedValue = $0.textHex }), supportsOpacity: false)
    }

    private func bind<T>(_ path: WritableKeyPath<TextStyle, T>) -> Binding<T> {
        Binding(get: { style[keyPath: path] }, set: { new in editor.updateSelection("text") { $0.text?[keyPath: path] = new } })
    }
}
