import AVFoundation
import SwiftUI

enum Scope: String, CaseIterable, Sendable {
    case parade = "Parade", waveform = "Waveform", vectorscope = "Vectorscope", histogram = "Histogram"

    static let columns = 480
    /// One bin is four 10-bit codes.
    static let levels = 256

    var size: (width: Int, height: Int) {
        switch self {
        case .parade: (Self.columns * 3, Self.levels)
        case .waveform: (Self.columns, Self.levels)
        case .vectorscope: (Self.levels, Self.levels)
        case .histogram: (Self.levels, 3)
        }
    }

    /// Counts pixels per bin in a 10-bit 4:2:0 video range frame. Row 0 is the lowest code.
    /// Parade: red, green and blue side by side. Vectorscope: Cb across, Cr up. Histogram: one row per channel.
    func counts(_ buffer: CVPixelBuffer) -> [UInt32]? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let y0 = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let c0 = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), cRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        // Even steps, so each luma sample sits on its chroma sample, and at least one sample per column.
        let dx = max(2, width / (Self.columns * 2) * 2), dy = max(2, height / 720 * 2)
        let bins = size
        var result = [UInt32](repeating: 0, count: bins.width * bins.height)
        result.withUnsafeMutableBufferPointer { out in
            for y in stride(from: 0, to: height - 1, by: dy) {
                let luma = (y0 + y * yRow).assumingMemoryBound(to: UInt16.self)
                let chroma = (c0 + y / 2 * cRow).assumingMemoryBound(to: UInt16.self)
                for x in stride(from: 0, to: width - 1, by: dx) {
                    // Samples sit in the top 10 of 16 bits.
                    let code = Int(luma[x] >> 6), cb = Int(chroma[x] >> 6), cr = Int(chroma[x + 1] >> 6)
                    switch self {
                    case .waveform: out[(code >> 2) * bins.width + x * Self.columns / width] += 1
                    case .vectorscope: out[(cr >> 2) * bins.width + (cb >> 2)] += 1
                    case .parade:
                        let rgb = Self.rgb(code, cb, cr), column = x * Self.columns / width
                        out[(rgb.x >> 2) * bins.width + column] += 1
                        out[(rgb.y >> 2) * bins.width + column + Self.columns] += 1
                        out[(rgb.z >> 2) * bins.width + column + Self.columns * 2] += 1
                    case .histogram:
                        let rgb = Self.rgb(code, cb, cr)
                        out[rgb.x >> 2] += 1
                        out[bins.width + (rgb.y >> 2)] += 1
                        out[bins.width * 2 + (rgb.z >> 2)] += 1
                    }
                }
            }
        }
        return result
    }

    /// Rec.709 Y'CbCr codes to R'G'B' codes on the same 64 to 940 scale, limited to what 10 bits hold.
    static func rgb(_ y: Int, _ cb: Int, _ cr: Int) -> SIMD3<Int> {
        // Fixed point with 16 bits after the comma: this runs for every sample.
        let u = cb - 512, v = cr - 512
        func code(_ shift: Int) -> Int { min(max(y + (shift + 32768) >> 16, 0), 1023) }
        return SIMD3(code(100902 * v), code(-12002 * u - 29994 * v), code(118894 * u))
    }

    /// Where a Rec.709 colour lands on the vectorscope, as 10-bit Cb and Cr codes.
    static func chroma(_ r: Double, _ g: Double, _ b: Double) -> (cb: Double, cr: Double) {
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return (512 + 896 * (b - y) / 1.8556, 512 + 896 * (r - y) / 1.5748)
    }

    func image(_ buffer: CVPixelBuffer) -> CGImage? { counts(buffer).flatMap(draw) }

    private func draw(_ counts: [UInt32]) -> CGImage? {
        let bins = size
        let width = bins.width, height = self == .histogram ? 200 : bins.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        func put(_ x: Int, _ y: Int, _ c: SIMD3<Float>) {
            let i = (y * width + x) * 4
            for k in 0..<3 { pixels[i + k] = UInt8(min(255, Float(pixels[i + k]) + c[k] * 255)) }
            pixels[i + 3] = 255
        }
        if self == .histogram {
            // The end bins hold everything clipped, so they do not set the scale.
            let inner = counts.enumerated().filter { ![0, width - 1].contains($0.offset % width) }.map(\.element)
            let top = Float(max(1, inner.max() ?? 1))
            for k in 0..<3 {
                var c = SIMD3<Float>(repeating: 0.12)
                c[k] = 0.75
                for x in 0..<width {
                    let bar = min(height, Int((Float(counts[k * width + x]) / top).squareRoot() * Float(height)))
                    for y in 0..<bar { put(x, height - 1 - y, c) }
                }
            }
        } else {
            let gain = self == .vectorscope ? Float(0.12) : 0.35
            for row in 0..<height { for x in 0..<width {
                let n = counts[row * width + x]
                if n == 0 { continue }
                var c = SIMD3<Float>(0.8, 0.95, 0.85)
                if self == .parade { c = SIMD3(repeating: 0.2); c[x / Self.columns] = 1 }
                // A floor keeps single pixels visible, the curve keeps flat areas from burning out.
                c *= 0.18 + 0.82 * (1 - exp(-Float(n) * gain))
                put(x, height - 1 - row, c)
                // A flat colour is a single bin. Spread it, or it disappears on screen.
                if self == .vectorscope, x > 0, x < width - 1, row > 0, row < height - 1 {
                    for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] { put(x + dx, height - 1 - row + dy, c * 0.6) }
                }
            } }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Measures the composited frames of the player item, before any screen colour conversion.
@MainActor @Observable
final class ScopeFeed {
    var scope: Scope { didSet { UserDefaults.standard.set(scope.rawValue, forKey: "scope") } }
    private(set) var image: CGImage?

    init(_ scope: Scope? = nil) {
        self.scope = scope ?? UserDefaults.standard.string(forKey: "scope").flatMap(Scope.init) ?? .parade
    }

    /// Runs until the surrounding task is cancelled, which SwiftUI does when the scopes are hidden.
    func run(_ player: AVPlayer) async {
        var item: AVPlayerItem?, output: AVPlayerItemVideoOutput?, last: CVPixelBuffer?, drawn: Scope?
        defer { if let output { item?.remove(output) } }
        while !Task.isCancelled {
            if player.currentItem !== item {
                if let output { item?.remove(output) }
                item = player.currentItem
                output = item.map { item in
                    let new = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                    ])
                    item.add(new)
                    return new
                }
                if item == nil { (last, image) = (nil, nil) }
            }
            if let item, let output {
                let now = item.currentTime(), fresh = output.hasNewPixelBuffer(forItemTime: now)
                if fresh, let buffer = output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil) { last = buffer }
                if let buffer = last, fresh || drawn != scope {
                    let scope = scope
                    nonisolated(unsafe) let frame = buffer
                    image = await Task.detached(priority: .utility) { scope.image(frame) }.value
                    drawn = scope
                }
            }
            try? await Task.sleep(for: .milliseconds(66))
        }
    }
}

