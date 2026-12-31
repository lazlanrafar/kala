import AVFoundation
import os
import VideoToolbox

/// The moments of a file that slow motion shows, in seconds. They depend on where a clip starts, so a trim can ask for others.
struct Moments: Hashable, Sendable {
    /// Between one shown picture and the next.
    var step: Double
    /// Where they stand, as a share of `step`. nil when the frames of the file fall on them already: then each gap is only divided evenly.
    var shift: Double?

    /// A new frame this close to a real one is left out, and the real one shows. The composition asks for each moment 1 ms late, so this must stay under that.
    private static let near = 0.0005

    /// The times of the new frames between two real ones.
    func times(from a: Double, to b: Double) -> [Double] {
        guard let shift else {
            let parts = max(1, Int(((b - a) / step).rounded()))
            return (1..<parts).map { a + (b - a) * Double($0) / Double(parts) }
        }
        let first = Int(((a + Self.near) / step - shift).rounded(.up)), last = Int(((b - Self.near) / step - shift).rounded(.down))
        return first > last ? [] : (first...last).map { (Double($0) + shift) * step }
    }
}

extension Project {
    /// Where new frames would make this clip smoother. nil when it has a frame of its own for each one of the project, or cannot get any.
    func moments(_ clip: Clip, _ media: Media) -> Moments? {
        guard media.kind == .video, !clip.audioOnly, !clip.frozen, BetweenStep.supported, let fps = media.fps, fps * BetweenStep.longest > 1 else { return nil }
        // Shown for each real one. 29.97 in 30 repeats one frame in half a minute, which nobody sees.
        let need = rate.fps / (fps * clip.speed)
        guard need > 1.02 else { return nil }
        // More than 12 for each real one would need too much memory at 4K. Then each new one stays for two or three.
        let each = (need / 12).rounded(.up), step = clip.speed * each / rate.fps, parts = need / each
        if abs(parts - parts.rounded()) < 0.003 * parts { return Moments(step: step) }
        let shift = (Double(clip.sourceIn) / (clip.speed * each) * 1000).rounded() / 1000
        return Moments(step: step, shift: shift - shift.rounded(.down))
    }
}

/// Puts new frames between those of the source, made by VideoToolbox. The real ones pass through as they are.
final class BetweenStep: PictureStep {
    static let supported = VTFrameRateConversionConfiguration.isSupported
    /// Seconds between two frames that are still one movement. A longer gap is a pause in the recording, and the last frame stays.
    static let longest = 0.15
    /// New frames made at a time. In half floats each takes 66 MB at 4K.
    private static let batch = 3

    /// Pairs of frames after which the processor forgets the ones before. It starts from the last movement to be faster, but on plain pictures its error grows with each pair, to more than a pixel.
    private static let fresh = 8

    private let moments: Moments, stopped: () -> Bool
    private var last: PictureFrame?, lastRGB: CVPixelBuffer?
    /// Since the last start from nothing.
    private var pairs = 0
    private var processor: VTFrameProcessor?
    private var colours: Colours?

    init(_ moments: Moments, stopped: @escaping () -> Bool = { false }) { (self.moments, self.stopped) = (moments, stopped) }
    deinit { processor?.endSession() }

