import AVFoundation
import CoreImage
import Testing
@testable import Goenting

/// Small files made once with ffmpeg.
private struct Fixtures {
    let folder: URL
    /// Red, lime above blue, white; and black and white stripes 8 pixels wide.
    let quarters, stripes: Media
    /// A red square on a studio-like green, and plain blue.
    let green, blue: Media
    let boom: URL

    static let shared = Task { try await Fixtures() }

    @MainActor init() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "goenting-effects-\(UUID().uuidString)")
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
            try make(name, "-f", "lavfi", "-i", filter + ",scale=out_color_matrix=bt709,format=yuv420p", "-t", "4", "-c:v", "libx264", "-crf", "8",
                     "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709")
        }
        let files = [
            try video("quarters.mp4", "color=red:s=640x360:r=30,drawbox=x=320:w=320:h=180:color=lime:t=fill,drawbox=y=180:w=320:h=180:color=blue:t=fill,drawbox=x=320:y=180:w=320:h=180:color=white:t=fill"),
            try make("stripes.png", "-f", "lavfi", "-i", "color=black:s=640x360,format=rgb24,geq=r='255*mod(floor(X/8),2)':g='255*mod(floor(X/8),2)':b='255*mod(floor(X/8),2)'", "-frames:v", "1"),
            try video("green.mp4", "color=0x2FB04A:s=640x360:r=30,drawbox=x=240:y=100:w=160:h=160:color=red:t=fill"),
            try video("blue.mp4", "color=blue:s=640x360:r=30"),
        ]
        boom = try make("big boom.wav", "-f", "lavfi", "-i", "sine=90:duration=1")
        let editor = Editor()
        let media = await editor.importFiles(files)
        try #require(media.count == files.count, "\(editor.alert ?? "")")
        (quarters, stripes, green, blue) = (media[0], media[1], media[2], media[3])
    }
}

@Suite(.serialized) @MainActor
struct EffectTests {
    private let f: Fixtures
    init() async throws { f = try await Fixtures.shared.value }

    private func project(_ clip: Clip, under: Clip? = nil) -> Project {
        var tracks = [Track(kind: .video, isMain: true, clips: [under ?? clip])]
        if under != nil { tracks.insert(Track(kind: .video, clips: [clip]), at: 0) }
        return Project(media: [f.quarters, f.stripes, f.green, f.blue], tracks: tracks, magnet: false)
    }

