import AVFoundation
import CoreImage
import Testing
@testable import Goenting

/// A video of flat patches with exact 10-bit code values, and what the engine makes of it.
@MainActor
struct Chart {
    static let side = 64, columns = 10
    let folder: URL
    let media: Media

    /// `yuv` in 10-bit code values. `tags` are ffmpeg colour options.
    init(_ yuv: [SIMD3<Int>], _ codec: [String] = ["-c:v", "v210"], tags: (String, String, String) = ("bt709", "bt709", "bt709"), range: String = "tv") async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "chart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let w = Self.side * Self.columns, h = 360
        var planes = Data()
        for (plane, width) in [(0, w), (1, w / 2), (2, w / 2)] {
            for y in 0..<h { for x in 0..<width {
                let i = min(y / Self.side * Self.columns + x * Self.columns / width, yuv.count - 1)
                withUnsafeBytes(of: UInt16(yuv[i][plane]).littleEndian) { planes.append(contentsOf: $0) }
            } }
        }
        let raw = folder.appending(path: "raw.yuv"), file = folder.appending(path: "chart.mov")
        try planes.write(to: raw)
        let p = Process()
        p.executableURL = URL(filePath: "/opt/homebrew/bin/ffmpeg")
        p.arguments = ["-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "yuv422p10le", "-s", "\(w)x\(h)", "-r", "30", "-color_range", range,
                       "-color_primaries", tags.0, "-color_trc", tags.1, "-colorspace", tags.2, "-stream_loop", "3", "-i", raw.path]
            + codec + ["-color_range", range, "-color_primaries", tags.0, "-color_trc", tags.1, "-colorspace", tags.2, file.path]
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        media = try #require(await Editor().importFiles([file]).first)
    }

    func project(_ change: (inout Media, inout Clip) -> Void = { _, _ in }) -> Project {
        var m = media, c = Clip(mediaID: media.id, duration: 2)
        change(&m, &c)
        return Project(media: [m], tracks: [Track(kind: .video, isMain: true, clips: [c])])
    }

    /// Mean 10-bit code values in the middle of each patch. The chart fills the width of a 1920x1080 canvas.
    static func read(_ buffer: CVPixelBuffer, _ count: Int) -> [SIMD3<Double>] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let side = 192
        func mean(_ plane: Int, _ cx: Int, _ cy: Int, _ step: Int, _ offset: Int) -> Double {
            let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!, row = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            var sum = 0.0
            for y in cy - 8..<cy + 8 { for x in cx - 8..<cx + 8 { sum += Double(base.load(fromByteOffset: y * row + (x * step + offset) * 2, as: UInt16.self) >> 6) } }
            return sum / 256
        }
        return (0..<count).map { i in
            let x = i % columns * side + side / 2, y = i / columns * side + side / 2
            return SIMD3(mean(0, x, y, 1, 0), mean(1, x / 2, y / 2, 2, 0), mean(1, x / 2, y / 2, 2, 1))
        }
    }

    static func rendered(_ project: Project, _ count: Int) async throws -> [SIMD3<Double>] {
        let cut = try await Cut(Timing(project), known: [:])
        let reader = try AVAssetReader(asset: cut.composition)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: cut.composition.tracks(withMediaType: .video),
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
        output.videoComposition = cut.visuals(project).0
        reader.add(output)
        reader.startReading()
        let buffer = try #require(output.copyNextSampleBuffer().flatMap(CMSampleBufferGetImageBuffer))
        return read(buffer, count)
    }
}