    func add(_ frame: PictureFrame) throws -> [PictureFrame] {
        defer { last = frame }
        guard let last else { return [frame] }
        let (a, b) = (last.at.seconds, frame.at.seconds), times = b - a > Self.longest ? [] : moments.times(from: a, to: b)
        // Some files hold each frame twice. The second is no new moment, so nothing moves between them.
        guard !times.isEmpty, !Self.same(last.image, frame.image) else {
            (lastRGB, pairs) = (nil, 0)
            return [frame]
        }
        let colours = try open(frame.image), from = try lastRGB ?? colours.rgb(last.image), to = try colours.rgb(frame.image)
        var result: [PictureFrame] = []
        for start in stride(from: 0, to: times.count, by: Self.batch) {
            if stopped() { throw CancellationError() }
            let part = times[start..<min(start + Self.batch, times.count)], new = try part.map { _ in try colours.empty() }
            func item(_ image: CVPixelBuffer, _ at: Double) throws -> VTFrameProcessorFrame {
                guard let item = VTFrameProcessorFrame(buffer: image, presentationTimeStamp: CMTime(seconds: at, preferredTimescale: 90000)) else { throw EngineError("New frames could not be made.") }
                return item
            }
            guard let work = VTFrameRateConversionParameters(sourceFrame: try item(from, a), nextFrame: try item(to, b), opticalFlow: nil, interpolationPhase: part.map { Float(($0 - a) / (b - a)) },
                                                             submissionMode: start > 0 ? .sequentialReferencesUnchanged : pairs % Self.fresh == 0 ? .random : .sequential,
                                                             destinationFrames: try zip(new, part).map { try item($0, $1) }) else { throw EngineError("New frames could not be made.") }
            let done = DispatchSemaphore(value: 0), problem = OSAllocatedUnfairLock<(any Error)?>(uncheckedState: nil)
            processor?.process(parameters: work) { _, error in
                problem.withLockUnchecked { $0 = error }
                done.signal()
            }
            done.wait()
            if let error = problem.withLockUnchecked({ $0 }) { throw error }
            for (image, at) in zip(new, part) { result.append(PictureFrame(image: try colours.video(image, like: last.image), at: CMTime(value: CMTimeValue((at * 90000).rounded()), timescale: 90000))) }
        }
        (lastRGB, pairs) = (to, pairs + 1)
        return result + [frame]
    }

    func finish() throws -> [PictureFrame] {
        (last, lastRGB, pairs) = (nil, nil, 0)
        return []
    }

    /// Starts the processor at the first gap, when the size is known.
    private func open(_ image: CVPixelBuffer) throws -> Colours {
        if let colours { return colours }
        let (width, height) = (CVPixelBufferGetWidth(image), CVPixelBufferGetHeight(image)), processor = VTFrameProcessor()
        guard let configuration = VTFrameRateConversionConfiguration(frameWidth: width, frameHeight: height, usePrecomputedFlow: false, qualityPrioritization: .quality, revision: VTFrameRateConversionConfiguration.defaultRevision)
        else { throw EngineError("macOS cannot make new frames for a picture of \(width) x \(height).") }
        // The first time for a size, macOS prepares its model for some seconds, and nothing can stop that. A cancel leaves it behind.
        let done = DispatchSemaphore(value: 0), problem = OSAllocatedUnfairLock<(any Error)?>(uncheckedState: nil)
        DispatchQueue.global(qos: .userInitiated).async {
            do { try processor.startSession(configuration: configuration) } catch { problem.withLockUnchecked { $0 = error } }
            done.signal()
        }
        while done.wait(timeout: .now() + 0.1) == .timedOut { if stopped() { throw CancellationError() } }
        if let error = problem.withLockUnchecked({ $0 }) { throw error }
        self.processor = processor
        let new = try Colours(width, height)
        colours = new
        return new
    }

    private static func same(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(a, .readOnly)
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(a, .readOnly)
            CVPixelBufferUnlockBaseAddress(b, .readOnly)
        }
        guard let one = CVPixelBufferGetBaseAddressOfPlane(a, 0), let two = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { return false }
        let (rowA, rowB) = (CVPixelBufferGetBytesPerRowOfPlane(a, 0), CVPixelBufferGetBytesPerRowOfPlane(b, 0)), width = CVPixelBufferGetWidth(a) * 2
        return (0..<CVPixelBufferGetHeight(a)).allSatisfy { memcmp(one + $0 * rowA, two + $0 * rowB, width) == 0 }
    }
}

/// Between the video format of the files and the half float RGB of the processor. VideoToolbox can convert too, but cuts off what is above white, and blurs colour at edges.
/// Always the numbers of Rec. 709, whatever the file is: the way back undoes them, so log and HLG come out as they went in.
final class Colours {
    private static let pipelines = Result {
        guard let device = ColorKernel.device, let queue = device.makeCommandQueue() else { throw EngineError("This Mac has no Metal device.") }
        let library = try device.makeLibrary(source: source, options: nil)
        return (device: device, queue: queue, rgb: try device.makeComputePipelineState(function: library.makeFunction(name: "rgb")!), video: try device.makeComputePipelineState(function: library.makeFunction(name: "video")!))
    }
    private let half, ten: CVPixelBufferPool

