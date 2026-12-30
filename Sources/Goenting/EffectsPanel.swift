import AppKit
import SwiftUI

struct EffectsPanel: View {
    let editor: Editor

    var body: some View {
        let clips = editor.pictures
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if clips.isEmpty { Text(editor.pictureHint("an effect")).foregroundStyle(Theme.dim).frame(maxWidth: .infinity) }
                if let clip = editor.selected, clip.mediaID != nil || clip.adjustment, !clip.effects.isEmpty {
                    Text("On this clip").fontWeight(.semibold)
                    ForEach(clip.effects) { EffectControls(editor: editor, clip: clip, effect: $0) }
                    Divider()
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 132), spacing: 12)], alignment: .leading, spacing: 14) {
                    ForEach(Effect.Kind.allCases, id: \.self) { kind in
                        Button { add(kind, to: Set(clips.map(\.id))) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Theme.control.aspectRatio(16 / 9, contentMode: .fit)
                                    .overlay { if let image = EffectSample.images[kind] { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                                    .clipShape(.rect(cornerRadius: 5))
                                Text(kind.name).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Add \(kind.name)")
                    }
                }
                .disabled(clips.isEmpty).opacity(clips.isEmpty ? 0.5 : 1)
                Text("Scribble is a drawing style. It follows a face, but it does not guarantee that a person cannot be recognised.").font(.system(size: 11)).foregroundStyle(Theme.dim)
                Text("An effect runs from the start to the end of its clip. Split the clip to use it on a part.").font(.system(size: 11)).foregroundStyle(Theme.dim)
            }
            .padding(14)
        }
    }

    private func add(_ kind: Effect.Kind, to ids: Set<UUID>) {
        guard kind == .scribble else {
            editor.edit { p in ids.forEach { p.update($0) { $0.effects.append(Effect(kind: kind, amount: kind == .punchIn ? 0.15 : 0.5)) } } }
            return
        }
        // An adjustment layer has no picture with a face to follow.
        for id in ids where editor.project.clip(id)?.adjustment == false {
            let effect = Effect(kind: .scribble, color: "#FFFFFF")
            editor.edit("drag:scribble-\(effect.id)") { $0.update(id) { $0.effects.append(effect) } }
            FaceSearch.shared.start(editor, clip: id, effect: effect.id)
        }
    }
}

private struct EffectControls: View {
    let editor: Editor
    let clip: Clip
    let effect: Effect
    @State private var note: String?
    @State private var looking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(effect.kind.name)
                Spacer()
                Button("Remove \(effect.kind.name)", systemImage: "xmark") { change("remove") { clip, i in clip.effects.remove(at: i) } }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.dim)
            }
            ValueRow(effect.kind == .scribble ? "Size" : "Amount", bind(\.amount), 0...1, reset: 0.5, units: Units(factor: 100), unit: "%")
            if effect.kind == .pixelate { ValueRow("Size", bind(\.size), 0.02...1, reset: 0.3, units: Units(factor: 100), unit: "%") }
            if effect.kind.aims {
                ValueRow("Across", bind(\.x), 0...1, reset: 0.5, units: Units(factor: 100), unit: "%")
                if effect.kind != .stretch { ValueRow("Down", bind(\.y), 0...1, reset: 0.5, units: Units(factor: 100), unit: "%") }
            }
            if effect.kind == .chromaKey {
                ColorPicker("Remove colour", selection: Binding(get: { Color(textHex: effect.color) }, set: { bind(\.color).wrappedValue = $0.textHex }), supportsOpacity: false)
            }
            if effect.kind == .scribble { ScribbleControls(editor: editor, clip: clip, effect: effect, color: bind(\.color), under: bind(\.underGrade)) }
            if effect.kind == .punchIn {
                HStack {
                    Button("Aim at face", action: aim).disabled(looking)
                    if looking { ProgressView().controlSize(.small) }
                    if let note { Text(note).foregroundStyle(Theme.dim) }
                }
            }
        }
        .padding(10).background(Theme.header, in: .rect(cornerRadius: 5))
        .disabled(editor.free.isEmpty)
    }

    /// Finds the effect again on every change: the agent or an undo may have moved it.
    private func change(_ key: String, _ change: (inout Clip, Int) -> Void) {
        editor.edit("effect-\(key)-\(effect.id)") { p in
            p.update(clip.id) { clip in clip.effects.firstIndex { $0.id == effect.id }.map { change(&clip, $0) } }
        }
    }

    private func bind<T>(_ path: WritableKeyPath<Effect, T>) -> Binding<T> {
        Binding(get: { effect[keyPath: path] }, set: { new in change("\(path)") { $0.effects[$1][keyPath: path] = new } })
    }

    private func aim() {
        (looking, note) = (true, nil)
        Task {
            do {
                if let face = try await FaceFinder.centre(of: clip, in: editor.project, at: editor.preview.frame) {
                    change("face") { ($0.effects[$1].x, $0.effects[$1].y) = (face.x, face.y) }
                } else { note = "No face found in this frame. Move the playhead or set the point yourself." }
            } catch { note = error.localizedDescription }
            looking = false
        }
    }
}

