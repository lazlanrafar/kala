import AVFoundation
import CoreImage
import Testing
@testable import Goenting

@MainActor
struct KeyframeTests {
    private let rate = FrameRate.r30

    @Test func movesFromKeyToKey() {
        var clip = Clip(duration: 91, x: 50, fadeIn: 0)
        clip.keys = [Key(t: 0, x: 0), Key(t: 1, scale: 2, x: 300, ease: .easeInOut), Key(t: 2, scale: 1, x: 0, opacity: 0.5)]
        #expect(clip.placed(at: 15, rate).x == 150 && clip.placed(at: 30, rate).scale == 2)
        #expect(abs(clip.placed(at: 45, rate).x - 150) < 1e-9 && clip.placed(at: 37, rate).x > 250, "slow at the start")
        #expect(clip.placed(at: 90, rate).opacity == 0.5 && clip.placed(at: 0, rate).x == 0)
    }

    @Test func changesGoIntoTheKeyAtThePlayhead() {
        let editor = Editor(file: FileManager.default.temporaryDirectory.appending(path: "keys-\(UUID().uuidString).json"))
        defer { editor.close() }
        let clip = Clip(text: TextStyle(), duration: 100)
        editor.edit { $0.tracks.insert(Track(kind: .text, clips: [clip]), at: 0) }
        editor.selection = [clip.id]
        func now() -> Clip { editor.project.clip(clip.id)! }
        editor.updateSelection("x") { $0.x = 10 }
        #expect(now().keys.isEmpty && now().x == 10, "without keys nothing is new")
        editor.toggleKey(now())
        editor.preview.seek(60)
        editor.updateSelection("x") { $0.x = 200 }
        #expect(now().keys.map(\.x) == [10, 200] && now().keys.map(\.t) == [0, 2])
        editor.preview.seek(30)
        #expect(editor.atPlayhead(now()).x == 105)
        // Colour and words make no key.
        editor.updateSelection("words") { $0.text?.string = "new" }
        #expect(now().keys.count == 2 && now().text?.string == "new")
        editor.updateSelection("scale") { $0.scale = 3 }
        #expect(now().keys.map(\.scale) == [1, 3, 1] && now().keys[1].x == 105)
        editor.toggleKey(now())
        #expect(now().keys.count == 2)
        editor.updateSelection("reset") { $0.scale = 1; $0.x = 0; $0.keys = [] }
        #expect(now().keys.isEmpty && now().x == 0)
        editor.undo()
        #expect(now().keys.count == 2)
    }

