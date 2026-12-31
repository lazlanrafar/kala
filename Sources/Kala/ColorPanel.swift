import SwiftUI
import UniformTypeIdentifiers

/// How a stored value is shown. Resolve's neutral values are not all zero.
struct Units {
    var zero = 0.0
    var factor = 1.0
    var digits: Int?

    static let contrast = Units(digits: 3)
    static let saturation = Units(factor: 50, digits: 2)
    /// Resolve shows hue from 0 to 100 around 50, for -180 to 180 degrees.
    static let hue = Units(zero: 50, factor: 100 / 360, digits: 2)
    static let temperature = Units(factor: 4000, digits: 0)
    static let percent = Units(factor: 100, digits: 1)
    static let wheel = Units(digits: 2)
    /// One unit is one percent of the signal, around 25.
    static let offset = Units(zero: 25, factor: 100, digits: 2)

    func shown(_ value: Double) -> Double { zero + value * factor }
    func stored(_ number: Double) -> Double { (number - zero) / factor }
}

/// Colour balance as a point on a disc: Cb across, Cr up, like the vectorscope. Keeps brightness.
enum Balance {
    static func rgb(_ p: CGPoint) -> SIMD3<Double> {
        let r = 1.5748 * p.y, b = 1.8556 * p.x
        return SIMD3(r, -(0.2126 * r + 0.0722 * b) / 0.7152, b)
    }
    static func luma(_ c: SIMD3<Double>) -> Double { (c * SIMD3(0.2126, 0.7152, 0.0722)).sum() }
    static func point(_ c: SIMD3<Double>) -> CGPoint {
        let y = luma(c)
        return CGPoint(x: (c.z - y) / 1.8556, y: (c.x - y) / 1.5748)
    }
}

extension Wheel {
    var rgb: SIMD3<Double> {
        get { SIMD3(r, g, b) }
        set { (r, g, b) = (newValue.x, newValue.y, newValue.z) }
    }
}

/// Edits all selected video and image clips together. With several, it shows the values of the first, and a dash for a number that differs.
struct ColorPanel: View {
    let editor: Editor
    let clips: [Clip]
    private var clip: Clip { clips[0] }

    private var grade: ColorGrade { clip.grade }

    var body: some View {
        HStack {
            Text("Primaries").fontWeight(.semibold)
            Spacer()
            if editor.selection.count == 1 { KeyframeButtons(editor: editor, clip: clip, row: .color) }
            Button("Reset all") { editor.updateSelection("grade") { $0.grade = ColorGrade(); $0.colorKeys = [] } }
                .buttonStyle(.pointing).foregroundStyle(Theme.dim).disabled(grade == ColorGrade() && clip.colorKeys.isEmpty).help("Reset wheels, sliders, LUT and colour keyframes")
        }
        if let first = clip.colorKeys.first {
            EasePicker(name: "Between keyframes", ease: Binding(get: { first.ease }, set: { ease in editor.updateSelection("color-ease") { for k in $0.colorKeys.indices { $0.colorKeys[k].ease = ease } } }))
        }
        input
        Divider()
        // While playing the panel shows the first frame, and a wheel writes all its numbers at once.
        GradeControls(grades: clips.map(\.grade), fixed: editor.preview.isPlaying && !clip.colorKeys.isEmpty,
                      change: { key, change in editor.updateSelection(key) { change(&$0.grade) } }, setLUT: setLUT) { editor.alert = $0 }
    }

    // MARK: Input colour space

