import AVFoundation
import SwiftUI
import Testing
@testable import Kala

/// Grain on patterns whose clean version is known.
@Suite(.serialized, .enabled(if: NoiseStep.isSupported)) @MainActor
final class DenoiseTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "kala-noise-\(UUID().uuidString)")
    private let maker: PictureMaker
    private nonisolated static let strengths = NoiseSection.steps.map(\.strength).filter { $0 > 0 }

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        maker = PictureMaker(folder: folder.appending(path: "copies"))
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    // MARK: Films

    private nonisolated static let x264 = ["-c:v", "libx264", "-qp", "3", "-pix_fmt", "yuv420p"], x265 = ["-c:v", "libx265", "-x265-params", "log-level=none:qp=3", "-tag:v", "hvc1", "-pix_fmt", "yuv420p10le"]
    /// A test picture at the brightness of a night street.
    private static let night = "trim=end_frame=1,loop=-1:1,setpts=N/30/TB", dark = "format=yuv420p,lutyuv=y=16+(val-16)*0.25:u=128+(val-128)*0.5:v=128+(val-128)*0.5"
    private static let still = "testsrc2=s=1280x720:r=30,\(night),crop=640:360:200:200,\(dark)", moving = "testsrc2=s=1280x720:r=30,\(night),crop=640:360:7*n:3*n,\(dark)"
    private static let grain = ",noise=c0s=12:c0f=t:c1s=8:c1f=t:c2s=8:c2f=t"

    private func film(_ name: String, _ picture: String, _ codec: [String] = x264, frames: Int = 24, tags: (String, String, String) = ("bt709", "bt709", "bt709"), more: [String] = []) throws -> URL {
        let url = folder.appending(path: name), p = Process()
        (p.executableURL, p.arguments) = (URL(filePath: "/opt/homebrew/bin/ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", picture, "-frames:v", "\(frames)"] + more + codec + ["-color_primaries", tags.0, "-color_trc", tags.1, "-colorspace", tags.2, url.path])
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        return url
    }

    /// The frames of a file as `PictureWork` reads them.
    private func frames(_ url: URL) async throws -> [PictureFrame] {
        let asset = AVURLAsset(url: url), reader = try AVAssetReader(asset: asset), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]])
        reader.add(output)
        reader.startReading()
        var result: [PictureFrame] = []
        while let sample = output.copyNextSampleBuffer() { if let image = CMSampleBufferGetImageBuffer(sample) { result.append(PictureFrame(image: image, at: CMSampleBufferGetPresentationTimeStamp(sample))) } }
        try #require(reader.status == .completed)
        return result
    }

    private func worked(_ frames: [PictureFrame], _ step: NoiseStep) throws -> [PictureFrame] { try frames.flatMap(step.add) + step.finish() }

    /// The 10-bit values of one plane.
    private func values(_ frame: PictureFrame, plane: Int = 0) -> [Double] {
        CVPixelBufferLockBaseAddress(frame.image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame.image, .readOnly) }
        let base = CVPixelBufferGetBaseAddressOfPlane(frame.image, plane)!, row = CVPixelBufferGetBytesPerRowOfPlane(frame.image, plane), width = CVPixelBufferGetWidthOfPlane(frame.image, plane) * (plane + 1)
        return (0..<CVPixelBufferGetHeightOfPlane(frame.image, plane)).flatMap { y in (0..<width).map { Double(base.load(fromByteOffset: y * row + $0 * 2, as: UInt16.self) >> 6) } }
    }

    private func mean(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 - $1.1 } / Double(a.count) }
    private func apart(_ a: [Double], _ b: [Double]) -> Double { sqrt(zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } / Double(a.count)) }
    /// How much of the edges and fine lines of `clean` is in `picture`: 1 is all. Grain does not count, because it has nothing in common with them.
    private func detail(_ picture: [Double], _ clean: [Double], _ width: Int) -> Double {
        var both = 0.0, own = 0.0
        for y in 1..<clean.count / width - 1 { for x in 1..<width - 1 {
            let i = y * width + x
            func fine(_ v: [Double]) -> Double { v[i] - (v[i - 1] + v[i + 1] + v[i - width] + v[i + width]) / 4 }
            let c = fine(clean)
            (both, own) = (both + fine(picture) * c, own + c * c)
        } }
        return both / own
    }

    // MARK: Tests

    @Test(arguments: [false, true]) func grainGoesAndDetailStays(_ moves: Bool) async throws {
        let picture = moves ? Self.moving : Self.still
        let clean = try await frames(film("clean.mp4", picture)), noisy = try await frames(film("noisy.mp4", picture + Self.grain))
        try #require(clean.count == 24 && noisy.count == 24)
        var left: [Double] = []
        // From the third frame of a shot on, it has settled.
        for strength in Self.strengths {
            let result = try worked(noisy, NoiseStep(strength: strength))
            var before = 0.0, after = 0.0, color = 0.0, kept = 0.0, shift = 0.0
            for i in [4, 12, 20] {
                let (c, n, r) = (values(clean[i]), values(noisy[i]), values(result[i]))
                (before, after, kept, shift) = (before + apart(n, c), after + apart(r, c), kept + detail(r, c, 640) / 3, max(shift, abs(mean(r, n))))
                color += apart(values(result[i], plane: 1), values(clean[i], plane: 1)) / apart(values(noisy[i], plane: 1), values(clean[i], plane: 1)) / 3
                #expect(abs(mean(values(result[i], plane: 1), values(noisy[i], plane: 1))) < 0.8)
            }
            left.append(after / before)
            print("TIMING noise \(moves ? "moving" : "still") \(strength): grain \(before / 3) -> \(after / 3) (\(after / before)), colour \(color), detail \(kept), brightness \(shift)")
            #expect(kept > 0.9 && shift < 0.6 && color < 0.8)
        }
        #expect(left[0] < 0.7 && left[1] < left[0] - 0.1 && left[2] < left[1] - 0.05, "\(left)")
        // A clean picture has nothing to lose.
        let same = try worked(clean, NoiseStep(strength: 1))
        for i in [4, 12, 20] { #expect(detail(values(same[i]), values(clean[i]), 640) > 0.97) }
    }

    /// A bar that is a little brighter than the night goes over it. Behind it the picture must be the night again.
    @Test func movingThingsLeaveNoTrail() async throws {
        let noisy = try await frames(film("bar.mp4", "color=0x202020:s=640x360:r=30,format=yuv420p,lutyuv=y=36[a];color=white:s=40x360:r=30,format=yuv420p,lutyuv=y=51[b];[a][b]overlay=x=100+6*n:y=0" + Self.grain))
        for strength in Self.strengths {
            let result = try worked(noisy, NoiseStep(strength: strength))
            for i in [10, 18] {
                let v = values(result[i]), edge = 100 + 6 * i
                func level(_ columns: Range<Int>) -> Double { columns.reduce(0) { sum, x in sum + (0..<360).reduce(0) { $0 + v[$1 * 640 + x] } } / Double(columns.count * 360) }
                let night = level(560..<640), bar = level(edge + 10..<edge + 30) - night, near = (level(edge - 7..<edge - 1) - night) / bar, far = (level(edge - 40..<edge - 10) - night) / bar
                print("TIMING trail \(strength), frame \(i): bar \(bar), behind it \(near), farther \(far)")
                #expect(abs(bar - 60) < 3 && near < 0.04 && abs(far) < 0.02)
            }
        }
    }

    @Test func aShotKnowsNothingOfTheOneBefore() async throws {
        let a = try await frames(film("a.mp4", Self.moving + Self.grain, frames: 7)), b = try await frames(film("b.mp4", Self.still + Self.grain, frames: 6))
        let step = NoiseStep(strength: 1), offset = a.last!.at + CMTime(value: 1, timescale: 30)
        let after = b.map { PictureFrame(image: $0.image, at: $0.at + offset) }, both = try worked(a, step) + worked(after, step), alone = try worked(a, NoiseStep(strength: 1)) + worked(b, NoiseStep(strength: 1))
        #expect(both.map(\.at) == (a + after).map(\.at))
        for (x, y) in zip(both, alone) { #expect(values(x) == values(y) && values(x, plane: 1) == values(y, plane: 1)) }
        // Shots of one, two and three frames, and none.
        for count in 0...3 { #expect(try worked(Array(a.prefix(count)), step).map(\.at) == a.prefix(count).map(\.at)) }
        #expect(try values(worked([a[0]], step)[0]) == values(a[0]))
    }

    @Test func aCutInAFileStaysSharp() async throws {
        let night = "\(Self.still),trim=end_frame=8", day = "testsrc2=s=640x360:r=30,format=yuv420p,trim=end_frame=8", join = "[a];\(day)%[b];[a][b]concat"
        let clean = try film("clean.mp4", night + join.replacing("%", with: ""), frames: 16), noisy = try film("noisy.mp4", night + Self.grain + join.replacing("%", with: Self.grain), frames: 16)
        let copy = folder.appending(path: "copy.mov")
        try await PictureMaker.write(PicturePart(url: noisy, work: PictureWork(noise: 1), from: 0, to: 1), to: copy) { _ in }
        let (c, n, r) = (try await frames(clean), try await frames(noisy), try await frames(copy))
        try #require(c.count == 16 && r.count == 16)
        for i in c.indices { #expect(apart(values(r[i]), values(c[i])) < apart(values(n[i]), values(c[i])), "frame \(i)") }
    }

    @Test func everyFrameKeepsItsTime() async throws {
        for (name, more) in [("a.mp4", []), ("b.mov", ["-r", "24000/1001"]), ("uneven.mov", ["-vf", "select=not(eq(mod(n\\,5)\\,1))", "-fps_mode", "vfr"])] as [(String, [String])] {
            let url = try film(name, Self.moving + Self.grain, frames: 50, more: more), copy = folder.appending(path: "copy-\(name).mov")
            try await PictureMaker.write(PicturePart(url: url, work: PictureWork(noise: 0.7), from: 0, to: 3), to: copy) { _ in }
            let (old, new) = (try await frames(url), try await frames(copy))
            #expect(old.count == 50 && old.count == new.count)
            for (a, b) in zip(old, new) { #expect(abs((a.at - b.at).seconds) < 1.0 / 80000, "\(name) \(a.at.seconds) \(b.at.seconds)") }
        }
    }

    /// Numbers and tags of the file stay, and the compositor makes the same of both.
    @Test func coloursStay() async throws {
        let codes = [[64, 512, 512], [150, 512, 512], [420, 512, 512], [600, 500, 530], [940, 512, 512], [300, 600, 440], [500, 420, 640], [180, 540, 500]].map { SIMD3($0[0], $0[1], $0[2]) }
        let hlg = ("bt2020", "arib-std-b67", "bt2020nc"), pq = ("bt2020", "smpte2084", "bt2020nc"), rec709 = ("bt709", "bt709", "bt709"), none = ("unknown", "unknown", "unknown")
        for (name, codec, tags, range, input) in [("709 8 bit", Self.x264, rec709, "tv", nil), ("untagged 8 bit", Self.x264, none, "tv", nil), ("709 10 bit", Self.x265, rec709, "tv", nil), ("untagged 10 bit", Self.x265, none, "tv", nil),
            ("HLG", Self.x265, hlg, "tv", nil), ("PQ", Self.x265, pq, "tv", nil), ("log", Self.x265, rec709, "tv", .sLog3Cine), ("log, full range", Self.x265, none, "pc", .sLog3Cine)] as [(String, [String], (String, String, String), String, ColorInput?)] {
            let chart = try await Chart(codes, codec, tags: tags, range: range)
            defer { try? FileManager.default.removeItem(at: chart.folder) }
            let old = try await frames(chart.media.url), before = marks(old[0]), step = try worked(old, NoiseStep(strength: 1))
            for (a, b) in zip(old, step) {
                #expect(values(a) == values(b) && values(a, plane: 1) == values(b, plane: 1), "\(name)")
                for mode in [CVAttachmentMode.shouldPropagate, .shouldNotPropagate] { #expect(CVBufferCopyAttachments(a.image, mode).map { $0 as NSDictionary } == CVBufferCopyAttachments(b.image, mode).map { $0 as NSDictionary }, "\(name)") }
                #expect(CVPixelBufferGetPixelFormatType(b.image) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            }
            var p = chart.project { m, _ in if let input { m.input = input } }
            let plain = try await Chart.rendered(p, codes.count)
            p.tracks[0].clips[0].denoise = 1
            try await maker.finish(p.pictureParts())
            let copy = try #require(p.pictureParts().first.flatMap(PictureMaker.known))
            #expect(Timing(p).tracks.values.joined().allSatisfy { $0.picture == copy })
            for (a, b) in zip(plain, try await Chart.rendered(p, codes.count)) { #expect((0..<3).allSatisfy { abs(a[$0] - b[$0]) <= 3 }, "\(name) \(a) \(b)") }
            #expect([before, before] == [marks(old[0]), marks(try await frames(copy.url)[0])], "\(name)")
        }
        // macOS takes untagged HD for something else than untagged SD.
        let hd = try film("hd.mp4", "testsrc2=s=1280x720:r=30", frames: 3, tags: none), copy = folder.appending(path: "hd-copy.mov")
        try await PictureMaker.write(PicturePart(url: hd, work: PictureWork(noise: 1), from: 0, to: 1), to: copy) { _ in }
        #expect(marks(try await frames(hd)[0]) == marks(try await frames(copy)[0]))
        func marks(_ frame: PictureFrame) -> [String?] { [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey].map { CVBufferCopyAttachment(frame.image, $0, nil) as? String } }
    }

    @Test func previewAndExportShowTheSame() async throws {
        let clean = try await #require(Editor().importFiles([try film("clean.mp4", Self.moving, frames: 45)]).first), noisy = try await #require(Editor().importFiles([try film("noisy.mp4", Self.moving + Self.grain, frames: 45)]).first)
        func shown(_ asset: AVAsset, _ picture: AVVideoComposition? = nil) async throws -> [Double] {
            let generator = AVAssetImageGenerator(asset: asset)
            (generator.videoComposition, generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (picture, .zero, .zero)
            let image = try await generator.image(at: CMTime(value: 20, timescale: 30)).image
            let context = try #require(CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 640, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: 640, height: 360))
            return UnsafeRawBufferPointer(start: context.data!, count: 640 * 360).map(Double.init)
        }
        let preview = Preview()
        preview.pictures.copies.folder = maker.copies.folder
        var results: [[Double]] = []
        for (media, strength) in [(clean, nil), (noisy, nil), (noisy, 1)] as [(Media, Double?)] {
            let p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [Clip(mediaID: media.id, duration: 40, denoise: strength)])]), url = folder.appending(path: "out.mov")
            _ = try await preview.export(p, to: url, preset: .master, loudness: false) { _ in }
            let cut = try await Cut(Timing(p), known: [:])
            let (seen, written) = (try await shown(cut.composition, cut.picture(p)), try await shown(AVURLAsset(url: url)))
            #expect(apart(seen, written) < 1.5, "\(String(describing: strength)): \(apart(seen, written))")
            results.append(seen)
        }
        #expect(apart(results[2], results[0]) < 0.6 * apart(results[1], results[0]))
    }

    @Test func aSizeTheFilterRefusesIsTold() async throws {
        let small = try film("small.mp4", "testsrc2=s=128x96:r=30", frames: 60), media = Media(url: small, kind: .video, seconds: 2, fps: 30)
        let p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [Clip(mediaID: media.id, duration: 30, denoise: 1)])])
        // The first call only looks for copies on disk.
        maker.want(p.pictureParts()) { self.maker.want(p.pictureParts()) {} }
        for _ in 0..<300 { if case .failed = maker.state(of: p.pictureParts()) { break }; try await Task.sleep(for: .milliseconds(20)) }
        guard case .failed(let reason) = maker.state(of: p.pictureParts()) else { Issue.record("no failure"); return }
        #expect(reason.hasPrefix("Noise cannot be reduced at 128 x 96. The picture must be between 160 x 64 and "))
        #expect(Timing(p).tracks.values.joined().allSatisfy { $0.picture == nil })
    }

    @Test func cancelStopsAtOnce() async throws {
        let url = try film("long.mp4", "testsrc2=s=1920x1080:r=30", ["-c:v", "h264_videotoolbox", "-b:v", "20M"], frames: 600), copy = folder.appending(path: "copy.mov")
        let (begun, begin) = AsyncStream<Void>.makeStream()
        let work = Task { try await PictureMaker.write(PicturePart(url: url, work: PictureWork(noise: 1), from: 0, to: 20), to: copy) { if $0 > 0.02 { begin.yield() } } }
        for await _ in begun { break }
        let clock = ContinuousClock.now
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(ContinuousClock.now - clock < .seconds(1))
    }

    private nonisolated static func memory() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1e6
    }

    /// How fast it is and how much memory it takes. `KALA_NOISE_SPEED` turns it on.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_NOISE_SPEED"] != nil)) func speed() async throws {
        for (size, frames) in [("1920x1080", 60), ("1920x1080", 240), ("3840x2160", 60), ("3840x2160", 150)] {
            let url = try film("\(size)-\(frames).mp4", "testsrc2=s=\(size):r=30,noise=c0s=12:c0f=t", ["-c:v", "hevc_videotoolbox", "-b:v", "80M", "-pix_fmt", "yuv420p", "-tag:v", "hvc1"], frames: frames)
            for work in [PictureWork(noise: 1), PictureWork()] {
                let before = Self.memory(), clock = ContinuousClock.now
                let peak = Task.detached { var top = 0.0; while !Task.isCancelled { top = max(top, Self.memory()); try? await Task.sleep(for: .milliseconds(5)) }; return top }
                try await PictureMaker.write(PicturePart(url: url, work: work, from: 0, to: 60), to: folder.appending(path: UUID().uuidString + ".mov")) { _ in }
                let time = ContinuousClock.now - clock
                peak.cancel()
                print("TIMING \(size), \(frames) frames, noise \(work.noise ?? 0): \(time / frames) a frame, memory \(Int(before)) MB, at most \(Int(await peak.value)) MB")
            }
        }
    }

    /// Pictures of the inspector to look at: off, at work, done, several clips and failed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func render() async throws {
        let editor = Editor(file: folder.appending(path: "project.json"))
        editor.preview.pictures.copies.folder = maker.copies.folder
        let media = await editor.importFiles([try film("a.mp4", Self.moving + Self.grain, frames: 60), try film("long.mp4", "testsrc2=s=1920x1080:r=30", ["-c:v", "h264_videotoolbox", "-b:v", "20M"], frames: 900), try film("small.mp4", "testsrc2=s=128x96:r=30", frames: 60)])
        var start = 0
        let clips = zip(media, [50, 800, 50]).map { media, length in defer { start += length }; return Clip(mediaID: media.id, start: start, duration: length) }
        editor.edit { $0 = Project(media: media, tracks: [Track(kind: .video, isMain: true, clips: clips)]) }
        func shot(_ chosen: [Int], _ strength: Double?, _ name: String) async throws {
            editor.selection = Set(chosen.map { clips[$0].id })
            if let strength { editor.updateSelection("noise") { $0.denoise = strength } }
            let view = Inspector(editor: editor, tab: "Video").modifier(PanelStyle()).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).environment(\.colorScheme, .dark)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 560), styleMask: [.borderless], backing: .buffered, defer: true)
            (window.appearance, window.isReleasedWhenClosed, window.contentView) = (NSAppearance(named: .darkAqua), false, NSHostingView(rootView: view))
            try await Task.sleep(for: .milliseconds(2000))
            try WindowTests().save(window.contentView!, "noise-" + name)
            window.close()
        }
        try await shot([0], nil, "off")
        try await shot([0], 0.7, "done")
        try await shot([0, 1], nil, "several")
        try await shot([2], 0.1, "failed")
        try await shot([1], 1, "working")
    }
}