    private func still(_ asset: AVAsset, _ visuals: AVVideoComposition?, _ frame: Int) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = visuals
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        return try await generator.image(at: CMTime(value: CMTimeValue(frame), timescale: 30)).image
    }
    private func still(_ project: Project, _ frame: Int) async throws -> CGImage {
        let cut = try await Cut(Timing(project), known: [:])
        return try await still(cut.composition, cut.visuals(project).0, frame)
    }

    /// 8-bit values at points of the canvas, 0 to 1 from the top left.
    private func pixels(_ image: CGImage, _ points: [(Double, Double)]) -> [[Int]] {
        let w = image.width, h = image.height
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: image.colorSpace!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return points.map { x, y in
            let at = (min(h - 1, Int(y * Double(h))) * w + min(w - 1, Int(x * Double(w)))) * 4
            return (0..<3).map { Int(bytes[at + $0]) }
        }
    }
    private func names(_ project: Project, _ frame: Int, _ points: (Double, Double)...) async throws -> [String] {
        let known = ["black": [0, 0, 0], "red": [255, 0, 0], "blue": [0, 0, 255], "lime": [0, 255, 0], "white": [255, 255, 255]]
        return pixels(try await still(project, frame), points).map { c in
            known.first { zip($0.value, c).allSatisfy { abs($0 - $1) < 40 } }?.key ?? "\(c)"
        }
    }
    private func clip(_ effects: Effect..., media: Media? = nil) -> Clip { Clip(mediaID: (media ?? f.quarters).id, duration: 31, effects: effects) }

    @Test func punchInSnapsAndHolds() async throws {
        let p = project(clip(Effect(kind: .punchIn, amount: 0.5, x: 0.25, y: 0.25)))
        #expect(try await names(p, 0, (0.1, 0.1), (0.9, 0.1), (0.1, 0.9), (0.9, 0.9)) == ["red", "lime", "blue", "white"])
        for frame in [5, 15, 30] { #expect(try await names(p, frame, (0.05, 0.05), (0.95, 0.05), (0.05, 0.95), (0.95, 0.95)) == ["red", "red", "red", "red"], "frame \(frame)") }
        // A point at the edge does not pull black into the picture.
        let corner = project(clip(Effect(kind: .punchIn, amount: 1, x: 1, y: 1)))
        #expect(try await names(corner, 30, (0.001, 0.001), (0.999, 0.999)) == ["white", "white"])
    }

    @Test func slowZoomIsEven() async throws {
        let p = project(clip(Effect(kind: .slowZoom, amount: 1, x: 0, y: 0)))
        // The middle line moves from 0.5 to 0.6 at half time and to 0.7 at the end.
        #expect(try await names(p, 0, (0.48, 0.1), (0.52, 0.1)) == ["red", "lime"])
        #expect(try await names(p, 15, (0.58, 0.1), (0.62, 0.1)) == ["red", "lime"])
        #expect(try await names(p, 30, (0.68, 0.1), (0.72, 0.1)) == ["red", "lime"])
    }

    @Test func stretchShrinkAndFlash() async throws {
        let wide = project(clip(Effect(kind: .stretch, amount: 1, x: 0)))
        #expect(try await names(wide, 0, (0.9, 0.1)) == ["lime"])
        #expect(try await names(wide, 15, (0.95, 0.45), (0.95, 0.55)) == ["red", "blue"], "only the width changes")

        let small = project(clip(Effect(kind: .shrink, amount: 0.5)))
        #expect(try await names(small, 0, (0.01, 0.01)) == ["red"])
        #expect(try await names(small, 30, (0.18, 0.18), (0.22, 0.22), (0.78, 0.78), (0.82, 0.82)) == ["black", "red", "white", "black"])

        var flash = clip(Effect(kind: .flash, amount: 1))
        flash.look = .night
        let p = project(flash)
        #expect(try await names(p, 0, (0.1, 0.1)) == ["white"], "white under any grade")
        #expect(pixels(try await still(p, 11), [(0.1, 0.1)]) == pixels(try await still(project(Clip(mediaID: f.quarters.id, duration: 31, look: .night)), 11), [(0.1, 0.1)]))
    }

    @Test func shakeRepeatsAndCoversTheFrame() async throws {
        let p = project(clip(Effect(kind: .shake, amount: 1)))
        let line = stride(from: 0.4, to: 0.6, by: 0.002).map { ($0, 0.1) }
        let runs = [try await still(p, 7), try await still(p, 7), try await still(p, 12)].map { pixels($0, line) }
        #expect(runs[0] == runs[1] && runs[0] != runs[2])
        for frame in 0..<31 {
            let w = EffectMoment(Clip(duration: 31, effects: [Effect(kind: .shake, amount: 1)]), frame: frame, rate: .r30).window
            #expect(w.minX > 0 && w.minY > 0 && w.maxX < 1 && w.maxY < 1, "never held by the edge at \(frame)")
        }
    }

    @Test func pixelateHidesOnlyItsArea() async throws {
        func contrast(_ image: CGImage, _ from: Double) -> Int {
            let v = pixels(image, stride(from: from, to: from + 0.1, by: 0.002).map { ($0, 0.5) }).map { $0[0] }
            return v.max()! - v.min()!
        }
        let part = try await still(project(clip(Effect(kind: .pixelate, size: 0.3), media: f.stripes)), 3)
        #expect(contrast(part, 0.45) < 80 && contrast(part, 0.1) > 240, "\(contrast(part, 0.45)) \(contrast(part, 0.1))")
        let all = try await still(project(clip(Effect(kind: .pixelate, x: 0, size: 1), media: f.stripes)), 3)
        #expect(contrast(all, 0.0) < 80 && contrast(all, 0.85) < 80)
        let edge = try await still(project(clip(Effect(kind: .pixelate, x: 0, size: 0.3), media: f.stripes)), 3)
        #expect(contrast(edge, 0.0) < 80 && contrast(edge, 0.2) < 80 && contrast(edge, 0.4) > 240)
    }

    @Test func greenScreenShowsWhatIsBelow() async throws {
        let below = Clip(mediaID: f.blue.id, duration: 31)
        #expect(try await names(project(clip(Effect(kind: .chromaKey), media: f.green), under: below), 5, (0.1, 0.1), (0.5, 0.5)) == ["blue", "red"])
        // Skin and white stay as they are, also above white, and a green tint goes.
        let context = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf])
        func out(_ c: SIMD3<Float>, _ effect: Effect = Effect(kind: .chromaKey)) -> SIMD4<Float> {
            var value = SIMD4(c, 1)
            let data = withUnsafeBytes(of: &value) { Data($0) }
            let image = effect.keyed(CIImage(bitmapData: data, bytesPerRow: 16, size: CGSize(width: 1, height: 1), format: .RGBAf, colorSpace: nil))
            context.render(image, toBitmap: &value, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
            return value
        }
        for c in [SIMD3<Float>(1.2, 1.2, 1.2), [0.85, 0.68, 0.58], [0.2, 0.3, 0.8]] {
            #expect(simd_distance(out(c), SIMD4(c, 1)) < 1e-4)
        }
        #expect(out([0, 1, 0]).w == 0 && out([0.1, 0.6, 0.15]).w < 0.1)
        let spill = out([0.5, 0.58, 0.5])
        #expect(spill.w > 0.9 && abs(spill.y - spill.x) / spill.w < 0.01)
        #expect(simd_distance(out([0.1, 0.9, 0.1], Effect(kind: .chromaKey, color: "#808080")), [0.1, 0.9, 0.1, 1]) < 1e-4)
    }

    @Test func speedTrimAndPlacementDoNotChangeTheEffect() async throws {
        let punch = Effect(kind: .punchIn, amount: 0.5, x: 0.25, y: 0.25)
        for (speed, sourceIn) in [(2.0, 0), (0.5, 0), (1, 50)] {
            let p = project(Clip(mediaID: f.quarters.id, start: 10, duration: 30, sourceIn: sourceIn, speed: speed, effects: [punch]))
            #expect(try await names(p, 10, (0.9, 0.9)) == ["white"])
            #expect(try await names(p, 15, (0.9, 0.9)) == ["red"], "speed \(speed) from \(sourceIn)")
        }
        // An overlay zooms inside its own place, also when it is turned.
        for angle in [0.0, 90, 180] {
            var small = clip(punch)
            (small.scale, small.rotation) = (0.25, angle)
            let p = project(small, under: Clip(mediaID: f.blue.id, duration: 31))
            #expect(try await names(p, 20, (0.5, 0.5), (0.5, 0.4), (0.5, 0.2), (0.7, 0.5)) == ["red", "red", "blue", "blue"], "\(angle)")
        }
        // Text has no picture to zoom into.
        #expect(try await names(project(Clip(duration: 31, effects: [punch]), under: Clip(mediaID: f.blue.id, duration: 31)), 5, (0.1, 0.1)) == ["blue"])
    }

    @Test func noRebuildAndExportMatchesPreview() async throws {
        var p = project(clip())
        let before = Timing(p)
        p.tracks[0].clips[0].effects = [Effect(kind: .slowZoom, amount: 1, x: 0.3, y: 0.6), Effect(kind: .shake), Effect(kind: .pixelate, x: 0.2, y: 0.2), Effect(kind: .flash), Effect(kind: .shrink, amount: 0.3)]
        #expect(Timing(p) == before)
        let target = f.folder.appending(path: "effects.mp4")
        try await Preview().export(p, to: target) { _ in }
        // Away from edges, where the encoder softens.
        let points = [(0.25, 0.25), (0.3, 0.75), (0.75, 0.25), (0.7, 0.8), (0.02, 0.02)]
        for frame in [0, 4, 15, 30] {
            let a = pixels(try await still(p, frame), points), b = pixels(try await still(AVURLAsset(url: target), nil, frame), points)
            for (x, y) in zip(a.joined(), b.joined()) { #expect(abs(x - y) <= 6, "frame \(frame): \(a) \(b)") }
        }
    }

    @Test func facesAreOnlyReportedWhenFound() async throws {
        #expect(try await FaceFinder.centre(in: f.quarters, at: 1) == nil)
        await #expect(throws: AgentError.self) { try await FaceFinder.centre(in: Media(url: URL(filePath: "/gone.mov"), kind: .video), at: 0) }
    }

    // MARK: Agent

    @Test func theAgentZoomsAndAddsABoom() async throws {
        let store = MemeStore(folder: f.folder.appending(path: "memes")) { _ in throw MemeError("offline") }
        await store.addFiles([f.boom, f.stripes.url])
        store.update(try #require(store.items.first { $0.kind == .sound }).id) { $0.licence = .free }
        let editor = Editor(), tools = AgentTools(editor: editor, memes: store)
        await editor.importFiles([f.quarters.url])
        editor.add(editor.project.media[0])
        editor.preview.seek(30)
        editor.turn = 1
        func call(_ tool: String, _ input: [String: Any]) async -> ToolResult {
            await tools.call(tool, try! JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: input)) as! [String: Any])
        }
        func main() -> [Clip] { editor.project.tracks[editor.project.mainIndex].clips }
        let first = main()[0].id.short
        #expect(await !call("split_clips", ["clips": [["clip": first, "at": [1]]]]).failed)
        let right = main()[1].id.short

        let faceless = await call("set_effects", ["clips": [["clip": right, "effects": [["kind": "punchIn", "at_face": true]]]]])
        #expect(faceless.failed && faceless.text.contains("No face") && main()[1].effects.isEmpty)
        let zoom: [String: Any] = ["clips": [["clip": right, "effects": [["kind": "punchIn", "amount": 0.4, "x": 0.3, "y": 0.2]]]]]
        let zoomed = await call("set_effects", zoom)
        #expect(!zoomed.failed && zoomed.text.contains("punchIn") && main()[1].effects.first?.x == 0.3 && main()[0].effects.isEmpty)
        #expect(await call("set_effects", zoom).text.contains("Nothing changed"))
        #expect(await call("set_effects", ["clips": [["clip": right, "effects": [["kind": "chromaKey", "color": "green"]]]]]).failed)

        let search = await call("search_memes", ["words": "boom", "kind": "sound"])
        #expect(search.text.contains("Free to use") && search.text.contains("big boom"))
        #expect(await call("search_memes", ["words": "nothing", "kind": "meme", "online": true]).text.contains("offline"))
        let item = try #require(store.items.first { $0.kind == .sound })
        #expect(await call("add_memes", ["items": [["item": "x"]]]).failed)
        let added = await call("add_memes", ["items": [["item": item.id]]])
        #expect(!added.failed && added.text.contains("big boom: Free to use"), "\(added.text)")
        let sound = try #require(editor.project.tracks.last?.clips.first)
        #expect(editor.project.tracks.last?.kind == .audio && sound.start == 30 && sound.duration == 30)
        let picture = try #require(store.items.first { $0.kind == .meme })
        #expect(await call("add_memes", ["items": [["start": 2, "item": picture.id]]]).text.contains("Rights unclear"))
        #expect(editor.project.tracks[0].clips[0].duration == 60 && main().count == 2)

        #expect(await !call("set_effects", ["clips": [["clip": right, "effects": []]]]).failed)
        #expect(main()[1].effects.isEmpty)
        editor.undoTurn()
        #expect(main().count == 1 && editor.project.tracks.count == 1, "the whole turn goes")
        #expect(tools.aim("search_memes", "{}", complete: true)?.target == .panel("library"))
        #expect(tools.aim("add_memes", #"{"items":[{"item":"a"}]}"#, complete: true)?.target == .time(30))
    }

    @Test func aSliderIsOneStep() async throws {
        let editor = Editor()
        editor.edit { p in p = project(clip(Effect(kind: .punchIn))) }
        let id = editor.project.tracks[0].clips[0].id
        for i in 1...5 { editor.edit("effect-amount") { $0.update(id) { $0.effects[0].amount = Double(i) / 10 } } }
        editor.undo()
        #expect(editor.project.clip(id)?.effects[0].amount == 0.5 && editor.canUndo)
    }
}
