import AVFoundation
import Testing
@testable import Kala

/// Transitions, freeze, reverse, crop, adjustment layers and voice recordings.
@Suite(.serialized) @MainActor
struct CutToolsTests {
    let folder: URL
    let editor: Editor

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "kala-cut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        editor = Editor(file: folder.appending(path: "project.json"))
        Reverser.shared.copies.folder = folder.appending(path: "reversed")
    }

    private func make(_ name: String, _ arguments: String...) async throws -> Media {
        let ffmpeg = Process()
        ffmpeg.executableURL = URL(filePath: "/opt/homebrew/bin/ffmpeg")
        ffmpeg.currentDirectoryURL = folder
        ffmpeg.arguments = ["-v", "error", "-y"] + arguments + [name]
        try ffmpeg.run()
        ffmpeg.waitUntilExit()
        #expect(ffmpeg.terminationStatus == 0)
        return try #require(await editor.importFiles([folder.appending(path: name)]).first)
    }

    private static let tags = ["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709"]
    private func plain(_ color: String) async throws -> Media {
        try await make("\(color).mp4", "-f", "lavfi", "-i", "color=\(color):s=640x360:r=30:d=4,scale=out_color_matrix=bt709,format=yuv420p", "-c:v", "libx264", Self.tags[0], Self.tags[1], Self.tags[2], Self.tags[3], Self.tags[4], Self.tags[5])
    }
    /// The upper half shows the tens of the frame number as a grey, the lower half the ones, 20 apart. A tone sounds in the first second only.
    private func ramp(_ rate: String = "30") async throws -> Media {
        try await make("ramp\(rate.count).mp4", "-f", "lavfi", "-i", "color=black:s=320x180:r=\(rate):d=3.2,format=yuv420p,geq=lum='25+20*if(lt(Y\\,90)\\,floor(N/10)\\,mod(N\\,10))':cb=128:cr=128", "-f", "lavfi", "-i", "sine=440:d=1:r=48000,apad=whole_dur=3.2",
                       "-c:v", "libx264", "-crf", "1", "-c:a", "aac", "-shortest", Self.tags[0], Self.tags[1], Self.tags[2], Self.tags[3], Self.tags[4], Self.tags[5])
    }

    /// The colour at one point of the picture, for frames of the timeline.
    private func pixels(_ project: Project, _ frames: [Int], _ x: Double = 0.5, _ y: Double = 0.5) async throws -> [[Double]] { try await points(project, frames, [(x, y)]).map { $0[0] } }

    private func points(_ project: Project, _ frames: [Int], _ places: [(x: Double, y: Double)]) async throws -> [[[Double]]] {
        let cut = try await Cut(Timing(project), known: [:]), generator = AVAssetImageGenerator(asset: cut.composition)
        generator.videoComposition = cut.picture(project)
        generator.maximumSize = CGSize(width: 480, height: 480)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        var result: [[[Double]]] = []
        for await made in generator.images(for: frames.map { project.rate.time($0) }) {
            let image = try made.image
            result.append(places.map { x, y in
                var p = [UInt8](repeating: 0, count: 4)
                let context = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: image.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                context?.interpolationQuality = .none
                context?.draw(image, in: CGRect(x: -x * Double(image.width), y: -(1 - y) * Double(image.height), width: Double(image.width), height: Double(image.height)))
                return p.prefix(3).map(Double.init)
            })
        }
        return result
    }
    /// Which frame of the ramp is showing.
    private func numbers(_ project: Project, _ frames: [Int], _ x: Double = 0.5) async throws -> [Int] {
        try await points(project, frames, [(x, 0.25), (x, 0.75)]).map { p in
            let digits = p.map { Int((($0[1] * 219 / 255 + 16 - 25) / 20).rounded()) }
            return digits[0] * 10 + digits[1]
        }
    }
    private func project(_ clips: [Clip], over: [Clip] = [], magnet: Bool = true) -> Project {
        Project(media: editor.project.media, tracks: (over.isEmpty ? [] : [Track(kind: .video, clips: over)]) + [Track(kind: .video, isMain: true, clips: clips)], magnet: magnet)
    }

    // MARK: Transitions

    @Test func transitionMixesBothSidesAndMovesNothing() async throws {
        let red = try await plain("red"), blue = try await plain("blue")
        var p = project([Clip(mediaID: red.id, duration: 60, sourceIn: 20), Clip(mediaID: blue.id, start: 60, duration: 60, sourceIn: 20)])
        let plain = p
        p.tracks[0].clips[1].transition = Transition(kind: .dissolve, seconds: 1)
        #expect(p.duration == plain.duration && p.tracks[0].blend(into: 1, p.rate)! == (15, 15))
        #expect(Timing(p) != Timing(plain), "a transition needs both pictures at once")
        let c = try await pixels(p, [44, 60, 75])
        #expect(c[0][0] > 240 && c[0][2] < 15 && c[2][2] > 240 && c[2][0] < 15)
        #expect((100...160).contains(c[1][0]) && (100...160).contains(c[1][2]), "\(c[1])")
        for kind in Transition.Kind.allCases {
            p.tracks[0].clips[1].transition?.kind = kind
            let ends = try await pixels(p, [44, 45, 74, 75])
            #expect(ends[0][0] > 240 && ends[3][2] > 240, "\(kind)")
            #expect(ends[1][0] > 200 && ends[2][2] > 200, "\(kind) starts and ends without a jump: \(ends)")
        }
        p.tracks[0].clips[1].transition?.kind = .black
        #expect(try await pixels(p, [60])[0].max()! < 25)
        p.tracks[0].clips[1].transition?.kind = .wipe
        let left = try await pixels(p, [60], 0.1), right = try await pixels(p, [60], 0.9)
        #expect(left[0][2] > 240 && right[0][0] > 240)
        // The kind only changes how it is drawn.
        var other = p
        other.tracks[0].clips[1].transition?.kind = .push
        #expect(Timing(p) == Timing(other))
    }

    @Test func transitionPlaysOnAndHoldsWhereTheFileEnds() async throws {
        let ramp = try await ramp(), blue = try await plain("blue"), length = editor.project.frames(ramp)
        #expect(length == 96)
        // The first clip ends at frame 50 of the file, so 10 more follow. The second starts at the file's first frame.
        var p = project([Clip(mediaID: ramp.id, duration: 50), Clip(mediaID: ramp.id, start: 50, duration: 40), Clip(mediaID: blue.id, start: 90, duration: 40)])
        p.tracks[0].clips[1].transition = Transition(kind: .wipe, seconds: 0.67)
        p.tracks[0].clips[2].transition = Transition(kind: .wipe, seconds: 0.67)
        #expect(p.tracks[0].blend(into: 1, p.rate)! == (10, 10) && p.tracks[0].lanes(p.rate) == [0, 1, 0])
        func number(_ x: Double, _ frames: [Int]) async throws -> [Int] { try await numbers(p, frames, x) }
        #expect(try await number(0.97, [40, 45, 50, 55]) == [40, 45, 50, 55], "the old picture plays on")
        #expect(try await number(0.03, [48, 50, 55, 70]) == [0, 0, 5, 20], "the new one waits on its first frame, then plays")
        #expect(try await number(0.97, [85, 92]) == [35, 42])
    }

    @Test func transitionsNeverMeetAndFollowTheirClips() {
        var p = Project(tracks: [Track(kind: .video, isMain: true, clips: [Clip(duration: 30), Clip(start: 30, duration: 5), Clip(start: 35, duration: 30)])])
        for c in [1, 2] { p.tracks[0].clips[c].transition = Transition(kind: .dissolve, seconds: 3) }
        #expect(p.tracks[0].blend(into: 1, p.rate)! == (15, 2) && p.tracks[0].blend(into: 2, p.rate)! == (2, 15))
        #expect(p.tracks[0].blend(into: 0, p.rate) == nil && p.tracks[0].blend(into: 3, p.rate) == nil)
        // The right part of a split comes in with a plain cut.
        _ = p.cut(at: 50, ids: [p.tracks[0].clips[2].id])
        #expect(p.tracks[0].clips.map { $0.transition != nil } == [false, true, true, false])
        // A gap ends it, and a copy alone has nothing to come from.
        #expect(p.copy([p.tracks[0].clips[1].id])!.clips[0].transition == nil)
        #expect(p.copy(Set(p.tracks[0].clips.map(\.id)))!.clips[1].transition != nil)
        p.magnet = false
        p.tracks[0].clips[2].start += 1
        #expect(p.tracks[0].blend(into: 2, p.rate) == nil)
    }

    // MARK: Freeze

    @Test func freezeHoldsOneFrame() async throws {
        let ramp = try await ramp()
        var p = project([Clip(mediaID: ramp.id, duration: 60, sourceIn: 10)], over: [])
        let title = Clip(text: TextStyle(), start: 45, duration: 10)
        p.tracks.insert(Track(kind: .text, clips: [title]), at: 0)
        let before = p, made = p.freeze(p.tracks[1].clips[0].id, at: 20, for: 30), id = try #require(made)
        p.settle(from: before)
        #expect(p.tracks[1].clips.map(\.duration) == [20, 30, 40] && p.tracks[1].clips.map(\.start) == [0, 20, 50] && p.tracks[1].clips[1].id == id)
        #expect(p.clip(title.id)?.start == 75, "a title stays with its picture")
        #expect(try await numbers(p, [0, 19, 20, 35, 49, 50, 70]) == [10, 29, 30, 30, 30, 30, 50])
        // It can be as long as wanted, has no speed, and a part of it shows the same frame.
        p.trim(id, .trailing, by: 300)
        #expect(p.clip(id)?.duration == 330)
        p.setSpeed(id, 4)
        #expect(p.clip(id)?.duration == 330 && p.clip(id)?.speed == 1)
        let parts = p.split(at: 100, ids: [id])
        #expect(p.clip(parts[0].right)?.sourceIn == 30)
        #expect(try await numbers(p, [100, 340]) == [30, 30])
        // Silent.
        let cut = try await Cut(Timing(project([p.clip(id)!])), known: [:])
        #expect(cut.composition.tracks(withMediaType: .audio).isEmpty)
        // At the first frame it goes in front, after the last there is nothing to hold.
        var q = before
        #expect(q.freeze(q.tracks[1].clips[0].id, at: 60, for: 5) == nil && q == before)
        q.freeze(q.tracks[1].clips[0].id, at: 0, for: 5)
        #expect(q.tracks[1].clips.map(\.frozen) == [true, false] && q.tracks[1].clips.map(\.start) == [0, 5])
    }

    @Test func freezeOnAFreeTrackMovesOnlyWhatIsInTheWay() async throws {
        let ramp = try await ramp()
        var p = project([], over: [Clip(mediaID: ramp.id, duration: 30), Clip(mediaID: ramp.id, start: 50, duration: 10), Clip(mediaID: ramp.id, start: 200, duration: 10)])
        p.freeze(p.tracks[0].clips[0].id, at: 10, for: 40)
        #expect(p.tracks[0].clips.map(\.start) == [0, 10, 50, 70, 200])
    }

    // MARK: Reverse

    @Test(arguments: ["30", "30000/1001"]) func reversePlaysEveryFrameBackwards(_ rate: String) async throws {
        let ramp = try await ramp(rate)
        var p = project([Clip(mediaID: ramp.id, duration: 60, sourceIn: 15)])
        p.rate = rate == "30" ? .r30 : .r2997
        editor.edit { $0 = p }
        let clip = p.tracks[0].clips[0]
        try await Reverser.shared.reverse([clip], editor) { change in editor.edit { change(&$0) } }
        var now = editor.project
        let made = try #require(now.media(now.clip(clip.id)?.mediaID))
        #expect(made.reversed != nil && now.clip(clip.id)?.sourceIn == 0 && now.clip(clip.id)?.duration == 60)
        let shown = try await numbers(now, Array(0..<60))
        #expect(shown == Array((15..<75).reversed()), "\(shown)")
        // The tone was in the first second of the file, so now it comes last: source 0.5 to 1 s is the end of the clip.
        var samples: [Float] = []
        let cut = try await Cut(Timing(now), known: [:])
        try cut.readSamples(cut.visuals(now).1) { samples += $0 }
        func level(_ from: Double, _ to: Double) -> Float { samples[Int(from * 96000)..<Int(to * 96000)].map(abs).max() ?? 0 }
        #expect(level(0.1, 1.4) < 0.001 && level(1.6, 1.9) > 0.05)
        // Trimmed and reversed again it shows the same part of the original, without a new file.
        editor.edit { $0.trim(clip.id, .leading, by: 10) }
        try await Reverser.shared.reverse([editor.project.clip(clip.id)!], editor) { change in editor.edit { change(&$0) } }
        now = editor.project
        #expect(now.clip(clip.id)?.mediaID == ramp.id && now.clip(clip.id)?.sourceIn == 15 && now.clip(clip.id)?.duration == 50)
        #expect(try await numbers(now, [0, 49]) == [15, 64])
        editor.undo()
        #expect(editor.project.clip(clip.id)?.mediaID == made.id)
    }

    @Test func reversedFaceTrack() {
        let track = [FacePoint(t: 1, x: 0.1, y: 0, w: 0.2, lost: true), FacePoint(t: 2, x: 0.2, y: 0, w: 0.2), FacePoint(t: 4, x: 0.3, y: 0, w: 0.2)]
        let back = track.reversed(1, 5, start: 0)
        #expect(back.map(\.t) == [1, 3, 4] && back.map(\.x) == [0.3, 0.2, 0.1] && back.map(\.lost) == [false, true, false])
        #expect(back.reversed(0, 4, start: 1) == track)
    }

    // MARK: Crop and adjustment

    @Test func cropKeepsOnePartAndFitsIt() async throws {
        let halves = try await make("halves.mp4", "-f", "lavfi", "-i", "color=yellow:s=640x360:r=30:d=1,drawbox=w=320:h=360:color=blue:t=fill,format=yuv420p", "-c:v", "libx264")
        var clip = Clip(mediaID: halves.id, duration: 20)
        clip.crop = Crop(left: 0.5)
        func blue(_ p: [Double]) -> Bool { p[2] > 200 && p[0] < 60 }
        func yellow(_ p: [Double]) -> Bool { p[0] > 200 && p[1] > 200 && p[2] < 60 }
        var p = project([clip])
        // What stays is half as wide as high for the canvas, so it stands in the middle.
        #expect(baseSize(of: clip, in: p) == CGSize(width: 960, height: 1080))
        let left = try await pixels(p, [0], 0.3)[0], right = try await pixels(p, [0], 0.7)[0]
        #expect(yellow(left) && yellow(right))
        #expect(try await pixels(p, [0], 0.2)[0].max()! < 10)
        // With an effect, and turned, the cut part stays away too.
        p.tracks[0].clips[0].effects = [Effect(kind: .punchIn, amount: 0.3)]
        #expect(yellow(try await pixels(p, [10], 0.3)[0]))
        #expect(try await pixels(p, [10], 0.2)[0].max()! < 10)
        p.tracks[0].clips[0].rotation = 90
        #expect(try await pixels(p, [10], 0.5, 0.03)[0].max()! < 10)
        p.tracks[0].clips[0].crop = Crop(right: 0.5)
        #expect(blue(try await pixels(p, [10])[0]))
    }

    @Test func cropCorner() {
        let crop = Crop(left: 0.1, top: 0.1, right: 0.1, bottom: 0.1)
        #expect(crop.pulled(0.2, 0.1, left: true, top: true, shape: nil, least: 0.05).left.short(3) == 0.3)
        #expect(crop.pulled(-5, 5, left: true, top: false, shape: nil, least: 0.05).kept(of: CGRect(x: 0, y: 0, width: 1, height: 1)).height.short(3) == 0.9)
        #expect(crop.pulled(5, 0, left: true, top: true, shape: nil, least: 0.05).left.short(3) == 0.85)
        let square = crop.pulled(-0.05, 0.3, left: true, top: true, shape: 1, least: 0.05).kept(of: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(square.width.short(3) == square.height.short(3) && square.maxX.short(3) == 0.9)
    }

    @Test func adjustmentLayerChangesWhatIsUnderIt() async throws {
        let red = try await plain("red")
        editor.edit { $0 = project([Clip(mediaID: red.id, duration: 60)]) }
        editor.addAdjustment()
        let layer = try #require(editor.selected)
        #expect(layer.adjustment && editor.project.locate(layer.id)?.track == 0 && editor.project.tracks[1].isMain)
        #expect(editor.pictures.map(\.id) == [layer.id], "filters and effects can go on it")
        editor.edit { p in p.update(layer.id) { ($0.look, $0.start, $0.duration) = (.mono, 0, 30) } }
        var c = try await pixels(editor.project, [10, 40])
        #expect(abs(c[0][0] - c[0][2]) < 6 && c[0][0] < 200 && c[1][0] > 240 && c[1][2] < 15)
        editor.edit { $0.update(layer.id) { $0.opacity = 0.5 } }
        c = try await pixels(editor.project, [10])
        #expect(c[0][0] - c[0][2] > 60)
        // A new one goes over every other picture, next to the first one when there is room.
        editor.edit { $0.place(Clip(mediaID: red.id, duration: 10), on: nil) }
        let over = editor.project.tracks.firstIndex { $0.clips.contains { $0.duration == 10 } }!
        editor.edit { p in
            let beside = p.adjust(from: 40, for: 10)!
            #expect(p.locate(beside)?.track == 0 && p.tracks[0].clips.count == 2 && over == 1)
            let above = p.adjust(from: 45, for: 100)!
            #expect(p.clip(above)?.end == 60 && p.duration == 60, "a layer never makes the video longer")
            #expect(p.adjust(from: 60, for: 10) == nil)
            #expect(p.locate(above)?.track == 0 && p.tracks[0].clips.count == 1)
            p.tracks[0].clips = []; p.tracks[1].clips.removeLast(); p.normalize()
        }
        // It covers nothing: an empty picture under it is still a finding.
        editor.edit { p in p.update(layer.id) { $0.duration = 100 } }
        #expect(editor.project.findings().contains { $0.text.hasPrefix("Empty picture") })
        // It cannot go on the main track, where nothing is under it.
        editor.edit { $0.move(layer.id, to: $0.tracks[$0.mainIndex].id, start: 0) }
        #expect(editor.project.tracks[editor.project.locate(layer.id)!.track].isMain == false)
    }

    // MARK: The rest

    @Test(arguments: Motion.Ease.allCases) func splitDoesNotJumpInAMove(_ ease: Motion.Ease) {
        var p = Project(tracks: [Track(kind: .video, isMain: true, clips: [Clip(duration: 100, motion: Motion(scale: 2, x: 300, rotation: 40, ease: ease))])])
        let whole = p.tracks[0].clips[0]
        for at in [30, 70] { _ = p.split(at: at, ids: []) }
        #expect(p.tracks[0].clips.count == 3)
        for clip in p.tracks[0].clips { for f in clip.start..<clip.end {
            let a = whole.moved(at: f, p.rate), b = clip.moved(at: f - clip.start, p.rate)
            #expect(abs(a.scale - b.scale) < 1e-9 && abs(a.x - b.x) < 1e-6 && abs(a.rotation - b.rotation) < 1e-6)
        } }
    }

    @Test func cuttingPausesKeepsOneTransitionAndTheMove() {
        var second = Clip(start: 30, duration: 90, motion: Motion(scale: 2, ease: .linear), transition: Transition(kind: .zoom))
        var p = Project(tracks: [Track(kind: .video, isMain: true, clips: [Clip(duration: 30), second])])
        p.cutOut([second.id: [20..<40, 60..<70]])
        #expect(p.tracks[0].clips.map(\.duration) == [30, 20, 20, 20] && p.tracks[0].clips.map { $0.transition != nil } == [false, true, false, false])
        second.transition = nil
        #expect(abs(p.tracks[0].clips[2].moved(at: 0, p.rate).scale - second.moved(at: 40, p.rate).scale) < 1e-9)
    }

    /// Bugs that a review found.
    @Test func detachedSoundStaysWithReversedAndFrozenPictures() async throws {
        let ramp = try await ramp()
        var p = project([Clip(mediaID: ramp.id, duration: 60, sourceIn: 30)])
        let picture = p.tracks[0].clips[0].id
        p.detachSound([picture])
        var q = p
        q.reverse(picture, with: Media(url: folder, kind: .video, seconds: 2, hasAudio: true), sourceIn: 0, from: 1, to: 3)
        q.settle(from: p)
        #expect(q.tracks[1].clips.map(\.start) == [0] && q.duration == 60)
        q = p
        q.freeze(picture, at: 20, for: 30)
        q.settle(from: p)
        #expect(q.tracks[0].clips.map(\.start) == [0, 20, 50] && q.tracks[1].clips.map(\.start) == [0, 50] && q.tracks[1].clips.map(\.sourceIn) == [30, 50])
        #expect(q.tracks[1].clips.map(\.duration) == [20, 40] && q.canAttach([q.tracks[0].clips[2].id]))
        q = p
        q.freeze(picture, at: 0, for: 30)
        q.settle(from: p)
        #expect(q.tracks[0].clips.map(\.start) == [0, 30] && q.tracks[1].clips.map(\.start) == [30])
    }

    @Test func splittingAFreezeLeavesTitlesAlone() {
        let media = Media(url: folder, kind: .video, seconds: 10)
        var still = Clip(mediaID: media.id, start: 30, duration: 90, sourceIn: 30)
        still.frozen = true
        let titles = [40, 90, 119].map { Clip(text: TextStyle(), start: $0, duration: 1) }
        var p = Project(media: [media], tracks: [Track(kind: .text, clips: titles), Track(kind: .video, isMain: true, clips: [Clip(mediaID: media.id, duration: 30), still])])
        for at in [75, 60] {
            let before = p
            _ = p.cut(at: at, ids: [])
            p.settle(from: before)
            #expect(p.tracks[0].clips.map(\.start) == [40, 90, 119])
        }
    }

    @Test func effectsAroundTransitionsAndFreezes() {
        let media = Media(url: folder, kind: .video, seconds: 10)
        var clip = Clip(mediaID: media.id, duration: 60)
        clip.effects = [Effect(kind: .slowZoom, amount: 1), Effect(kind: .flash, amount: 1)]
        let early = EffectMoment(clip, frame: -15, rate: .r30)
        #expect(early.window.width == 1 && early.flash == 0)
        var p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [clip])])
        p.freeze(clip.id, at: 40, for: 30)
        let at = EffectMoment(clip, frame: 40, rate: .r30)
        for f in [0, 29] {
            let still = EffectMoment(p.tracks[0].clips[1], frame: f, rate: .r30)
            #expect(still.window == at.window && still.flash == 0)
        }
        p.tracks[0].clips[1].effects.append(Effect(kind: .punchIn))
        #expect(EffectMoment(p.tracks[0].clips[1], frame: 0, rate: .r30).window != EffectMoment(p.tracks[0].clips[1], frame: 20, rate: .r30).window, "a new one moves")
        var talking = clip
        talking.volume = 2
        p.paste(.all, of: talking, to: [p.tracks[0].clips[1].id])
        #expect(p.tracks[0].clips[1].volume == 0)
    }

    @Test func splitMoveIsOneShotAndCanBeStretched() {
        var p = Project(tracks: [Track(kind: .video, isMain: true, clips: [Clip(mediaID: UUID(), duration: 100, motion: Motion(scale: 2, ease: .linear))])])
        _ = p.cut(at: 60, ids: [])
        #expect(p.shots().count == 1)
        p.tracks[0].clips[1].motion?.seconds = 0
        #expect(p.tracks[0].clips[1].moved(at: 0, p.rate).scale == 1 && p.shots().count == 2)
    }

    @Test func reversedCopyFollowsItsMovedOriginal() {
        let old = folder.appending(path: "b.mp4"), new = folder.appending(path: "moved/b.mp4")
        let original = Media(url: old, kind: .video), copy = Media(url: folder.appending(path: "x.mov"), kind: .video, reversed: Reversed(url: old, from: 0, to: 1))
        var p = Project(media: [original, copy])
        p.relink([original.id: new])
        #expect(p.media[0].url == new && p.media[1].reversed?.url == new && p.media[1].url == copy.url)
    }

    @Test func reversedSoundHasNoSeams() async throws {
        let tone = try await make("tone.mov", "-f", "lavfi", "-i", "color=black:s=64x64:r=30:d=12", "-f", "lavfi", "-i", "sine=440:d=12:r=44100", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16le", "-shortest")
        let out = folder.appending(path: "back.mov")
        try await Reverser.write(Reversed(url: tone.url, from: 0, to: 12), of: tone, to: out) { _ in }
        var data: [Float] = []
        let asset = AVURLAsset(url: out)
        try readSamples(asset, try await asset.loadTracks(withMediaType: .audio)) { data += $0 }
        let left = stride(from: 0, to: data.count, by: 2).map { data[$0] }
        #expect(abs(left.count - 48000 * 12) < 50)
        let jumps = zip(left, left.dropFirst()).dropFirst(4800).dropLast(4800).map { abs($0 - $1) }
        // The steepest step of a 440 Hz sine at 48 kHz.
        #expect(jumps.max()! < left.max()! * 0.065, "\(jumps.max()!) of \(left.max()!)")
    }

    @Test func shrinkOnALayerLeavesNoSecondPicture() async throws {
        let red = try await plain("red")
        var p = project([Clip(mediaID: red.id, duration: 60)])
        let layer = p.adjust(from: 0, for: 60)!
        p.update(layer) { $0.effects = [Effect(kind: .shrink, amount: 1)] }
        #expect(try await pixels(p, [59], 0.1)[0].max()! < 10)
        #expect(try await pixels(p, [59])[0][0] > 240)
        var model = Clip(mediaID: red.id, duration: 9, scale: 0.5)
        model.crop = Crop(left: 0.3)
        p.paste(.all, of: model, to: [layer])
        #expect(p.clip(layer)?.scale == 1 && p.clip(layer)?.crop == nil)
    }

    @Test func recordingGetsATrackOfItsOwn() async throws {
        let music = try await make("music.m4a", "-f", "lavfi", "-i", "sine=300:d=8"), red = try await plain("red")
        editor.edit { $0 = project([Clip(mediaID: red.id, duration: 100)]); $0.place(Clip(mediaID: music.id, duration: 60), on: nil) }
        let recordings = folder.appending(path: "recordings")
        func voice(_ n: Int) -> Media { Media(url: recordings.appending(path: "\(n).m4a"), kind: .audio, seconds: 2, hasAudio: true) }
        editor.addVoice(voice(1), at: 70)
        editor.addVoice(voice(2), at: 10)
        editor.addVoice(voice(3), at: 80)
        let tracks = editor.project.tracks
        #expect(tracks.map(\.clips.count) == [1, 1, 2, 1], "the third would lie over the first, the music stays alone")
        #expect(tracks.last!.clips[0].mediaID == music.id && editor.selected?.start == 80 && editor.selected?.duration == 60)
    }

    @Test func colourKeysCornersAndSplitScreenAreDrawn() async throws {
        let red = try await plain("red"), blue = try await plain("blue")
        var clip = Clip(mediaID: red.id, duration: 61)
        clip.colorKeys = [ColorKey(t: 0), ColorKey(t: 2)]
        clip.colorKeys[1].grade.saturation = 0
        let faded = try await pixels(project([clip]), [0, 30, 60])
        #expect(faded[0][0] > 240 && faded[0][1] < 15 && abs(faded[2][0] - faded[2][1]) < 6, "\(faded)")
        #expect(faded[1][0] < faded[0][0] - 40 && faded[1][0] > faded[2][0] + 40)

        // A circle over blue: its corners show what is under it, also when it is turned or cropped.
        var round = Clip(mediaID: red.id, duration: 60)
        (round.corners, round.crop) = (1, Crop(left: 0.21875, top: 0, right: 0.21875, bottom: 0))
        for turn in [0.0, 30] {
            round.rotation = turn
            let p = project([Clip(mediaID: blue.id, duration: 60)], over: [round])
            let seen = try await points(p, [10], [(0.5, 0.5), (0.5, 0.03), (0.24, 0.04), (0.05, 0.5)])[0]
            #expect(seen[0][0] > 240 && seen[1][0] > 240 && seen[2][2] > 240 && seen[3][2] > 240, "\(turn): \(seen)")
        }

        for ratio in [Ratio.wide, .vertical] {
            var p = project([Clip(mediaID: red.id, duration: 60)], over: [Clip(mediaID: blue.id, start: 20, duration: 60)], magnet: false)
            p.ratio = ratio
            let ids = Set(p.tracks.flatMap(\.clips).map(\.id))
            #expect(p.sharers(ids)?.count == 2 && p.sharers([ids.first!]) == nil)
            p.splitScreen(ids)
            let wide = ratio == .wide, seen = try await points(p, [30], wide ? [(0.02, 0.03), (0.48, 0.97), (0.52, 0.03), (0.98, 0.97)] : [(0.03, 0.02), (0.97, 0.48), (0.03, 0.52), (0.97, 0.98)])[0]
            #expect(seen[0][0] > 240 && seen[1][0] > 240 && seen[2][2] > 240 && seen[3][2] > 240, "\(ratio) \(seen)")
        }
        var hidden = project([Clip(mediaID: red.id, duration: 60)], over: [Clip(mediaID: blue.id, duration: 60, opacity: 0, motion: Motion(opacity: 1))])
        hidden.splitScreen(Set(hidden.tracks.flatMap(\.clips).map(\.id)))
        #expect(hidden.tracks[0].clips[0].opacity == 1)
        // Clips that never run together have nothing to share.
        let apart = project([Clip(mediaID: red.id, duration: 60), Clip(mediaID: blue.id, start: 60, duration: 60)])
        #expect(apart.sharers(Set(apart.tracks[0].clips.map(\.id))) == nil)
    }

    @Test func savesAndOpensOldFiles() throws {
        var clip = Clip(duration: 9, motion: Motion(into: 0.5))
        (clip.frozen, clip.crop, clip.transition, clip.adjustment) = (true, Crop(left: 0.2), Transition(kind: .whip), true)
        let p = Project(media: [Media(url: folder, kind: .video, reversed: Reversed(url: folder, from: 1, to: 2))], tracks: [Track(kind: .video, isMain: true, clips: [clip])])
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
        let old = try JSONDecoder().decode(Clip.self, from: Data(#"{"id":"\#(UUID())","start":0,"duration":5}"#.utf8))
        #expect(!old.frozen && !old.adjustment && old.crop == nil && old.transition == nil)
    }

    /// A WAV that was never closed says that it is empty, and its clip would be silent without a word.
    @Test func aFileWithoutLengthIsRefused() async throws {
        let url = folder.appending(path: "open.wav"), format: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2]
        try { _ = try AVAudioFile(forWriting: url, settings: format) }()
        #expect(await editor.importFiles([url]).isEmpty && editor.alert?.contains("open.wav") == true)
    }

    @Test func peekingLeavesThePlayheadAlone() async throws {
        let red = try await plain("red")
        editor.edit { $0 = project([Clip(mediaID: red.id, duration: 100)]) }
        func until(_ done: () -> Bool) async throws { for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) } }
        let preview = editor.preview
        try await until { preview.player.currentItem?.status == .readyToPlay }
        func at() -> Int { editor.project.rate.frame(preview.player.currentTime().seconds) }
        preview.seek(20)
        preview.peek(70)
        try await until { at() == 70 }
        #expect(at() == 70 && preview.frame == 20)
        preview.togglePlay()
        try await until { preview.frame > 22 }
        #expect((21..<70).contains(preview.frame), "it plays from the playhead, not from the pointer")
        preview.togglePlay()
    }

    @Test func agentUsesThemAll() async throws {
        let ramp = try await ramp(), red = try await plain("red")
        editor.edit { $0 = project([Clip(mediaID: red.id, duration: 60), Clip(mediaID: ramp.id, start: 60, duration: 60)]) }
        let tools = AgentTools(editor: editor), a = editor.project.tracks[0].clips[0].id.short, b = editor.project.tracks[0].clips[1].id.short
        func call(_ name: String, _ input: [String: Any]) async -> ToolResult { await tools.call(name, input) }
        #expect(await call("set_transitions", ["clips": [["clip": a, "kind": "dissolve"]]]).failed, "nothing is before the first clip")
        var r = await call("set_transitions", ["clips": [["clip": b, "kind": "whip", "seconds": 0.4]]])
        #expect(!r.failed && r.text.contains("whip"))
        r = await call("freeze_frames", ["clips": [["clip": b, "at": 3.0, "duration": 1.0]]])
        #expect(!r.failed && r.text.contains("frozen") && editor.project.duration == 150)
        #expect(await call("freeze_frames", ["clips": [["clip": a, "at": 3.0]]]).failed)
        r = await call("set_clips", ["clips": [["clip": a, "crop": [0.1, 0.0, 0.1, 0.0]]]])
        #expect(!r.failed && editor.project.clip(editor.project.tracks[0].clips[0].id)?.crop == Crop(left: 0.1, right: 0.1))
        #expect(await call("set_clips", ["clips": [["clip": a, "crop": [0.9, 0.0, 0.9, 0.0]]]]).failed)
        r = await call("add_adjustments", ["layers": [["start": 0.0, "duration": 2.0]]])
        let layer = try #require(editor.project.tracks[0].clips.first)
        #expect(!r.failed && layer.adjustment)
        #expect(!(await call("set_color", ["clips": [["clip": layer.id.short, "look": "mono"]]])).failed)
        #expect(!(await call("set_effects", ["clips": [["clip": layer.id.short, "effects": [["kind": "shake"]]]]])).failed)
        #expect(await call("reverse_clips", ["clips": [layer.id.short]]).failed)
        r = await call("reverse_clips", ["clips": [b]])
        #expect(!r.failed, "\(r.text)")
        let made = try #require(editor.project.media.first { $0.reversed != nil })
        editor.setAgentPictures(.allowed)
        #expect(await call("view_timeline", ["times": [0.5, 2.0, 3.5]]).jpeg != nil)
        #expect(!(await call("undo_last_edit", [:])).failed && !editor.project.tracks.flatMap(\.clips).contains { $0.mediaID == made.id })
    }
}

private extension BinaryFloatingPoint {
    func short(_ digits: Int) -> Double { let f = pow(10, Double(digits)); return (Double(self) * f).rounded() / f }
}
