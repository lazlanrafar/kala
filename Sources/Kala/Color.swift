import CoreImage
import Foundation
import Metal
import simd

// The timeline holds Rec.709 values encoded for a gamma 2.4 display, as in a default Resolve project.
// Per layer, in 32-bit float and without clamping: camera input, primary correction, look, .cube file.

/// What is done to the colours of one layer.
struct ColorWork: @unchecked Sendable {
    var input: ColorInput
    var grade: ColorGrade
    var look: Look
    var cube: CubeFile?

    init(_ clip: Clip = Clip(), _ media: Media? = nil) {
        (input, grade, look) = (media?.input ?? .rec709, clip.colorKeys.first?.grade ?? clip.grade, clip.look)
        // A file that cannot be read is reported by `Project.lutProblems`.
        cube = grade.lut.flatMap { try? CubeFile.cached($0) }
    }

    func with(_ new: ColorGrade) -> ColorWork {
        var work = self
        work.grade = new
        if new.lut != grade.lut { work.cube = new.lut.flatMap { try? CubeFile.cached($0) } }
        return work
    }

    /// `primaries` and `transfer` are the tags of the source frame. They count only when the clip has no camera input set.
    func apply(to image: CIImage, primaries: String? = nil, transfer: String? = nil) -> CIImage {
        guard let values = uniforms(primaries, transfer) else { return image }
        var arguments: [String: Any] = ["values": values.withUnsafeBytes { Data($0) } as NSData]
        arguments["table"] = cube?.table
        return (try? ColorKernel.apply(withExtent: image.extent, inputs: [image], arguments: arguments)) ?? image
    }

    /// The numbers for the kernel, in the order it reads them. nil when nothing changes.
    private func uniforms(_ primaries: String?, _ transfer: String?) -> [SIMD4<Float>]? {
        var mode: Float = 0, gamut = Gamut.rec709, curve = LogCurve()
        if input != .rec709 {
            (mode, gamut, curve) = (2, input.gamut, input.curve)
        } else {
            gamut = Gamut(tag: primaries)
            if transfer == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String { (mode, curve.peak) = (3, 1000 / 203) }
            else if transfer == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String { (mode, curve.peak) = (4, 10000 / 203) }
            else if gamut != .rec709 { mode = 1 }
        }
        let graded = Self.changes(grade), lut = cube != nil && grade.lutAmount != 0
        if mode == 0, !graded, look == .none, !lut { return nil }

        let g = grade, turn = g.hue * .pi / 180
        // On pure-gamma values a gain in light is a gain in code, so white balance is one multiplication.
        var balance = SIMD3(exp2(0.5 * g.temperature + 0.2 * g.tint), exp2(-0.3 * g.tint), exp2(-0.5 * g.temperature + 0.2 * g.tint))
        balance /= (balance * SIMD3(0.2126, 0.7152, 0.0722)).sum()
        func wheel(_ w: Wheel, _ join: (Double, Double) -> Double) -> SIMD4<Float> {
            SIMD4(Float(join(w.r, w.master)), Float(join(w.g, w.master)), Float(join(w.b, w.master)), 0)
        }
        let m = gamut.toRec709
        return [
            SIMD4(mode, graded ? 1 : 0, Float(Look.allCases.firstIndex(of: look)!), lut ? Float(g.lutAmount) : 0),
            curve.high, curve.low, SIMD4(curve.cut.x, curve.cut.y, curve.peak, 0),
            SIMD4(SIMD3<Float>(m.transpose[0]), 0), SIMD4(SIMD3<Float>(m.transpose[1]), 0), SIMD4(SIMD3<Float>(m.transpose[2]), 0),
            SIMD4(Float(pow(balance.x, 1 / 2.4)), Float(pow(balance.y, 1 / 2.4)), Float(pow(balance.z, 1 / 2.4)), 0),
            wheel(g.lift, +), wheel(g.gamma) { exp2(-($0 + $1)) }, wheel(g.gain, *), wheel(g.offset, +),
            SIMD4(Float(g.contrast), Float(g.pivot), Float(g.shadows), Float(g.highlights)),
            SIMD4(Float(g.saturation * cos(turn)), Float(g.saturation * sin(turn)), 0, 0),
        ] + (cube?.layout ?? Array(repeating: .zero, count: 5))
    }