struct ScopesView: View {
    let editor: Editor
    @State private var feed: ScopeFeed

    init(editor: Editor, feed: ScopeFeed? = nil) {
        self.editor = editor
        _feed = State(initialValue: feed ?? ScopeFeed())
    }

    var body: some View {
        VStack(spacing: 6) {
            Picker("Scope", selection: $feed.scope) { ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) } }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            ZStack {
                Color.black
                if feed.scope == .vectorscope { plot.aspectRatio(1, contentMode: .fit).padding(6) }
                else { plot.padding(6) }
            }
            .clipShape(.rect(cornerRadius: 4))
        }
        .task { await feed.run(editor.preview.player) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Video scopes")
    }

    private var plot: some View {
        ZStack {
            if let image = feed.image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    .padding(.leading, feed.scope == .parade || feed.scope == .waveform ? Graticule.labels : 0)
            }
            Graticule(scope: feed.scope)
        }
    }
}

/// Scale lines. 0 and 100 percent are the 10-bit codes 64 and 940.
private struct Graticule: View {
    let scope: Scope
    /// Room for the code values left of the parade and waveform.
    static let labels = 24.0

    var body: some View {
        Canvas { context, size in
            func line(_ from: CGPoint, _ to: CGPoint, _ opacity: Double) {
                context.stroke(Path { $0.move(to: from); $0.addLine(to: to) }, with: .color(.yellow.opacity(opacity)), lineWidth: 1)
            }
            func label(_ text: String, _ at: CGPoint, _ anchor: UnitPoint) {
                context.draw(Text(text).font(.system(size: 9)).foregroundStyle(.yellow.opacity(0.75)), at: at, anchor: anchor)
            }
            if scope == .vectorscope {
                func point(_ c: (cb: Double, cr: Double)) -> CGPoint { CGPoint(x: c.cb / 1024 * size.width, y: (1 - c.cr / 1024) * size.height) }
                let centre = point((512, 512)), radius = size.width * 448 / 1024
                context.stroke(Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)), with: .color(.yellow.opacity(0.3)))
                line(CGPoint(x: centre.x - radius, y: centre.y), CGPoint(x: centre.x + radius, y: centre.y), 0.2)
                line(CGPoint(x: centre.x, y: centre.y - radius), CGPoint(x: centre.x, y: centre.y + radius), 0.2)
                // Boxes for 75 percent colour bars, as in broadcast scopes.
                for (name, r, g, b) in [("R", 1.0, 0.0, 0.0), ("Y", 1, 1, 0), ("G", 0, 1, 0), ("C", 0, 1, 1), ("B", 0, 0, 1), ("M", 1, 0, 1)] {
                    let p = point(Scope.chroma(r * 0.75, g * 0.75, b * 0.75))
                    context.stroke(Path(CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(.yellow.opacity(0.75)))
                    label(name, CGPoint(x: p.x + (p.x < centre.x ? -8 : 8), y: p.y), p.x < centre.x ? .trailing : .leading)
                }
                // Skin tones of every complexion fall near this 123 degree line.
                let skin = 123 * Double.pi / 180
                line(centre, CGPoint(x: centre.x + cos(skin) * radius, y: centre.y - sin(skin) * radius), 0.75)
            } else if scope == .histogram {
                for percent in stride(from: 0, through: 100, by: 25) {
                    let x = (64 + 8.76 * Double(percent)) / 1024 * size.width
                    line(CGPoint(x: x, y: 0), CGPoint(x: x, y: size.height), percent % 100 == 0 ? 0.6 : 0.2)
                    label("\(percent)", CGPoint(x: x + 3, y: 2), .topLeading)
                }
            } else {
                for percent in stride(from: 0, through: 100, by: 25) {
                    let y = (1 - (64 + 8.76 * Double(percent)) / 1024) * size.height
                    line(CGPoint(x: Self.labels, y: y), CGPoint(x: size.width, y: y), percent % 100 == 0 ? 0.6 : 0.2)
                    label("\(Int((64 + 8.76 * Double(percent)).rounded()))", CGPoint(x: Self.labels - 4, y: y), .trailing)
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
