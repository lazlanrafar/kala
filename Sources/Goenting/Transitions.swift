import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

extension Transition.Kind {
    var name: String {
        switch self {
        case .dissolve: "Dissolve"
        case .black: "Fade to Black"
        case .white: "Fade to White"
        case .wipe: "Wipe"
        case .slide: "Slide"
        case .push: "Push"
        case .whip: "Whip Pan"
        case .zoom: "Zoom"
        case .blur: "Blur"
        }
    }

    /// One moment of the transition, `part` 0 to 1. Both pictures are on the canvas already, and nil draws nothing.
    func mix(_ from: CIImage?, _ to: CIImage?, _ part: Double, on canvas: CGRect) -> CIImage {
        let clear = CIImage(color: .clear).cropped(to: canvas)
        let a = from?.composited(over: clear) ?? clear, b = to?.composited(over: clear) ?? clear
        let eased = part * part * (3 - 2 * part)
        func dissolve(_ a: CIImage, _ b: CIImage, _ time: Double) -> CIImage {
            let filter = CIFilter.dissolveTransition()
            (filter.inputImage, filter.targetImage, filter.time) = (a, b, Float(time))
            return filter.outputImage ?? b
        }
        /// Towards black or white, without filling what is empty.
        func faded(_ image: CIImage, _ keep: Double, white: Bool) -> CIImage {
            let filter = CIFilter.colorMatrix(), add = white ? 1 - keep : 0
            filter.inputImage = image
            (filter.rVector, filter.gVector, filter.bVector) = (CIVector(x: keep, y: 0, z: 0), CIVector(x: 0, y: keep, z: 0), CIVector(x: 0, y: 0, z: keep))
            filter.biasVector = CIVector(x: add, y: add, z: add, w: 0)
            return filter.outputImage ?? image
        }
        func pushed(_ way: Double) -> CIImage {
            b.transformed(by: CGAffineTransform(translationX: canvas.width * (1 - way), y: 0)).composited(over: a.transformed(by: CGAffineTransform(translationX: -canvas.width * way, y: 0)))
        }
        let image: CIImage = switch self {
        case .dissolve: dissolve(a, b, part)
        case .black, .white: part < 0.5 ? faded(a, 1 - 2 * part, white: self == .white) : faded(b, 2 * part - 1, white: self == .white)
        // The part of the new picture that is in, beside what is left of the old one.
        case .wipe: b.cropped(to: CGRect(x: canvas.minX, y: canvas.minY, width: canvas.width * eased, height: canvas.height))
            .composited(over: a.cropped(to: CGRect(x: canvas.minX + canvas.width * eased, y: canvas.minY, width: canvas.width * (1 - eased), height: canvas.height)))
        case .slide: b.transformed(by: CGAffineTransform(translationX: canvas.width * (1 - eased), y: 0)).composited(over: a)
        case .push: pushed(eased)
        case .whip: {
            let blur = CIFilter.motionBlur()
            // Strongest in the middle, where the pictures move fastest.
            (blur.inputImage, blur.radius, blur.angle) = (pushed(eased).clampedToExtent(), Float(canvas.width * 0.05 * sin(part * .pi)), 0)
            return blur.outputImage ?? b
        }()
        case .zoom: {
            let scale = 1 + 0.8 * eased
            let grown = a.transformed(by: CGAffineTransform(translationX: -canvas.midX, y: -canvas.midY).concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: canvas.midX, y: canvas.midY)), highQualityDownsample: true).cropped(to: canvas)
            return dissolve(grown, b, eased)
        }()
        case .blur: {
            let blur = CIFilter.gaussianBlur()
            (blur.inputImage, blur.radius) = (dissolve(a, b, eased).clampedToExtent(), Float(canvas.width * 0.025 * sin(part * .pi)))
            return blur.outputImage ?? b
        }()
        }
        return image.cropped(to: canvas)
    }
}

extension Editor {
    /// The starts of the selected clips that touch a clip before them. Without a selection the cut nearest to the playhead on the main track.
    func transitionPlaces(near frame: Int) -> Set<UUID> {
        func open(_ track: Track, _ c: Int) -> Bool {
            track.kind == .video && !track.locked && c > 0 && track.clips[c - 1].end == track.clips[c].start && !track.clips[c].adjustment && !track.clips[c - 1].adjustment
        }
        if !selection.isEmpty {
            return Set(project.tracks.flatMap { track in track.clips.indices.filter { selection.contains(track.clips[$0].id) && open(track, $0) }.map { track.clips[$0].id } })
        }
        let main = project.tracks[project.mainIndex]
        return Set([main.clips.indices.filter { open(main, $0) }.min { abs(main.clips[$0].start - frame) < abs(main.clips[$1].start - frame) }.map { main.clips[$0].id }].compactMap { $0 })
    }