    private static func changes(_ grade: ColorGrade) -> Bool {
        var g = grade
        (g.lut, g.lutAmount, g.pivot) = (nil, 1, 0.435)
        return g != ColorGrade()
    }
}

// MARK: Camera inputs

/// Chromaticities of red, green and blue, all with a D65 white.
struct Gamut: Hashable {
    let r, g, b: SIMD2<Double>
    static let rec709 = Gamut(r: [0.64, 0.33], g: [0.30, 0.60], b: [0.15, 0.06])
    static let rec2020 = Gamut(r: [0.708, 0.292], g: [0.170, 0.797], b: [0.131, 0.046])

    init(r: SIMD2<Double>, g: SIMD2<Double>, b: SIMD2<Double>) { (self.r, self.g, self.b) = (r, g, b) }

    /// The primaries a video file is tagged with. Unknown or missing tags count as Rec.709.
    init(tag: String?) {
        self = switch (tag ?? "") as CFString {
        case kCVImageBufferColorPrimaries_ITU_R_2020: .rec2020
        case kCVImageBufferColorPrimaries_P3_D65: Gamut(r: [0.680, 0.320], g: [0.265, 0.690], b: [0.150, 0.060])
        case kCVImageBufferColorPrimaries_SMPTE_C: Gamut(r: [0.630, 0.340], g: [0.310, 0.595], b: [0.155, 0.070])
        case kCVImageBufferColorPrimaries_EBU_3213: Gamut(r: [0.64, 0.33], g: [0.29, 0.60], b: [0.15, 0.06])
        default: .rec709
        }
    }

    private var toXYZ: simd_double3x3 {
        func xyz(_ c: SIMD2<Double>) -> SIMD3<Double> { [c.x / c.y, 1, (1 - c.x - c.y) / c.y] }
        let m = simd_double3x3(xyz(r), xyz(g), xyz(b)), s = m.inverse * xyz([0.3127, 0.3290])
        return m * simd_double3x3(diagonal: s)
    }
    var toRec709: simd_double3x3 { self == .rec709 ? matrix_identity_double3x3 : Gamut.rec709.toXYZ.inverse * toXYZ }
}

/// A camera curve from code value (0 to 1 = 10-bit 0 to 1023) to scene light, where 0.18 is mid grey:
/// `A * exp((x - d) * c) - B` above `cut.x`, a simple segment down to `cut.y`, and the exponential mirrored below that.
struct LogCurve {
    var high = SIMD4<Float>.zero
    /// Segment kind (0 linear `(x - p) * q`, 1 cubic `(x * p)^3 + q`, 2 root `sqrt(x / p) + q`), p, q, and `d` of the mirrored part.
    var low = SIMD4<Float>.zero
    var cut = SIMD2<Float>(0, -.greatestFiniteMagnitude)
    /// Light at code value 1. The highlight roll-off places it at display white.
    var peak: Float = 1

    init() {}

    init(_ a: Double, _ d: Double, _ c: Double, _ b: Double, above: Double, low kind: Float = 0, _ p: Double, _ q: Double) {
        high = SIMD4(Float(a), Float(d), Float(c), Float(b))
        low = SIMD4(kind, Float(p), Float(q), 0)
        cut.x = Float(above)
        peak = Float(a * exp((1 - d) * c) - b)
    }
}

