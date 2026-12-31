import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import simd
import Vision

extension Effect.Kind {
    var name: String {
        switch self {
        case .punchIn: "Punch In"
        case .slowZoom: "Slow Zoom"
        case .stretch: "Stretch"
        case .shrink: "Shrink"
        case .shake: "Shake"
        case .pixelate: "Pixelate"
        case .flash: "Flash"
        case .chromaKey: "Green Screen"
        case .cutout: "Cut Out Person"
        case .scribble: "Scribble"
        }
    }
    /// Whether the effect has a point it aims at.
    var aims: Bool { [.punchIn, .slowZoom, .stretch, .pixelate].contains(self) }
}

/// The picture changes of a clip's effects at one frame. It depends only on the clip and the frame since the clip's start,
/// so preview, stills and export are the same.
///
/// Order: green screen, pixelate and a scribble under the grade work on the source picture, zooms, stretch, shake and shrink are
/// part of its placement, then comes the colour work, a scribble over the grade, and flash is last so it is white under any grade.
struct EffectMoment {
    /// The part of the picture that fills its place, 0 to 1 from the top left.
    private(set) var window = CGRect(x: 0, y: 0, width: 1, height: 1)
    private(set) var shrink = 1.0
    private(set) var flash = 0.0
    private let source: [Effect]
    /// Each with its place among the scribbles of the clip.
    private let scribbles: [(offset: Int, element: Effect)]
    private let time, seconds, step: Double

    init(_ clip: Clip, frame: Int, rate: FrameRate) {
        let effects = clip.effects, duration = clip.duration
        let time = Double(frame) / rate.fps, progress = Self.progress(frame, duration)
        (self.time, seconds, step) = (time, clip.seconds(at: frame, rate), clip.speed / rate.fps)
        scribbles = Array(effects.filter { $0.kind == .scribble }.enumerated())
        source = effects.filter { [.chromaKey, .cutout, .pixelate].contains($0.kind) }
        var zoom = SIMD2(1.0, 1.0), centre = SIMD2(0.5, 0.5), shift = SIMD2(0.0, 0.0)
        for e in effects {
            let time = e.held?.time ?? time, progress = e.held?.progress ?? progress
            switch e.kind {
            case .punchIn:
                zoom *= 1 + e.amount * 2 * Self.ease(time / Self.snap)
                centre = [e.x, e.y]
            case .slowZoom:
                zoom *= 1 + e.amount * 0.4 * progress
                centre = [e.x, e.y]
            case .stretch:
                zoom.x *= 1 + e.amount * Self.ease(time / Self.snap)
                centre.x = e.x
            case .shake:
                // Out of step waves look random and are the same on every run.
                let size = 0.05 * e.amount, t = time * 2 * .pi
                zoom *= 1 + 2 * size
                let across = 0.6 * sin(t * 7.3) + 0.4 * sin(t * 11.9 + 1), down = 0.6 * sin(t * 8.7 + 2) + 0.4 * sin(t * 13.1 + 4)
                shift.x += size * across
                shift.y += size * down
            case .shrink: shrink *= 1 - 0.8 * e.amount * Self.ease(progress)
            case .flash where time >= 0: flash = max(flash, e.amount * max(0, 1 - time / 0.35))
            case .flash, .pixelate, .chromaKey, .cutout, .scribble: break
            }
        }
        let size = 1 / zoom, corner = simd_clamp(centre - size / 2 + shift * size, .zero, 1 - size)
        window = CGRect(x: corner.x, y: corner.y, width: size.x, height: size.y)
    }

    /// A transition shows a clip before its start. Nothing has begun there.
    static func progress(_ frame: Int, _ duration: Int) -> Double { duration > 1 ? max(0, Double(frame) / Double(duration - 1)) : 1 }

    /// Five frames at 30 fps.
    private static let snap = 5.0 / 30
    private static func ease(_ t: Double) -> Double { 1 - pow(1 - min(max(t, 0), 1), 3) }

    /// The source with green screen and pixelate, in its own size and place.
    private func prepared(_ image: CIImage) -> CIImage {
        let ready = source.reduce(image) { $1.kind == .chromaKey ? $1.keyed($0) : $1.kind == .cutout ? $1.cutOut($0) : $1.pixelated($0) }
        return draw(under: true, on: ready, image.extent, .identity).cropped(to: image.extent)
    }

    /// The scribbles over the grade, on the picture that `place` has put on the canvas.
    func scribbled(_ image: CIImage, _ box: CGRect, _ place: CGAffineTransform) -> CIImage {
        draw(under: false, on: image, box, zoom(box).concatenating(place))
    }