    func setTransition(_ transition: Transition?, on ids: Set<UUID>, key: String? = nil) {
        edit(key) { p in ids.forEach { p.update($0) { $0.transition = transition } } }
    }
}

struct TransitionsPanel: View {
    let editor: Editor

    var body: some View {
        // While playing the nearest cut changes all the time, and only the next click needs it.
        let places = !editor.selection.isEmpty ? editor.transitionPlaces(near: 0) : editor.preview.isPlaying ? [] : editor.transitionPlaces(near: editor.preview.frame)
        let clips = editor.project.tracks.flatMap(\.clips).filter { places.contains($0.id) }, current = clips.first?.transition
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(hint(clips)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                if let current {
                    ValueRow("Duration", Binding(get: { current.seconds }, set: { seconds in
                        editor.edit("transition-length") { p in places.forEach { p.update($0) { $0.transition?.seconds = seconds } } }
                    }), 0.1...3, reset: 0.5, units: Units(digits: 2), unit: "s")
                    Toggle("Cross over the sound too", isOn: Binding(get: { current.sound }, set: { on in editor.edit { p in places.forEach { p.update($0) { $0.transition?.sound = on } } } }))
                        .toggleStyle(.checkbox).help("Plays a little of each file past the cut. A word that was cut out can come back.")
                    HStack {
                        Button("Remove") { editor.setTransition(nil, on: places) }
                        Button("Use on all cuts of the main track") {
                            let main = editor.project.tracks[editor.project.mainIndex]
                            editor.setTransition(current, on: Set(main.clips.dropFirst().filter { !$0.adjustment }.map(\.id)))
                        }
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 132), spacing: 12)], alignment: .leading, spacing: 14) {
                    ForEach(Transition.Kind.allCases, id: \.self) { kind in
                        Button { editor.setTransition(Transition(kind: kind, seconds: current?.seconds ?? 0.5, sound: current?.sound ?? false), on: places.isEmpty ? editor.transitionPlaces(near: editor.preview.frame) : places) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Theme.control.aspectRatio(16 / 9, contentMode: .fit)
                                    .overlay { if let image = TransitionSample.images[kind] { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                                    .clipShape(.rect(cornerRadius: 5))
                                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(current?.kind == kind ? Theme.accent : .clear, lineWidth: 2) }
                                Text(kind.name).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityLabel(kind.name).accessibilityAddTraits(current?.kind == kind ? .isSelected : [])
                    }
                }
                .disabled(clips.isEmpty && !editor.preview.isPlaying).opacity(clips.isEmpty && !editor.preview.isPlaying ? 0.5 : 1)
                Text("A transition covers half its time before the cut and half after it, and at most half of each clip. Clips keep their place. Where a file has no more frames, its first or last frame is held.")
                    .font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
    }

    private func hint(_ clips: [Clip]) -> String {
        if clips.count > 1 { return "\(clips.count) cuts, at the starts of the selected clips" }
        if let clip = clips.first { return "Cut at \(timecode(clip.start, editor.project.rate))" }
        if editor.preview.isPlaying { return "Pause at a cut to choose its transition" }
        return editor.selection.isEmpty ? "Put two clips next to each other on the main track first" : "Select a clip that starts right where another one ends"
    }
}

/// The card pictures: the middle of the real transition between two plain scenes.
@MainActor
private enum TransitionSample {
    static let images: [Transition.Kind: CGImage] = {
        let canvas = CGRect(x: 0, y: 0, width: 256, height: 144), context = CIContext(options: [.workingColorSpace: NSNull()])
        func scene(_ back: CIColor, _ front: CIColor, _ box: CGRect) -> CIImage { CIImage(color: front).cropped(to: box).composited(over: CIImage(color: back).cropped(to: canvas)) }
        let a = scene(CIColor(red: 0.85, green: 0.5, blue: 0.25), CIColor(red: 0.98, green: 0.85, blue: 0.6), CGRect(x: 40, y: 34, width: 76, height: 76))
        let b = scene(CIColor(red: 0.1, green: 0.32, blue: 0.4), CIColor(red: 0.4, green: 0.75, blue: 0.8), CGRect(x: 140, y: 34, width: 76, height: 76))
        return Dictionary(uniqueKeysWithValues: Transition.Kind.allCases.compactMap { kind in
            let part = [.black: 0.3, .white: 0.3, .whip: 0.35][kind] ?? 0.5
            return context.createCGImage(kind.mix(a, b, part, on: canvas).composited(over: CIImage(color: .black)), from: canvas).map { (kind, $0) }
        })
    }()
}
