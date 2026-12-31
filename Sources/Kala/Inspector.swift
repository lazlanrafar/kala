import SwiftUI

struct Inspector: View {
    let editor: Editor
    @State var tab = "Video"

    var body: some View {
        Group { content }.onChange(of: editor.place, initial: true) { if case .inspector(let asked) = editor.place { (tab, editor.place) = (asked, nil) } }
    }

    @ViewBuilder private var content: some View {
        let clips = editor.chosen, tabs = tabs(for: clips)
        if let first = tabs.first {
            let shown = tabs.contains(tab) ? tab : first, locked = editor.free.isEmpty
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { name in
                        Button(name) { tab = name }.lineLimit(1).fixedSize().foregroundStyle(name == shown ? Theme.accent : Theme.text)
                            .accessibilityAddTraits(name == shown ? .isSelected : [])
                        Spacer(minLength: 10).frame(maxWidth: 24)
                    }
                    Spacer(minLength: 0)
                }
                .buttonStyle(.pointing).font(.system(size: 13)).padding(.horizontal, 16).frame(height: 46).background(Theme.header)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if locked { Label(clips.count == 1 ? "This track is locked. Unlock it in the timeline to change the clip." : "These tracks are locked. Unlock them in the timeline to change the clips.", systemImage: "lock.fill").foregroundStyle(Theme.dim) }
                        else if editor.selection.count > 1 {
                            let kept = editor.selection.count - clips.count
                            Text("\(editor.selection.count) clips selected. " + (kept == 0 ? "Changes apply to all of them." : "Changes apply to \(clips.count), the others are on locked tracks.")).foregroundStyle(Theme.dim)
                        }
                        content(shown, clips.map(editor.atPlayhead)).disabled(locked)
                        if shown == "Audio" {
                            Divider()
                            Text("Whole project").fontWeight(.semibold)
                            DuckingToggle(editor: editor)
                        }
                    }
                    .padding(16)
                }
            }
            .id(editor.selection)
        } else {
            VStack(spacing: 0) {
                Text("Details").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).frame(height: 46).background(Theme.header)
                if editor.selection.isEmpty { ScrollView { details; FeatureHints() } } else {
                    Text("\(editor.selection.count) clips selected").foregroundStyle(Theme.dim).frame(maxHeight: .infinity)
                }
            }
        }
    }

    /// The tabs that all of these clips have.
    func tabs(for clips: [Clip]) -> [String] {
        guard let first = clips.first else { return [] }
        // Hundreds of captions have the same tabs, so each set is looked at once.
        let others = Set(clips.dropFirst().map(tabs))
        return tabs(for: first).filter { name in others.allSatisfy { $0.contains(name) } }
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

    /// The values of the first clip are shown. A dash stands for a number that is not the same in all of them.
    @ViewBuilder private func content(_ tab: String, _ clips: [Clip]) -> some View {
        switch tab {
        case "Text":
            TextSection(editor: editor, clips: clips)
            Divider()
            transform(clips)
        case "Audio":
            let volume = clips[0].volume
            row("Volume", \.volume, clips, 0...4, reset: 1)
            Text("100% is the original level. " + (clips.differ(\.volume) ? "These clips have different levels." : "Now " + (volume > 0 ? String(format: "%+.1f dB.", 20 * log10(volume)) : "silent."))).foregroundStyle(Theme.dim)
            CleanVoice(editor: editor, clips: clips)
            FadeRows(editor: editor, clips: clips)
            if editor.showsBeats != nil {
                Divider()
                BeatSection(editor: editor, clips: clips)
            }
        case "Speed":
            SpeedSection(editor: editor, clips: clips)
        case "Animation": AnimationSection(editor: editor, clips: clips)
        case "Color": ColorPanel(editor: editor, clips: clips)
        case "Blend": blend(clips)
        default:
            transform(clips)
            let films = Set(editor.project.media.filter { $0.kind == .video }.map(\.id))
            if NoiseStep.isSupported || clips.contains(where: { $0.denoise != nil }), clips.allSatisfy({ $0.mediaID.map(films.contains) == true }) {
                Divider()
                NoiseSection(editor: editor, clips: clips)
            }
        }
    }

    @ViewBuilder private func transform(_ clips: [Clip]) -> some View {
        HStack {
            Text("Transform").fontWeight(.semibold)
            Spacer()
            if editor.selection.count == 1 { KeyframeButtons(editor: editor, clip: clips[0], row: .place) }
            Button("Reset transform", systemImage: "arrow.counterclockwise") {
                editor.updateSelection("reset") { $0.scale = 1; $0.x = 0; $0.y = 0; $0.rotation = 0; $0.mirrored = false; $0.keys = [] }
            }
            .labelStyle(.iconOnly).buttonStyle(.pointing)
        }
        row("Scale", \.scale, clips, 0.01...4, reset: 1)
        HStack {
            RowName("Position") { editor.updateSelection("position") { ($0.x, $0.y) = (0, 0) } }
            NumberBox(label: "X", value: bind("x", clips, \.x), mixed: clips.differ(\.x)).accessibilityLabel("Position X")
            NumberBox(label: "Y", value: bind("y", clips, \.y), mixed: clips.differ(\.y)).accessibilityLabel("Position Y")
        }
        HStack {
            RowName("Rotate") { editor.updateSelection("rotation") { $0.rotation = 0 } }
            NumberBox(label: "°", value: Binding(get: { clips[0].rotation }, set: { new in editor.updateSelection("rotation") { $0.rotation = new.truncatingRemainder(dividingBy: 360) } }), mixed: clips.differ(\.rotation)).accessibilityLabel("Rotate")
            Spacer()
        }
        HStack(spacing: 0) {
            align("Left", "align.horizontal.left", x: -1)
            align("Centre horizontally", "align.horizontal.center", x: 0)
            align("Right", "align.horizontal.right", x: 1)
            align("Top", "align.vertical.top", y: 1)
            align("Centre vertically", "align.vertical.center", y: 0)
            align("Bottom", "align.vertical.bottom", y: -1)
        }
        .frame(height: 30).background(Theme.control, in: .rect(cornerRadius: 4))
        if clips.allSatisfy({ $0.mediaID != nil }) {
            HStack(spacing: 10) {
                row("Corners", \.corners, clips, 0...1, reset: 0)
                Button("Circle", systemImage: "circle") { circle() }.labelStyle(.iconOnly).buttonStyle(.pointing).help("Crop to a circle")
            }
        }
        Divider()
        blend(clips)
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

    @ViewBuilder private func blend(_ clips: [Clip]) -> some View {
        Text("Blend").fontWeight(.semibold)
        row("Opacity", \.opacity, clips, 0...1, reset: 1)
    }

    private func align(_ name: String, _ icon: String, x: Double? = nil, y: Double? = nil) -> some View {
        Button(name, systemImage: icon) {
            let project = editor.project, canvas = project.ratio.size
            editor.updateSelection("align") {
                guard let box = shownSize(of: $0, in: project) else { return }
                if let x { $0.x = x * (canvas.width - box.width) / 2 }
                if let y { $0.y = y * (canvas.height - box.height) / 2 }
            }
        }
        .labelStyle(.iconOnly).buttonStyle(.pointing).frame(maxWidth: .infinity).help(name)
    }

    private func bind(_ key: String, _ clips: [Clip], _ path: WritableKeyPath<Clip, Double>) -> Binding<Double> {
        Binding(get: { clips[0][keyPath: path] }, set: { new in editor.updateSelection(key) { $0[keyPath: path] = new } })
    }

    /// A slider in percent.
    private func row(_ name: String, _ path: WritableKeyPath<Clip, Double>, _ clips: [Clip], _ range: ClosedRange<Double>, reset: Double) -> some View {
        ValueRow(name, bind(name.lowercased(), clips, path), range, reset: reset, units: Units(factor: 100), unit: "%", mixed: clips.differ(path))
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
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow { Text(name).foregroundStyle(Theme.dim); Text(value) }
    }
}

/// What one can do with a clip, for when none is selected.
private struct FeatureHints: View {
    @Environment(\.app) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("With a clip you can").fontWeight(.semibold).padding(.horizontal, 8).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            ForEach(["voice", "slow", "noise", "color", "split"].map(Feature.named)) { feature in FeatureRow(feature: feature) { app?.show(feature) } }
        }
        .padding(.horizontal, 8).padding(.vertical, 12).overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 16) }
    }
}