/// Runs colours through the kernel in float and reads them back.
func through(_ work: ColorWork, _ colors: [SIMD3<Float>], primaries: String? = nil, transfer: String? = nil) -> [SIMD3<Float>] {
    let context = CIContext(options: [.workingFormat: CIFormat.RGBAf, .workingColorSpace: NSNull()])
    let input = colors.map { SIMD4($0, 1) }, size = CGSize(width: colors.count, height: 1), row = colors.count * 16
    let image = CIImage(bitmapData: input.withUnsafeBytes { Data($0) }, bytesPerRow: row, size: size, format: .RGBAf, colorSpace: nil)
    var output = [SIMD4<Float>](repeating: .zero, count: colors.count)
    context.render(work.apply(to: image, primaries: primaries, transfer: transfer), toBitmap: &output, rowBytes: row,
                   bounds: CGRect(origin: .zero, size: size), format: .RGBAf, colorSpace: nil)
    return output.map { SIMD3($0.x, $0.y, $0.z) }
}

@Suite(.serialized) @MainActor
struct ColorTests {
    /// Near-black, greys, white, skin and saturated colours, in 10-bit Rec.709 code values.
    let codes: [SIMD3<Int>] = [[64, 512, 512], [68, 512, 512], [80, 514, 510], [120, 508, 517], [502, 512, 512], [940, 512, 512],
        [640, 440, 600], [420, 463, 577], [250, 409, 960], [674, 175, 118], [127, 960, 471], [738, 169, 553], [300, 480, 560], [860, 520, 505]]

