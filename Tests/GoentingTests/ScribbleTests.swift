import AppKit
import AVFoundation
import CoreImage
import SwiftUI
import Testing
@testable import Goenting

/// Following and correcting a face, without pictures.
struct FaceTrackTests {
    private typealias Face = FaceTracker.Face
    /// 30 moments a second, with what `faces` gives at each time.
    private func moments(_ seconds: Double, _ faces: (Double) -> [Face]) -> [FaceTracker.Moment] {
        (0..<Int(seconds * 30)).map { FaceTracker.Moment(t: Double($0) / 30, faces: faces(Double($0) / 30)) }
    }

    @Test func drawingsTakeTurns() {
        let frames = (0..<26).map { Scribble.drawing(at: Double($0) / 24) }
        #expect(frames == [0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 2, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 2])
        #expect(Scribble.drawing(at: 0, offset: 1) == 1)
    }

    @Test func followsOneOfTwoThatCross() {
        // One walks from left to right, the other the other way, 0.16 apart in height.
        let track = FaceTracker.follow(moments(4) { [Face(x: 0.2 + 0.15 * $0, y: 0.4, w: 0.1), Face(x: 0.8 - 0.15 * $0, y: 0.56, w: 0.11)] },
                                       near: CGPoint(x: 0.35, y: 0.4), at: 1, start: 0, end: 4, tall: 0.5625)
        for t in stride(from: 0, to: 3.9, by: 0.1) {
            let p = track.place(at: t)!
            #expect(abs(p.x - 0.2 - 0.15 * t) < 0.005 && abs(p.y - 0.4) < 0.005, "at \(t): \(p)")
        }
        #expect(track.count < 8 && track.lostParts(from: 0, to: 4).isEmpty)
        // A second scribble takes the free face, the largest without a choice.
        #expect(FaceTracker.follow(moments(1) { _ in [Face(x: 0.3, y: 0.4, w: 0.2), Face(x: 0.7, y: 0.4, w: 0.1)] }, at: 0, taken: [CGPoint(x: 0.3, y: 0.4)], start: 0, end: 1, tall: 0.5625)[0].x == 0.7)
    }

    @Test func bridgesShortGapsAndStaysPutInLongOnes() {
        func x(_ t: Double) -> Double { 0.3 + 0.05 * t }
        // Hidden for 0.4 s and for 2 s. Someone else stands on the right all the time.
        let track = FaceTracker.follow(moments(8) { t in
            [Face(x: 0.85, y: 0.5, w: 0.1)] + ((1..<1.4).contains(t) || (3..<5).contains(t) ? [] : [Face(x: x(t), y: 0.4, w: 0.12)])
        }, near: CGPoint(x: 0.3, y: 0.4), at: 0, start: 0, end: 8, tall: 0.5625)
        #expect(abs(track.place(at: 1.2)!.x - x(1.2)) < 0.005)
        #expect(abs(track.place(at: 4)!.x - x(3)) < 0.01 && abs(track.place(at: 4.9)!.x - x(3)) < 0.01, "stays put")
        #expect(abs(track.place(at: 6)!.x - x(6)) < 0.005)
        let lost = track.lostParts(from: 0, to: 8)
        #expect(lost.count == 1 && abs(lost[0].lowerBound - 3) < 0.1 && abs(lost[0].upperBound - 5) < 0.1)
        // Gone for good, with only the other person left.
        let gone = FaceTracker.follow(moments(5) { [Face(x: 0.7, y: 0.5, w: 0.1)] + ($0 < 2 ? [Face(x: 0.4, y: 0.5, w: 0.1)] : []) }, near: CGPoint(x: 0.4, y: 0.5), at: 0, start: 0, end: 5, tall: 0.5625)
        #expect(gone.place(at: 4.5)!.x == 0.4 && gone.lostParts(from: 0, to: 5).count == 1)
    }