private struct FeatureRow: View {
    let feature: Feature
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                FeatureDemo(id: feature.id).frame(width: 58, height: 34).clipShape(.rect(cornerRadius: 4))
                Text(feature.name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 4).background(hovering ? Theme.control : .clear, in: .rect(cornerRadius: Theme.rControl)).contentShape(.rect)
        }
        .buttonStyle(.pointing).onHover { hovering = $0 }.help(feature.does)
    }
}

/// Takes away what is around a voice.
private struct CleanVoice: View {
    let editor: Editor
    let clips: [Clip]

    var body: some View {
        let on = clips.allSatisfy { $0.cleanVoice != nil }
        Toggle("Clean Voice", isOn: Binding(get: { on }, set: { set($0 ? Clip.cleanStrength : nil) })).help("Lower wind, traffic and other noise around speech")
        if on {
            ValueRow("Strength", Binding(get: { clips[0].cleanVoice ?? 0 }, set: { set($0) }), 0...1, reset: Clip.cleanStrength, units: Units(factor: 100), unit: "%", mixed: clips.differ(\.cleanVoice))
            let ids = Set(clips.compactMap(\.mediaID)), files = Set(editor.project.media.filter { ids.contains($0.id) }.map(\.url)), states = files.compactMap { editor.preview.voice.states[$0] }
            let shares = states.compactMap { if case .working(let share) = $0 { share } else { nil } }, reason = states.compactMap { if case .failed(let reason) = $0 { reason } else { nil } }.first
            if let share = shares.min() {
                HStack(spacing: 10) {
                    Text("Cleaning \(Int(share * 100))%").monospacedDigit().foregroundStyle(Theme.dim)
                    ProgressView(value: share).controlSize(.small).accessibilityLabel("Cleaning the voice")
                    Button("Cancel") { set(nil) }.buttonStyle(.pointing).accessibilityLabel("Cancel cleaning the voice")
                }
            } else if let reason {
                Label("The voice could not be cleaned, so the original sound plays. \(reason)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { editor.preview.cleanAgain(files) }.buttonStyle(.pointing).foregroundStyle(Theme.accent).accessibilityLabel("Try to clean the voice again")
            }
        }
    }

    private func set(_ strength: Double?) { editor.updateSelection("clean voice") { $0.cleanVoice = strength } }
}

/// How far the worked pictures of these clips are, under the setting that asks for them. Nothing when they are ready.
struct PictureProgress: View {
    let editor: Editor
    let clips: [Clip]
    let cancel: () -> Void

