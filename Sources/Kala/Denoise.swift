import SwiftUI
import VideoToolbox

/// Takes grain out of dark footage. Each frame is compared with the one before and the two after it in the same shot.
final class NoiseStep: PictureStep {
    private typealias Filter = VTTemporalNoiseFilterConfiguration
    /// The filter wants compressed buffers. This one holds the same 10 bits, so going there and back changes nothing.
    private static let format = kCVPixelFormatType_Lossless_420YpCbCr10PackedBiPlanarVideoRange
    static let isSupported = Filter.isSupported && Filter.supportedSourcePixelFormats.contains(format)

    private struct Tools { let processor = VTFrameProcessor(), transfer: VTPixelTransferSession, sources, targets, results: CVPixelBufferPool }
    private struct Held { let frame: VTFrameProcessorFrame, tags: [CVAttachmentMode: CFDictionary] }

    private let strength: Float
    private var tools: Tools?
    /// The frame before, once there is one, then those that still have to go out.
    private var held: [Held] = []
    private var isFirst = true

    init(strength: Double) { self.strength = Float(min(max(strength, 0), 1)) }
    deinit { tools?.processor.endSession() }

    func add(_ frame: PictureFrame) throws -> [PictureFrame] {
        try autoreleasepool {
            let tools = try tools ?? start(CVPixelBufferGetWidth(frame.image), CVPixelBufferGetHeight(frame.image))
            self.tools = tools
            let tags = Dictionary(uniqueKeysWithValues: [CVAttachmentMode.shouldPropagate, .shouldNotPropagate].compactMap { mode in CVBufferCopyAttachments(frame.image, mode).map { (mode, $0) } })
            // A transfer that is told where the colours lie moves them by half a pixel.
            tag(frame.image, [:])
            defer { tag(frame.image, tags) }
            held.append(Held(frame: try wrap(copy(frame.image, to: tools.sources), frame.at), tags: tags))
            return held.count == (isFirst ? 3 : 4) ? [try next()] : []
        }
    }

    func finish() throws -> [PictureFrame] {
        defer { (held, isFirst) = ([], true) }
        return try autoreleasepool {
            var frames: [PictureFrame] = []
            while held.count > (isFirst ? 0 : 1) { frames.append(try next()) }
            return frames
        }
    }

    /// Works on the oldest frame that has not gone out.
    private func next() throws -> PictureFrame {
        guard let tools else { throw EngineError("The noise filter has not started.") }
        let now = isFirst ? 0 : 1, one = held[now], before = held[..<now].map(\.frame), after = held[(now + 1)...].map(\.frame)
        var image = one.frame.buffer
        // A shot of one frame has nothing to compare with.
        if !before.isEmpty || !after.isEmpty {
            let target = try wrap(buffer(tools.targets), one.frame.presentationTimeStamp)
            guard let work = VTTemporalNoiseFilterParameters(sourceFrame: one.frame, nextFrames: after, previousFrames: before, destinationFrame: target, filterStrength: strength, hasDiscontinuity: isFirst) else { throw EngineError("The noise filter refused a frame.") }
            let done = DispatchSemaphore(value: 0)
            var failure: (any Error)?
            tools.processor.process(parameters: work) { _, error in failure = error; done.signal() }
            done.wait()
            if let failure { throw failure }
            image = target.buffer
        }
        if isFirst { isFirst = false } else { held.removeFirst() }
        let result = try copy(image, to: tools.results)
        // The filter leaves a tag of its own.
        tag(result, one.tags)
        return PictureFrame(image: result, at: one.frame.presentationTimeStamp)
    }

    private func start(_ width: Int, _ height: Int) throws -> Tools {
        guard Self.isSupported else { throw EngineError("This Mac cannot reduce noise in a picture.") }
        guard let filter = Filter(frameWidth: width, frameHeight: height, sourcePixelFormat: Self.format) else {
            let limits = [Filter.minimumDimensions, Filter.maximumDimensions].compactMap { $0.map { "\($0.width) x \($0.height)" } }
            throw EngineError("Noise cannot be reduced at \(width) x \(height)." + (limits.count == 2 ? " The picture must be between \(limits[0]) and \(limits[1])." : ""))
        }
        func pool(_ attributes: [String: Any]) throws -> CVPixelBufferPool {
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            guard let pool else { throw EngineError("There is not enough memory for the noise filter.") }
            return pool
        }
        var transfer: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
        guard let transfer else { throw EngineError("The noise filter could not start.") }
        let tools = Tools(transfer: transfer, sources: try pool(filter.sourcePixelBufferAttributes), targets: try pool(filter.destinationPixelBufferAttributes), results: try pool([
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]))
        try tools.processor.startSession(configuration: filter)
        return tools
    }

    private func buffer(_ pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        var image: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &image)
        guard let image else { throw EngineError("There is not enough memory for the noise filter.") }
        return image
    }

    private func tag(_ image: CVPixelBuffer, _ tags: [CVAttachmentMode: CFDictionary]) {
        CVBufferRemoveAllAttachments(image)
        for (mode, tags) in tags { CVBufferSetAttachments(image, tags, mode) }
    }

    private func wrap(_ image: CVPixelBuffer, _ at: CMTime) throws -> VTFrameProcessorFrame {
        guard let frame = VTFrameProcessorFrame(buffer: image, presentationTimeStamp: at) else { throw EngineError("The noise filter refused a frame.") }
        return frame
    }

    private func copy(_ image: CVPixelBuffer, to pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        let result = try buffer(pool)
        guard let tools, VTPixelTransferSessionTransferImage(tools.transfer, from: image, to: result) == noErr else { throw EngineError("A frame could not be prepared for the noise filter.") }
        return result
    }
}

/// Steps instead of a slider, because each value is new work on the whole clip.
struct NoiseSection: View {
    /// Measured on dark pictures with grain: about a third, more than half and two thirds of it goes. Above Low, moving things as faint as the grain leave a slight trail.
    static let steps: [(name: String, strength: Double)] = [("Off", 0), ("Low", 0.1), ("Medium", 0.7), ("High", 1)]
    let editor: Editor
    let clips: [Clip]

    var body: some View {
        Text("Reduce Noise").fontWeight(.semibold)
        Segments(label: "Reduce Noise", values: Self.steps.map { Double?.some($0.strength) }, chosen: Binding(get: { clips.differ(\.denoise) ? nil : clips[0].denoise ?? 0 }, set: { set($0) }), height: 20) { strength in
            Self.steps.first { $0.strength == strength }?.name ?? ""
        }
        .help("Lower the grain of dark footage")
        if clips.differ(\.denoise) { Text("These clips have different settings.").foregroundStyle(Theme.dim) }
        PictureProgress(editor: editor, clips: clips) { set(0) }
    }

    private func set(_ strength: Double?) {
        guard let strength else { return }
        editor.updateSelection("noise") { $0.denoise = strength > 0 ? strength : nil }
    }
}