    private func draw(under: Bool, on image: CIImage, _ box: CGRect, _ transform: CGAffineTransform) -> CIImage {
        scribbles.filter { $0.element.underGrade == under }.reduce(image) {
            $1.element.scribble(at: seconds, step: step, since: $1.element.held?.time ?? max(time, 0), offset: $1.offset, in: box, transform)?.composited(over: $0) ?? $0
        }
    }

    /// Moves a point of the source to where the zoom shows it, still inside `box`.
    func zoom(_ box: CGRect) -> CGAffineTransform {
        let part = CGRect(x: box.minX + window.minX * box.width, y: box.maxY - window.maxY * box.height,
                          width: window.width * box.width, height: window.height * box.height)
        return CGAffineTransform(translationX: -part.midX, y: -part.midY)
            .concatenating(CGAffineTransform(scaleX: box.width / part.width, y: box.height / part.height))
            .concatenating(CGAffineTransform(translationX: box.midX, y: box.midY))
    }

    /// The picture on the canvas. `place` moves the source to its place, without effects.
    func drawn(_ source: CIImage, _ place: CGAffineTransform) -> CIImage {
        let box = source.extent, image = prepared(source)
        guard window != CGRect(x: 0, y: 0, width: 1, height: 1) else { return image.put(place) }
        let zoomed = image.clampedToExtent().transformed(by: zoom(box).concatenating(place), highQualityDownsample: true)
        // The zoom stays inside the place of the picture, which is a plain rectangle unless the clip is turned.
        return zoomed.masked(to: box, place)
    }

    func flashed(_ image: CIImage) -> CIImage {
        guard flash > 0 else { return image }
        let filter = CIFilter.colorMatrix(), keep = 1 - flash
        filter.inputImage = image
        (filter.rVector, filter.gVector, filter.bVector) = (CIVector(x: keep, y: 0, z: 0), CIVector(x: 0, y: keep, z: 0), CIVector(x: 0, y: 0, z: keep))
        filter.biasVector = CIVector(x: flash, y: flash, z: flash, w: 0)
        return filter.outputImage ?? image
    }
}

extension Effect {
    fileprivate func pixelated(_ image: CIImage) -> CIImage {
        let box = image.extent, w = min(size, 1) * box.width, h = min(size, 1) * box.height
        let area = CGRect(x: min(max(box.minX + x * box.width - w / 2, box.minX), box.maxX - w),
                          y: min(max(box.maxY - y * box.height - h / 2, box.minY), box.maxY - h), width: w, height: h)
        guard w > 0 else { return image }
        // Averaged blocks: CIPixellate takes one source pixel per block, which flickers in motion.
        let block = max(2, box.width * (0.008 + 0.07 * amount)), corner = CGAffineTransform(translationX: -area.minX, y: -area.minY)
        return image.clampedToExtent()
            .transformed(by: corner.concatenating(CGAffineTransform(scaleX: 1 / block, y: 1 / block)), highQualityDownsample: true)
            .samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: block, y: block).concatenating(corner.inverted()))
            .cropped(to: area).composited(over: image)
    }

    /// Only the people of the picture. Every frame is looked at on its own, so preview, stills and export are the same.
    func cutOut(_ image: CIImage) -> CIImage {
        let box = image.extent, find = CIFilter.personSegmentation()
        (find.inputImage, find.qualityLevel) = (image.transformed(by: CGAffineTransform(translationX: -box.minX, y: -box.minY)), 1)
        guard let mask = find.outputImage, mask.extent.width > 0, !mask.extent.isInfinite else { return image }
        let size = CGAffineTransform(translationX: -mask.extent.minX, y: -mask.extent.minY)
            .concatenating(CGAffineTransform(scaleX: box.width / mask.extent.width, y: box.height / mask.extent.height)).concatenating(CGAffineTransform(translationX: box.minX, y: box.minY))
        // More strength takes more of the soft edge away.
        let edge = CIFilter.colorMatrix(), clamp = CIFilter.colorClamp(), from = 0.1 + amount * 0.6, slope = 1 / 0.2
        edge.inputImage = mask.transformed(by: size).cropped(to: box)
        (edge.rVector, edge.gVector, edge.bVector) = (CIVector(x: slope, y: 0, z: 0), CIVector(x: slope, y: 0, z: 0), CIVector(x: slope, y: 0, z: 0))
        edge.biasVector = CIVector(x: -from * slope, y: -from * slope, z: -from * slope, w: 0)
        clamp.inputImage = edge.outputImage
        let blend = CIFilter.blendWithRedMask()
        (blend.inputImage, blend.backgroundImage, blend.maskImage) = (image, CIImage(color: .clear).cropped(to: box), clamp.outputImage)
        return blend.outputImage ?? image
    }

    /// What leans towards the key colour fades out, and what stays loses its tint of it.
    func keyed(_ image: CIImage) -> CIImage {
        let v = UInt32(color.drop { $0 == "#" }, radix: 16) ?? 0x00FF00
        let r = Double(v >> 16 & 255) / 255, g = Double(v >> 8 & 255) / 255, b = Double(v & 255) / 255
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b, key = SIMD2((b - y) / 1.8556, (r - y) / 1.5748), strength = simd_length(key)
        // A grey key colour has no direction, so it removes nothing.
        guard strength > 0.02 else { return image }
        let high = 0.8 - 0.7 * amount
        let values = SIMD4(Float(key.x / strength), Float(key.y / strength), Float(high * 0.35 * strength), Float(high * strength))
        return (try? KeyKernel.apply(withExtent: image.extent, inputs: [image], arguments: ["values": withUnsafeBytes(of: values) { Data($0) }])) ?? image
    }
}