/// Colour, layer and the face a scribble follows.
private struct ScribbleControls: View {
    let editor: Editor
    let clip: Clip
    let effect: Effect
    @Binding var color: String
    @Binding var under: Bool
    @State private var faces: [(centre: CGPoint, picture: CGImage)] = []
    @State private var note: String?
    private let search = FaceSearch.shared

    var body: some View {
        let rate = editor.project.rate
        ColorPicker("Color", selection: Binding(get: { Color(textHex: color) }, set: { color = $0.textHex }), supportsOpacity: false)
        Toggle("Under the grade, so it takes the tint of the scene", isOn: $under).toggleStyle(.checkbox)
        if let part = search.running[effect.id] {
            HStack {
                ProgressView(value: part) { Text("Following the face, \(Int(part * 100))%").monospacedDigit() }
                Button("Cancel") { search.cancel(effect.id) }
            }
        } else {
            HStack {
                Button(effect.track.contains { !$0.fixed } ? "Follow again" : "Follow a face") { search.start(editor, clip: clip.id, effect: effect.id) }
                Button("Choose face", action: choose)
            }
        }
        if let note = search.notes[effect.id] ?? note { Text(note).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
        if !faces.isEmpty {
            HStack {
                ForEach(faces.indices, id: \.self) { i in
                    Button {
                        search.start(editor, clip: clip.id, effect: effect.id, near: faces[i].centre)
                        faces = []
                    } label: { Image(decorative: faces[i].picture, scale: 1).resizable().frame(width: 52, height: 52).clipShape(.rect(cornerRadius: 5)) }
                        .buttonStyle(.plain).accessibilityLabel("Follow face \(i + 1)")
                }
            }
        }
        if !effect.track.isEmpty, search.running[effect.id] == nil, editor.project.media(clip.mediaID)?.kind == .video {
            let lost = effect.track.lostParts(from: clip.seconds(at: 0, rate), to: clip.seconds(at: clip.duration, rate))
            ForEach(lost, id: \.lowerBound) { part in
                Button { editor.preview.seek(frame((part.lowerBound + part.upperBound) / 2)) } label: {
                    Label("Face lost from \(timecode(frame(part.lowerBound), rate)) to \(timecode(frame(part.upperBound), rate))", systemImage: "exclamationmark.triangle.fill").monospacedDigit()
                }
                .buttonStyle(.plain).foregroundStyle(.orange)
            }
        }
        Text("Pause and drag the ring in the player to correct the place at that frame.").foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
    }

    /// The timeline frame that shows a source second.
    private func frame(_ seconds: Double) -> Int {
        min(max(clip.start + Int(((seconds * editor.project.rate.fps - Double(clip.sourceIn)) / clip.speed).rounded()), clip.start), clip.end - 1)
    }

    private func choose() {
        let project = editor.project, frame = editor.preview.frame
        note = nil
        Task {
            do {
                faces = try await FaceTracker.portraits(of: clip, in: project, at: clip.seconds(at: clip.start <= frame && frame < clip.end ? frame - clip.start : 0, project.rate))
                if faces.isEmpty { note = "No face found in this frame. Move the playhead to a frame where the face is clear." }
            } catch { note = error.localizedDescription }
        }
    }
}

/// The card pictures: a drawn figure, run through the real effects.
@MainActor
private enum EffectSample {
    static let images: [Effect.Kind: CGImage] = {
        let canvas = CGRect(x: 0, y: 0, width: 256, height: 144), context = CIContext(options: [.workingColorSpace: NSNull()])
        var images: [Effect.Kind: CGImage] = [:]
        for kind in Effect.Kind.allCases {
            guard let scene = scene(green: kind == .chromaKey || kind == .cutout) else { continue }
            // A drawn figure is no person to macOS.
            let clip = Clip(duration: 31, effects: [Effect(kind: kind == .cutout ? .chromaKey : kind, y: kind == .scribble ? 0.44 : 0.4, size: 0.4, color: kind == .scribble ? "#FFFFFF" : "#00FF00")]), rate = FrameRate.r30
            let frame = [.flash: 3, .shake: 9][kind] ?? 30
            var image = Compositor.draw(Layer(clip: clip), scene, on: canvas, at: frame, rate)
            if kind == .shake {
                // One frame of a shake looks like any other, so the card shows two.
                let next = CIFilter.dissolveTransition()
                (next.inputImage, next.targetImage, next.time) = (image, Compositor.draw(Layer(clip: clip), scene, on: canvas, at: 12, rate), 0.5)
                image = next.outputImage ?? image
            }
            let back = CIImage(color: kind == .chromaKey ? CIColor(red: 0.45, green: 0.3, blue: 0.6) : kind == .cutout ? CIColor(red: 0.85, green: 0.6, blue: 0.2) : .black)
            images[kind] = context.createCGImage(image.composited(over: back), from: canvas)
        }
        return images
    }()