    @Test func aTurnedHeadKeepsItsSize() {
        let track = FaceTracker.follow(moments(2) { [Face(x: 0.5, y: 0.4, w: $0 < 1 ? 0.12 : 0.03, guessed: $0 >= 1)] }, at: 0, start: 0, end: 2, tall: 0.5625)
        #expect(abs(track.place(at: 1.8)!.w - 0.12) < 0.001)
        #expect(FaceTracker.follow(moments(1) { _ in [] }, at: 0, start: 0, end: 1, tall: 1).isEmpty)
    }

    @Test func correctionsBlendInAndFillLostParts() {
        var track = [FacePoint(t: 0, x: 0.2, y: 0.5, w: 0.1), FacePoint(t: 10, x: 0.8, y: 0.5, w: 0.1)]
        track.correct(FacePoint(t: 5, x: 0.6, y: 0.4, w: 0.1))
        #expect(track.place(at: 5)!.x == 0.6 && track.place(at: 5)!.y == 0.4)
        #expect(abs(track.place(at: 4.6)!.x - 0.476) < 0.001 && abs(track.place(at: 6)!.x - 0.56) < 0.001, "only near the correction")
        track.correct(FacePoint(t: 5, x: 0.5, y: 0.4, w: 0.1))
        #expect(track.filter(\.fixed).count == 1 && track.place(at: 5)!.x == 0.5, "a second drag at the same frame replaces it")

        var lost = [FacePoint(t: 0, x: 0.2, y: 0.5, w: 0.1, lost: true), FacePoint(t: 3.98, x: 0.2, y: 0.5, w: 0.1), FacePoint(t: 4, x: 0.8, y: 0.5, w: 0.1), FacePoint(t: 5, x: 0.8, y: 0.5, w: 0.1)]
        lost.correct(FacePoint(t: 2, x: 0.4, y: 0.5, w: 0.1))
        #expect(lost.lostParts(from: 0, to: 5).isEmpty && abs(lost.place(at: 3)!.x - 0.6) < 0.001)

        var none: [FacePoint] = []
        none.correct(FacePoint(t: 1, x: 0.3, y: 0.3, w: 0.1))
        #expect(none.place(at: 9)!.x == 0.3)
        #expect(none.lostParts(from: 0, to: 9).count == 2)
    }

    @Test func opensClipsFromBefore() throws {
        let old = ##"{"id":"\##(UUID())","kind":"pixelate","amount":0.7,"x":0.2,"y":0.3,"size":0.4,"color":"#00FF00"}"##
        let effect = try JSONDecoder().decode(Effect.self, from: Data(old.utf8))
        #expect(effect.amount == 0.7 && effect.track.isEmpty && !effect.underGrade)
        var clip = Clip(duration: 9, effects: [Effect(kind: .scribble)], motion: Motion(seconds: 0.4), wordsOver: 2)
        clip.effects[0].track = [FacePoint(t: 1, x: 0.1, y: 0.2, w: 0.3, fixed: true)]
        #expect(try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip)) == clip)
    }
}

struct MotionTests {
    let canvas = CGSize(width: 1920, height: 1080), rate = FrameRate.r30

    @Test func movesFromTheClipToTheEnd() {
        var clip = Clip(duration: 31, scale: 1, x: 100, opacity: 1)
        #expect(clip.moved(at: 7, rate) == clip)
        clip.motion = Motion(scale: 2, x: 200, y: -50, rotation: 10, opacity: 0.5, ease: .linear)
        #expect(clip.moved(at: 0, rate).x == 100 && clip.moved(at: 15, rate).x == 150 && clip.moved(at: 15, rate).scale == 1.5)
        #expect(clip.moved(at: 30, rate).y == -50 && clip.moved(at: 30, rate).opacity == 0.5)
        clip.motion!.seconds = 0.5
        #expect(clip.moved(at: 15, rate).x == 200 && clip.moved(at: 25, rate).x == 200, "rests at the end")
        clip.motion!.ease = .easeOut
        #expect(clip.moved(at: 5, rate).x > 150)
    }

