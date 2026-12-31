import AVFoundation
import SwiftUI

struct PlayerPanel: View {
    let editor: Editor
    @Binding var full: Bool
    /// Screen pixels per pixel of the video. nil fits the panel. Only the view: nothing of it is saved.
    @State var zoom: Double?
    @State private var guides = Guides()
    @Environment(\.displayScale) private var displayScale

    /// The canvas on screen.
    private func size(in area: CGSize) -> CGSize {
        let whole = editor.project.ratio.size
        let scale = zoom.map { $0 / displayScale } ?? max(0, min((area.width - 16) / whole.width, (area.height - 16) / whole.height))
        return CGSize(width: whole.width * scale, height: whole.height * scale)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Player").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).frame(height: 46).background(Theme.header)
            GeometryReader { area in
                let canvas = size(in: area.size)
                ScrollView([.horizontal, .vertical]) {
                    ZStack {
                        ZStack {
                            Color.black
                            PlayerLayer(player: editor.preview.player)
                            if let edge = editor.preview.edge { PlayerLayer(player: edge).id(ObjectIdentifier(edge)) }
                        }
                        .frame(width: canvas.width, height: canvas.height).allowsHitTesting(false)
                        Stage(editor: editor, guides: guides, canvas: canvas)
                        TransformBox(editor: editor, guides: guides, canvas: canvas)
                    }
                    .frame(width: max(area.size.width, canvas.width), height: max(area.size.height, canvas.height))
                }
                .defaultScrollAnchor(.center).scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
                .overlay {
                    EdgeMark(editor: editor).frame(width: min(area.size.width, canvas.width), height: min(area.size.height, canvas.height), alignment: .bottomLeading).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if let problem = editor.preview.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.white).padding(8)
                        .background(.black.opacity(0.75), in: .rect(cornerRadius: 5)).padding(16)
                }
            }
            // Colours are judged on it, so it is dark in both themes.
            .background(Theme.stage)
            .clipped()
            controls
        }
    }

    private var controls: some View {
        ZStack {
            Button { editor.preview.togglePlay() } label: {
                Image(systemName: editor.preview.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 15)).frame(width: 34, height: 30).contentShape(.rect)
            }
            .disabled(editor.project.duration == 0)
            .accessibilityLabel(editor.preview.isPlaying ? "Pause" : "Play")
            HStack(spacing: 10) {
                Timecode(preview: editor.preview, duration: editor.project.duration, rate: editor.project.rate) { editor.canvas?.showPlayhead() }
                Spacer()
                Menu {
                    Picker("View size", selection: $zoom) {
                        Text("Fit").tag(Double?.none)
                        ForEach([0.5, 1, 2], id: \.self) { Text("\(Int($0 * 100))%").tag(Double?.some($0)) }
                    }
                    .pickerStyle(.inline)
                } label: { Label(zoom.map { "\(Int($0 * 100))%" } ?? "Fit", systemImage: "magnifyingglass") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(.link)
                .foregroundStyle(zoom == nil ? Theme.dim : Theme.accent).frame(height: 24)
                .help("Size of the picture in this panel. The video does not change.")
                .accessibilityLabel("View size").accessibilityValue(zoom.map { "\(Int($0 * 100))%" } ?? "Fit")
                Menu(editor.project.ratio.rawValue) {
                    Picker("Aspect ratio", selection: Binding(get: { editor.project.ratio }, set: { r in editor.edit { $0.ratio = r } })) {
                        ForEach(Ratio.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(.link)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.text.opacity(0.7)) }
                .accessibilityLabel("Aspect ratio")
                Button { full.toggle() } label: {
                    Image(systemName: full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").frame(width: 24, height: 24).contentShape(.rect)
                }
                .help(full ? "Show all panels" : "Large preview")
                .accessibilityLabel(full ? "Show all panels" : "Large preview")
            }
        }
        .buttonStyle(.pointing)
        .padding(.horizontal, 12)
        .frame(height: 44)
    }
}

/// Its own view, so the playhead does not redraw the rest of the panel. A click on the time lets the user type another.
struct Timecode: View {
    let preview: Preview
    let duration: Int
    let rate: FrameRate
    @State var typed: String?
    var jumped: () -> Void = {}
    @State private var wrong = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            if typed != nil {
                TextField("Go to time", text: Binding(get: { typed ?? "" }, set: { if typed != nil { (typed, wrong) = ($0, false) } }))
                    .textFieldStyle(.plain).foregroundStyle(wrong ? Theme.bad : Theme.accent).focused($focused)
                    .padding(.horizontal, 4).frame(width: 84, height: 22).background(Theme.control, in: .rect(cornerRadius: 4))
                    .onSubmit(go).onExitCommand { typed = nil }
                    .onAppear { focused = true }
                    .onChange(of: focused) {
                        // Return lets go of the keyboard for a moment, and after a wrong time the field takes it back.
                        if !focused { Task { try? await Task.sleep(for: .milliseconds(100)); if !focused { typed = nil } } }
                    }
            } else {
                Button { (typed, wrong) = (timecode(preview.frame, rate), false) } label: { Text(timecode(preview.frame, rate)).frame(height: 22).contentShape(.rect) }
                    .buttonStyle(.pointing).foregroundStyle(Theme.accent)
                    .help("Click to type a time: 1:23, 00:01:23:10, 83 seconds, or +10 and -10 frames")
                    .accessibilityLabel("Playhead at \(timecode(preview.frame, rate))").accessibilityHint("Type a time to go there")
            }
            Text("/").foregroundStyle(Theme.dim)
            Text(timecode(duration, rate))
        }
        .monospacedDigit().fixedSize()
    }

    private func go() {
        guard let typed, let frame = rate.frame(typed: typed, from: preview.frame) else { return (wrong, focused) = (true, true) }
        self.typed = nil
        preview.seek(frame)
        jumped()
    }
}