    private static func scene(green: Bool) -> CIImage? {
        let image = NSImage(size: CGSize(width: 256, height: 144), flipped: false) { box in
            (green ? NSColor(red: 0.1, green: 0.8, blue: 0.15, alpha: 1) : NSColor(red: 0.55, green: 0.68, blue: 0.75, alpha: 1)).setFill()
            box.fill()
            if !green {
                NSColor(red: 0.85, green: 0.7, blue: 0.5, alpha: 1).setFill()
                CGRect(x: 0, y: 0, width: 256, height: 34).fill()
                CGRect(x: 24, y: 70, width: 44, height: 50).fill()
            }
            NSColor(red: 0.16, green: 0.17, blue: 0.22, alpha: 1).setFill()
            NSBezierPath(roundedRect: CGRect(x: 88, y: -30, width: 80, height: 86), xRadius: 26, yRadius: 26).fill()
            NSBezierPath(ovalIn: CGRect(x: 102, y: 56, width: 52, height: 64)).fill()
            NSColor(red: 0.93, green: 0.76, blue: 0.64, alpha: 1).setFill()
            NSBezierPath(ovalIn: CGRect(x: 107, y: 52, width: 42, height: 54)).fill()
            NSColor(red: 0.16, green: 0.17, blue: 0.22, alpha: 1).setFill()
            for eye in [118.0, 133] { NSBezierPath(ovalIn: CGRect(x: eye, y: 80, width: 5, height: 6)).fill() }
            return true
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil).map { CIImage(cgImage: $0, options: [.colorSpace: NSNull()]) }
    }
}