    @Test func aMoveBecomesKeys() {
        let clip = Clip(duration: 61, x: -40, motion: Motion(scale: 1.5, x: 40, ease: .easeOut))
        var keyed = clip
        keyed.addKey(at: 60, rate)
        #expect(keyed.motion == nil && keyed.keys.count == 2)
        for f in 0..<61 { #expect(abs(keyed.placed(at: f, rate).x - clip.placed(at: f, rate).x) < 1e-6) }
        MotionPreset.popIn.apply(to: &keyed, size: CGSize(width: 100, height: 100), canvas: CGSize(width: 100, height: 100), rate: rate)
        #expect(keyed.keys.isEmpty && keyed.motion != nil)
    }

    @Test func keysStayWithThePictureInEveryCut() {
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 100)
        var clip = Clip(mediaID: media.id, duration: 90, sourceIn: 100)
        clip.keys = [Key(t: 0.5, x: 0), Key(t: 2.5, x: 600)]
        let whole = clip
        let p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [clip])])
        /// By source frame, since every cut leaves that with its place.
        func check(_ p: Project, _ what: String) {
            for c in p.tracks[0].clips { for f in 0..<c.duration {
                let into = Int((Double(c.sourceIn - 100) + Double(f) * c.speed).rounded())
                if (0..<90).contains(into) { #expect(abs(c.placed(at: f, p.rate).x - whole.placed(at: into, p.rate).x) < 12, "\(what) \(f)") }
            } }
        }
        var q = p
        _ = q.split(at: 40, ids: [])
        check(q, "split")
        #expect(q.shots().count == 1)
        q = p
        q.trim(clip.id, .leading, by: 25)
        check(q, "trim")
        q.trim(clip.id, .leading, by: -40)
        check(q, "longer")
        q = p
        q.setSpeed(clip.id, 2)
        check(q, "speed")
        q = p
        q.cutOut([clip.id: [20..<35]])
        #expect(q.tracks[0].clips.count == 2)
        check(q, "pause")
        q = p
        q.tracks[0].clips.insert(Clip(mediaID: media.id, duration: 30), at: 0)
        q.normalize()
        q.roll(q.tracks[0].clips[0].id, by: 10)
        check(Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [q.tracks[0].clips[1]])]), "roll")
        q = p
        let still = q.freeze(clip.id, at: 45, for: 30)!
        #expect(q.clip(still)!.keys.isEmpty && q.clip(still)!.x == whole.placed(at: 45, q.rate).x)
        q = p
        q.setRate(.r60)
        #expect(q.tracks[0].clips[0].placed(at: 90, q.rate).x == whole.placed(at: 45, p.rate).x)
        #expect(p.enlarged(by: 2).tracks[0].clips[0].keys[1].x == 1200)
        #expect(try! JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
    }

    /// Bugs that a review found.
    @Test func fadesByKeysAreSeenAndGroupMovesKeepKeys() {
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 100)
        var faded = Clip(mediaID: media.id, duration: 150, opacity: 0)
        faded.keys = [Key(t: 0, opacity: 0), Key(t: 1)]
        let p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [faded])])
        #expect(p.findings().isEmpty && p.shots().count == 1)

        var over = Clip(mediaID: media.id, start: 120, duration: 150, sourceIn: 0)
        over.keys = [Key(t: 0), Key(t: 4, x: 120)]
        let first = Clip(mediaID: media.id, duration: 150), second = Clip(mediaID: media.id, start: 150, duration: 60, sourceIn: 500)
        var q = Project(media: [media], tracks: [Track(kind: .video, clips: [over]), Track(kind: .video, isMain: true, clips: [first, second])])
        q.move([over.id, second.id], lead: second.id, to: q.tracks[1].id, start: 0)
        let now = q.clip(over.id)!
        #expect(now.start == 0 && now.sourceIn == 30)
        #expect(now.placed(at: 0, q.rate).x == over.placed(at: 30, q.rate).x)
    }

    @Test func aSliderDuringPlaybackMakesOneKey() async throws {
        let editor = Editor(file: FileManager.default.temporaryDirectory.appending(path: "play-\(UUID().uuidString).json"))
        defer { editor.close() }
        var clip = Clip(text: TextStyle(), duration: 300)
        clip.keys = [Key(t: 0)]
        editor.edit { $0.tracks.insert(Track(kind: .text, clips: [clip]), at: 0) }
        editor.selection = [clip.id]
        for _ in 0..<300 where editor.preview.player.currentItem?.status != .readyToPlay { try await Task.sleep(for: .milliseconds(10)) }
        editor.preview.togglePlay()
        for _ in 0..<300 where editor.preview.frame < 5 { try await Task.sleep(for: .milliseconds(10)) }
        editor.updateSelection("words") { $0.text?.string = "new" }
        #expect(editor.preview.isPlaying)
        for i in 1...5 { editor.updateSelection("scale") { $0.scale = 1 + Double(i) / 10 }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(!editor.preview.isPlaying && editor.project.clip(clip.id)?.keys.count == 2)
    }

    @Test func agentSetsKeys() async throws {
        let editor = Editor(), tools = AgentTools(editor: editor), clip = Clip(text: TextStyle(), start: 30, duration: 90)
        editor.edit { $0.tracks.insert(Track(kind: .text, clips: [clip]), at: 0) }
        let id = clip.id.short
        let r = await tools.call("set_keyframes", ["clips": [["clip": id, "keys": [["at": 1.0, "x": -500.0], ["at": 2.0, "x": 0.0, "scale": 1.5, "ease": "easeOut"], ["at": 3.5, "opacity": 0.0]]]]])
        #expect(!r.failed && r.text.contains("\"keys\""), "\(r.text)")
        #expect(editor.project.clip(clip.id)?.keys == [Key(t: 0, x: -500), Key(t: 1, scale: 1.5, ease: .easeOut), Key(t: 2.5, scale: 1.5, opacity: 0)])
        #expect(await tools.call("set_keyframes", ["clips": [["clip": id, "keys": [["at": 9.0]]]]]).failed)
        #expect(await tools.call("set_keyframes", ["clips": [["clip": id, "keys": [["at": 2.0], ["at": 1.5]]]]]).failed)
        #expect(await tools.call("set_clips", ["clips": [["clip": id, "x": 5.0]]]).failed)
        #expect(!(await tools.call("set_keyframes", ["clips": [["clip": id, "keys": [] as [Any]]]])).failed && editor.project.clip(clip.id)!.keys.isEmpty)
    }

    @Test func colourChangesFromKeyToKeyAndStaysWithThePicture() {
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 100)
        var clip = Clip(mediaID: media.id, duration: 91, sourceIn: 60)
        clip.addColorKey(at: 0, rate)
        clip.addColorKey(at: 60, rate)
        clip.colorKeys[1].grade.saturation = 0
        clip.colorKeys[1].grade.gain.r = 2
        #expect(clip.graded(at: 30, rate).saturation == 0.5 && clip.graded(at: 30, rate).gain.r == 1.5 && clip.graded(at: 90, rate).saturation == 0)
        let whole = clip, p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [clip])])
        func check(_ p: Project, _ what: String) {
            for c in p.tracks[0].clips { for f in 0..<c.duration {
                let into = Int((Double(c.sourceIn - 60) + Double(f) * c.speed).rounded())
                if (0..<91).contains(into) { #expect(abs(c.graded(at: f, p.rate).saturation - whole.graded(at: into, p.rate).saturation) < 0.02, "\(what) \(f)") }
            } }
        }
        var q = p
        q.split(at: 25, ids: [])
        check(q, "split")
        #expect(q.shots().count == 1)
        q = p
        q.trim(clip.id, .leading, by: 20)
        check(q, "trim")
        q.setSpeed(clip.id, 0.5)
        check(q, "speed")
        q = p
        let held = q.freeze(clip.id, at: 30, for: 20)!, still = q.clip(held)!
        #expect(still.grade.saturation == 0.5 && still.colorKeys.isEmpty)
        #expect(try! JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
    }

    @Test func aGradeGoesIntoTheColourKeyAndAMoveDoesNot() {
        let editor = Editor(file: FileManager.default.temporaryDirectory.appending(path: "color-\(UUID().uuidString).json"))
        defer { editor.close() }
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 100), clip = Clip(mediaID: media.id, duration: 100, motion: Motion(scale: 2))
        editor.edit { $0.media = [media]; $0.tracks[0].clips = [clip] }
        editor.selection = [clip.id]
        func now() -> Clip { editor.project.clip(clip.id)! }
        editor.updateSelection("a") { $0.grade.saturation = 0.8 }
        #expect(now().colorKeys.isEmpty)
        editor.toggleKey(now(), .color)
        editor.preview.seek(50)
        editor.updateSelection("b") { $0.grade.saturation = 0.2 }
        #expect(now().colorKeys.map(\.grade.saturation) == [0.8, 0.2] && now().grade.saturation == 0.8)
        editor.preview.seek(25)
        #expect(abs(editor.atPlayhead(now()).grade.saturation - 0.5) < 1e-9)
        #expect(editor.atPlayhead(now()).scale == 1, "a plain move shows its own place, not where it is now")
        editor.updateSelection("c") { $0.x = 40 }
        #expect(now().colorKeys.count == 2 && now().x == 40 && now().motion != nil)
        editor.toggleKey(now(), .color)
        #expect(now().colorKeys.count == 3)
        editor.toggleKey(now(), .color)
        #expect(now().colorKeys.count == 2)
        editor.updateSelection("d") { $0.grade = ColorGrade(); $0.colorKeys = [] }
        #expect(now().colorKeys.isEmpty && now().grade == ColorGrade())
    }

    @Test func aDraggedKeyStopsAtItsNeighbours() {
        var clip = Clip(duration: 91)
        clip.keys = [Key(t: 0, x: 0), Key(t: 1, x: 5), Key(t: 2, x: 9)]
        clip.moveKey(.place, from: 30, to: 45, rate)
        #expect(clip.keyFrames(.place, rate) == [0, 45, 60])
        clip.moveKey(.place, from: 45, to: 80, rate)
        #expect(clip.keyFrames(.place, rate) == [0, 59, 60] && clip.keys.map(\.x) == [0, 5, 9])
        clip.moveKey(.place, from: 60, to: 500, rate)
        clip.moveKey(.place, from: 0, to: -30, rate)
        #expect(clip.keyFrames(.place, rate) == [0, 59, 90])
        // A key that a trim has cut off is not the way to a place before the clip.
        clip.keys[0].t = -1
        clip.moveKey(.place, from: 59, to: -5, rate)
        #expect(clip.keyFrames(.place, rate) == [0, 90] && clip.keys.count == 3)
    }

    /// Bugs that a review found.
    @Test func keysBetweenTwoFramesCanBeChanged() {
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 100)
        var clip = Clip(mediaID: media.id, duration: 120)
        clip.keys = [Key(t: 0), Key(t: 0.5, x: 90)]
        clip.colorKeys = [ColorKey(t: 10.0 / 30), ColorKey(t: 40.0 / 30)]
        clip.colorKeys[0].grade.contrast = 1.5
        var p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [clip])])
        p.setSpeed(clip.id, 2)
        var fast = p.clip(clip.id)!
        #expect(fast.keyFrames(.place, rate) == [0, 8])
        fast.removeKey(at: 8, rate)
        #expect(fast.keys.count == 1)
        p.setSpeed(clip.id, 1.5)
        var odd = p.clip(clip.id)!
        #expect(odd.keyFrames(.color, rate) == [7, 27])
        let before = odd.graded(at: 7, rate).contrast
        for i in 1...100 { odd.change(at: 7, rate) { $0.grade.saturation = Double(i) / 100 } }
        #expect(odd.colorKeys.count == 2 && abs(odd.graded(at: 7, rate).contrast - before) < 1e-9 && odd.graded(at: 7, rate).saturation == 1)
        // Away from the playhead a change counts for the whole clip.
        odd.change(at: 5000, rate) { $0.grade.tint = 0.3 }
        #expect(odd.colorKeys.map(\.grade.tint) == [0.3, 0.3])
        // Two keys on one frame never change places.
        clip.keys = [Key(t: 0.21), Key(t: 0.22, x: 5), Key(t: 1)]
        clip.change(at: 7, rate) { $0.x = 60 }
        #expect(clip.keys.map(\.t) == clip.keys.map(\.t).sorted() && clip.placed(at: 7, rate).x == 60)
    }

    @Test func aRemovedLUTIsGoneAndPastedKeysKeepTheirTimes() {
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 100, width: 1920, height: 1080)
        var model = Clip(mediaID: media.id, duration: 60, speed: 2)
        model.grade.lut = URL(filePath: "/gone.cube")
        model.addColorKey(at: 30, rate)
        model.keys = [Key(t: 1, x: 7)]
        var p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [model, Clip(mediaID: media.id, start: 60, duration: 100, sourceIn: 500)])])
        #expect(p.lutProblems.count == 1)
        p.paste(.all, of: model, to: [p.tracks[0].clips[1].id])
        #expect(p.tracks[0].clips[1].keys == model.keys && p.tracks[0].clips[1].colorKeys == model.colorKeys && p.tracks[0].clips[1].speed == 2)
        for c in 0...1 { p.tracks[0].clips[c].colorKeys[0].grade.lut = nil }
        #expect(p.lutProblems.isEmpty)
    }

    @Test func agentGradesOverTime() async throws {
        let editor = Editor(), tools = AgentTools(editor: editor)
        let a = Media(url: URL(filePath: "/a.mov"), kind: .video, seconds: 100, width: 1920, height: 1080)
        let main = Clip(mediaID: a.id, duration: 90), over = Clip(mediaID: a.id, start: 30, duration: 90)
        editor.edit { $0.media = [a]; $0.tracks[0].clips = [main]; $0.tracks.insert(Track(kind: .video, clips: [over]), at: 0) }
        let id = main.id.short
        let r = await tools.call("set_color", ["clips": [["clip": id, "at": 0.0, "saturation": 1.0], ["clip": id, "at": 2.0, "saturation": 0.0]]])
        #expect(!r.failed && r.text.contains("color_keys"), "\(r.text)")
        #expect(editor.project.clip(main.id)?.colorKeys.map(\.grade.saturation) == [1, 0])
        #expect(await tools.call("set_color", ["clips": [["clip": id, "at": 9.0, "saturation": 1.0]]]).failed)
        #expect(!(await tools.call("set_color", ["clips": [["clip": id, "look": "amber"]]])).failed && editor.project.clip(main.id)!.colorKeys.count == 2)
        #expect(!(await tools.call("set_color", ["clips": [["clip": id, "contrast": 1.2]]])).failed)
        #expect(editor.project.clip(main.id)!.colorKeys.isEmpty && editor.project.clip(main.id)!.grade.contrast == 1.2)
        #expect(!(await tools.call("split_screen", ["clips": [id, over.id.short]])).failed)
        #expect(editor.project.clip(main.id)!.x == -480 && editor.project.clip(over.id)!.x == 480)
        #expect(await tools.call("split_screen", ["clips": [id, id]]).failed)
        #expect(!(await tools.call("set_clips", ["clips": [["clip": id, "corners": 0.2]]])).failed && editor.project.clip(main.id)!.corners == 0.2)
    }

    @Test func emojiAreDrawnInColour() throws {
        let image = try #require(TextStyle(string: "🔴", size: 200).image), context = CIContext()
        var p = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &p, rowBytes: 4, bounds: CGRect(x: image.extent.midX, y: image.extent.midY, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        #expect(p[0] > 150 && p[1] < 100 && p[3] == 255, "\(p)")
    }
}