    @ViewBuilder private var input: some View {
        let ids = Set(editor.free.compactMap(\.mediaID))
        if let media = editor.project.media(clip.mediaID) {
            VStack(alignment: .leading, spacing: 5) {
                Picker("Input", selection: Binding(get: { media.input }, set: { new in
                    editor.edit { p in for i in p.media.indices where ids.contains(p.media[i].id) { p.media[i].input = new } }
                })) {
                    ForEach(ColorInput.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                Text(ids.count > 1 ? "Applies to every clip of the \(ids.count) selected files." : "Applies to every clip of \(media.name).")
                    .font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    /// Two LUT files cannot be mixed, so all keyframes of a clip share one.
    private func setLUT(_ url: URL?) {
        func set(_ grade: inout ColorGrade) { grade.lut = url; if url == nil { grade.lutAmount = 1 } }
        editor.updateSelection("lut") { clip in
            set(&clip.grade)
            for k in clip.colorKeys.indices { set(&clip.colorKeys[k].grade) }
        }
    }
}

/// Wheels, sliders and LUT, for clips and for photos. With several grades, it shows the values of the first.
struct GradeControls: View {
    let grades: [ColorGrade]
    /// The wheels cannot be moved now.
    var fixed = false
    /// The first argument is an undo key.
    let change: (String, (inout ColorGrade) -> Void) -> Void
    let setLUT: (URL?) -> Void
    let problem: (String) -> Void
    private var grade: ColorGrade { grades[0] }

    var body: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 16) {
            GridRow { wheel("Lift", \.lift, 0, reach: 0.15, range: -0.5...0.5); wheel("Gamma", \.gamma, 0, reach: 0.3, range: -1...1) }
            GridRow { wheel("Gain", \.gain, 1, reach: 0.5, range: 0...2); wheel("Offset", \.offset, 0, reach: 0.15, range: -0.5...0.5, .offset) }
        }
        .disabled(fixed)
        Divider()
        row("Contrast", \.contrast, 0...2, .contrast)
        row("Pivot", \.pivot, 0...1, .contrast)
        row("Saturation", \.saturation, 0...2, .saturation)
        row("Hue", \.hue, -180...180, .hue)
        row("Temp", \.temperature, -1...1, .temperature)
        row("Tint", \.tint, -1...1, .percent)
        row("Shadows", \.shadows, -1...1, .percent)
        row("Highlights", \.highlights, -1...1, .percent)
        Divider()
        lut
    }

    private func wheel(_ name: String, _ path: WritableKeyPath<ColorGrade, Wheel>, _ neutral: Double, reach: Double,
                       range: ClosedRange<Double>, _ units: Units = .wheel) -> some View {
        WheelView(name: name, value: grade[keyPath: path], neutral: neutral, reach: reach, range: range, units: units, mixed: { part in grades.differ(path.appending(path: part)) }) { key, set in
            change("\(key) \(name)") { set(&$0[keyPath: path]) }
        }
    }

    private func row(_ name: String, _ path: WritableKeyPath<ColorGrade, Double>, _ range: ClosedRange<Double>, _ units: Units) -> some View {
        ValueRow(name, Binding(get: { grade[keyPath: path] }, set: { new in change(name) { $0[keyPath: path] = new } }),
                 range, reset: ColorGrade()[keyPath: path], units: units, mixed: grades.differ(path))
    }

    // MARK: LUT

    @ViewBuilder private var lut: some View {
        HStack {
            Text("LUT").frame(width: 76, alignment: .leading)
            Text(grade.lut?.deletingPathExtension().lastPathComponent ?? "None").lineLimit(1).truncationMode(.middle)
                .foregroundStyle(grade.lut == nil ? Theme.dim : Theme.text).help(grade.lut?.path ?? "")
            Spacer()
            Button(grade.lut == nil ? "Import .cube…" : "Replace…", action: importLUT)
            if grade.lut != nil { Button("Remove") { setLUT(nil) } }
        }
        .controlSize(.small)
        if grade.lut != nil {
            row("LUT amount", \.lutAmount, 0...1, .percent)
            Text("Applied last, on Rec.709 values.").font(.system(size: 11)).foregroundStyle(Theme.dim)
        }
    }

    private func importLUT() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube")].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            _ = try CubeFile(url)
            setLUT(url)
        } catch {
            problem("\(url.lastPathComponent) cannot be used: \(error.localizedDescription)")
        }
    }
}

/// One Resolve wheel: a colour balance disc, a master slider and the four numbers.
private struct WheelView: View {
    let name: String
    let value: Wheel
    let neutral: Double
    /// Chroma at the rim of the disc.
    let reach: Double
    let range: ClosedRange<Double>
    let units: Units
    let mixed: (KeyPath<Wheel, Double>) -> Bool
    /// The first argument is an undo key: one per drag. A change of one part keeps the others of each clip.
    let set: (String, (inout Wheel) -> Void) -> Void
    @State private var drag: (key: String, last: CGPoint, point: CGPoint)?

    private static let size = 104.0