    @Test func fades() {
        let clip = Clip(duration: 30, fadeIn: 10, fadeOut: 10)
        #expect(clip.moved(at: 0, rate).opacity == 0.05 && clip.moved(at: 15, rate).opacity == 1 && abs(clip.moved(at: 29, rate).opacity - 0.05) < 1e-9)
    }

    @Test func wordsComeOneByOne() {
        let clip = Clip(text: TextStyle(string: "why do\nI still"), duration: 90, wordsOver: 2)
        #expect([0, 14, 15, 30, 44, 45].map { clip.words(at: $0, rate) } == [1, 1, 2, 3, 3, nil])
        #expect(Clip(text: TextStyle(string: "one"), wordsOver: 2).words(at: 0, rate) == nil)
    }

    @Test func presetsKeepThePlaceTheUserChose() {
        let size = CGSize(width: 1920, height: 1080), home = Clip(duration: 90, scale: 0.5, x: 200, y: 40)
        var clip = home
        for preset in MotionPreset.allCases {
            preset.apply(to: &clip, size: size, canvas: canvas, rate: rate)
            #expect(MotionPreset.of(clip) == preset, "\(preset)")
            if preset == .popIn || preset == .slideIn {
                let rest = clip.moved(at: 60, rate)
                #expect(rest.scale == 0.5 && rest.x == 200 && rest.y == 40, "\(preset)")
            }
            clip = home
        }
        MotionPreset.popIn.apply(to: &clip, size: size, canvas: canvas, rate: rate)
        MotionPreset.none.apply(to: &clip, size: size, canvas: canvas, rate: rate)
        #expect(clip == home)
        // A pan of a full picture never shows its edge.
        clip = Clip(duration: 90)
        MotionPreset.pan.apply(to: &clip, size: size, canvas: canvas, rate: rate)
        for f in [0, 45, 89] { let c = clip.moved(at: f, rate); #expect(abs(c.x) <= size.width * (c.scale - 1) / 2 + 0.001) }
    }
}

/// Real frames through the compositor.
@Suite(.serialized) @MainActor
struct ScribbleFrameTests {
    private static let files = Task { () throws -> [Media] in
        let folder = FileManager.default.temporaryDirectory.appending(path: "goenting-scribble-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls: [URL] = []
        for (name, color) in [("grey.mp4", "0x404040"), ("wide.mp4", "0x203040")] {
            let ffmpeg = try Process.run(URL(filePath: "/opt/homebrew/bin/ffmpeg"), arguments: ["-v", "error", "-y", "-f", "lavfi", "-i", "color=\(color):s=\(name == "wide.mp4" ? "3840x2160" : "640x360"):r=30,format=yuv420p", "-t", "3",
                                       "-c:v", "h264_videotoolbox", "-b:v", "4M", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", folder.appending(path: name).path])
            ffmpeg.waitUntilExit()
            urls.append(folder.appending(path: name))
        }
        return await Editor().importFiles(urls)
    }

    private func project(_ clip: Clip, _ media: Media) -> Project { Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [clip])], magnet: false) }

    private func image(_ asset: AVAsset, _ visuals: AVVideoComposition?, _ frame: Int) async throws -> NSBitmapImageRep {
        let g = AVAssetImageGenerator(asset: asset)
        g.videoComposition = visuals
        (g.requestedTimeToleranceBefore, g.requestedTimeToleranceAfter) = (.zero, .zero)
        return NSBitmapImageRep(cgImage: try await g.image(at: CMTime(value: CMTimeValue(frame), timescale: 30)).image)
    }
    private func shown(_ p: Project, _ frame: Int) async throws -> NSBitmapImageRep {
        let cut = try await Cut(Timing(p), known: [:])
        return try await image(cut.composition, cut.visuals(p).0, frame)
    }