    init(_ width: Int, _ height: Int) throws {
        func pool(_ format: OSType) throws -> CVPixelBufferPool {
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pool)
            guard let pool else { throw EngineError("There is not enough memory for new frames.") }
            return pool
        }
        (half, ten) = (try pool(kCVPixelFormatType_64RGBAHalf), try pool(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange))
    }

    func empty() throws -> CVPixelBuffer { try new(half) }

    func rgb(_ image: CVPixelBuffer) throws -> CVPixelBuffer {
        let result = try new(half)
        try run(\.rgb, image, result)
        return result
    }

    /// With the tags of `original`.
    func video(_ image: CVPixelBuffer, like original: CVPixelBuffer) throws -> CVPixelBuffer {
        let result = try new(ten)
        CVBufferPropagateAttachments(original, result)
        try run(\.video, result, image)
        return result
    }

    private func new(_ pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        var image: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &image)
        guard let image else { throw EngineError("There is not enough memory for new frames.") }
        return image
    }

    private func run(_ step: KeyPath<(device: any MTLDevice, queue: any MTLCommandQueue, rgb: any MTLComputePipelineState, video: any MTLComputePipelineState), any MTLComputePipelineState>, _ ten: CVPixelBuffer, _ half: CVPixelBuffer) throws {
        let tools = try Self.pipelines.get(), pipeline = tools[keyPath: step]
        func texture(_ image: CVPixelBuffer, _ format: MTLPixelFormat, _ plane: Int, _ part: Int) -> (any MTLTexture)? {
            guard let surface = CVPixelBufferGetIOSurface(image)?.takeUnretainedValue() else { return nil }
            let look = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: (CVPixelBufferGetWidth(image) + part - 1) / part, height: (CVPixelBufferGetHeight(image) + part - 1) / part, mipmapped: false)
            look.usage = [.shaderRead, .shaderWrite]
            return tools.device.makeTexture(descriptor: look, iosurface: surface, plane: plane)
        }
        guard let light = texture(ten, .r16Unorm, 0, 1), let tint = texture(ten, .rg16Unorm, 1, 2), let colour = texture(half, .rgba16Float, 0, 1),
              let commands = tools.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw EngineError("The colours could not be converted.") }
        encoder.setComputePipelineState(pipeline)
        encoder.setTextures([light, tint, colour], range: 0..<3)
        encoder.dispatchThreads(MTLSize(width: tint.width, height: tint.height, depth: 1), threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 8, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
    }

    // One run for each point of colour, which covers four of light. Ten bits stand at the top of sixteen.
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    constant float unit = 65535.0 / 64;

    kernel void rgb(texture2d<float, access::read> light [[texture(0)]], texture2d<float, access::read> tint [[texture(1)]],
                    texture2d<float, access::write> colour [[texture(2)]], uint2 at [[thread_position_in_grid]]) {
        float2 c = (tint.read(at).rg * unit - 512) / 896;
        for (uint i = 0; i < 4; i++) {
            uint2 p = at * 2 + uint2(i & 1, i >> 1);
            if (p.x >= light.get_width() || p.y >= light.get_height()) continue;
            float y = (light.read(p).r * unit - 64) / 876, r = y + 1.5748 * c.y, b = y + 1.8556 * c.x;
            colour.write(float4(r, (y - 0.2126 * r - 0.0722 * b) / 0.7152, b, 1), p);
        }
    }

    kernel void video(texture2d<float, access::write> light [[texture(0)]], texture2d<float, access::write> tint [[texture(1)]],
                      texture2d<float, access::read> colour [[texture(2)]], uint2 at [[thread_position_in_grid]]) {
        float2 c = 0;
        for (uint i = 0; i < 4; i++) {
            uint2 p = at * 2 + uint2(i & 1, i >> 1), inside = min(p, uint2(light.get_width(), light.get_height()) - 1);
            float3 v = colour.read(inside).rgb;
            float y = dot(v, float3(0.2126, 0.7152, 0.0722));
            c += float2((v.b - y) / 1.8556, (v.r - y) / 1.5748) / 4;
            if (all(p == inside)) light.write(float4(clamp(round(y * 876 + 64), 0.0, 1023.0) / unit), p);
        }
        tint.write(float4(clamp(round(c * 896 + 512), 0.0, 1023.0) / unit, 0, 0), at);
    }
    """
}