    var body: some View {
        switch editor.preview.pictures.state(of: editor.project.pictureParts(of: Set(clips.map(\.id)))) {
        case .working(let share):
            HStack(spacing: 10) {
                Text("Preparing \(Int(share * 100))%").monospacedDigit().foregroundStyle(Theme.dim)
                ProgressView(value: share).controlSize(.small).accessibilityLabel("Preparing the picture")
                Button("Cancel", action: cancel).buttonStyle(.pointing).accessibilityLabel("Cancel preparing the picture")
            }
        case .failed(let reason):
            Label("The picture could not be prepared, so the original shows. \(reason)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { editor.preview.retryPictures() }.buttonStyle(.pointing).foregroundStyle(Theme.accent).accessibilityLabel("Try to prepare the picture again")
        case nil: EmptyView()
        }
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
        .labelStyle(.iconOnly).buttonStyle(.pointing)
    }

    private func step(_ name: String, _ icon: String, _ frame: Int?) -> some View {
        Button(name, systemImage: icon) { if let frame { editor.go(to: clip.start + frame) } }.disabled(frame == nil).opacity(frame == nil ? 0.3 : 1)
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

extension Editor {
    /// The selected clips that the inspector shows: those that can be changed, or all when every one is locked.
    var chosen: [Clip] {
        let free = free
        return free.isEmpty ? project.tracks.flatMap(\.clips).filter { selection.contains($0.id) } : free
    }
}

extension Array {
    func differ<T: Equatable>(_ path: KeyPath<Element, T>) -> Bool { dropFirst().contains { $0[keyPath: path] != self[0][keyPath: path] } }
}

/// The name of a row. A double-click on it resets the value.
struct RowName: View {
    let name: String
    let reset: () -> Void
    init(_ name: String, reset: @escaping () -> Void) { (self.name, self.reset) = (name, reset) }
    var body: some View {
        Text(name).frame(width: 76, alignment: .leading).frame(minHeight: 20).contentShape(.rect).onTapGesture(count: 2, perform: reset).help("Double-click to reset")
    }
}

struct ValueRow: View {
    let name: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let reset: Double
    let units: Units
    let unit: String
    /// The selected clips do not have the same value.
    let mixed: Bool

    init(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, reset: Double, units: Units, unit: String = "", mixed: Bool = false) {
        self.name = name; _value = value; self.range = range; self.reset = reset; self.units = units; self.unit = unit; self.mixed = mixed
    }

    /// One point of a drag on the number: 1, or a power of ten that crosses the range in one to nine hundred points.
    private var step: Double { pow(10, floor(log10((units.shown(range.upperBound) - units.shown(range.lowerBound)) / 90))) }

    var body: some View {
        HStack(spacing: 10) {
            RowName(name) { value = reset }
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { value = $0 }), in: range).controlSize(.small)
                .opacity(mixed ? 0.5 : 1).accessibilityLabel(name)
            NumberBox(label: unit, value: Binding(get: { units.shown(value) }, set: { value = min(max(units.stored($0), range.lowerBound), range.upperBound) }), mixed: mixed, digits: units.digits, step: step)
                .frame(width: 72).accessibilityLabel(name)
            Button("Reset \(name)", systemImage: "arrow.counterclockwise") { value = reset }
                .labelStyle(.iconOnly).buttonStyle(.pointing).foregroundStyle(Theme.dim).opacity(value == reset && !mixed ? 0.3 : 1).disabled(value == reset && !mixed)
        }
    }
}

extension Binding<Double> {
    /// For number fields. They also read "nan" and "∞", which no value of a project can be: the old one stays.
    var finite: Binding { Binding(get: { wrappedValue }, set: { if $0.isFinite { wrappedValue = $0 } }) }
}

struct NumberBox: View {
    let label: String
    @Binding var value: Double
    var mixed = false
    /// Fixed decimals, or up to one when nil.
    var digits: Int?
    var step = 1.0
    var dragging: (Bool) -> Void = { _ in }
    var body: some View {
        NumberField(label: label, value: $value, mixed: mixed, digits: digits, step: step, inset: 8, dragging: dragging)
            .frame(height: 24).background(Theme.control, in: .rect(cornerRadius: 4))
    }
}

/// A number to type, to drag sideways, or to step with the arrow keys. Shift is ten times as fast, Command ten times as fine.
struct NumberField: View {
    let label: String
    @Binding var value: Double
    /// Shows a dash, for clips that differ.
    var mixed = false
    var digits: Int?
    /// One point of a drag, or one press of an arrow key.
    var step = 1.0
    var inset = 0.0
    /// Called with true when a drag starts and false when it ends.
    var dragging: (Bool) -> Void = { _ in }
    @FocusState private var typing: Bool

