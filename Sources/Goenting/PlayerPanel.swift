import AVFoundation
import SwiftUI

struct PlayerPanel: View {
    let editor: Editor
    @Binding var full: Bool

    var body: some View {
        VStack(spacing: 0) {
            Text("Player").font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).frame(height: 46).background(Theme.header)
            ZStack {
                Color.black
                PlayerLayer(player: editor.preview.player)
                if let edge = editor.preview.edge { PlayerLayer(player: edge).id(ObjectIdentifier(edge)) }
                TransformBox(editor: editor)
            }
            .aspectRatio(editor.project.ratio.size, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                if let problem = editor.preview.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").padding(8)
                        .background(.black.opacity(0.75), in: .rect(cornerRadius: 5)).padding(8)
                }
            }
            .padding(8)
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
                Timecode(preview: editor.preview, duration: editor.project.duration, rate: editor.project.rate)
                Spacer()
                Menu(editor.project.ratio.rawValue) {
                    Picker("Aspect ratio", selection: Binding(get: { editor.project.ratio }, set: { r in editor.edit { $0.ratio = r } })) {
                        ForEach(Ratio.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                .menuStyle(.button).menuIndicator(.hidden).fixedSize()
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
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .frame(height: 44)
    }
}

/// Its own view, so the playhead does not redraw the rest of the panel.
private struct Timecode: View {
    let preview: Preview
    let duration: Int
    let rate: FrameRate
    var body: some View {
        HStack(spacing: 6) {
            Text(timecode(preview.frame, rate)).foregroundStyle(Theme.accent)
            Text("/").foregroundStyle(Theme.dim)
            Text(timecode(duration, rate))
        }
        .monospacedDigit().fixedSize()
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

/// The white box around the selected clip: drag to move, drag a corner to scale. A clip with a move also shows where it ends.
private struct TransformBox: View {
    let editor: Editor
    @State private var origin: Clip?

    var body: some View {
        GeometryReader { area in
            let ratio = area.size.width / editor.project.ratio.size.width
            if let clip = editor.selected.map(editor.atPlayhead), clip.start <= editor.preview.frame, editor.preview.frame < clip.end,
               !editor.preview.isPlaying, let base = baseSize(of: clip, in: editor.project) {
                if clip.keys.isEmpty, let motion = clip.motion {
                    var end = clip
                    let _ = (end.scale, end.x, end.y, end.rotation) = (motion.scale, motion.x, motion.y, motion.rotation)
                    box(clip, end, base, area.size, ratio, name: "End") { change, clip in
                        guard var motion = clip.motion else { return }
                        change(&motion.x, &motion.y, &motion.scale)
                        clip.motion = motion
                    }
                }
                box(clip, clip, base, area.size, ratio, name: clip.motion == nil || !clip.keys.isEmpty ? nil : "Start") { change, clip in change(&clip.x, &clip.y, &clip.scale) }
                if !editor.free.isEmpty { ForEach(clip.effects.filter { $0.kind == .scribble }) { ScribbleRing(editor: editor, clip: clip, effect: $0, area: area.size) } }
            }
        }
        .coordinateSpace(.named("canvas"))
        .accessibilityHidden(true) // the inspector offers the same controls
    }

    private typealias Change = (inout Double, inout Double, inout Double) -> Void

    /// `shown` has the place to draw and drag, `write` hands the values of that place to a change of x, y and scale.
    private func box(_ clip: Clip, _ shown: Clip, _ base: CGSize, _ area: CGSize, _ ratio: Double, name: String?, write: @escaping (Change, inout Clip) -> Void) -> some View {
        let size = CGSize(width: base.width * shown.scale * ratio, height: base.height * shown.scale * ratio)
        let centre = CGPoint(x: area.width / 2 + shown.x * ratio, y: area.height / 2 - shown.y * ratio), isEnd = name == "End"
        return ZStack {
            Rectangle().strokeBorder(isEnd ? Theme.accent : .white, style: StrokeStyle(lineWidth: 1.5, dash: isEnd ? [6, 4] : [])).contentShape(.rect)
                .overlay(alignment: isEnd ? .topTrailing : .topLeading) {
                    if let name { Text(name).font(.system(size: 10, weight: .semibold)).foregroundStyle(.black).padding(.horizontal, 5).background(isEnd ? Theme.accent : .white) }
                }
                .gesture(DragGesture(coordinateSpace: .named("canvas"))
                    .onChanged { drag in
                        let from = begin(shown)
                        editor.updateSelection("position") { clip in
                            write({ x, y, _ in
                                x = (from.x + drag.translation.width / ratio).rounded()
                                y = (from.y - drag.translation.height / ratio).rounded()
                            }, &clip)
                        }
                    }
                    .onEnded { _ in origin = nil })
            // Nothing to hold on a locked track.
            ForEach(0..<(editor.free.isEmpty ? 0 : 4), id: \.self) { corner in
                Circle().fill(isEnd ? Theme.accent : .white).frame(width: 10, height: 10).padding(6).contentShape(.circle)
                    .gesture(DragGesture(coordinateSpace: .named("canvas"))
                        .onChanged { drag in
                            let from = begin(shown)
                            func distance(_ p: CGPoint) -> Double { hypot(p.x - centre.x, p.y - centre.y) }
                            let change = distance(drag.location) / max(distance(drag.startLocation), 1)
                            editor.updateSelection("scale") { clip in write({ _, _, scale in scale = min(max(from.scale * change, 0.01), 10) }, &clip) }
                        }
                        .onEnded { _ in origin = nil })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: [.topLeading, .topTrailing, .bottomLeading, .bottomTrailing][corner])
                    .padding(-11)
            }
        }
        .frame(width: max(size.width, 12), height: max(size.height, 12))
        .rotationEffect(.degrees(shown.rotation))
        .position(centre)
    }

    private func begin(_ clip: Clip) -> Clip {
        if origin?.id != clip.id { origin = clip }
        return origin!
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
            Circle().strokeBorder(Theme.accent, lineWidth: 3).background(Circle().fill(.black.opacity(0.25))).frame(width: 30, height: 30).contentShape(.circle)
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
