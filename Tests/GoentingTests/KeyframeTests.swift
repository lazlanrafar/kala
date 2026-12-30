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

    @Test func emojiAreDrawnInColour() throws {
        let image = try #require(TextStyle(string: "🔴", size: 200).image), context = CIContext()
        var p = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &p, rowBytes: 4, bounds: CGRect(x: image.extent.midX, y: image.extent.midY, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        #expect(p[0] > 150 && p[1] < 100 && p[3] == 255, "\(p)")
    }
}