    private var format: FloatingPointFormatStyle<Double> { .number.precision(.fractionLength(digits.map { $0...$0 } ?? 0...1)).grouping(.never) }

    /// What the field reads and writes. It writes its rounded text back when a click only enters it, and that is no change.
    private var shown: Binding<Double?> {
        Binding(get: { mixed ? nil : value }, set: { new in
            if let new, mixed || new.formatted(format) != value.formatted(format) { $value.finite.wrappedValue = new }
        })
    }

    var body: some View {
        HStack(spacing: 4) {
            TextField(label, value: shown, format: format, prompt: Text(mixed ? "–" : "")).textFieldStyle(.plain).multilineTextAlignment(.center)
                .focused($typing)
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    value += (press.key == .upArrow ? step : -step) * Scrub.pace(press.modifiers.contains(.shift), press.modifiers.contains(.command))
                    return .handled
                }
            if !label.isEmpty { Text(label).foregroundStyle(Theme.dim) }
        }
        .padding(.horizontal, inset).frame(maxHeight: .infinity)
        .overlay {
            if !typing { Scrub(value: value, step: step, set: { value = $0 }, dragging: dragging) { typing = true }.pointerStyle(.columnResize) }
        }
    }
}

/// Lies over a number while nobody types in it. A drag changes the number, a click goes into the field.
struct Scrub: NSViewRepresentable {
    let value, step: Double
    let set: (Double) -> Void
    let dragging: (Bool) -> Void
    let click: () -> Void