extension ColorInput {
    // Sources: Sony S-Log3 technical summary; Panasonic V-Log/V-Gamut reference manual; Canon Log gamma curves v1.2;
    // ARRI LogC (EI 800) and LogC4 specifications; Fujifilm F-Log and F-Log2 data sheets; Nikon N-Log specification;
    // DJI D-Log and D-Gamut white paper; Apple Log profile white paper.
    var curve: LogCurve {
        let ln10 = log(10.0)
        switch self {
        case .rec709: return LogCurve()
        case .sLog3Cine, .sLog3:
            return LogCurve(0.19, 420 / 1023, 1023 / 261.5 * ln10, 0.01, above: 171.2102946929 / 1023, 95 / 1023, 1023 * 0.01125 / (171.2102946929 - 95))
        case .sLog2:
            // Defined on video levels, so 64 to 940 of the 10-bit code is 0 to 1.
            let k = 0.9 * 219 / 155, zero = 0.030001222851889303, scale = 1023.0 / 876, black = 64.0 / 1023
            return LogCurve(k, 0.646596 / scale + black, scale / 0.432699 * ln10, 0.037584 * k, above: zero / scale + black, zero / scale + black, scale * k / 5)
        case .vLog: return LogCurve(1, 0.598206, ln10 / 0.241514, 0.00873, above: 0.181, 0.125, 1 / 5.6)
        case .cLog2:
            var c = LogCurve(0.9 / 87.09937546, 0.092864125, ln10 / 0.24136077, 0.9 / 87.09937546, above: 0.092864125, 0, 0)
            (c.cut.y, c.low.w) = (c.cut.x, 0.092864125)
            return c
        case .cLog3:
            var c = LogCurve(0.9 / 14.98325, 0.12240537, ln10 / 0.36726845, 0.9 / 14.98325, above: 0.15277891, 0.12512219, 0.9 / 1.9754798)
            (c.cut.y, c.low.w) = (0.097465473, 0.12783901)
            return c
        case .logC3: return LogCurve(1 / 5.555556, 0.385537, ln10 / 0.247190, 0.052272 / 5.555556, above: 5.367655 * 0.010591 + 0.092809, 0.092809, 1 / 5.367655)
        case .logC4:
            let a = (pow(2.0, 18) - 16) / 117.45, b = 928.0 / 1023, c = 95.0 / 1023, ln2 = log(2.0)
            let slope = 7 * ln2 * pow(2, 7 - 14 * c / b) / (a * b), t = (pow(2, 14 * -c / b + 6) - 64) / a
            return LogCurve(64 / a, c, 14 * ln2 / b, 64 / a, above: 0, -t / slope, slope)
        case .fLog: return LogCurve(1 / 0.555556, 0.790453, ln10 / 0.344676, 0.009468 / 0.555556, above: 0.100537775223865, 0.092864, 1 / 8.735631)
        case .fLog2: return LogCurve(1 / 5.555556, 0.384316, ln10 / 0.245281, 0.064829 / 5.555556, above: 0.100686685370811, 0.092864, 1 / 8.799461)
        case .nLog: return LogCurve(1, 619 / 1023, 1023 / 150, 0, above: 452 / 1023, low: 1, 1023 / 650, -0.0075)
        case .dLog: return LogCurve(1 / 0.9892, 2.27752 / 3.89616, 3.89616 * ln10, 0.0108 / 0.9892, above: 0.14, 0.0929, 1 / 6.025)
        case .appleLog:
            let r0 = -0.05641088, c = 47.28711236
            return LogCurve(1, 0.69336945, log(2) / 0.08550479, 0.00964052, above: c * pow(0.01 - r0, 2), low: 2, c, r0)
        }
    }

    var gamut: Gamut {
        switch self {
        case .rec709: .rec709
        case .sLog3Cine: Gamut(r: [0.766, 0.275], g: [0.225, 0.800], b: [0.089, -0.087])
        case .sLog3, .sLog2: Gamut(r: [0.730, 0.280], g: [0.140, 0.855], b: [0.100, -0.050])
        case .vLog: Gamut(r: [0.730, 0.280], g: [0.165, 0.840], b: [0.100, -0.030])
        case .cLog2, .cLog3: Gamut(r: [0.740, 0.270], g: [0.170, 1.140], b: [0.080, -0.100])
        case .logC3: Gamut(r: [0.6840, 0.3130], g: [0.2210, 0.8480], b: [0.0861, -0.1020])
        case .logC4: Gamut(r: [0.7347, 0.2653], g: [0.1424, 0.8576], b: [0.0991, -0.0308])
        case .dLog: Gamut(r: [0.71, 0.31], g: [0.21, 0.88], b: [0.09, -0.08])
        case .fLog, .fLog2, .nLog, .appleLog: .rec2020
        }
    }
}

