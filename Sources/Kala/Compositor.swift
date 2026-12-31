import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText

/// One clip as the compositor sees it: from a source track, or a still that is already drawn.
struct Layer: @unchecked Sendable {
    var clip: Clip
    var trackID: CMPersistentTrackID?
    var orientation = CGImagePropertyOrientation.up
    var still: CIImage?
    var color = ColorWork()
    var blend: Blend?
}

/// A transition into a layer. `under` holds the layer it comes from, or nothing when that one has no picture.
struct Blend {
    var kind: Transition.Kind
    var start, length: Int
    var under: [Layer]
}

final class Instruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let layers: [Layer]
    let rate: FrameRate
    let requiredSourceTrackIDs: [NSValue]?
    let enablePostProcessing = false
    /// Without this, export writes a still stretch as one long frame, and players can end the video early.
    let containsTweening = true
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    /// `base` is always required, so the compositor also runs where there is no source video.
    init(_ timeRange: CMTimeRange, layers: [Layer], rate: FrameRate, base: CMPersistentTrackID) {
        self.timeRange = timeRange
        self.layers = layers
        self.rate = rate
        requiredSourceTrackIDs = ([base] + layers.flatMap { [$0] + ($0.blend?.under ?? []) }.compactMap(\.trackID)).map { NSNumber(value: $0) }
    }
}

/// Draws every visual for preview, stills and export.
///
/// Core Image's own colour management is off: layers are blended as encoded Rec.709 values, as in a default Resolve
/// project, and every conversion is in `ColorWork`. So a Rec.709 clip keeps its code values.
final class Compositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    // Sources arrive as decoded. A format that is not listed here would be converted, colours included.
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_444YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
        ],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    // 10-bit out: the dark grades band in 8-bit.
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    let supportsWideColorSourceFrames = true
    let supportsHDRSourceFrames = true
    let canConformColorOfSourceFrames = true
    private let context = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAf, .workingColorSpace: NSNull()])

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            guard let instruction = request.videoCompositionInstruction as? Instruction,
                  let out = request.renderContext.newPixelBuffer()
            else { return request.finish(with: AVError(.unknown)) }
            let canvas = CGRect(origin: .zero, size: request.renderContext.size)
            var image = CIImage(color: .black).cropped(to: canvas)
            let rate = instruction.rate, now = rate.frame(request.compositionTime.seconds)
            func picture(_ layer: Layer) -> CIImage? {
                if layer.clip.adjustment { return Self.adjusted(layer, image, on: canvas, at: now, rate) }
                if let still = layer.still { return Self.draw(layer, still, on: canvas, at: now, rate) }
                // A source frame can be missing at a cut or in a damaged file. Skip that layer only.
                guard let frame = layer.trackID.flatMap(request.sourceFrame(byTrackID:)) else { return nil }
                func tag(_ key: CFString) -> String? { CVBufferCopyAttachment(frame, key, nil) as? String }
                if tag(kCVImageBufferYCbCrMatrixKey) == nil {
                    let matrix = CVPixelBufferGetHeight(frame) < 720 ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2
                    CVBufferSetAttachment(frame, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
                }
                var source = CIImage(cvPixelBuffer: frame, options: [.colorSpace: NSNull()])
                // DV and HDV store pixels that are not square.
                if let pixel = CVBufferCopyAttachment(frame, kCVImageBufferPixelAspectRatioKey, nil) as? [CFString: Double],
                   let across = pixel[kCVImageBufferPixelAspectRatioHorizontalSpacingKey], let down = pixel[kCVImageBufferPixelAspectRatioVerticalSpacingKey], across != down, down > 0 {
                    source = source.transformed(by: CGAffineTransform(scaleX: across / down, y: 1))
                }
                source = source.oriented(layer.orientation)
                return Self.draw(layer, source, on: canvas, at: now, rate, primaries: tag(kCVImageBufferColorPrimariesKey), transfer: tag(kCVImageBufferTransferFunctionKey))
            }
            for layer in instruction.layers {
                let shown = picture(layer)
                if let blend = layer.blend {
                    let part = (Double(now - blend.start) + 0.5) / Double(blend.length)
                    image = blend.kind.mix(blend.under.first.flatMap(picture), shown, min(max(part, 0), 1), on: canvas).composited(over: image)
                } else if let shown { image = shown.composited(over: image) }
            }
            context.render(image, to: out, bounds: canvas, colorSpace: nil)
            request.finish(withComposedVideoFrame: out)
        }
    }

    /// `frame` is the timeline frame. Only effects, moves, fades and text that appears word by word depend on it.
    static func draw(_ layer: Layer, _ source: CIImage, on canvas: CGRect, at frame: Int, _ rate: FrameRate, primaries: String? = nil, transfer: String? = nil) -> CIImage {
        let into = frame - layer.clip.start, clip = layer.clip.moved(at: into, rate), box = source.extent
        let words = clip.words(at: into, rate), lit = clip.spoken(at: into, rate)
        let source = words == nil && lit == nil ? source : clip.text?.image(words: words, lit: lit) ?? source
        let effects = clip.text == nil && !clip.effects.isEmpty ? EffectMoment(clip, frame: into, rate: rate) : nil
        // Effects and faces keep their places on the whole picture, so with them the cut comes after.
        let kept = clip.crop?.kept(of: box) ?? box, place = clip.place(of: kept, on: canvas, shrink: effects?.shrink ?? 1)
        var image = (effects?.drawn(source, place) ?? (clip.crop == nil ? source : source.cropped(to: kept)).put(place)).cropped(to: canvas)
        guard !image.extent.isEmpty else { return image }
        image = (clip.colorKeys.isEmpty ? layer.color : layer.color.with(clip.graded(at: into, rate))).apply(to: image, primaries: primaries, transfer: transfer)
        if let effects {
            image = effects.scribbled(image, box, place)
            if clip.crop != nil { image = image.masked(to: kept, place) }
            image = effects.flashed(image).cropped(to: canvas)
        }
        if clip.corners > 0, clip.text == nil, !clip.adjustment { image = image.rounded(clip.corners, kept, place) }
        return clip.opacity < 1 ? image.faded(clip.opacity) : image
    }

    /// The picture under an adjustment layer with its colour and effects. Where a shrunk picture leaves room it is black, as on a clip.
    static func adjusted(_ layer: Layer, _ under: CIImage, on canvas: CGRect, at frame: Int, _ rate: FrameRate) -> CIImage {
        let opacity = layer.clip.moved(at: frame - layer.clip.start, rate).opacity
        var solid = layer
        (solid.clip.opacity, solid.clip.fadeIn, solid.clip.fadeOut, solid.clip.motion, solid.clip.keys) = (1, 0, 0, nil, [])
        return draw(solid, under, on: canvas, at: frame, rate).composited(over: CIImage(color: .black).cropped(to: canvas)).faded(opacity)
    }
}

