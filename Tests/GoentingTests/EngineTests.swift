import AVFoundation
import Testing
@testable import Goenting

/// Small clips made once with ffmpeg.
private struct Fixtures {
    let folder: URL
    let red, blue, halves, portrait, change, tone, photo: Media

    static let shared = Task { try await Fixtures() }

    @MainActor init() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "goenting-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folder = folder
        func make(_ name: String, _ arguments: String...) throws -> URL {
            let ffmpeg = Process()
            ffmpeg.executableURL = URL(filePath: "/opt/homebrew/bin/ffmpeg")
            ffmpeg.currentDirectoryURL = folder
            ffmpeg.arguments = ["-v", "error", "-y"] + arguments + [name]
            try ffmpeg.run()
            ffmpeg.waitUntilExit()
            #expect(ffmpeg.terminationStatus == 0, "ffmpeg failed for \(name)")
            return folder.appending(path: name)
        }
        func video(_ name: String, _ filter: String) throws -> URL {
            try make(name, "-f", "lavfi", "-i", filter + ",scale=out_color_matrix=bt709,format=yuv420p",
                     "-f", "lavfi", "-i", "sine=440:duration=4", "-shortest", "-c:v", "libx264", "-c:a", "aac",
                     "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709")
        }
        let size = "s=640x360:r=30"
        let files = [
            try video("red.mp4", "color=red:\(size):d=4"),
            try video("blue.mp4", "color=blue:\(size):d=4"),
            try video("halves.mp4", "color=yellow:\(size):d=4,drawbox=w=320:h=360:color=lime:t=fill"),
            // Red for two seconds, then blue.
            try video("change.mp4", "color=red:\(size):d=4,drawbox=color=blue:t=fill:enable='gte(t,2)'"),
            try make("tone.m4a", "-f", "lavfi", "-i", "sine=880:duration=4"),
            try make("photo.png", "-f", "lavfi", "-i", "color=white:s=400x400", "-frames:v", "1"),
            try make("portrait.mp4", "-display_rotation", "-90", "-i", "halves.mp4", "-c", "copy"),
        ]
        let editor = Editor(file: folder.appending(path: "project.json"))
        let media = await editor.importFiles(files)
        try #require(media.count == files.count, "\(editor.alert ?? "")")
        (red, blue, halves, change, tone, photo, portrait) = (media[0], media[1], media[2], media[3], media[4], media[5], media[6])
    }
}

@Suite(.serialized) @MainActor
struct EngineTests {
    private let f: Fixtures
    init() async throws { f = try await Fixtures.shared.value }

    private func project(_ tracks: Track..., ratio: Ratio = .wide) -> Project {
        Project(media: [f.red, f.blue, f.halves, f.portrait, f.change, f.tone, f.photo], tracks: tracks, ratio: ratio, magnet: false)
    }
    private func main(_ clips: Clip...) -> Track { Track(kind: .video, isMain: true, clips: clips) }
    private func over(_ clips: Clip...) -> Track { Track(kind: .video, clips: clips) }

    /// Names of the colours at points of the canvas, 0 to 1 from the top left.
    private func colors(_ project: Project, at frame: Int, _ points: (Double, Double)...) async throws -> [String] {
        let image = try await still(project, at: frame)
        return points.map { name(pixel(image, $0.0, $0.1)) }
    }

    private func still(_ project: Project, at frame: Int) async throws -> CGImage {
        let cut = try await Cut(Timing(project), known: [:])
        let generator = AVAssetImageGenerator(asset: cut.composition)
        generator.videoComposition = cut.visuals(project).0
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        return try await generator.image(at: CMTime(value: CMTimeValue(frame), timescale: 30)).image
    }