    /// Box and share of the pixels where `test` holds, every fourth pixel.
    private func area(_ image: NSBitmapImageRep, _ test: (NSColor) -> Bool) -> (box: CGRect, share: Double) {
        var box = CGRect.null, hits = 0, all = 0
        for y in stride(from: 0, to: image.pixelsHigh, by: 4) { for x in stride(from: 0, to: image.pixelsWide, by: 4) {
            all += 1
            if test(image.colorAt(x: x, y: y)!) { box = box.union(CGRect(x: x, y: y, width: 1, height: 1)); hits += 1 }
        } }
        return (box, Double(hits) / Double(all))
    }
    private func isRed(_ c: NSColor) -> Bool { c.redComponent > 0.6 && c.greenComponent < 0.35 }

    @Test func sitsOnTheTrackedPlace() async throws {
        let media = try await Self.files.value[0]
        var effect = Effect(kind: .scribble, color: "#FF0000")
        effect.track = [FacePoint(t: 1, x: 0.25, y: 0.5, w: 0.1), FacePoint(t: 2, x: 0.75, y: 0.5, w: 0.1)]
        // Double speed and a late start: source second 1.5 is shown 0.25 s in.
        for (mirrored, more, at) in [(false, [Effect](), 0.5), (true, [], 0.5), (false, [Effect(kind: .punchIn, amount: 0.25, x: 0.5, y: 0.5)], 0.5)] {
            var clip = Clip(mediaID: media.id, duration: 30, sourceIn: 30, speed: 2, mirrored: mirrored, effects: [effect] + more)
            let middle = area(try await shown(project(clip, media), 7), isRed), canvas = Ratio.wide.size
            #expect(abs(middle.box.midX / canvas.width - at) < 0.04 && middle.share > 0.02, "\(middle)")
            let first = area(try await shown(project(clip, media), 0), isRed)
            let ring = CGPoint(x: 0.25, y: 0.5).applying(clip.onCanvas(at: 0, media: media, canvas: canvas, .r30))
            #expect(abs(first.box.midX - ring.x) < 40 && abs(canvas.height - first.box.midY - ring.y) < 60, "the ring in the player is on the scribble: \(first.box) \(ring)")
            clip.effects[0].amount = 1
            #expect(area(try await shown(project(clip, media), 7), isRed).share > middle.share * 1.5)
        }
    }

    @Test func overOrUnderTheGrade() async throws {
        let media = try await Self.files.value[0]
        var clip = Clip(mediaID: media.id, duration: 30, look: .mono, effects: [Effect(kind: .scribble, color: "#FF0000")])
        #expect(area(try await shown(project(clip, media), 5), isRed).share > 0.02)
        clip.effects[0].underGrade = true
        let under = try await shown(project(clip, media), 5)
        #expect(area(under, isRed).share == 0, "it takes the look")
    }