    static func pace(_ shift: Bool, _ command: Bool) -> Double { (shift ? 10 : 1) * (command ? 0.1 : 1) }

    func makeNSView(context: Context) -> Area { Area(self) }
    func updateNSView(_ view: Area, context: Context) { (view.scrub, view.enabled) = (self, context.environment.isEnabled) }

    final class Area: NSView {
        var scrub: Scrub, enabled = true
        private var last = 0.0, value: Double?

        init(_ scrub: Scrub) {
            self.scrub = scrub
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func mouseDown(with event: NSEvent) { (last, value) = (event.locationInWindow.x, nil) }

        override func mouseDragged(with event: NSEvent) {
            let x = event.locationInWindow.x
            guard enabled else { return }
            if value == nil {
                guard abs(x - last) >= 3 else { return }
                (last, value) = (x, scrub.value)
                return scrub.dragging(true)
            }
            // Relative steps, so pressing Shift halfway does not make the number jump.
            value! += (x - last) * scrub.step * Scrub.pace(event.modifierFlags.contains(.shift), event.modifierFlags.contains(.command))
            last = x
            scrub.set(value!)
        }

        override func mouseUp(with event: NSEvent) {
            guard enabled else { return }
            if value == nil { scrub.click() } else { scrub.dragging(false) }
            value = nil
        }
    }
}

/// Moves from the clip's own place to an end place, fades, and words one by one.
private struct AnimationSection: View {
    let editor: Editor
    let clips: [Clip]
    private var clip: Clip { clips[0] }