// MARK: .cube files

/// A 1D or 3D LUT in the .cube format of Adobe and Resolve, including Resolve's 1D shaper followed by a 3D cube.
struct CubeFile: @unchecked Sendable {
    /// The entries on the GPU, 1D first. A class, so Core Image can pass it on without copying.
    final class Table: NSObject, @unchecked Sendable {
        let buffer: any MTLBuffer
        init(_ buffer: any MTLBuffer) { self.buffer = buffer }
    }
    let name: String
    let size1D, size3D: Int
    fileprivate let table: Table
    private let low1D, high1D, low3D, high3D: SIMD3<Float>

    fileprivate var layout: [SIMD4<Float>] {
        [SIMD4(Float(size1D), Float(size3D), 0, 0), SIMD4(low1D, 0), SIMD4(high1D, 0), SIMD4(low3D, 0), SIMD4(high3D, 0)]
    }

    init(_ url: URL) throws {
        name = url.deletingPathExtension().lastPathComponent
        let file = url.lastPathComponent
        guard let data = try? Data(contentsOf: url) else { throw EngineError("Cannot read the LUT \(file).") }
        var n1 = 0, n3 = 0, entries: [SIMD4<Float>] = []
        var domain = (SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1)), range1: (Float, Float)?, range3: (Float, Float)?
        var number = 0
        for line in data.split(whereSeparator: { $0 == 10 || $0 == 13 }) {
            number += 1
            func fail(_ why: String) -> EngineError { EngineError("The LUT \(file) is not valid: \(why) (entry line \(number)).") }
            if let entry = Self.entry(line) {
                if entries.isEmpty { entries.reserveCapacity(n1 + n3 * n3 * n3) }
                entries.append(entry)
                continue
            }
            let words = line.split(whereSeparator: { $0 == 32 || $0 == 9 }).map { String(decoding: $0, as: UTF8.self) }
            guard let first = words.first, !first.hasPrefix("#") else { continue }
            func numbers(_ count: Int, from start: Int) throws -> [Float] {
                let values = words.dropFirst(start).prefix { !$0.hasPrefix("#") }.compactMap(Float.init)
                guard values.count == count, values.allSatisfy(\.isFinite) else { throw fail("expected \(count) numbers") }
                return values
            }
            switch first.uppercased() {
            case "TITLE": continue
            case "LUT_1D_SIZE":
                guard let n = Int(words.last!), 2...65536 ~= n else { throw fail("a 1D size must be 2 to 65536") }
                n1 = n
            case "LUT_3D_SIZE":
                guard let n = Int(words.last!), 2...129 ~= n else { throw fail("a 3D size must be 2 to 129") }
                n3 = n
            case "DOMAIN_MIN": domain.0 = SIMD3(try numbers(3, from: 1))
            case "DOMAIN_MAX": domain.1 = SIMD3(try numbers(3, from: 1))
            case "LUT_1D_INPUT_RANGE": range1 = try numbers(2, from: 1).withUnsafeBufferPointer { ($0[0], $0[1]) }
            case "LUT_3D_INPUT_RANGE": range3 = try numbers(2, from: 1).withUnsafeBufferPointer { ($0[0], $0[1]) }
            default:
                // Other keywords exist in the wild and carry no colour.
                if first.first!.isLetter, Float(first) == nil { continue }
                throw fail("expected 3 numbers")
            }
        }
        guard n1 + n3 > 0 else { throw EngineError("The LUT \(file) is not valid: it has no LUT_1D_SIZE or LUT_3D_SIZE.") }
        guard entries.count == n1 + n3 * n3 * n3 else {
            throw EngineError("The LUT \(file) is not valid: it has \(entries.count) entries and needs \(n1 + n3 * n3 * n3).")
        }
        (low1D, high1D) = range1.map { (SIMD3(repeating: $0.0), SIMD3(repeating: $0.1)) } ?? domain
        (low3D, high3D) = range3.map { (SIMD3(repeating: $0.0), SIMD3(repeating: $0.1)) } ?? (n1 > 0 ? (.zero, .one) : domain)
        guard all(low1D .< high1D), all(low3D .< high3D) else { throw EngineError("The LUT \(file) is not valid: its input range is empty.") }
        guard let buffer = ColorKernel.device?.makeBuffer(bytes: entries, length: entries.count * 16) else { throw EngineError("Not enough memory for the LUT \(file).") }
        (size1D, size3D, table) = (n1, n3, Table(buffer))
    }

    /// Three finite numbers, or nil. A large cube has 274,625 such lines, so this makes no strings.
    private static func entry(_ line: Data) -> SIMD4<Float>? {
        line.withUnsafeBytes { bytes in
            // strtof needs an end mark, and the line lies in the middle of the file.
            withUnsafeTemporaryAllocation(of: CChar.self, capacity: 128) { text in
                guard bytes.count < 127 else { return nil }
                for (i, byte) in bytes.enumerated() { text[i] = CChar(truncatingIfNeeded: byte) }
                text[bytes.count] = 0
                var value = SIMD4<Float>.zero, at = text.baseAddress!
                for i in 0..<3 {
                    var end: UnsafeMutablePointer<CChar>?
                    value[i] = strtof(at, &end)
                    guard let end, end != at, value[i].isFinite else { return nil }
                    at = end
                }
                while at.pointee == 32 || at.pointee == 9 { at += 1 }
                return at.pointee == 0 || at.pointee == 35 ? value : nil
            }
        }
    }

    private final class Box {
        let file: CubeFile, changed: Date, checked = Date.now
        init(_ file: CubeFile, _ changed: Date) { (self.file, self.changed) = (file, changed) }
    }
    private static let cache = NSCache<NSString, Box>()

    /// Reads a file once, and again when it changes on disk. It looks at the disk once a second: every edit asks for every clip.
    static func cached(_ url: URL) throws -> CubeFile {
        let key = url.path as NSString, hit = cache.object(forKey: key)
        if let hit, 0..<1 ~= Date.now.timeIntervalSince(hit.checked) { return hit.file }
        let changed = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        let file = if let hit, hit.changed == changed { hit.file } else { try CubeFile(url) }
        if let changed { cache.setObject(Box(file, changed), forKey: key) }
        return file
    }
}