extension CGAffineTransform {
    /// Whether a rectangle stays one: no turn, or a quarter turn, whose cosine is not exactly 0.
    var level: Bool { abs(a * b) < 1e-9 }
}

extension CIImage {
    /// The picture on its place. When its sides are level, they stay as bright as the rest: resampling alone mixes them with the nothing outside.
    func put(_ place: CGAffineTransform) -> CIImage {
        guard place.level else { return transformed(by: place, highQualityDownsample: true) }
        return clampedToExtent().transformed(by: place, highQualityDownsample: true).cropped(to: extent.applying(place))
    }
}

extension CIImage {
    func faded(_ opacity: Double) -> CIImage {
        let filter = CIFilter.colorMatrix()
        filter.inputImage = self
        filter.aVector = CIVector(x: 0, y: 0, z: 0, w: opacity)
        return filter.outputImage ?? self
    }

    /// `box`, once `place` has moved it, with round corners.
    func rounded(_ corners: Double, _ box: CGRect, _ place: CGAffineTransform) -> CIImage {
        // Drawn on the canvas when the sides are level, so a small picture gets a sharp edge too.
        let area = place.level ? box.applying(place) : box, shape = CIFilter.roundedRectangleGenerator(), filter = CIFilter.sourceInCompositing()
        (shape.extent, shape.radius, shape.color) = (area, Float(min(corners, 1) * min(area.width, area.height) / 2), .white)
        filter.inputImage = self
        filter.backgroundImage = place.level ? shape.outputImage : shape.outputImage?.transformed(by: place, highQualityDownsample: true)
        return filter.outputImage ?? self
    }

    /// Only what lies in `box` once `place` has moved it.
    func masked(to box: CGRect, _ place: CGAffineTransform) -> CIImage {
        if place.level { return cropped(to: box.applying(place)) }
        let filter = CIFilter.sourceInCompositing()
        filter.inputImage = self
        filter.backgroundImage = CIImage(color: .white).cropped(to: box).transformed(by: place)
        return filter.outputImage ?? self
    }
}

extension Clip {
    /// The scale that shows a whole picture on the canvas. One that misses the shape of the canvas by a pixel or two,
    /// such as 854x480 on 16:9, fills it: a dark line would run along its edge.
    static func fit(_ size: CGSize, in canvas: CGSize) -> Double {
        let across = canvas.width / size.width, down = canvas.height / size.height, small = min(across, down), large = max(across, down)
        return large < small * 1.002 ? large : small
    }

    /// Moves a picture with the extent `box` to its place on the canvas, without the zoom of effects.
    func place(of box: CGRect, on canvas: CGRect, shrink: Double) -> CGAffineTransform {
        let scale = (text == nil ? Self.fit(box.size, in: canvas.size) : 1) * scale * shrink
        return CGAffineTransform(translationX: -box.midX, y: -box.midY)
            .concatenating(CGAffineTransform(scaleX: mirrored ? -scale : scale, y: scale))
            .concatenating(CGAffineTransform(rotationAngle: -rotation * .pi / 180))
            .concatenating(CGAffineTransform(translationX: canvas.midX + x, y: canvas.midY + y))
    }
}