    var body: some View {
        let length = editor.project.rate.time(clips.map(\.duration).max()!).seconds, chosen = Set(clips.map(MotionPreset.of)).count == 1 ? MotionPreset.of(clip) : nil
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
            ForEach(MotionPreset.allCases, id: \.self) { preset in
                Button { apply(preset) } label: {
                    Text(preset.rawValue).frame(maxWidth: .infinity).frame(height: 30).contentShape(.rect)
                        .background(Theme.control, in: .rect(cornerRadius: 4))
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(preset == chosen ? Theme.accent : .clear, lineWidth: 1.5) }
                }
                .buttonStyle(.pointing).accessibilityAddTraits(preset == chosen ? .isSelected : [])
            }
        }
        if !clip.keys.isEmpty, clips.count == 1 {
            Divider()
            Text("\(clip.keys.count) keyframe\(clip.keys.count == 1 ? "" : "s")").fontWeight(.semibold)
            EasePicker(name: "Between them", ease: Binding(get: { clip.keys[0].ease }, set: { ease in editor.updateSelection("key-ease") { for k in $0.keys.indices { $0.keys[k].ease = ease } } }))
            Text("Move the playhead, then drag the clip in the player or change its values. The diamond beside Transform adds and removes keyframes. A move above replaces them.").foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            Button("Remove All Keyframes") { let shown = editor.atPlayhead(clip); editor.edit { $0.update(clip.id) { $0 = shown; $0.keys = [] } } }
        } else if let motion = clip.motion, clips.allSatisfy({ $0.motion != nil && $0.keys.isEmpty }) {
            Divider()
            Text("End of the move").fontWeight(.semibold)
            ValueRow("Scale", end(\.scale), 0.01...4, reset: clip.scale, units: Units(factor: 100), unit: "%", mixed: clips.differ(\.motion?.scale))
            HStack {
                RowName("Position") { editor.updateSelection("motion-place") { $0.motion?.x = $0.x; $0.motion?.y = $0.y } }
                NumberBox(label: "X", value: end(\.x), mixed: clips.differ(\.motion?.x)).accessibilityLabel("End position X")
                NumberBox(label: "Y", value: end(\.y), mixed: clips.differ(\.motion?.y)).accessibilityLabel("End position Y")
            }
            HStack {
                RowName("Rotate") { editor.updateSelection("motion-turn") { $0.motion?.rotation = $0.rotation } }
                NumberBox(label: "°", value: end(\.rotation), mixed: clips.differ(\.motion?.rotation)).accessibilityLabel("End rotation")
                Spacer()
            }
            ValueRow("Opacity", end(\.opacity), 0...1, reset: clip.opacity, units: Units(factor: 100), unit: "%", mixed: clips.differ(\.motion?.opacity))
            ValueRow("Seconds", end(\.seconds), 0...max(length, 0.1), reset: 0, units: Units(factor: 1), unit: "s", mixed: clips.differ(\.motion?.seconds))
            Text(motion.seconds == 0 ? "0 seconds means the whole clip." : "The clip rests at its end place after this.").foregroundStyle(Theme.dim)
            EasePicker(name: "Easing", ease: Binding(get: { motion.ease }, set: { ease in editor.updateSelection("ease") { $0.motion?.ease = ease } }))
            Text("The start is the clip's own place. Both boxes can be dragged in the player.").foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
        Divider()
        FadeRows(editor: editor, clips: clips)
        if clip.text != nil {
            let highlight = clips.allSatisfy { $0.text?.highlight != nil }
            if clips.allSatisfy({ !$0.wordTimes.isEmpty }) {
                Toggle("Show words as they are spoken", isOn: Binding(get: { clips.allSatisfy { $0.wordsOver > 0 } }, set: { on in editor.updateSelection("words") { $0.wordsOver = on ? 1 : 0 } }))
            } else {
                ValueRow("Words over", Binding(get: { clip.wordsOver }, set: { v in editor.updateSelection("words") { $0.wordsOver = v } }), 0...max(length, 0.1), reset: 0, units: Units(factor: 1), unit: "s", mixed: clips.differ(\.wordsOver))
                Text("Words appear one by one over this time. 0 shows all at once.").foregroundStyle(Theme.dim)
            }
            HStack {
                Toggle("Highlight the current word", isOn: Binding(get: { highlight }, set: { on in editor.updateSelection("highlight") { if on != ($0.text?.highlight != nil) { $0.text?.highlight = on ? TextStyle.highlighted : nil } } }))
                if highlight {
                    ColorPicker("Highlight color", selection: Binding(get: { Color(textHex: clip.text?.highlight ?? TextStyle.highlighted) }, set: { new in editor.updateSelection("highlight-color") { $0.text?.highlight = new.textHex } }), supportsOpacity: false).labelsHidden()
                    if clips.differ(\.text?.highlight) { Text("–").foregroundStyle(Theme.dim).accessibilityLabel("Different colors") }
                }
            }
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

/// Fades of sound and picture in seconds.
private struct FadeRows: View {
    let editor: Editor
    let clips: [Clip]

    var body: some View {
        let longest = max(min(editor.project.rate.time(clips.map(\.duration).max()!).seconds, 5), 0.1)
        row("Fade in", \.fadeIn, \.fadeOut, longest)
        row("Fade out", \.fadeOut, \.fadeIn, longest)
    }

    private func row(_ name: String, _ path: WritableKeyPath<Clip, Int>, _ other: WritableKeyPath<Clip, Int>, _ longest: Double) -> some View {
        let rate = editor.project.rate
        return ValueRow(name, Binding(get: { Double(clips[0][keyPath: path]) / rate.fps }, set: { seconds in
            // The two fades never overlap.
            editor.updateSelection(name) { $0[keyPath: path] = min(rate.frame(seconds), $0.duration - $0[keyPath: other]) }
        }), 0...longest, reset: 0, units: Units(digits: 2), unit: "s", mixed: clips.differ(path))
    }
}

/// Applied on release: every speed change rebuilds the timeline and rounds the clip to whole frames.
private struct SpeedSection: View {
    let editor: Editor
    let clips: [Clip]
    @State private var draft: Double?
    @State private var dragging = false

    var body: some View {
        let speed = draft ?? clips[0].speed, mixed = draft == nil && clips.differ(\.speed)
        let lengths = Set(clips.map { max(1, Int((Double($0.sourceLength) / (draft ?? $0.speed)).rounded())) })
        HStack(spacing: 10) {
            RowName("Speed") { commit(1) }
            Slider(value: Binding(get: { log10(speed) }, set: { draft = (pow(10, $0) * 10).rounded() / 10 }), in: -1...1) { editing in
                if !editing, let draft { commit(draft) }
            }
            .controlSize(.small).opacity(mixed ? 0.5 : 1).accessibilityLabel("Speed")
            NumberBox(label: "x", value: Binding(get: { speed }, set: { dragging ? draft = min(max($0, 0.1), 10) : commit($0) }), mixed: mixed, step: 0.1) { now in
                dragging = now
                if !now, let draft { commit(draft) }
            }
            .frame(width: 72).accessibilityLabel("Speed")
        }
        HStack {
            Text("Duration").frame(width: 76, alignment: .leading)
            Text(lengths.count == 1 ? timecode(lengths.first!, editor.project.rate) : "–").monospacedDigit().foregroundStyle(Theme.dim)
        }
        let films = clips.filter { !$0.audioOnly && !$0.frozen && editor.project.media($0.mediaID)?.kind == .video }
        if !films.isEmpty, BetweenStep.supported {
            let on = films.allSatisfy(\.smooth), useful = films.contains { clip in editor.project.media(clip.mediaID).flatMap { editor.project.moments(clip, $0) } != nil }
            Toggle("Smooth Slow Motion", isOn: Binding(get: { on }, set: smooth)).disabled(!useful && !on).help("Add new frames between the real ones")
            if !useful { Text("Not needed at this speed").foregroundStyle(Theme.dim) }
            if on { PictureProgress(editor: editor, clips: films) { smooth(false) } }
        }
    }

    private func smooth(_ on: Bool) { editor.updateSelection("smooth") { $0.smooth = on } }

    private func commit(_ speed: Double) {
        draft = nil
        let ids = clips.filter { $0.speed != speed }.map(\.id)
        if !ids.isEmpty { editor.edit("speed") { p in ids.forEach { p.setSpeed($0, speed) } } }
    }
}

private struct TextSection: View {
    let editor: Editor
    let clips: [Clip]
    private var style: TextStyle { clips[0].text ?? TextStyle() }

    var body: some View {
        // With several clips one edit here would give all of them the same words.
        if clips.count == 1 {
            TextEditor(text: bind(\.string)).font(.system(size: 13)).scrollContentBackground(.hidden).padding(6).frame(height: 84)
                .background(Theme.control, in: .rect(cornerRadius: 4)).accessibilityLabel("Text")
        }
        let font = clips.differ(\.text?.font) ? nil : style.font
        Picker("Font", selection: Binding(get: { font }, set: { if let new = $0 { bind(\.font).wrappedValue = new } })) {
            if font == nil { Text("–").tag(String?.none) }
            ForEach(Fonts.all, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
            // A font set by the agent need not be in the list.
            if let font, !Fonts.all.contains(where: { $0.id == font }) { Text(font).tag(String?.some(font)) }
        }
        ValueRow("Size", bind(\.size), 10...400, reset: 90, units: Units(), mixed: clips.differ(\.text?.size))
        color("Color", \.color, mixed: clips.differ(\.text?.color))
        ValueRow("Outline", bind(\.outline), 0...0.3, reset: 0, units: Units(factor: 100), unit: "%", mixed: clips.differ(\.text?.outline))
        if clips.contains(where: { ($0.text?.outline ?? 0) > 0 }) { color("Outline color", \.outlineColor, mixed: clips.differ(\.text?.outlineColor)) }
    }

    private func color(_ name: String, _ path: WritableKeyPath<TextStyle, String>, mixed: Bool) -> some View {
        HStack {
            ColorPicker(name, selection: Binding(get: { Color(textHex: style[keyPath: path]) }, set: { bind(path).wrappedValue = $0.textHex }), supportsOpacity: false)
            if mixed { Text("–").foregroundStyle(Theme.dim).accessibilityLabel("Different colors") }
        }
    }

    private func bind<T>(_ path: WritableKeyPath<TextStyle, T>) -> Binding<T> {
        Binding(get: { style[keyPath: path] }, set: { new in editor.updateSelection("text-\(path)") { $0.text?[keyPath: path] = new } })
    }
}