private func all(_ mask: SIMDMask<SIMD3<Int32>>) -> Bool { mask[0] && mask[1] && mask[2] }

// MARK: Kernel

/// Runs the colour work on the GPU. The Metal source is compiled at first use, so the build needs no Metal step.
final class ColorKernel: CIImageProcessorKernel {
    static let device = MTLCreateSystemDefaultDevice()
    private static let pipeline = Result {
        guard let device else { throw EngineError("This Mac has no Metal device.") }
        let options = MTLCompileOptions()
        // Fast maths may drop the handling of values below 0 and above 1.
        options.mathMode = .safe
        return try device.makeComputePipelineState(function: device.makeLibrary(source: source, options: options).makeFunction(name: "color")!)
    }

    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [any CIImageProcessorInput]?, arguments: [String: Any]?, output: any CIImageProcessorOutput) throws {
        let pipeline = try pipeline.get()
        guard let input = inputs?.first, let from = input.metalTexture, let to = output.metalTexture,
              let values = arguments?["values"] as? Data, let encoder = output.metalCommandBuffer?.makeComputeCommandEncoder()
        else { throw EngineError("The colours could not be drawn.") }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(from, index: 0)
        encoder.setTexture(to, index: 1)
        values.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        var shift = SIMD2(Int32(output.region.minX - input.region.minX), Int32(input.region.maxY - output.region.maxY))
        encoder.setBytes(&shift, length: 8, index: 1)
        if let table = arguments?["table"] as? CubeFile.Table { encoder.setBuffer(table.buffer, offset: 0, index: 2) }
        else { encoder.setBytes([SIMD4<Float>.zero], length: 16, index: 2) }
        encoder.dispatchThreads(MTLSize(width: to.width, height: to.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: pipeline.maxTotalThreadsPerThreadgroup / pipeline.threadExecutionWidth, depth: 1))
        encoder.endEncoding()
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // Same order as ColorWork.uniforms.
    struct Values {
        float4 use, high, low, cut, red, green, blue, balance, lift, gamma, gain, offset, tone, chroma;
        float4 sizes, low1, high1, low3, high3;
    };

    constant float3 weights = float3(0.2126, 0.7152, 0.0722);

    // Powers that keep the sign, so colours outside the gamut survive.
    static float3 spow(float3 c, float3 p) { return sign(c) * pow(abs(c), p); }

    static float decode(float x, constant Values &v) {
        if (x >= v.cut.x) return v.high.x * exp((x - v.high.y) * v.high.z) - v.high.w;
        if (x < v.cut.y) return v.high.w - v.high.x * exp((v.low.w - x) * v.high.z);
        if (v.low.x == 1) { float t = max(x, 0.0f) * v.low.y; return t * t * t + v.low.z; }
        if (v.low.x == 2) return sqrt(max(x, 0.0f) / v.low.y) + v.low.z;
        return (x - v.low.y) * v.low.z;
    }

    // BT.2100 HLG to light on a 1000 nit display, 1 = 203 nits.
    static float3 hlg(float3 e) {
        const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
        float3 s = select((exp((e - c) / a) + b) / 12, sign(e) * e * e / 3, e <= 0.5);
        float y = max(dot(s, float3(0.2627, 0.6780, 0.0593)), 1e-6f);
        return s * pow(y, 0.2f) * (1000.0 / 203);
    }

    // SMPTE ST 2084 to light, 1 = 203 nits.
    static float3 pq(float3 e) {
        const float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
        float3 p = pow(max(e, 0), 1 / m2);
        return pow(max(p - c1, 0) / (c2 - c3 * p), 1 / m1) * (10000.0 / 203);
    }

    // Highlight roll-off: light up to 0.5 is untouched, `peak` lands on 1, with no kink between them.
    static float3 rolloff(float3 c, float peak) {
        const float knee = 0.5;
        float3 s = max(c - knee, 0) / (1 - knee);
        float top = (peak - knee) / (1 - knee);
        float3 y = knee + (1 - knee) * s * (1 + s / (top * top)) / (1 + s);
        return select(y, c, c <= knee);
    }

    static float3 grade(float3 c, constant Values &v) {
        c *= v.balance.xyz;
        // Lift pivots on white, gain on black, gamma keeps both, offset moves all.
        c = v.gain.xyz * (c + v.lift.xyz * (1 - c));
        if (any(v.gamma.xyz != 1)) c = spow(c, v.gamma.xyz);
        c += v.offset.xyz;
        c = (c - v.tone.y) * v.tone.x + v.tone.y;
        // Shadows and highlights scale all channels alike, so hue stays.
        float y = dot(c, weights), l = saturate(y), d = 1 - l;
        c *= 1 + v.tone.z * 0.8 * d * d * d;
        c *= 1 + v.tone.w * 0.25 * smoothstep(0.5f, 1.0f, l);
        // Saturation and hue turn the colour differences around the grey axis. Luma stays.
        y = dot(c, weights);
        float2 k = float2((c.b - y) / 1.8556, (c.r - y) / 1.5748);
        k = float2(k.x * v.chroma.x - k.y * v.chroma.y, k.x * v.chroma.y + k.y * v.chroma.x);
        float b = y + k.x * 1.8556, r = y + k.y * 1.5748;
        return float3(r, (y - weights.r * r - weights.b * b) / weights.g, b);
    }

    static float3 look(float3 c, int kind) {
        float l = saturate(dot(c, weights));
        switch (kind) {
        // Green-teal shadows, warm highlights, whites held under 0.88.
        case 1: return mix(c, l * mix(float3(0.45, 1.05, 1.1), float3(1.12, 0.98, 0.78), l), 0.45) * 0.88 * (0.7 + 0.3 * l);
        case 2: return mix(float3(l), c, 0.75) * 0.78 + float3(0.09, 0.09, 0.08);
        case 3: return mix(c, l * float3(0.25, 0.5, 1.1), 0.8) * 0.75;
        case 4: return mix(c, l * float3(1.15, 0.75, 0.35), 0.65) * 0.9;
        case 5: return float3(dot(c, weights));
        default: return c;
        }
    }

    static float3 lut(float3 c, constant Values &v, device const float4 *table) {
        int n1 = int(v.sizes.x), n3 = int(v.sizes.y);
        if (n1 > 0) {
            float3 p = saturate((c - v.low1.xyz) / (v.high1.xyz - v.low1.xyz)) * (n1 - 1);
            int3 i = min(int3(p), n1 - 2);
            float3 f = p - float3(i);
            for (int k = 0; k < 3; k++) c[k] = mix(table[i[k]][k], table[i[k] + 1][k], f[k]);
        }
        if (n3 > 0) {
            device const float4 *cube = table + n1;
            float3 p = saturate((c - v.low3.xyz) / (v.high3.xyz - v.low3.xyz)) * (n3 - 1);
            int3 i = min(int3(p), n3 - 2);
            float3 f = p - float3(i);
            int3 s = int3(1, n3, n3 * n3);
            int o = i.x + i.y * s.y + i.z * s.z;
            // Tetrahedral: walk from the low to the high corner, largest fraction first.
            int first = f.x >= f.y ? (f.x >= f.z ? 0 : 2) : (f.y >= f.z ? 1 : 2);
            int last = f.x < f.y ? (f.x < f.z ? 0 : 2) : (f.y < f.z ? 1 : 2);
            int middle = 3 - first - last;
            int a = o + s[first], b = a + s[middle], e = o + s.x + s.y + s.z;
            c = (1 - f[first]) * cube[o].xyz + (f[first] - f[middle]) * cube[a].xyz + (f[middle] - f[last]) * cube[b].xyz + f[last] * cube[e].xyz;
        }
        return c;
    }

    kernel void color(texture2d<float, access::read> from [[texture(0)]], texture2d<float, access::write> to [[texture(1)]],
                      constant Values &v [[buffer(0)]], constant int2 &shift [[buffer(1)]], device const float4 *table [[buffer(2)]],
                      uint2 at [[thread_position_in_grid]]) {
        float4 pixel = from.read(uint2(int2(at) + shift));
        if (pixel.a <= 0) { to.write(float4(0), at); return; }
        float3 c = pixel.rgb / pixel.a;
        int mode = int(v.use.x);
        if (mode > 0) {
            if (mode == 1) c = spow(c, 2.4);
            if (mode == 2) c = float3(decode(c.r, v), decode(c.g, v), decode(c.b, v));
            if (mode == 3) c = hlg(c);
            if (mode == 4) c = pq(c);
            c = float3(dot(v.red.xyz, c), dot(v.green.xyz, c), dot(v.blue.xyz, c));
            if (mode > 1) c = rolloff(c, v.cut.z);
            c = spow(c, 1 / 2.4);
        }
        if (v.use.y > 0) c = grade(c, v);
        c = look(c, int(v.use.z));
        if (v.use.w > 0) c = mix(c, lut(c, v, table), v.use.w);
        to.write(float4(c * pixel.a, pixel.a), at);
    }
    """
}