extension FrameRate {
    /// Reads `1:23`, `1:02:03`, `00:01:23:10`, `83` seconds, or `+10` and `-10` frames from `now`. nil when it is no time.
    func frame(typed: String, from now: Int) -> Int? {
        let text = typed.trimmingCharacters(in: .whitespaces), digits = text.drop { "+-".contains($0) }
        var parts = digits.split(separator: ":", omittingEmptySubsequences: false).map { $0.count < 8 && $0.allSatisfy { "0"..."9" ~= $0 } ? Int($0) : nil }
        guard !parts.contains(nil), parts.count < 5 else { return nil }
        if digits.count < text.count { return digits.count == text.count - 1 && parts.count == 1 ? now + (text.first == "-" ? -parts[0]! : parts[0]!) : nil }
        let frames = parts.count == 4 ? parts.removeLast()! : 0
        return parts.reduce(0) { $0 * 60 + $1! } * nominal + frames
    }
}

private struct PlayerLayer: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// Size of a clip on the canvas at 100% scale.
func baseSize(of clip: Clip, in project: Project) -> CGSize? {
    if let text = clip.text {
        let font = NSFont(name: text.font, size: text.size) ?? .boldSystemFont(ofSize: text.size)
        return NSAttributedString(string: text.string, attributes: [.font: font]).size()
    }
    guard let media = project.media(clip.mediaID), media.width > 0, media.height > 0 else { return nil }
    let kept = (clip.crop ?? Crop()).kept(of: CGRect(x: 0, y: 0, width: media.width, height: media.height)).size, fit = Clip.fit(kept, in: project.ratio.size)
    return CGSize(width: kept.width * fit, height: kept.height * fit)
}

/// The room a clip takes on the canvas, with its scale and turned as it is.
func shownSize(of clip: Clip, in project: Project) -> CGSize? {
    baseSize(of: clip, in: project).map {
        CGRect(origin: .zero, size: $0).applying(CGAffineTransform(rotationAngle: clip.rotation * .pi / 180).scaledBy(x: clip.scale, y: clip.scale)).size
    }
}

/// The white box around the selected clip, with the handles that `StageView` offers. A clip with a move also shows where it ends.
private struct TransformBox: View {
    let editor: Editor
    let guides: Guides
    let canvas: CGSize

    var body: some View {
        let shown = editor.boxed, locked = editor.free.isEmpty
        ZStack {
            ForEach(shown.reversed(), id: \.end) { clip, end in
                if let box = PictureBox(clip, editor.project, canvas: canvas) { outline(box, end: end, name: shown.count == 1 ? nil : end ? "End" : "Start", handles: !locked) }
            }
            ForEach(guides.lines, id: \.self) { line in
                let ratio = canvas.width / editor.project.ratio.size.width
                // The lines on the edges of the canvas stay inside it.
                let at = line.upright ? min(max(canvas.width / 2 + line.at * ratio, 1), canvas.width - 1) : min(max(canvas.height / 2 - line.at * ratio, 1), canvas.height - 1)
                Theme.bright.frame(width: line.upright ? 2 : canvas.width, height: line.upright ? canvas.height : 2)
                    .position(line.upright ? CGPoint(x: at, y: canvas.height / 2) : CGPoint(x: canvas.width / 2, y: at))
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .allowsHitTesting(false)
        .overlay {
            if !locked, let clip = shown.first?.clip { ForEach(clip.effects.filter { $0.kind == .scribble }) { ScribbleRing(editor: editor, clip: clip, effect: $0, area: canvas) } }
        }
        .coordinateSpace(.named("canvas"))
        .accessibilityHidden(true) // the inspector offers the same controls
    }

    @ViewBuilder private func outline(_ box: PictureBox, end: Bool, name: String?, handles: Bool) -> some View {
        let color = end ? Theme.bright : .white
        Rectangle().strokeBorder(color, style: StrokeStyle(lineWidth: 1.5, dash: end ? [6, 4] : []))
            .overlay(alignment: end ? .topTrailing : .topLeading) {
                if let name { Text(name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.black).padding(.horizontal, 5).background(color) }
            }
            .frame(width: box.size.width, height: box.size.height).rotationEffect(.radians(box.angle)).position(box.centre)
        if handles {
            ForEach(0..<4, id: \.self) { Circle().fill(color).frame(width: 10, height: 10).position(box.corners[$0]) }
            Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .bold)).foregroundStyle(.black).frame(width: 18, height: 18).background(color, in: .circle)
                .shadow(color: .black.opacity(0.5), radius: 1.5).position(box.knob(canvas, below: end))
            if !end, let angle = guides.angle {
                Text("\(angle.formatted(.number.precision(.fractionLength(0...1))))°").font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(.black.opacity(0.75), in: .rect(cornerRadius: 4)).position(box.centre)
            }
        }
    }
}