    @Test func exportMatchesPreview() async throws {
        let media = try await Self.files.value[0], target = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: target) }
        var effect = Effect(kind: .scribble, color: "#FFFFFF")
        effect.track = [FacePoint(t: 0, x: 0.3, y: 0.5, w: 0.12), FacePoint(t: 1, x: 0.7, y: 0.5, w: 0.12, angle: 20)]
        var p = project(Clip(mediaID: media.id, duration: 30, scale: 0.8, effects: [effect], fadeIn: 6, motion: Motion(scale: 1, x: 100, rotation: 5)), media)
        p.tracks.insert(Track(kind: .text, clips: [Clip(text: TextStyle(string: "why do I", size: 120), duration: 30, y: 300, wordsOver: 0.9)]), at: 0)
        try await Preview().export(p, to: target) { _ in }
        for frame in [0, 4, 13, 22, 29] {
            let a = try await shown(p, frame), b = try await image(AVURLAsset(url: target), nil, frame)
            var far = 0, all = 0
            for y in stride(from: 20, to: 1060, by: 26) { for x in stride(from: 20, to: 1900, by: 26) {
                all += 1
                if abs(a.colorAt(x: x, y: y)!.redComponent - b.colorAt(x: x, y: y)!.redComponent) > 0.12 { far += 1 }
            } }
            // Compression softens the thin edges of the strokes.
            #expect(Double(far) / Double(all) < 0.01, "frame \(frame): \(far) of \(all)")
        }
    }

    @Test func movesFadesAndWordsAreVisible() async throws {
        let media = try await Self.files.value[0]
        let clip = Clip(mediaID: media.id, duration: 31, scale: 0.25, x: -600, fadeOut: 10, motion: Motion(scale: 0.5, x: 600, ease: .linear))
        func light(_ c: NSColor) -> Bool { c.redComponent > 0.1 }
        let boxes = [area(try await shown(project(clip, media), 0), light).box, area(try await shown(project(clip, media), 15), light).box]
        #expect(abs(boxes[0].midX - 360) < 8 && abs(boxes[0].width - 480) < 8 && abs(boxes[1].midX - 960) < 8 && abs(boxes[1].width - 720) < 8, "\(boxes)")
        #expect(area(try await shown(project(clip, media), 30), light).share == 0, "faded out at the end place")

        var p = project(Clip(mediaID: media.id, duration: 60), media)
        p.tracks.insert(Track(kind: .text, clips: [Clip(text: TextStyle(string: "HHH HHH HHH", size: 200, outline: 0.05), duration: 60, wordsOver: 1.5)]), at: 0)
        func bright(_ c: NSColor) -> Bool { c.redComponent > 0.8 }
        var words: [CGRect] = []
        for frame in [0, 16, 31] { words.append(area(try await shown(p, frame), bright).box) }
        #expect(abs(words[0].minX - words[2].minX) < 5 && words[0].maxX < words[1].minX + words[2].width * 0.45 && words[1].maxX < words[2].maxX - 100, "\(words)")
    }

    @Test func aClipWithoutFacesSaysSo() async throws {
        let media = try await Self.files.value[0], editor = Editor()
        editor.edit { $0.media = [media] }
        editor.add(media)
        let id = editor.project.tracks[0].clips[0].id, effect = Effect(kind: .scribble)
        editor.edit { $0.update(id) { $0.effects = [effect] } }
        await FaceSearch.shared.start(editor, clip: id, effect: effect.id)?.value
        #expect(FaceSearch.shared.notes[effect.id]?.contains("No face") == true && FaceSearch.shared.running[effect.id] == nil)
        #expect(editor.project.clip(id)?.effects == [effect])
        #expect(try await FaceTracker.portraits(of: editor.project.clip(id)!, in: editor.project, at: 1).isEmpty)
    }

    @Test func costAt4K() async throws {
        let media = try await Self.files.value[1], target = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: target) }
        var scribble = Effect(kind: .scribble, color: "#FFFFFF")
        scribble.track = [FacePoint(t: 0, x: 0.3, y: 0.5, w: 0.2), FacePoint(t: 3, x: 0.7, y: 0.5, w: 0.2)]
        for (name, effects, motion) in [("nothing", [Effect](), Motion?.none), ("scribble", [scribble], nil), ("motion", [], Motion(scale: 1.2)), ("both", [scribble], Motion(scale: 1.2))] {
            let p = project(Clip(mediaID: media.id, duration: 90, effects: effects, motion: motion), media), clock = ContinuousClock()
            let time = try await clock.measure { try await Preview().export(p, to: target) { _ in } }
            print("TIMING 4K source, \(name): \(time / 90) per frame")
        }
    }

    /// Set GOENTING_PICTURES to a folder to look at the drawings and panels.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GOENTING_PICTURES"] != nil)) func pictures() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["GOENTING_PICTURES"]!), context = CIContext(options: [.workingColorSpace: NSNull()])
        func save(_ image: CGImage?, _ name: String) throws { try #require(image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }).write(to: folder.appending(path: name + ".png")) }
        for i in 0..<3 { try save(context.createCGImage(Scribble.image(i, color: "#BBBBBB")!.composited(over: CIImage(color: CIColor(red: 0.1, green: 0.15, blue: 0.18))), from: CGRect(x: -768, y: -768, width: 1536, height: 1536)), "drawing\(i)") }
        let media = try await Self.files.value[0], editor = Editor()
        editor.edit { $0.media = [media] }
        editor.add(media)
        let id = editor.project.tracks[0].clips[0].id
        var effect = Effect(kind: .scribble, color: "#FFFFFF")
        effect.track = [FacePoint(t: 0, x: 0.4, y: 0.5, w: 0.1, lost: true), FacePoint(t: 2, x: 0.6, y: 0.5, w: 0.1), FacePoint(t: 3, x: 0.6, y: 0.5, w: 0.1)]
        editor.edit { $0.update(id) { $0.effects = [effect]; $0.scale = 0.6; $0.x = -200; $0.motion = Motion(scale: 0.8, x: 200, y: 60, rotation: 8) } }
        editor.addText(TextStyle(string: "why do I still"))
        let text = editor.selection
        func panel(_ view: some View, _ size: CGSize, _ name: String) async throws {
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -4000, y: 0), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Theme.panel).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).environment(\.colorScheme, .dark))
            window.contentView = host
            try await Task.sleep(for: .milliseconds(500))
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try save(rep.cgImage, name)
        }
        editor.selection = [id]
        try await panel(EffectsPanel(editor: editor), CGSize(width: 600, height: 760), "effects")
        try await panel(Inspector(editor: editor, tab: "Animation"), CGSize(width: 390, height: 640), "animation")
        try await panel(PlayerPanel(editor: editor, full: .constant(false)), CGSize(width: 620, height: 460), "player")
        editor.edit { $0.place(Clip(mediaID: media.id, duration: 60, fadeIn: 12, audioOnly: true), on: nil) }
        editor.selection = [editor.project.tracks.last!.clips[0].id]
        try await panel(Inspector(editor: editor), CGSize(width: 390, height: 240), "audio-only")
        editor.selection = text
        try await panel(Inspector(editor: editor, tab: "Animation"), CGSize(width: 390, height: 640), "animation-text")
    }

    @Test func measuringTextMatchesDrawingIt() {
        for style in CaptionStyle.all.map(\.text) + [TextStyle(string: "two\nlines", outline: 0.1), TextStyle(string: "")] {
            #expect(style.extent == style.image?.extent.size ?? .zero, "\(style)")
        }
    }

    @Test func choosingAMoveAgainDoesNotEnlargeTheClip() {
        let size = CGSize(width: 1920, height: 1080)
        for preset in MotionPreset.allCases {
            var clip = Clip(duration: 90, scale: 1.3, x: 40)
            preset.apply(to: &clip, size: size, canvas: size, rate: .r24)
            let once = clip
            for _ in 0..<5 { preset.apply(to: &clip, size: size, canvas: size, rate: .r24) }
            #expect(abs(clip.scale - once.scale) < 1e-6 && abs(clip.x - once.x) < 1e-6, "\(preset)")
            MotionPreset.none.apply(to: &clip, size: size, canvas: size, rate: .r24)
            if preset != .driftIn { #expect(abs(clip.scale - 1.3) < 1e-6 && abs(clip.x - 40) < 1e-6, "\(preset)") }
        }
        var own = Clip(duration: 90, scale: 2, motion: Motion(scale: 1))
        MotionPreset.none.apply(to: &own, size: size, canvas: size, rate: .r24)
        #expect(own.scale == 2, "a move the user made keeps its start")
    }

}