    /// Exact Rec.709 or BT.2020 decoding of a 10-bit code.
    func rgb(_ c: SIMD3<Int>, kr: Double = 0.2126, kb: Double = 0.0722, full: Bool = false) -> SIMD3<Float> {
        let y = full ? Double(c.x) / 1023 : Double(c.x - 64) / 876, span = full ? 1023.0 : 896
        let b = y + Double(c.y - 512) / span * 2 * (1 - kb), r = y + Double(c.z - 512) / span * 2 * (1 - kr)
        return SIMD3(Float(r), Float((y - kr * r - kb * b) / (1 - kr - kb)), Float(b))
    }
    func code(_ c: SIMD3<Float>) -> SIMD3<Double> {
        let c = SIMD3<Double>(c.clamped(lowerBound: .zero, upperBound: .one)), y = (c * SIMD3(0.2126, 0.7152, 0.0722)).sum()
        return SIMD3(64 + 876 * y, 512 + 896 * (c.z - y) / 1.8556, 512 + 896 * (c.x - y) / 1.5748)
    }
    func far(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)) }

    @Test func rec709KeepsItsCodeValues() async throws {
        let chart = try await Chart(codes)
        let plain = try await Chart.rendered(chart.project(), codes.count)
        for (c, r) in zip(codes, plain) { #expect(far(SIMD3<Double>(c), r) <= 1, "\(c) \(r)") }

        // Whites above 940 are out of range, but a lower gain brings them back.
        let hot = try await Chart([[1000, 512, 512], [940, 512, 512]])
        let down = try await Chart.rendered(hot.project { $1.grade.gain.master = 0.8 }, 2)
        #expect(abs(down[0].x - (64 + 936 * 0.8)) <= 1 && abs(down[1].x - (64 + 876 * 0.8)) <= 1, "\(down)")

        // Layers blend as encoded values: half of white is 502.
        let half = try await Chart.rendered(hot.project { $1.opacity = 0.5; $1.grade.gain.master = 0.8; $1.scale = 1 }, 2)
        #expect(abs(half[1].x - (64 + 876 * 0.4)) <= 1, "\(half)")

        let skin = try await Chart(Array(repeating: [640, 440, 600], count: 60))
        for scale in [0.31, 0.5, 1.7] {
            // Patch 25 lies near the centre of the canvas.
            let r = try await Chart.rendered(skin.project { $1.scale = scale }, 26)[25]
            #expect(far(r, [640, 440, 600]) <= 1, "scale \(scale): \(r)")
        }
    }

    /// Luma 175 once came out as 184: the compositor used to convert between a tagged and a default curve.
    @Test func eightBitClipsKeepTheirCodeValues() async throws {
        for tags in [("bt709", "bt709", "bt709"), ("unknown", "unknown", "unknown"), ("bt709", "iec61966-2-1", "bt709")] {
            let chart = try await Chart([16, 40, 90, 175, 235].map { [$0 * 4, 512, 512] }, ["-c:v", "libx264", "-qp", "1", "-pix_fmt", "yuv420p"], tags: tags)
            let r = try await Chart.rendered(chart.project(), 5)
            for (y, c) in zip([16.0, 40, 90, 175, 235], r) { #expect(far(c, [y * 4, 512, 512]) <= 1, "\(tags) \(y) \(c)") }
        }
    }

    @Test func sourceTagsAreFollowed() async throws {
        // A log clip is read as recorded, whatever it is tagged with.
        for tags in [("bt709", "bt709", "bt709"), ("bt2020", "arib-std-b67", "bt2020nc"), ("bt2020", "smpte2084", "bt2020nc")] {
            let wide = tags.2 == "bt2020nc", chart = try await Chart(codes, tags: tags)
            var work = ColorWork()
            let colors = codes.map { wide ? rgb($0, kr: 0.2627, kb: 0.0593) : rgb($0) }
            work.input = .sLog3Cine
            let logged = try await Chart.rendered(chart.project { m, _ in m.input = .sLog3Cine }, codes.count)
            for (w, r) in zip(through(work, colors), logged) { #expect(far(code(w), r) <= 1.5, "log \(tags) \(code(w)) \(r)") }
            if !wide { continue }
            // Without a camera input, HLG and PQ become Rec.709.
            let trc = tags.1 == "smpte2084" ? kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ : kCVImageBufferTransferFunction_ITU_R_2100_HLG
            let sdr = through(ColorWork(), colors, primaries: kCVImageBufferColorPrimaries_ITU_R_2020 as String, transfer: trc as String)
            for (w, r) in zip(sdr, try await Chart.rendered(chart.project(), codes.count)) { #expect(far(code(w), r) <= 1.5, "hdr \(tags) \(code(w)) \(r)") }
        }
        // SD: another matrix and slightly other primaries.
        let sd = try await Chart(codes, tags: ("smpte170m", "bt709", "smpte170m"))
        let wanted = through(ColorWork(), codes.map { rgb($0, kr: 0.299, kb: 0.114) }, primaries: kCVImageBufferColorPrimaries_SMPTE_C as String)
        for (w, r) in zip(wanted, try await Chart.rendered(sd.project(), codes.count)) { #expect(far(code(w), r) <= 1.5, "sd \(code(w)) \(r)") }
        // Full range, as many cameras record.
        let full = try await Chart(codes, ["-c:v", "libx265", "-x265-params", "log-level=none:qp=1", "-tag:v", "hvc1", "-pix_fmt", "yuv420p10le"], range: "pc")
        for (c, r) in zip(codes, try await Chart.rendered(full.project(), codes.count)) { #expect(far(code(rgb(c, full: true)), r) <= 2.5, "full \(c) \(code(rgb(c, full: true))) \(r)") }
    }

    /// 10-bit codes for 0%, 18% and 90% reflectance, from the makers' papers. 18% has to land on 0.18 to the power 1/2.4.
    @Test func cameraCurvesHitThePublishedValues() {
        let published: [(ColorInput, Double, Double, Double)] = [
            (.sLog3Cine, 95, 420, 598), (.sLog3, 95, 420, 598), (.sLog2, 90, 347, 582), (.vLog, 128, 433, 602), (.cLog2, 95, 407, 575), (.cLog3, 128, 351, 577),
            (.logC3, 95, 400, 572), (.logC4, 95, 285, 428), (.fLog, 95, 470, 705), (.fLog2, 95, 400, 570), (.nLog, 127, 372, 603), (.dLog, 95, 408, 586), (.appleLog, 154, 500, 697),
        ]
        #expect(Set(published.map(\.0)).union([.rec709]) == Set(ColorInput.allCases))
        for (input, black, grey, white) in published {
            var work = ColorWork()
            work.input = input
            let c = through(work, [black, grey, white, 1023].map { SIMD3(repeating: Float($0 / 1023)) })
            // The published codes are rounded, and one code near black is a large step on a gamma scale.
            #expect(abs(c[0].x) < 0.08, "\(input) black \(c[0])")
            #expect(abs(c[1].x - 0.4894) < 0.004, "\(input) grey \(c[1])")
            #expect(abs(c[2].x - 0.8733) < 0.004, "\(input) white \(c[2])")
            #expect(abs(c[3].x - 1) < 0.0001, "\(input) clip \(c[3])")
            for v in c { #expect(abs(v.x - v.y) < 1e-4 && abs(v.z - v.y) < 1e-4, "\(input) greys stay neutral \(v)") }
        }
    }

    /// Computed with OpenColorIO 2.6 (first four) and colour-science 0.4.7, then our roll-off and the 1/2.4 power.
    @Test func cameraColoursMatchReferenceLibraries() {
        let table: [(ColorInput, SIMD3<Float>, SIMD3<Float>)] = [
            (.sLog3Cine, [0.48974, 0.45455, 0.42229], [0.71693, 0.58008, 0.48873]),
            (.sLog3Cine, [0.46725, 0.31378, 0.29130], [0.72133, 0.23396, 0.26385]),
            (.sLog3Cine, [0.63636, 0.63148, 0.61975], [0.92658, 0.92148, 0.90764]),
            (.cLog3, [0.43206, 0.39394, 0.36168], [0.71583, 0.57857, 0.48976]),
            (.cLog3, [0.39296, 0.24242, 0.22190], [0.71982, 0.23522, 0.26273]),
            (.cLog3, [0.63441, 0.62854, 0.61486], [0.92685, 0.92152, 0.90774]),
            (.logC3, [0.46725, 0.42913, 0.40078], [0.71837, 0.57879, 0.48952]),
            (.logC3, [0.44379, 0.26295, 0.26002], [0.72107, 0.23409, 0.26369]),
            (.logC3, [0.60997, 0.60411, 0.59335], [0.92714, 0.92124, 0.90757]),
            (.logC4, [0.33724, 0.31378, 0.28446], [0.71684, 0.57879, 0.48870]),
            (.logC4, [0.31281, 0.20723, 0.18377], [0.72196, 0.23111, 0.26423]),
            (.logC4, [0.46041, 0.45748, 0.44575], [0.92648, 0.92141, 0.90669]),
            (.sLog3, [0.48583, 0.45455, 0.41935], [0.71791, 0.57907, 0.48929]),
            (.sLog3, [0.45455, 0.30694, 0.28055], [0.72096, 0.23439, 0.26344]),
            (.sLog3, [0.63636, 0.63148, 0.61877], [0.92741, 0.92106, 0.90742]),
            (.sLog2, [0.43500, 0.39492, 0.34995], [0.71753, 0.58056, 0.48850]),
            (.sLog2, [0.39394, 0.22581, 0.20137], [0.72013, 0.23427, 0.26301]),
            (.sLog2, [0.64125, 0.63539, 0.61681], [0.92715, 0.92183, 0.90750]),
            (.vLog, [0.49560, 0.46628, 0.43206], [0.71697, 0.58014, 0.48932]),
            (.vLog, [0.46823, 0.32454, 0.29912], [0.72153, 0.23287, 0.26353]),
            (.vLog, [0.63734, 0.63343, 0.62072], [0.92709, 0.92152, 0.90733]),
            (.cLog2, [0.46823, 0.43891, 0.41349], [0.71826, 0.57887, 0.49037]),
            (.cLog2, [0.43793, 0.30401, 0.28152], [0.72004, 0.23367, 0.26366]),
            (.cLog2, [0.61095, 0.60606, 0.59726], [0.92750, 0.92076, 0.90804]),
            (.fLog, [0.56403, 0.52102, 0.46823], [0.71791, 0.57855, 0.48920]),
            (.fLog, [0.52981, 0.31867, 0.29032], [0.72164, 0.23314, 0.26361]),
            (.fLog, [0.76051, 0.75562, 0.73509], [0.92859, 0.92308, 0.90864]),
            (.fLog2, [0.46725, 0.43597, 0.39785], [0.71880, 0.57860, 0.48996]),
            (.fLog2, [0.44184, 0.28641, 0.26491], [0.72012, 0.23427, 0.26462]),
            (.fLog2, [0.60802, 0.60411, 0.58944], [0.92720, 0.92134, 0.90730]),
            (.nLog, [0.46237, 0.42033, 0.37146], [0.71541, 0.58026, 0.48934]),
            (.nLog, [0.42815, 0.25904, 0.24047], [0.72147, 0.23425, 0.26363]),
            (.nLog, [0.65982, 0.65494, 0.63441], [0.92709, 0.92167, 0.90738]),
            (.dLog, [0.47605, 0.43988, 0.41153], [0.71584, 0.57900, 0.49076]),
            (.dLog, [0.45064, 0.27761, 0.27370], [0.72033, 0.23354, 0.26365]),
            (.dLog, [0.62463, 0.61975, 0.60802], [0.92650, 0.92146, 0.90683]),
            (.appleLog, [0.57674, 0.54154, 0.49560], [0.71641, 0.58057, 0.48839]),
            (.appleLog, [0.54839, 0.36461, 0.33822], [0.72226, 0.23290, 0.26321]),
            (.appleLog, [0.73998, 0.73607, 0.71945], [0.92704, 0.92181, 0.90794]),
        ]
        for (input, x, wanted) in table {
            var work = ColorWork()
            work.input = input
            let c = through(work, [x])[0]
            #expect(far(code(c), code(wanted)) < 0.5, "\(input) \(c) \(wanted)")
        }
    }

    @Test func gradeControls() {
        func run(_ change: (inout ColorGrade) -> Void, _ c: SIMD3<Float>) -> SIMD3<Float> {
            var work = ColorWork()
            change(&work.grade)
            return through(work, [c])[0]
        }
        func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool { abs(a - b).max() < 1e-4 }
        let odd: SIMD3<Float> = [-0.2, 0.37, 1.3]
        #expect(run({ _ in }, odd) == odd)
        #expect(run({ $0.pivot = 0.2 }, odd) == odd, "a pivot alone changes nothing")
        #expect(near(run({ $0.lift.master = 0.1 }, [0, 0.5, 1]), [0.1, 0.55, 1]), "lift holds white")
        #expect(near(run({ $0.gain.master = 1.2 }, [0, 0.5, 1]), [0, 0.6, 1.2]), "gain holds black")
        #expect(near(run({ $0.gamma.master = 1 }, [0, 0.25, 1]), [0, 0.5, 1]), "gamma holds both")
        #expect(near(run({ $0.offset.r = 0.1 }, [0.2, 0.2, 0.2]), [0.3, 0.2, 0.2]))
        #expect(near(run({ $0.contrast = 1.5 }, [0.435, 0.635, 0.235]), [0.435, 0.735, 0.135]))
        #expect(near(run({ $0.saturation = 0 }, [1, 0, 0]), SIMD3(repeating: 0.2126)))
        let red = run({ $0.hue = 360 }, [0.7, 0.2, 0.1])
        #expect(near(red, [0.7, 0.2, 0.1]))
        for grey: Float in [0.01, 0.18, 0.5, 0.95] {
            let g = run({ $0.lift.master = 0.05; $0.gamma.master = -0.3; $0.gain.master = 1.1; $0.offset.master = -0.02; $0.contrast = 1.3
                $0.saturation = 1.6; $0.hue = 70; $0.shadows = 0.8; $0.highlights = -0.9 }, SIMD3(repeating: grey))
            #expect(abs(g.x - g.y) < 1e-5 && abs(g.z - g.y) < 1e-5, "neutral stays neutral \(g)")
        }
        let warm = run({ $0.temperature = 0.5 }, SIMD3(repeating: 0.5)), pink = run({ $0.tint = 0.5 }, SIMD3(repeating: 0.5))
        #expect(warm.x > warm.y && warm.y > warm.z && pink.y < pink.x && pink.y < pink.z)
        // Extreme settings never turn a brighter grey into a darker one.
        for (s, h) in [(1.0, 1.0), (-1, -1), (1, -1), (-1, 1)] {
            var work = ColorWork()
            (work.grade.shadows, work.grade.highlights) = (s, h)
            let ramp = through(work, (0...200).map { SIMD3(repeating: Float($0) / 200) }).map(\.x)
            #expect(zip(ramp, ramp.dropFirst()).allSatisfy(<), "shadows \(s) highlights \(h)")
        }
    }

    @Test func cubeFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "luts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) throws -> URL {
            let url = folder.appending(path: name)
            try Data(text.utf8).write(to: url)
            return url
        }
        func run(_ url: URL, _ c: SIMD3<Float>, amount: Double = 1) throws -> SIMD3<Float> {
            var work = ColorWork()
            (work.cube, work.grade.lutAmount) = (try CubeFile(url), amount)
            return through(work, [c])[0]
        }
        func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool { abs(a - b).max() < 1e-4 }
        // Tetrahedral differs from trilinear here: only the white corner is 1.
        let corner = try write("corner.cube", "TITLE \"a b\"\r\n# note\r\nLUT_3D_SIZE 2\r\n" + String(repeating: "0 0 0\r\n", count: 7) + "1 1 1 # white\r\n")
        #expect(near(try run(corner, [0.8, 0.5, 0.3]), SIMD3(repeating: 0.3)))
        #expect(near(try run(corner, [0.8, 0.5, 0.3], amount: 0.5), [0.55, 0.4, 0.3]))
        #expect(near(try run(corner, [3, 3, 3]), .one), "input is held to the domain")
        let order = try write("order.cube", "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 0 0\n0 0 0\n0 0 0\n0 0 0\n0 0 0\n0 0 0\n")
        #expect(near(try run(order, [1, 0, 0]), [1, 0, 0]), "red runs fastest")
        let domain = try write("domain.cube", "DOMAIN_MIN -1 -1 -1\nDOMAIN_MAX 1 1 1\nLUT_1D_SIZE 3\n0 0 0\n.5 .5 .5\n1 1 0\n")
        #expect(near(try run(domain, [0, 0.5, 1]), [0.5, 0.75, 0]))
        let both = try write("both.cube", "LUT_1D_SIZE 2\nLUT_1D_INPUT_RANGE 0 1\nLUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE 0 1\n1 1 1\n0 0 0\n" + (0..<8).map { "\($0 & 1) \($0 >> 1 & 1) \($0 >> 2)\n" }.joined())
        #expect(near(try run(both, [0.2, 0.5, 1]), [0.8, 0.5, 0]), "the 1D part runs first")
        for (name, text) in [("short", "LUT_3D_SIZE 2\n0 0 0\n"), ("none", "0 0 0\n"), ("size", "LUT_3D_SIZE 1\n"), ("huge", "LUT_3D_SIZE 100000\n"), ("words", "LUT_1D_SIZE 2\n0 0 zero\n1 1 1\n"),
                             ("nan", "LUT_1D_SIZE 2\n0 0 nan\n1 1 1\n"), ("range", "LUT_1D_SIZE 2\nDOMAIN_MAX 0 0 0\n0 0 0\n1 1 1\n")] {
            let url = try write(name + ".cube", text)
            #expect { try CubeFile(url) } throws: { $0.localizedDescription.contains(name + ".cube") }
        }
        // A LUT that changes on disk is read again, after a second at most.
        let edited = try write("edited.cube", "LUT_1D_SIZE 2\n0 0 0\n1 1 1\n")
        #expect(try CubeFile.cached(edited).size1D == 2)
        _ = try write("edited.cube", "LUT_1D_SIZE 3\n0 0 0\n0 0 0\n1 1 1\n")
        try await Task.sleep(for: .milliseconds(1100))
        #expect(try CubeFile.cached(edited).size1D == 3)
        // A LUT that is gone is reported and stops an export.
        let chart = try await Chart([[502, 512, 512]]), gone = folder.appending(path: "gone.cube")
        let p = chart.project { $1.grade.lut = gone }
        await #expect { try await Preview().export(p, to: folder.appending(path: "x.mp4")) { _ in } } throws: { $0.localizedDescription.contains("gone.cube") }
        let preview = Preview()
        preview.sync(p)
        for _ in 0..<300 where preview.problem == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(preview.problem?.contains("gone.cube") == true)
        try Data(contentsOf: corner).write(to: gone)
        preview.sync(p)
        #expect(preview.problem == nil, "a restored LUT is found again")
    }

    private static func writePhoto(_ space: CGColorSpace, _ url: URL) {
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 16, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(colorSpace: space, components: [0.6, 0.4, 0.3, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let file = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, context.makeImage()!, nil)
        CGImageDestinationFinalize(file)
    }

    /// The codes a photo of one colour in `space` ends up with.
    private func photo(in space: CFString) async throws -> [Double] {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        Self.writePhoto(CGColorSpace(name: space)!, url)
        let media = Media(url: url, kind: .image, width: 64, height: 64)
        let p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [Clip(mediaID: media.id, duration: 2)])])
        // The square photo covers x 420 to 1500. Patch 5 lies inside it.
        let r = try await Chart.rendered(p, 6)[5]
        return [r.x, r.y, r.z]
    }

    // Plain arrays: a SIMD3<Double> kept across an await crashes this test (Swift 6.3).
    @Test func photosKeepTheirColours() async throws {
        let srgb = try await photo(in: CGColorSpace.sRGB), p3 = try await photo(in: CGColorSpace.displayP3)
        #expect(far(SIMD3(srgb), code([0.6, 0.4, 0.3])) <= 1.5, "\(srgb)")
        #expect(far(SIMD3(p3), code([0.6345, 0.3887, 0.2800])) <= 1.5, "\(p3)")
    }

    @Test func exportsKeepTheColours() async throws {
        let chart = try await Chart(codes)
        for format in ExportFormat.allCases {
            let url = chart.folder.appending(path: "\(format).mp4")
            try await Preview().export(chart.project(), to: url, format: format) { _ in }
            let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
            let description = try #require(try await track.load(.formatDescriptions).first)
            let tags = [kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionExtension_TransferFunction, kCMFormatDescriptionExtension_YCbCrMatrix]
                .map { CMFormatDescriptionGetExtension(description, extensionKey: $0) as? String }
            #expect(tags == ["ITU_R_709_2", "ITU_R_709_2", "ITU_R_709_2"])
            #expect(CMFormatDescriptionGetMediaSubType(description) == (format == .hevc10 ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264))
            let bits = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int
            #expect((bits ?? 8) == (format == .hevc10 ? 10 : 8))
            let media = try #require(await Editor().importFiles([url]).first)
            let p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [Clip(mediaID: media.id, duration: 2)])])
            let r = try await Chart.rendered(p, codes.count), worst = zip(codes, r).map { far(SIMD3<Double>($0), $1) }.max()!
            print("TIMING \(format) export, largest code error: \(worst)")
            #expect(worst <= (format == .hevc10 ? 2 : 4))
        }
    }
}