/// Tells that the playhead is on the first or last frame of a clip. Its own view, like the timecode.
struct EdgeMark: View {
    let editor: Editor
    var body: some View {
        if !editor.preview.isPlaying, editor.preview.problem == nil, editor.preview.edge == nil, editor.preview.peeked == nil, let edge = editor.edgeFrame {
            Text(edge == .leading ? "First frame" : "Last frame").font(.system(size: 10)).foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.55), in: .rect(cornerRadius: 3)).padding(6)
        }
    }
}

extension Editor {
    /// The end of the selected clip that the playhead is on, or else of the clip on the main track.
    var edgeFrame: Edge? {
        let frame = preview.frame
        guard let clip = ([selected].compactMap { $0 } + project.tracks[project.mainIndex].clips).first(where: { frame == $0.start || frame == $0.end - 1 }) else { return nil }
        return frame == clip.start ? .leading : .trailing
    }
}

/// The ring on a scribble. Dragging it corrects the place at the playhead.
private struct ScribbleRing: View {
    let editor: Editor
    let clip: Clip
    let effect: Effect
    let area: CGSize
    @State private var origin: (effect: Effect, centre: CGPoint)?

    var body: some View {
        if let media = editor.project.media(clip.mediaID), media.width > 0 {
            let rate = editor.project.rate, into = editor.preview.frame - clip.start, seconds = clip.seconds(at: into, rate)
            let onView = clip.onCanvas(at: into, media: media, canvas: editor.project.ratio.size, rate)
                .concatenating(CGAffineTransform(scaleX: area.width / editor.project.ratio.size.width, y: -area.height / editor.project.ratio.size.height))
                .concatenating(CGAffineTransform(translationX: 0, y: area.height))
            let centre = effect.place(at: seconds).centre.applying(onView)
            Circle().strokeBorder(Theme.bright, lineWidth: 3).background(Circle().fill(.black.opacity(0.25))).frame(width: 30, height: 30).contentShape(.circle)
                .pointerStyle(origin == nil ? .grabIdle : .grabActive)
                .gesture(DragGesture(coordinateSpace: .named("canvas"))
                    .onChanged { drag in
                        if origin == nil { origin = (effect, centre) }
                        let from = origin!, p = CGPoint(x: from.centre.x + drag.translation.width, y: from.centre.y + drag.translation.height).applying(onView.inverted())
                        var place = from.effect.place(at: seconds), track = from.effect.track
                        (place.t, place.x, place.y) = (seconds, p.x, p.y)
                        track.correct(place)
                        editor.edit("drag:place-\(effect.id)-\(drag.startLocation)") { project in
                            project.update(clip.id) { c in c.effects.firstIndex { $0.id == effect.id }.map { c.effects[$0].track = track } }
                        }
                    }
                    .onEnded { _ in origin = nil })
                .position(centre)
        }
    }
}

extension FacePoint {
    var centre: CGPoint { CGPoint(x: x, y: y) }
}

extension Clip {
    /// Moves a point of the picture, 0 to 1 from the top left, to the canvas in pixels, y up, with the zoom of effects.
    func onCanvas(at frame: Int, media: Media, canvas: CGSize, _ rate: FrameRate) -> CGAffineTransform {
        let box = CGRect(x: 0, y: 0, width: media.width, height: media.height), effects = EffectMoment(self, frame: frame, rate: rate)
        return CGAffineTransform(scaleX: box.width, y: -box.height).concatenating(CGAffineTransform(translationX: 0, y: box.height))
            .concatenating(effects.zoom(box)).concatenating(moved(at: frame, rate).place(of: crop?.kept(of: box) ?? box, on: CGRect(origin: .zero, size: canvas), shrink: effects.shrink))
    }
}