/// The green screen on the GPU, in float: CIColorCube would round every colour to 8 bits.
private final class KeyKernel: CIImageProcessorKernel {
    private static let pipeline = Result {
        guard let device = ColorKernel.device else { throw EngineError("This Mac has no Metal device.") }
        return try device.makeComputePipelineState(function: device.makeLibrary(source: source, options: nil).makeFunction(name: "key")!)
    }

    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [any CIImageProcessorInput]?, arguments: [String: Any]?, output: any CIImageProcessorOutput) throws {
        let pipeline = try pipeline.get()
        guard let input = inputs?.first, let from = input.metalTexture, let to = output.metalTexture,
              let values = arguments?["values"] as? Data, let encoder = output.metalCommandBuffer?.makeComputeCommandEncoder()
        else { throw EngineError("The green screen could not be drawn.") }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(from, index: 0)
        encoder.setTexture(to, index: 1)
        values.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        var shift = SIMD2(Int32(output.region.minX - input.region.minX), Int32(input.region.maxY - output.region.maxY))
        encoder.setBytes(&shift, length: 8, index: 1)
        encoder.dispatchThreads(MTLSize(width: to.width, height: to.height, depth: 1), threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 8, depth: 1))
        encoder.endEncoding()
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    // key: direction of the key colour in Cb and Cr, then where it starts to fade and where it is gone.
    kernel void key(texture2d<float, access::read> from [[texture(0)]], texture2d<float, access::write> to [[texture(1)]],
                    constant float4 &key [[buffer(0)]], constant int2 &shift [[buffer(1)]], uint2 at [[thread_position_in_grid]]) {
        float4 pixel = from.read(uint2(int2(at) + shift));
        if (pixel.a <= 0) { to.write(float4(0), at); return; }
        float3 c = pixel.rgb / pixel.a;
        float y = dot(c, float3(0.2126, 0.7152, 0.0722));
        float2 k = float2((c.b - y) / 1.8556, (c.r - y) / 1.5748);
        float lean = dot(k, key.xy) - abs(dot(k, float2(-key.y, key.x)));
        if (lean > 0) {
            k -= key.xy * lean;
            c.b = y + k.x * 1.8556;
            c.r = y + k.y * 1.5748;
            c.g = (y - 0.2126 * c.r - 0.0722 * c.b) / 0.7152;
        }
        float alpha = pixel.a * (1 - smoothstep(key.z, key.w, lean));
        to.write(float4(c * alpha, alpha), at);
    }
    """
}

/// Finds a face, so a zoom can aim at it.
enum FaceFinder {
    /// The centre of the largest face, 0 to 1 from the top left of the source picture. nil when there is none.
    static func centre(in media: Media, at seconds: Double) async throws -> CGPoint? {
        guard media.kind != .audio, FileManager.default.isReadableFile(atPath: media.url.path) else { throw AgentError("\(media.name) cannot be read.") }
        let request = DetectFaceRectanglesRequest(), faces: [FaceObservation]
        if media.kind == .image {
            faces = try await request.perform(on: media.url)
        } else {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: media.url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1920, height: 1920)
            (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
            faces = try await request.perform(on: generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60000)).image)
        }
        return faces.map { $0.boundingBox.cgRect }.max { $0.width * $0.height < $1.width * $1.height }.map { CGPoint(x: $0.midX, y: 1 - $0.midY) }
    }

    /// The face on the frame `clip` shows at timeline frame `frame`, or at its start when that is outside the clip.
    static func centre(of clip: Clip, in project: Project, at frame: Int) async throws -> CGPoint? {
        guard let media = project.media(clip.mediaID) else { return nil }
        let into = clip.start <= frame && frame < clip.end ? frame - clip.start : 0
        return try await centre(in: media, at: clip.seconds(at: into, project.rate))
    }
}
