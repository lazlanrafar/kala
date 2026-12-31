import AVFoundation
import SwiftUI
import Testing
@testable import Kala

@Suite(.serialized) @MainActor
final class SlowMotionTests {
    nonisolated static let works = BetweenStep.supported
    private nonisolated static let ten = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    private let folder = FileManager.default.temporaryDirectory.appending(path: "kala-slow-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A light square of 60 by 60 on grey. Its left edge is at 48 and moves 8 to the right with each frame.
    private func film(_ name: String = "a.mov", fps: String = "24", seconds: Double = 2, size: String = "640x360", more: String = "", tags: [String] = ["bt709", "bt709", "bt709"], codec: [String] = ["-c:v", "libx264", "-qp", "4"]) throws -> Media {
        let url = folder.appending(path: name), p = Process()
        (p.executableURL, p.arguments) = (URL(filePath: "/opt/homebrew/bin/ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "color=0x404850:s=\(size):r=\(fps):d=\(seconds)", "-f", "lavfi", "-i", "color=0xe0d0b0:s=60x60:r=\(fps):d=\(seconds)",
            "-filter_complex", "[0][1]overlay=x='40+8*n':y=150:eval=frame,format=yuv420p\(more)"] + codec
            + (tags.isEmpty ? [] : ["-color_primaries", tags[0], "-color_trc", tags[1], "-colorspace", tags[2]]) + [url.path])
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        let parts = size.split(separator: "x").map { Double($0)! }
        return Media(url: url, kind: .video, seconds: seconds, fps: fps == "30000/1001" ? 29.97 : Double(fps), width: parts[0], height: parts[1])
    }

    private func project(_ media: Media, _ clips: [Clip], _ rate: FrameRate) -> Project { Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: clips)], rate: rate) }

    /// Every frame of a file, or of its part from a second on.
    private func frames(_ url: URL, from: Double = 0) async throws -> [PictureFrame] {
        let asset = AVURLAsset(url: url), track = try #require(try await asset.loadTracks(withMediaType: .video).first), reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: Self.ten, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]])
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 90000), end: .positiveInfinity)
        reader.startReading()
        var result: [PictureFrame] = []
        while let sample = output.copyNextSampleBuffer() { if let image = CMSampleBufferGetImageBuffer(sample) { result.append(PictureFrame(image: image, at: CMSampleBufferGetPresentationTimeStamp(sample))) } }
        return result
    }

    /// The levels of light and colour, 0 to 1023.
    private func levels(_ image: CVPixelBuffer) -> (light: [[Int]], tint: [[Int]]) {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        func plane(_ p: Int) -> [[Int]] {
            (0..<CVPixelBufferGetHeightOfPlane(image, p)).map { y in
                let row = (CVPixelBufferGetBaseAddressOfPlane(image, p)! + y * CVPixelBufferGetBytesPerRowOfPlane(image, p)).assumingMemoryBound(to: UInt16.self)
                return (0..<CVPixelBufferGetWidthOfPlane(image, p) * (p + 1)).map { Int(row[$0] >> 6) }
            }
        }
        return (plane(0), plane(1))
    }

    /// One line of light.
    private func line(_ image: CVPixelBuffer, _ y: Int) -> [Int] {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let row = (CVPixelBufferGetBaseAddressOfPlane(image, 0)! + y * CVPixelBufferGetBytesPerRowOfPlane(image, 0)).assumingMemoryBound(to: UInt16.self)
        return (0..<CVPixelBufferGetWidth(image)).map { Int(row[$0] >> 6) }
    }

    /// The left edge of the square, from the weight of all that is light.
    private func edge(_ image: CVPixelBuffer) -> Double {
        var (sum, weight) = (0.0, 0.0)
        for y in stride(from: 160, to: 200, by: 5) { for (x, v) in line(image, y).enumerated() where v > 400 { sum += Double(x) * Double(v - 300); weight += Double(v - 300) } }
        return sum / weight - 29.5
    }

    /// A picture made from levels.
    private func picture(_ width: Int = 640, _ height: Int = 360, tags: [CFString: CFString] = [:], light: (Int, Int) -> Int, tint: (Int, Int) -> (Int, Int) = { _, _ in (512, 512) }) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, Self.ten, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
        let image = try #require(made)
        for (key, value) in tags { CVBufferSetAttachment(image, key, value, .shouldPropagate) }
        CVPixelBufferLockBaseAddress(image, [])
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        for p in 0..<2 {
            for y in 0..<CVPixelBufferGetHeightOfPlane(image, p) {
                let row = (CVPixelBufferGetBaseAddressOfPlane(image, p)! + y * CVPixelBufferGetBytesPerRowOfPlane(image, p)).assumingMemoryBound(to: UInt16.self)
                for x in 0..<CVPixelBufferGetWidthOfPlane(image, p) {
                    if p == 0 { row[x] = UInt16(light(x, y) << 6) } else { let c = tint(x, y); (row[2 * x], row[2 * x + 1]) = (UInt16(c.0 << 6), UInt16(c.1 << 6)) }
                }
            }
        }
        return image
    }

    /// Light at the time of a frame, with a square that moves so that no two are the same.
    private func moving(_ n: Int) throws -> CVPixelBuffer { try picture(light: { x, y in (40 + 8 * n..<100 + 8 * n).contains(x) && (150..<210).contains(y) ? 850 : 300 }) }

    // MARK: Which moments

    /// What the viewer gets: at every frame of the project a picture of that moment, so that all steps are equally large.
    @Test(.enabled(if: works), arguments: [23.976, 24, 25, 29.97, 30, 50, 60], [FrameRate.r24, .r2997, .r30, .r60]) func everyFrameShowsItsMoment(_ fps: Double, _ rate: FrameRate) throws {
        let media = Media(url: URL(filePath: "/a.mov"), kind: .video, seconds: 60, fps: fps), exact = fps == 23.976 ? 24000 / 1001.0 : fps == 29.97 ? 30000 / 1001.0 : fps
        for tenths in 1...20 {
            for start in [0, 7, 100, 301] {
                let clip = Clip(mediaID: media.id, duration: 200, sourceIn: start, speed: Double(tenths) / 10, smooth: true), p = project(media, [clip], rate), need = rate.fps / (fps * clip.speed)
                guard let moments = p.moments(clip, media) else { #expect(need < 1.02); continue }
                let real = (0...Int(60 * exact)).map { Double($0) / exact }, from = Double(start) / rate.fps, to = from + 200 * clip.speed / rate.fps
                var all: [Double] = []
                for (a, b) in zip(real, real.dropFirst()) where b > from - 1 && a < to { all += [a] + moments.times(from: a, to: b) }
                #expect(zip(all, all.dropFirst()).allSatisfy { $1 - $0 > 0.0004 })
                let wanted = (0..<200).map { from + Double($0) * clip.speed / rate.fps }, shown = wanted.map { t in all.last { $0 <= t + 0.001 }! }
                let each = (need / 12).rounded(.up), late = zip(wanted, shown).map { $0 - $1 }
                // An even division can stay behind by less than one step, always the same one.
                #expect(late.allSatisfy { $0 < moments.step + 0.0001 }, "\(fps) at \(clip.speed) in \(rate.rawValue)")
                if each == 1 {
                    let odd = zip(shown, shown.dropFirst()).filter { abs($1 - $0 - moments.step) > 0.0021 }.count
                    #expect(odd <= 1, "\(fps) at \(clip.speed) in \(rate.rawValue): \(odd) uneven steps")
                }
                // No more than are shown, or 4K would not play.
                #expect(all.filter { $0 >= from && $0 <= to }.count <= 203 + Int(200 / need))
            }
        }
    }

    @Test(.enabled(if: works)) func onlyClipsThatNeedFramesGetThem() {
        let media = Media(url: URL(filePath: "/a.mov"), kind: .video, seconds: 20, fps: 24)
        func moments(_ speed: Double, _ rate: FrameRate, _ change: (inout Clip) -> Void = { _ in }) -> Moments? {
            var clip = Clip(mediaID: media.id, duration: 60, speed: speed, smooth: true)
            change(&clip)
            return project(media, [clip], rate).pictureParts().first?.work.between
        }
        #expect(moments(1, .r24) == nil && moments(2, .r60)?.shift != nil && moments(1, .r30)?.times(from: 0, to: 1 / 24.0).count == 1)
        #expect(moments(0.5, .r24)?.times(from: 0, to: 1 / 24.0) == [1 / 48.0])
        #expect(moments(0.1, .r24)?.times(from: 0, to: 1 / 24.0).count == 9 && moments(0.1, .r60)?.times(from: 0, to: 1 / 24.0).count == 8)
        #expect(moments(0.5, .r24) { $0.frozen = true } == nil && moments(0.5, .r24) { $0.audioOnly = true } == nil && moments(0.5, .r24) { $0.smooth = false } == nil)
        // A trim of whole frames asks for the same moments at the usual speeds.
        #expect(moments(0.5, .r30) == moments(0.5, .r30) { $0.sourceIn = 7 } && moments(0.4, .r30) == moments(0.4, .r30) { $0.sourceIn = 2 })
        #expect(project(Media(url: media.url, kind: .video, seconds: 20, fps: 5), [Clip(duration: 60, smooth: true)], .r30).pictureParts().isEmpty)
    }

    // MARK: The new frames

    @Test(.enabled(if: works)) func aShapeLandsBetween() async throws {
        let media = try film(), clip = Clip(mediaID: media.id, duration: 48, speed: 0.5, smooth: true), p = project(media, [clip], .r24)
        let part = try #require(p.pictureParts().first), url = folder.appending(path: "copy.mov")
        try await PictureMaker.write(part, to: url) { _ in }
        let real = try await frames(media.url), all = try await frames(url)
        try #require(real.count == 48 && all.count == 95)
        for (n, frame) in all.enumerated() {
            #expect(abs(frame.at.seconds - Double(n) / 48) < 0.00001)
            #expect(abs(edge(frame.image) - (48 + 4 * Double(n))) < 0.3, "frame \(n) at \(edge(frame.image))")
        }
        // The real ones are what the codec makes of them, and the new ones differ no more.
        func off(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double { let (a, b) = (levels(a).light.joined(), levels(b).light.joined()); return Double(zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) }) / Double(a.count) }
        for n in stride(from: 0, to: 48, by: 7) { #expect(off(real[n].image, all[2 * n].image) < 1.5) }
        for n in stride(from: 1, to: 95, by: 12) {
            let (a, b) = (levels(all[n - 1].image), levels(all[n].image))
            #expect(abs(a.light[20][20] - b.light[20][20]) <= 2 && abs(a.tint[20][20] - b.tint[20][20]) <= 2 && abs(a.tint[20][21] - b.tint[20][21]) <= 2)
        }
        if let out = ProcessInfo.processInfo.environment["KALA_RENDER"] { for n in 20...22 { try save(all[n].image, "between-\(n)", out) } }
    }

    private func save(_ image: CVPixelBuffer, _ name: String, _ folder: String) throws {
        let rep = NSBitmapImageRep(ciImage: CIImage(cvPixelBuffer: image))
        try rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: name + ".png"))
    }

    /// Above white and below black too, where cameras and log keep detail.
    @Test(.enabled(if: works), arguments: ["709", "hlg", "log", "none"]) func newFramesHaveTheSameColours(_ kind: String) throws {
        let tags: [CFString: CFString] = switch kind {
        case "709": [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2]
        case "hlg": [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_2100_HLG, kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_2020]
        case "log": [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_2020]
        default: [:]
        }
        let tints = [(512, 512), (420, 600), (640, 440), (380, 512), (512, 700), (200, 850)]
        func shot(_ grain: Int) throws -> CVPixelBuffer {
            // The lowest row changes, or the frames would count as the same one.
            try picture(tags: tags, light: { x, y in y >= 356 ? 500 + grain * 4 : 20 + x / 40 * 65 }, tint: { x, y in tints[min(5, y / 30)] })
        }
        let step = BetweenStep(Moments(step: 1 / 96.0)), first = try shot(0), second = try shot(1)
        #expect(try step.add(PictureFrame(image: first, at: .zero)).map(\.at) == [.zero])
        let result = try step.add(PictureFrame(image: second, at: CMTime(value: 1, timescale: 24)))
        try #require(result.count == 4 && result[3].image === second)
        let a = levels(first)
        for frame in result.dropLast() {
            #expect(CVPixelBufferGetPixelFormatType(frame.image) == Self.ten)
            #expect(CVBufferCopyAttachments(frame.image, .shouldPropagate) as NSDictionary? ?? [:] == CVBufferCopyAttachments(first, .shouldPropagate) as NSDictionary? ?? [:])
            let b = levels(frame.image)
            for x in 0..<16 { for y in 0..<6 {
                #expect(abs(a.light[y * 60 + 30][x * 40 + 20] - b.light[y * 60 + 30][x * 40 + 20]) <= 2, "light \(x) \(y) \(a.light[y * 60 + 30][x * 40 + 20]) \(b.light[y * 60 + 30][x * 40 + 20])")
                for c in 0..<2 { #expect(abs(a.tint[y * 30 + 15][x * 40 + 20 + c] - b.tint[y * 30 + 15][x * 40 + 20 + c]) <= 2, "tint \(x) \(y) \(a.tint[y * 30 + 15][x * 40 + 20 + c]) \(b.tint[y * 30 + 15][x * 40 + 20 + c])") }
            } }
        }
    }

    /// VideoToolbox moves colour at edges when a file says where its colour points are, as nearly all do.
    @Test(.enabled(if: works), arguments: [true, false]) func sharpColourEdgesStay(_ tagged: Bool) throws {
        var tags: [CFString: CFString] = [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2]
        if tagged { (tags[kCVImageBufferChromaLocationTopFieldKey], tags[kCVImageBufferChromaLocationBottomFieldKey]) = (kCVImageBufferChromaLocation_Left, kCVImageBufferChromaLocation_Left) }
        // Fields of 13 by 11 points of colour, and single lines of them below.
        func shot(_ grain: Int) throws -> CVPixelBuffer {
            try picture(tags: tags, light: { x, y in y >= 356 ? 500 + grain * 4 : 500 }, tint: { x, y in (y < 140 ? x / 13 + y / 11 : x + y) % 2 == 0 ? (380, 640) : (660, 420) })
        }
        let first = try shot(0), before = levels(first), colours = try Colours(640, 360), back = levels(try colours.video(try colours.rgb(first), like: first))
        #expect(zip(before.light.joined(), back.light.joined()).allSatisfy { abs($0 - $1) <= 1 } && zip(before.tint.joined(), back.tint.joined()).allSatisfy { abs($0 - $1) <= 1 })
        // The processor softens a little by itself, with and without the tag: 10 on a step of 280 when this was written.
        let step = BetweenStep(Moments(step: 1 / 48.0))
        _ = try step.add(PictureFrame(image: first, at: .zero))
        let new = levels(try step.add(PictureFrame(image: try shot(1), at: CMTime(value: 1, timescale: 24)))[0].image)
        let off = zip(before.tint[0..<130].joined(), new.tint[0..<130].joined()).map { abs($0 - $1) }
        #expect(off.max()! <= 15, "worst \(off.max()!), mean \(Double(off.reduce(0, +)) / Double(off.count))")
    }

    /// A phone changes its frame rate as it gets dark, and a screen recording stops when nothing moves.
    @Test(.enabled(if: works)) func unevenTimesAndPauses() throws {
        let step = BetweenStep(Moments(step: 0.02, shift: 0.5)), times = [0, 0.033, 0.075, 1.075, 1.115]
        var all: [Double] = []
        for (n, t) in times.enumerated() { all += try step.add(PictureFrame(image: try moving(n), at: CMTime(seconds: t, preferredTimescale: 90000))).map(\.at.seconds) }
        #expect(zip(all, [0, 0.01, 0.03, 0.033, 0.05, 0.07, 0.075, 1.075, 1.09, 1.11, 1.115]).allSatisfy { abs($0 - $1) < 0.00002 } && all.count == 11)
        // The same frame again.
        let twin = BetweenStep(Moments(step: 1 / 48.0)), frame = try moving(0)
        #expect(try twin.add(PictureFrame(image: frame, at: .zero)).count == 1)
        #expect(try twin.add(PictureFrame(image: try moving(0), at: CMTime(value: 1, timescale: 24))).count == 1)
        #expect(try twin.add(PictureFrame(image: try moving(1), at: CMTime(value: 2, timescale: 24))).count == 2)
        #expect(try twin.finish().isEmpty)
        #expect(try twin.add(PictureFrame(image: try moving(9), at: CMTime(value: 3, timescale: 24))).count == 1)
    }

    /// The square moves by a third of the gap at a third of the time.
    @Test(.enabled(if: works)) func theMomentDecidesThePlace() throws {
        let step = BetweenStep(Moments(step: 0.01, shift: 0.3))
        _ = try step.add(PictureFrame(image: try moving(0), at: .zero))
        let result = try step.add(PictureFrame(image: try moving(2), at: CMTime(value: 1, timescale: 25)))
        #expect(result.count == 5)
        for frame in result { #expect(abs(edge(frame.image) - (40 + 16 * frame.at.seconds * 25)) < 0.4, "\(frame.at.seconds) \(edge(frame.image))") }
    }

    @Test(.enabled(if: works)) func nothingMixesAcrossACut() async throws {
        let media = try film(more: ",negate=enable='gte(n,24)'"), p = project(media, [Clip(mediaID: media.id, duration: 48, speed: 0.5, smooth: true)], .r24), url = folder.appending(path: "copy.mov")
        try await PictureMaker.write(try #require(p.pictureParts().first), to: url) { _ in }
        let all = try await frames(url), shades = all.map { line($0.image, 20)[20] }, dark = try #require(shades.first), light = try #require(shades.last)
        #expect(light - dark > 300 && shades.allSatisfy { abs($0 - dark) <= 3 || abs($0 - light) <= 3 })
        #expect(all.count == 94 && all.last { line($0.image, 20)[20] < dark + 10 }!.at.seconds < 0.96)
    }

    // MARK: In the app

    @Test(.enabled(if: works)) func previewAndExportShowTheSame() async throws {
        let media = try film(), first = Clip(mediaID: media.id, duration: 30, speed: 0.5, smooth: true), second = Clip(mediaID: media.id, start: 30, duration: 20, sourceIn: 24, speed: 0.4, smooth: true)
        let editor = Editor(file: folder.appending(path: "project.json")), url = folder.appending(path: "out.mov")
        editor.preview.pictures.copies.folder = folder.appending(path: "copies")
        var p = project(media, [first, second], .r24)
        (p.ratio, p.name) = (.wide, "a")
        try await editor.preview.export(p, to: url, preset: .master) { _ in }
        #expect(Timing(p).tracks.values.joined().allSatisfy { $0.picture != nil })
        let cut = try await Cut(Timing(p), known: [:]), out = AVURLAsset(url: url)
        let preview = AVAssetImageGenerator(asset: cut.composition), written = AVAssetImageGenerator(asset: out)
        preview.videoComposition = cut.picture(p)
        for g in [preview, written] { (g.requestedTimeToleranceBefore, g.requestedTimeToleranceAfter, g.maximumSize) = (.zero, .zero, CGSize(width: 640, height: 360)) }
        /// The left edge of the square in the film.
        func edge(_ image: CGImage) throws -> Double {
            let context = try #require(CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 640, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 640, height: 360))
            let row = context.data!.assumingMemoryBound(to: UInt8.self) + 180 * 640, light = (0..<640).map { Double(max(0, Int(row[$0]) - 120)) }
            var sum = 0.0
            for (x, v) in light.enumerated() { sum += Double(x) * v }
            return sum / light.reduce(0, +) - 29.5
        }
        // Another size moves the edge by the same part of a pixel in all frames.
        let shift = try edge(await preview.image(at: .zero).image) - edge(await written.image(at: .zero).image)
        for frame in Array(stride(from: 0, to: 50, by: 3)) + [1, 29, 31, 49] {
            let wanted = frame < 30 ? 48 + 8 * 0.5 * Double(frame) : 48 + 8 * (24 + 0.4 * Double(frame - 30))
            let (a, b) = (try edge(await preview.image(at: p.rate.time(frame)).image), try edge(await written.image(at: p.rate.time(frame)).image))
            #expect(abs(a - wanted) < 0.6 && abs(b - wanted) < 0.6 && abs(a - b - shift) < 0.15, "frame \(frame): \(a) and \(b), not \(wanted)")
        }
    }

    @Test(.enabled(if: works)) func aCancelIsQuick() async throws {
        let media = try film(seconds: 20, size: "1280x720", codec: ["-c:v", "libx264", "-preset", "ultrafast"]), part = try #require(project(media, [Clip(mediaID: media.id, duration: 4000, speed: 0.1, smooth: true)], .r24).pictureParts().first)
        let maker = PictureMaker(folder: folder.appending(path: "copies"))
        maker.want([part]) {}
        for _ in 0..<3000 { if case .working(let share) = maker.state(of: [part]), share > 0 { break }; maker.want([part]) {}; try await Task.sleep(for: .milliseconds(20)) }
        guard case .working(let share) = maker.state(of: [part]), share > 0 else { Issue.record("it did not start"); return }
        let clock = ContinuousClock(), start = clock.now
        maker.want([]) {}
        #expect(maker.states.isEmpty)
        // The next work begins when the file of the last one is gone.
        while try !FileManager.default.contentsOfDirectory(atPath: maker.copies.folder.path).isEmpty, clock.now - start < .seconds(5) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(clock.now - start < .seconds(1))
    }

    @Test(.enabled(if: works)) func aSizeThatIsTooLargeIsTold() throws {
        let step = BetweenStep(Moments(step: 1 / 48.0))
        _ = try step.add(PictureFrame(image: try picture(64, 4400, light: { _, _ in 300 }), at: .zero))
        #expect(throws: EngineError.self) { try step.add(PictureFrame(image: try self.picture(64, 4400, light: { x, _ in 300 + x }), at: CMTime(value: 1, timescale: 24))) }
        // Odd and small ones work.
        for (width, height) in [(321, 181), (16, 16)] {
            let step = BetweenStep(Moments(step: 1 / 48.0))
            _ = try step.add(PictureFrame(image: try picture(width, height, light: { x, _ in 300 + x }), at: .zero))
            let result = try step.add(PictureFrame(image: try picture(width, height, light: { x, _ in 304 + x }), at: CMTime(value: 1, timescale: 24)))
            #expect(result.count == 2 && CVPixelBufferGetWidth(result[0].image) == width && abs(levels(result[0].image).light[height - 1][width - 1] - (301 + width)) <= 4)
        }
    }

    @Test(.enabled(if: works)) func theChoiceIsOneUndo() throws {
        let media = Media(url: URL(filePath: "/a.mov"), kind: .video, seconds: 20, fps: 24), clip = Clip(mediaID: media.id, duration: 60, speed: 0.5), editor = Editor(file: folder.appending(path: "project.json"))
        editor.edit { $0 = self.project(media, [clip], .r24) }
        editor.selection = [clip.id]
        editor.updateSelection("smooth") { $0.smooth = true }
        let saved = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(try #require(editor.project.clip(clip.id))))
        #expect(saved.smooth)
        editor.undo()
        #expect(editor.project.clip(clip.id)?.smooth == false)
    }

    // MARK: To look at

    /// Speed, memory and likeness, with SLOW_FILM: a file with many frames a second. Every tenth is taken, and the nine between are made and compared with the real ones.
    @Test(.enabled(if: works && ProcessInfo.processInfo.environment["SLOW_FILM"] != nil)) func measure() async throws {
        func memory() -> Double {
            var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
            _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
            return Double(info.phys_footprint) / 1e6
        }
        func noise(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
            for image in [a, b] { CVPixelBufferLockBaseAddress(image, .readOnly) }
            defer { for image in [a, b] { CVPixelBufferUnlockBaseAddress(image, .readOnly) } }
            var sum = 0.0, count = 0.0
            for y in stride(from: 0, to: CVPixelBufferGetHeight(a), by: 3) {
                func row(_ i: CVPixelBuffer) -> UnsafePointer<UInt16> { UnsafePointer((CVPixelBufferGetBaseAddressOfPlane(i, 0)! + y * CVPixelBufferGetBytesPerRowOfPlane(i, 0)).assumingMemoryBound(to: UInt16.self)) }
                let (one, two) = (row(a), row(b))
                for x in stride(from: 0, to: CVPixelBufferGetWidth(a), by: 3) { let d = Double(Int(one[x] >> 6) - Int(two[x] >> 6)); sum += d * d; count += 1 }
            }
            return 10 * log10(1023 * 1023 / max(sum / count, 0.001))
        }
        let path = ProcessInfo.processInfo.environment["SLOW_FILM"]!, film = Array(try await frames(URL(filePath: path)).prefix(61)), real = Array(stride(from: 0, to: film.count, by: 10)), before = memory(), clock = ContinuousClock()
        for parts in [2, 5, 10] {
            let work = BetweenStep(Moments(step: (film[10].at - film[0].at).seconds / Double(parts)))
            _ = try work.add(film[0])
            var likeness: [Double] = [], repeated: [Double] = [], peak = 0.0, took = Duration.zero
            for n in real.dropFirst() {
                let start = clock.now, new = try work.add(film[n])
                if n == 10 { print("MEASURE", parts, "first pair", clock.now - start) } else { took += clock.now - start }
                peak = max(peak, memory())
                for (i, frame) in new.dropLast().enumerated() {
                    let truth = film[n - 10 + (i + 1) * 10 / parts].image
                    likeness.append(noise(frame.image, truth))
                    repeated.append(noise(film[n - 10].image, truth))
                    if n == 40, i == (parts - 1) / 2, let out = ProcessInfo.processInfo.environment["KALA_RENDER"] { for (name, image) in [("before", film[30].image), ("new", frame.image), ("truth", truth), ("after", film[40].image)] { try save(image, "\(parts)-\(name)", out) } }
                }
            }
            let mean = { (v: [Double]) in String(format: "%.1f dB", v.reduce(0, +) / Double(v.count)) }
            print("MEASURE", parts, "each new frame", took / ((real.count - 2) * (parts - 1)), "like the real one", mean(likeness), "worst", mean([likeness.min()!]), "repeated", mean(repeated), "memory \(Int(before)) to \(Int(peak)) MB")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func renderSettings() async throws {
        let media = try film(seconds: 20), clip = Clip(mediaID: media.id, duration: 100, speed: 0.5), editor = Editor(file: folder.appending(path: "project.json")), bad = folder.appending(path: "bad.mov")
        editor.preview.pictures.copies.folder = folder.appending(path: "copies")
        try Data("no film".utf8).write(to: bad)
        var broken = media
        broken.url = bad
        func shot(_ name: String) async throws {
            let host = NSHostingView(rootView: Inspector(editor: editor, tab: "Speed").modifier(PanelStyle()).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.contentView = host
            try await Task.sleep(for: .milliseconds(300))
            try WindowTests().save(host, name)
        }
        for (name, media, speed, smooth) in [("slow-off", media, 0.5, false), ("slow-useless", media, 1, false), ("slow-on", media, 0.1, true), ("slow-failed", broken, 0.5, true)] {
            var clip = clip
            (clip.speed, clip.smooth) = (speed, smooth)
            editor.edit { $0 = self.project(media, [clip], .r24) }
            editor.selection = [clip.id]
            for _ in 0..<400 where smooth {
                switch editor.preview.pictures.state(of: editor.project.pictureParts()) {
                case nil: break
                case .working(let share): if share > 0.3 { continue }
                case .failed: continue
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            try await shot(name)
        }
    }
}