    var body: some View {
        let neutral = Wheel(neutral), changed = value != neutral || [\Wheel.r, \.g, \.b, \.master].contains(where: mixed)
        VStack(spacing: 7) {
            HStack {
                Text(name).contentShape(.rect).onTapGesture(count: 2) { set("reset") { $0 = neutral } }.help("Double-click to reset")
                Spacer()
                Button("Reset \(name)", systemImage: "arrow.counterclockwise") { set("reset") { $0 = neutral } }
                    .labelStyle(.iconOnly).buttonStyle(.pointing).foregroundStyle(Theme.dim)
                    .opacity(changed ? 1 : 0.3).disabled(!changed)
            }
            disc
            Slider(value: Binding(get: { min(max(value.master, range.lowerBound), range.upperBound) }, set: { change(\.master, $0) }), in: range)
                .controlSize(.mini).accessibilityLabel("\(name) master")
            HStack(spacing: 2) {
                field("master", \.master, Theme.pair(0xFFFFFF, 0x1E1E21))
                field("red", \.r, Theme.color(0xE5484D))
                field("green", \.g, Theme.pair(0x46A758, 0x2F8542))
                field("blue", \.b, Theme.color(0x3E7BFA))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var disc: some View {
        let r = Self.size / 2, p = limited(position)
        return ZStack {
            Circle().fill(Theme.color(0x151517))
            Circle().strokeBorder(AngularGradient(stops: Self.rim, center: .center), lineWidth: 5)
            Path { $0.move(to: CGPoint(x: r, y: 8)); $0.addLine(to: CGPoint(x: r, y: r * 2 - 8)); $0.move(to: CGPoint(x: 8, y: r)); $0.addLine(to: CGPoint(x: r * 2 - 8, y: r)) }
                .stroke(.white.opacity(0.12))
            Circle().strokeBorder(.white, lineWidth: 1.5).background(Circle().fill(.black.opacity(0.4))).frame(width: 11, height: 11)
                .offset(x: p.x * (r - 8), y: -p.y * (r - 8))
        }
        .frame(width: Self.size, height: Self.size)
        .contentShape(.circle)
        .pointerStyle(drag == nil ? .grabIdle : .grabActive)
        .onTapGesture(count: 2) { set("balance") { $0.rgb = SIMD3(repeating: neutral) } }
        .gesture(DragGesture(minimumDistance: 1).onChanged { move($0) }.onEnded { _ in drag = nil })
        .help("Drag for colour balance, hold Shift for fine control, double-click to reset")
        .accessibilityHidden(true) // the four fields offer the same control
    }

    /// The balance as a point, 1 at the rim.
    private var position: CGPoint {
        let p = Balance.point(value.rgb - neutral)
        return CGPoint(x: p.x / reach, y: p.y / reach)
    }

    private func limited(_ p: CGPoint) -> CGPoint {
        let d = max(1, hypot(p.x, p.y))
        return CGPoint(x: p.x / d, y: p.y / d)
    }

    private func move(_ gesture: DragGesture.Value) {
        var now = drag ?? (key: "drag:\(UUID().uuidString)", last: gesture.startLocation, point: limited(position))
        // Relative steps, so pressing Shift halfway does not make the point jump.
        let step = (NSEvent.modifierFlags.contains(.shift) ? 0.2 : 1) / (Self.size / 2 - 8)
        now.point = limited(CGPoint(x: now.point.x + (gesture.location.x - now.last.x) * step, y: now.point.y - (gesture.location.y - now.last.y) * step))
        now.last = gesture.location
        drag = now
        let new = Balance.rgb(CGPoint(x: now.point.x * reach, y: now.point.y * reach)) + Balance.luma(value.rgb - neutral) + neutral
        set(now.key) { $0.rgb = new }
    }

    private func change(_ path: WritableKeyPath<Wheel, Double>, _ number: Double) {
        set("wheel") { $0[keyPath: path] = number }
    }

    private func field(_ part: String, _ path: WritableKeyPath<Wheel, Double>, _ color: Color) -> some View {
        // Typed values may pass the slider, up to where a grade still makes sense.
        let limits = neutral == 1 ? 0.0...16.0 : -2.0...2.0
        return NumberField(label: "", value: Binding(get: { units.shown(value[keyPath: path]) }, set: { change(path, min(max(units.stored($0), limits.lowerBound), limits.upperBound)) }), mixed: mixed(path), digits: 2, step: units.factor == 1 ? 0.01 : 1)
            .font(.system(size: 10)).monospacedDigit()
            .frame(height: 20).background(Theme.control)
            .overlay(alignment: .bottom) { color.frame(height: 1.5) }
            .clipShape(.rect(cornerRadius: 3))
            .accessibilityLabel("\(name) \(part)")
    }

    /// The colour that dragging in each direction adds. Gradient angles run clockwise from the right.
    private static let rim: [Gradient.Stop] = (0...24).map { i in
        let angle = Double(i) / 24 * 2 * .pi
        let c = Balance.rgb(CGPoint(x: cos(angle), y: -sin(angle)))
        let low = c.min(), top = c.max() - low
        return .init(color: Color(.sRGB, red: (c.x - low) / top, green: (c.y - low) / top, blue: (c.z - low) / top), location: Double(i) / 24)
    }
}