    private func pixel(_ image: CGImage, _ x: Double, _ y: Double) -> [Int] {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: image.colorSpace!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let w = Double(image.width), h = Double(image.height)
        context.draw(image, in: CGRect(x: -(w * x).rounded(.down), y: -(h * (1 - y)).rounded(.down), width: w, height: h))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Int(bytes[$0]) }
    }

    private func name(_ c: [Int]) -> String {
        let known = ["black": [0, 0, 0], "red": [255, 0, 0], "blue": [0, 0, 255], "green": [0, 255, 0], "yellow": [255, 255, 0], "white": [255, 255, 255]]
        return known.first { zip($0.value, c).allSatisfy { abs($0 - $1) < 45 } }?.key ?? "\(c)"
    }

    @Test func rightClipAtTheRightTime() async throws {
        let p = project(main(Clip(mediaID: f.red.id, start: 0, duration: 30), Clip(mediaID: f.blue.id, start: 60, duration: 30)))
        #expect(try await colors(p, at: 0, (0.5, 0.5)) == ["red"])
        #expect(try await colors(p, at: 29, (0.5, 0.5)) == ["red"])
        #expect(try await colors(p, at: 30, (0.5, 0.5)) == ["black"], "gap on the main track")
        #expect(try await colors(p, at: 59, (0.5, 0.5)) == ["black"])
        #expect(try await colors(p, at: 60, (0.5, 0.5)) == ["blue"])
        #expect(try await colors(p, at: 89, (0.5, 0.5)) == ["blue"])
    }

    @Test func startsLateOnATrackWithNothingBefore() async throws {
        let p = project(main(Clip(mediaID: f.blue.id, start: 45, duration: 30)))
        #expect(try await colors(p, at: 44, (0.5, 0.5)) == ["black"])
        #expect(try await colors(p, at: 45, (0.5, 0.5)) == ["blue"])
    }

    @Test func overlayPositionMirrorOpacityAndRotation() async throws {
        var top = Clip(mediaID: f.halves.id, duration: 30, scale: 0.25, x: 480, y: 270)
        let base = main(Clip(mediaID: f.red.id, duration: 30))
        // The overlay is 480x270 in the middle of the top right quarter.
        #expect(try await colors(project(over(top), base), at: 5, (0.7, 0.25), (0.8, 0.25), (0.25, 0.75)) == ["green", "yellow", "red"])
        top.mirrored = true
        #expect(try await colors(project(over(top), base), at: 5, (0.7, 0.25), (0.8, 0.25)) == ["yellow", "green"])
        top.mirrored = false
        top.rotation = 90
        #expect(try await colors(project(over(top), base), at: 5, (0.75, 0.15), (0.75, 0.35)) == ["green", "yellow"], "clockwise: left goes up")
        top.opacity = 0
        #expect(try await colors(project(over(top), base), at: 5, (0.75, 0.15)) == ["red"])
        var hidden = over(Clip(mediaID: f.halves.id, duration: 30))
        hidden.hidden = true
        #expect(try await colors(project(hidden, base), at: 5, (0.25, 0.5)) == ["red"])
    }

    @Test func portraitFitsUpright() async throws {
        let p = project(main(Clip(mediaID: f.portrait.id, duration: 30)))
        #expect(f.portrait.width == 360 && f.portrait.height == 640)
        // Turned 90 degrees clockwise: green was left, so it is on top.
        #expect(try await colors(p, at: 5, (0.5, 0.2), (0.5, 0.8), (0.1, 0.5), (0.9, 0.5)) == ["green", "yellow", "black", "black"])
    }

    @Test func everyOrientationPlaysAsInOtherPlayers() async throws {
        func ffmpeg(_ arguments: [String]) throws {
            let p = Process()
            p.executableURL = URL(filePath: "/opt/homebrew/bin/ffmpeg")
            p.arguments = ["-v", "error", "-y"] + arguments
            try p.run()
            p.waitUntilExit()
            try #require(p.terminationStatus == 0)
        }
        // Another colour in every corner: red, green, blue, white.
        let plain = f.folder.appending(path: "corners.mp4")
        try ffmpeg(["-f", "lavfi", "-i", "color=red:s=360x360:r=30:d=1,drawbox=x=180:w=180:h=180:color=lime:t=fill,drawbox=y=180:w=180:h=180:color=blue:t=fill,"
            + "drawbox=x=180:y=180:w=180:h=180:color=white:t=fill,scale=out_color_matrix=bt709,format=yuv420p",
            "-c:v", "libx264", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", plain.path])
        var seen: Set<[String]> = []
        for turn in ["0", "90", "180", "270"] {
            for flip in [[], ["-display_hflip"]] {
                let url = f.folder.appending(path: "corners\(turn)\(flip.count).mp4")
                try ffmpeg(["-display_rotation", turn] + flip + ["-i", plain.path, "-c", "copy", url.path])
                let media = try #require(await Editor().importFiles([url]).first)
                let p = Project(media: [media], tracks: [main(Clip(mediaID: media.id, duration: 30))], ratio: .square, magnet: false)
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                let apple = try await generator.image(at: .zero).image, corners = [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)]
                let wanted = corners.map { name(pixel(apple, $0.0, $0.1)) }, ours = try await still(p, at: 5)
                #expect(corners.map { name(pixel(ours, $0.0, $0.1)) } == wanted, "\(turn) \(flip)")
                seen.insert(wanted)
            }
        }
        #expect(seen.count == 8)
    }

    @Test func speedAndSourceIn() async throws {
        let fast = project(main(Clip(mediaID: f.change.id, duration: 60, speed: 2)))
        #expect(try await colors(fast, at: 28, (0.5, 0.5)) == ["red"])
        #expect(try await colors(fast, at: 31, (0.5, 0.5)) == ["blue"])
        #expect(try await colors(fast, at: 59, (0.5, 0.5)) == ["blue"])
        let trimmed = project(main(Clip(mediaID: f.change.id, duration: 30, sourceIn: 50)))
        #expect(try await colors(trimmed, at: 9, (0.5, 0.5)) == ["red"])
        #expect(try await colors(trimmed, at: 10, (0.5, 0.5)) == ["blue"])
    }

    @Test func photoTextAndWideRatio() async throws {
        let block = TextStyle(string: "■■■\n■■■", font: "Helvetica-Bold", size: 200, color: "#0000FF")
        var p = project(Track(kind: .text, clips: [Clip(text: block, start: 10, duration: 20)]),
                        main(Clip(mediaID: f.photo.id, duration: 40)), ratio: .ultra)
        let image = try await still(p, at: 5)
        #expect(image.width == 1920 && image.height == 720)
        #expect(try await colors(p, at: 5, (0.5, 0.5), (0.2, 0.5)) == ["white", "black"])
        #expect(try await rowHas("blue", p, at: 15))
        #expect(try await rowHas("blue", p, at: 5) == false)
        // Only text on the timeline still plays.
        p.tracks.removeLast()
        p.tracks.append(main())
        #expect(try await rowHas("blue", p, at: 15))
        #expect(TextStyle(string: "").image == nil)
    }

    private func rowHas(_ color: String, _ project: Project, at frame: Int) async throws -> Bool {
        let image = try await still(project, at: frame)
        return stride(from: 0.3, to: 0.7, by: 0.01).contains { y in
            stride(from: 0.4, to: 0.6, by: 0.02).contains { name(pixel(image, $0, y)) == color }
        }
    }

    @Test func looksAndAdjustments() async throws {
        let whites: [Look: [Double]] = [.tealOrange: [0.928, 0.872, 0.793], .faded: [0.87, 0.87, 0.86], .night: [0.3, 0.45, 0.81],
                                        .amber: [0.988, 0.754, 0.52], .mono: [1, 1, 1]]
        for look in Look.allCases where look != .none {
            let p = project(main(Clip(mediaID: f.photo.id, duration: 30, look: look)))
            let white = pixel(try await still(p, at: 5), 0.5, 0.5), wanted = try #require(whites[look])
            for i in 0..<3 { #expect(abs(Double(white[i]) - wanted[i] * 255) < 3, "\(look) \(white) \(wanted)") }
        }
        var low = ColorGrade(), plain = ColorGrade()
        (low.contrast, plain.saturation) = (0, 0)
        let dark = project(main(Clip(mediaID: f.photo.id, duration: 30, grade: low)))
        #expect(pixel(try await still(dark, at: 5), 0.5, 0.5)[0] < 200)
        let grey = project(main(Clip(mediaID: f.red.id, duration: 30, grade: plain)))
        let c = pixel(try await still(grey, at: 5), 0.5, 0.5)
        #expect(abs(c[0] - c[2]) < 8)
    }

    @Test func splitNeedsNoRebuild() {
        var p = project(main(Clip(mediaID: f.red.id, duration: 60)))
        let before = Timing(p)
        p.split(at: 20, ids: [])
        #expect(Timing(p) == before)
        p.trim(p.tracks[0].clips[0].id, .trailing, by: -5)
        #expect(Timing(p) != before)
    }

    @Test func previewPlaysSeeksAndReportsMissingFiles() async throws {
        let preview = Preview()
        preview.player.isMuted = true
        var p = project(main(Clip(mediaID: f.red.id, duration: 30), Clip(mediaID: f.blue.id, start: 30, duration: 30)))
        preview.sync(p)
        try await until { preview.player.currentItem?.status == .readyToPlay }
        for frame in [5, 50, 12, 40] { preview.seek(frame) }
        try await until { abs(preview.player.currentTime().seconds - 40.0 / 30) < 0.001 }
        #expect(preview.frame == 40)

        // A timing edit keeps the position, a visual edit keeps the item.
        let first = preview.player.currentItem
        p.tracks[0].clips[1].duration = 40
        preview.sync(p)
        try await until { preview.player.currentItem !== first && abs(preview.player.currentTime().seconds - 40.0 / 30) < 0.001 }
        let second = preview.player.currentItem
        p.tracks[0].clips[1].x = 50
        preview.sync(p)
        #expect(preview.player.currentItem === second)

        preview.togglePlay()
        #expect(preview.isPlaying)
        try await until { preview.frame > 45 }
        p.tracks[0].clips[0].speed = 2
        preview.sync(p)
        try await until { !preview.isPlaying }
        #expect(preview.frame == 70)
        preview.togglePlay()
        #expect(preview.frame == 0, "play from the end starts over")
        preview.togglePlay()

        let gone = Media(url: f.folder.appending(path: "gone.mov"), kind: .video, seconds: 100 / 30)
        p.media.append(gone)
        p.tracks.insert(over(Clip(mediaID: gone.id, duration: 30)), at: 0)
        #expect(try await colors(p, at: 5, (0.5, 0.5)) == ["red"], "the rest still draws")
        preview.sync(p)
        try await until { preview.problem?.contains("gone.mov") == true }

        let target = f.folder.appending(path: "kept.mp4")
        try Data("old".utf8).write(to: target)
        await #expect { try await preview.export(p, to: target) { _ in } } throws: { $0.localizedDescription.contains("gone.mov") }
        #expect(try Data(contentsOf: target) == Data("old".utf8), "a failed export leaves the old file")

        preview.sync(Project())
        #expect(preview.player.currentItem == nil && preview.frame == 0 && preview.problem == nil)
        await #expect(throws: (any Error).self) { try await preview.export(Project(), to: target) { _ in } }
    }

    private func until(_ done: () -> Bool) async throws {
        for _ in 0..<500 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("timed out")
    }

    @Test func exportLengthSizeVolumeAndCancel() async throws {
        var muted = Track(kind: .audio, clips: [Clip(mediaID: f.tone.id, duration: 60)])
        muted.muted = true
        var quiet = Clip(mediaID: f.red.id, start: 0, duration: 30)
        quiet.volume = 0
        let p = project(main(quiet, Clip(mediaID: f.blue.id, start: 30, duration: 30)), muted, ratio: .scope)
        let target = f.folder.appending(path: "out.mp4")
        try Data("old".utf8).write(to: target)
        var steps: [Double] = []
        try await Preview().export(p, to: target) { steps.append($0) }
        #expect(steps.last == 1)
        let asset = AVURLAsset(url: target)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await video.load(.naturalSize) == CGSize(width: 1920, height: 816))
        #expect(abs(try await asset.load(.duration).seconds - 2) < 0.05)
        #expect(try await loudness(asset, 0.1, 0.9) < 0.001, "volume 0 and a muted track are silent")
        #expect(try await loudness(asset, 1.1, 1.9) > 0.01)

        var long = p
        long.tracks[0].clips = (0..<40).map { Clip(mediaID: f.red.id, start: $0 * 120, duration: 120) }
        let other = f.folder.appending(path: "cancelled.mp4")
        let task = Task { [long] in try await Preview().export(long, to: other) { _ in } }
        try await Task.sleep(for: .milliseconds(700))
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: other.path))
    }

    /// GOENTING_CANCELS raises the number of rounds.
    @Test func cancelAtAnyMoment() async throws {
        let p = project(main(Clip(mediaID: f.red.id, duration: 110), Clip(mediaID: f.change.id, start: 110, duration: 110)))
        let target = f.folder.appending(path: "cut-short.mp4"), rounds = ProcessInfo.processInfo.environment["GOENTING_CANCELS"].flatMap { Int($0) } ?? 24
        try Data("old".utf8).write(to: target)
        var cancelled = 0, during = 0
        for round in 0..<rounds {
            var steps: [Double] = []
            let task = Task { try await Preview().export(p, to: target, preset: .vertical, loudness: round % 8 == 0) { steps.append($0) } }
            if round % 4 == 0 { try await Task.sleep(for: .milliseconds(round * 7 % 300)) }
            else {
                // Once the frames are being written.
                while !steps.contains(where: { $0 >= 0.1 }), !task.isCancelled { try await Task.sleep(for: .milliseconds(1)) }
                try await Task.sleep(for: .microseconds(round * 1931 % 60000))
            }
            during += steps.contains { $0 >= 0.1 } ? 1 : 0
            task.cancel()
            do { _ = try await task.value } catch { cancelled += 1; #expect(error is CancellationError, "\(error)") }
        }
        print("TIMING cancels: \(cancelled) of \(rounds), \(during) while writing")
        #expect(cancelled > rounds * 3 / 4)
        #expect(try cancelled < rounds || Data(contentsOf: target) == Data("old".utf8))
    }

    @Test func exportWritesEveryFrameOfAStillEnding() async throws {
        let p = project(main(Clip(mediaID: f.red.id, duration: 30), Clip(mediaID: f.photo.id, start: 30, duration: 60)))
        let target = f.folder.appending(path: "still.mp4")
        try await Preview().export(p, to: target) { _ in }
        let asset = AVURLAsset(url: target)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var frames = 0
        while let sample = output.copyNextSampleBuffer() { frames += sample.numSamples }
        #expect(frames == 90)
    }

    @Test func exportNeverReplacesItsOwnSource() async throws {
        let own = f.folder.appending(path: "own.mp4"), link = f.folder.appending(path: "link.mp4")
        try FileManager.default.copyItem(at: f.red.url, to: own)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: own)
        let before = try Data(contentsOf: own), media = try #require(await Editor().importFiles([own]).first)
        let p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [Clip(mediaID: media.id, duration: 10)])], magnet: false)
        for target in [own, link] {
            await #expect { try await Preview().export(p, to: target) { _ in } } throws: { $0.localizedDescription.contains("source of this project") }
        }
        #expect(try Data(contentsOf: own) == before)
    }

    @Test func exportsAtFilmRate() async throws {
        var p = project(main(Clip(mediaID: f.red.id, duration: 24), Clip(mediaID: f.blue.id, start: 24, duration: 24)))
        p.rate = .r23976
        let target = f.folder.appending(path: "film.mp4")
        try await Preview().export(p, to: target) { _ in }
        let video = try #require(try await AVURLAsset(url: target).loadTracks(withMediaType: .video).first)
        let (rate, range) = try await video.load(.nominalFrameRate, .timeRange)
        #expect(abs(Double(rate) - 24000.0 / 1001) < 0.01 && abs(range.duration.seconds - 48 * 1001.0 / 24000) < 0.001)
    }

    /// The number that every frame of `asset` shows: its source is 16 black or white bars, the highest bit left.
    private func numbers(_ asset: AVAsset, _ composition: AVVideoComposition? = nil) async throws -> [Int] {
        let reader = try AVAssetReader(asset: asset), tracks = try await asset.loadTracks(withMediaType: .video)
        let settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange]
        let output: AVAssetReaderOutput
        if let composition {
            let drawn = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: settings)
            drawn.videoComposition = composition
            output = drawn
        } else { output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: settings) }
        reader.add(output)
        reader.startReading()
        var result: [Int] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let image = sample.imageBuffer else { continue }
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            let width = CVPixelBufferGetWidth(image), row = CVPixelBufferGetHeight(image) / 2 * CVPixelBufferGetBytesPerRowOfPlane(image, 0)
            let luma = CVPixelBufferGetBaseAddressOfPlane(image, 0)!.advanced(by: row).assumingMemoryBound(to: UInt16.self)
            result.append((0..<16).reduce(0) { $0 * 2 + (luma[($1 * 2 + 1) * width / 32] >> 6 > 500 ? 1 : 0) })
        }
        #expect(reader.status == .completed, "\(String(describing: reader.error))")
        return result
    }

    /// Ten seconds in which every frame shows its number, starting at 1.
    private func counting(_ name: String, _ rate: String, _ more: String...) async throws -> Media {
        let url = f.folder.appending(path: name), p = Process()
        p.executableURL = URL(filePath: "/opt/homebrew/bin/ffmpeg")
        p.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "color=black:s=320x180:r=\(rate):d=10,format=gray,geq=lum='16+219*mod(floor((N+1)/pow(2,15-floor(X/20))),2)',format=yuv420p"]
            + more + ["-c:v", "libx264", "-preset", "ultrafast", "-colorspace", "bt709", url.path]
        try p.run()
        p.waitUntilExit()
        return try #require(await Editor().importFiles([url]).first)
    }

    /// Length and speed seldom give a whole number of source frames.
    @Test func everySpeedPlaysToTheEnd() async throws {
        let media = try await counting("count.mp4", "30")
        var p = Project(media: [media], magnet: false)
        for (duration, speed) in [(29, 0.5), (14, 0.25), (31, 1.7), (29, 1.5), (14, 0.3), (7, 0.1)] {
            p.tracks[0].clips = [Clip(mediaID: media.id, duration: duration, sourceIn: 20, speed: speed), Clip(mediaID: media.id, start: duration, duration: 5)]
            let cut = try await Cut(Timing(p), known: [:])
            #expect(cut.composition.duration == p.rate.time(p.duration), "\(duration) frames at \(speed)")
            let wanted = (0..<duration).map { 21 + Int(Double($0) * speed + 0.001) } + Array(1...5)
            #expect(try await numbers(cut.composition, cut.picture(p)) == wanted, "\(duration) frames at \(speed)")
        }
        let target = f.folder.appending(path: "speeds.mp4")
        try await Preview().export(p, to: target) { _ in }
        #expect(try await numbers(AVURLAsset(url: target)).count == 12)
    }

    /// In many files the times of the frames are rounded, to 1/600 s in QuickTime and 1/1000 s after a trip through MKV.
    @Test func everySourceFrameIsShownOnce() async throws {
        for (rate, fps, scale) in [(FrameRate.r23976, "24000/1001", "1000"), (.r2997, "30000/1001", "600"), (.r5994, "60000/1001", "90000")] {
            let media = try await counting("rounded\(scale).mov", fps, "-video_track_timescale", scale)
            var p = Project(media: [media], magnet: false)
            p.rate = rate
            p.tracks[0].clips = [Clip(mediaID: media.id, duration: 100, sourceIn: 7), Clip(mediaID: media.id, start: 100, duration: 50, sourceIn: 31)]
            let cut = try await Cut(Timing(p), known: [:])
            #expect(try await numbers(cut.composition, cut.picture(p)) == Array(8...107) + Array(32...81), "\(rate.rawValue)")
        }
    }

    @Test func pictureThatIsShorterThanItsSoundDoesNotFlashBlack() async throws {
        let short = try await counting("short.mov", "30", "-f", "lavfi", "-i", "sine=440:d=10.5", "-c:a", "aac", "-map", "0:v", "-map", "1:a")
        let late = f.folder.appending(path: "late.mov"), p1 = Process()
        p1.executableURL = URL(filePath: "/opt/homebrew/bin/ffmpeg")
        p1.arguments = ["-v", "error", "-y", "-itsoffset", "0.1", "-i", short.url.path, "-i", short.url.path, "-map", "0:v", "-map", "1:a", "-c", "copy", late.path]
        try p1.run()
        p1.waitUntilExit()
        let media = try #require(await Editor().importFiles([late]).first)
        #expect(media.seconds > 10.2)
        var p = Project(media: [media], magnet: false)
        p.tracks[0].clips = [Clip(mediaID: media.id, duration: 310), Clip(mediaID: media.id, start: 310, duration: 3, sourceIn: 305)]
        let cut = try await Cut(Timing(p), known: [:]), shown = try await numbers(cut.composition, cut.picture(p))
        #expect(shown == [1, 1, 1] + Array(1...300) + Array(repeating: 300, count: 10), "\(shown.prefix(6)) \(shown.suffix(14))")
    }

    /// The sound of a file can end before the picture. A clip from the rest has none.
    @Test func clipBehindTheEndOfItsSoundExports() async throws {
        let media = try await counting("quiet-end.mov", "30", "-f", "lavfi", "-i", "sine=440:d=3", "-c:a", "aac", "-map", "0:v", "-map", "1:a")
        #expect(media.hasAudio)
        let p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [Clip(mediaID: media.id, duration: 30, sourceIn: 200)])], magnet: false)
        let target = f.folder.appending(path: "quiet-end.mp4")
        try await Preview().export(p, to: target) { _ in }
        #expect(try await numbers(AVURLAsset(url: target)) == Array(201...230))
    }

    @Test func speedIsKeptAndPlaysBackwards() async throws {
        var p = project(main(Clip(mediaID: f.change.id, duration: 100), Clip(mediaID: f.blue.id, start: 100, duration: 110)))
        let preview = Preview()
        preview.player.isMuted = true
        preview.sync(p)
        try await until { preview.player.currentItem?.status == .readyToPlay }
        preview.shuttle(.forward)
        preview.shuttle(.forward)
        let old = preview.player.currentItem
        p.tracks[0].clips[0].sourceIn = 3
        preview.sync(p)
        try await until { preview.player.currentItem !== old && preview.player.timeControlStatus == .playing }
        // The player starts late on a busy Mac, so wait for the frames instead of counting them after a fixed time.
        let forward = preview.frame
        try await until { preview.frame > forward + 30 }
        #expect(preview.speed == 2 && preview.player.rate == 2)
        preview.shuttle(.back)
        let slow = preview.frame
        try await until { preview.frame < slow - 8 }
        #expect(preview.speed == -1 && preview.player.rate == -1)
        preview.seek(180)
        preview.shuttle(.back)
        try await until { preview.frame < 140 }
        #expect(preview.speed == -2 && preview.player.rate == -2)
        try await until { !preview.isPlaying }
        #expect(preview.frame == 0)
        preview.shuttle(.back)
        #expect(!preview.isPlaying, "nothing lies before the start")
        preview.togglePlay()
        #expect(preview.isPlaying && preview.speed == 1)
        preview.shuttle(.stop)
        #expect(!preview.isPlaying && preview.player.rate == 0)
        try await Task.sleep(for: .milliseconds(200))
        #expect(preview.player.currentTime() == p.rate.time(preview.frame), "the picture is that of the playhead")
    }

    /// The player froze for good when the sound of the next clip had another sample rate or number of channels.
    @Test func playsClipsWithOtherSound() async throws {
        let stereo = try await counting("stereo.mov", "30", "-f", "lavfi", "-i", "sine=440:d=10", "-c:a", "aac", "-ar", "48000", "-ac", "2", "-map", "0:v", "-map", "1:a")
        var p = project(main(Clip(mediaID: f.red.id, duration: 60), Clip(mediaID: stereo.id, start: 60, duration: 60)))
        p.media.append(stereo)
        let preview = Preview()
        preview.player.isMuted = true
        preview.sync(p)
        try await until { preview.player.currentItem?.status == .readyToPlay }
        for (start, way) in [(45, Preview.Shuttle.forward), (75, .forward), (110, .back)] {
            preview.seek(start)
            preview.shuttle(way)
            try await until { abs(preview.frame - start) > 8 }
            preview.shuttle(.stop)
        }
    }

    @Test func playsBackwardsWhileANewItemLoads() async throws {
        let stereo = try await counting("other.mov", "30", "-f", "lavfi", "-i", "sine=440:d=10", "-c:a", "aac", "-ar", "48000", "-ac", "2", "-map", "0:v", "-map", "1:a")
        var p = project(main(Clip(mediaID: f.red.id, duration: 60), Clip(mediaID: stereo.id, start: 60, duration: 60)))
        p.media.append(stereo)
        for round in 0..<8 {
            let preview = Preview()
            preview.player.isMuted = true
            preview.sync(p)
            try await until { preview.player.currentItem?.status == .readyToPlay }
            preview.seek(50)
            try await Task.sleep(for: .milliseconds(100))
            preview.seek(100)
            p.tracks[0].clips[0].sourceIn = round + 1
            preview.sync(p)
            preview.shuttle(.back)
            try await until { preview.frame < 92 }
        }
    }

    @Test func playbackMovesOnDuringABurstOfEdits() async throws {
        var p = project(main(Clip(mediaID: f.red.id, duration: 100), Clip(mediaID: f.blue.id, start: 100, duration: 100)))
        let preview = Preview()
        preview.player.isMuted = true
        preview.sync(p)
        try await until { preview.player.currentItem?.status == .readyToPlay }
        preview.togglePlay()
        // 3 s on an idle Mac are enough for 57 frames.
        for _ in 0..<40 where preview.frame <= 40 {
            p.tracks[0].clips[1].sourceIn = (p.tracks[0].clips[1].sourceIn + 1) % 20
            preview.sync(p)
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(preview.isPlaying && preview.frame > 40)
        preview.togglePlay()
    }

    private func loudness(_ asset: AVAsset, _ from: Double, _ to: Double) async throws -> Float {
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600), end: CMTime(seconds: to, preferredTimescale: 600))
        reader.startReading()
        var peak: Float = 0
        while let block = output.copyNextSampleBuffer()?.dataBuffer {
            try block.dataBytes().withUnsafeBytes { for v in $0.bindMemory(to: Float.self) { peak = max(peak, abs(v)) } }
        }
        return peak
    }

    @Test func fiftyClipsStayResponsive() async throws {
        var p = project(main())
        let media = [f.red, f.blue, f.halves, f.change]
        p.tracks[0].clips = (0..<50).map { Clip(mediaID: media[$0 % 4].id, start: $0 * 30, duration: 30, sourceIn: $0) }
        let clock = ContinuousClock()
        func milliseconds(_ d: Duration) -> Double { Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000 }
        func report(_ label: String, _ all: [Double]) { print("TIMING \(label): median \(all.sorted()[all.count / 2]) ms, max \(all.max()!) ms") }

        let cut = try await Cut(Timing(p), known: [:])
        var refresh: [Double] = [], build: [Double] = [], swap: [Double] = []
        for i in 1...20 {
            p.tracks[0].clips[i].grade.contrast = 1 + Double(i) / 40
            refresh.append(milliseconds(clock.measure { _ = cut.visuals(p) }))
        }
        for i in 1...20 {
            p.tracks[0].clips[i].sourceIn += 1
            let timing = Timing(p)
            build.append(try await milliseconds(clock.measure { _ = try await Cut(timing, known: cut.sources) }))
        }
        let preview = Preview()
        preview.player.isMuted = true
        preview.sync(p)
        try await until { preview.player.currentItem?.status == .readyToPlay }
        preview.seek(700)
        for i in 1...20 {
            p.tracks[0].clips[i].sourceIn += 1
            let old = preview.player.currentItem, start = clock.now
            preview.sync(p)
            while preview.player.currentItem === old || abs(preview.player.currentTime().seconds - 700.0 / 30) > 0.001
                || preview.player.currentItem?.status != .readyToPlay { try await Task.sleep(for: .milliseconds(1)) }
            swap.append(milliseconds(clock.now - start))
        }
        report("visual refresh, main thread", refresh)
        report("composition build, background", build)
        report("edit until the new item is at the playhead", swap)
        #expect(refresh.sorted()[10] < 100 && build.sorted()[10] < 500)
    }
}
