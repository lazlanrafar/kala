import Foundation
import Testing
@testable import Kala

struct ModelTests {
    let video = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 10, width: 1920, height: 1080, hasAudio: true)
    let song = Media(url: URL(filePath: "/a.m4a"), kind: .audio, seconds: 30, hasAudio: true)

    func project(_ lengths: Int...) -> Project {
        var p = Project(media: [video, song])
        for n in lengths { p.place(Clip(mediaID: video.id, start: p.duration, duration: n), on: p.tracks[p.mainIndex].id) }
        return p
    }
    func main(_ p: Project) -> [Clip] { p.tracks[p.mainIndex].clips }

    @Test func magnetClosesGapsAndReorders() {
        var p = project(100, 50, 30)
        let ids = main(p).map(\.id)
        p.remove([ids[0]])
        #expect(main(p).map(\.start) == [0, 50])
        p.move(ids[2], to: p.tracks[p.mainIndex].id, start: 0)
        #expect(main(p).map(\.id) == [ids[2], ids[1]])
        #expect(main(p).map(\.start) == [0, 30])
    }

    @Test func splitKeepsEverySourceFrame() {
        var p = project(100)
        p.setSpeed(main(p)[0].id, 2)
        #expect(main(p)[0].duration == 50)
        p.split(at: 20, ids: [])
        #expect(main(p).map(\.duration) == [20, 30])
        #expect(main(p).map(\.sourceIn) == [0, 40])
        #expect(main(p).map(\.sourceLength).reduce(0, +) == 100)
        p.split(at: 20, ids: [])
        #expect(main(p).count == 2, "a cut exactly between clips changes nothing")
    }

    @Test func fastAndBackKeepsTheLength() {
        var p = project(300)
        let id = main(p)[0].id
        p.trim(id, .leading, by: 195)
        p.setSpeed(id, 10)
        #expect(main(p)[0].duration == 11)
        p.setSpeed(id, 1)
        #expect(main(p)[0].duration == 105, "not five frames past the end of the file")
    }

    @Test func trimStopsAtSourceAndNeighbours() {
        var p = project(100)
        let id = main(p)[0].id
        p.trim(id, .trailing, by: 9999)
        #expect(main(p)[0].duration == 300)
        p.trim(id, .leading, by: 40)
        #expect(main(p)[0].start == 0 && main(p)[0].sourceIn == 40 && main(p)[0].duration == 260)
        p.trim(id, .leading, by: -9999)
        #expect(main(p)[0].sourceIn == 0 && main(p)[0].duration == 300)
        p.trim(id, .trailing, by: -9999)
        #expect(main(p)[0].duration == 1)
    }

    @Test func overlapsGoToAnotherTrack() {
        var p = project(100)
        p.place(Clip(mediaID: song.id, start: 0, duration: 60), on: nil)
        p.place(Clip(mediaID: song.id, start: 30, duration: 60), on: nil)
        p.place(Clip(mediaID: song.id, start: 60, duration: 30), on: nil)
        let audio = p.tracks.filter { $0.kind == .audio }
        #expect(audio.map(\.clips.count) == [2, 1])
        #expect(p.tracks.firstIndex { $0.kind == .audio }! > p.mainIndex)
        p.place(Clip(mediaID: video.id, start: 10, duration: 20), on: nil)
        #expect(p.tracks[0].kind == .video && !p.tracks[0].isMain)
        p.remove([p.tracks[0].clips[0].id])
        #expect(p.tracks[0].isMain, "an empty extra track disappears")
    }

    @Test func lockedTracksDoNotChange() {
        var p = project(100, 50)
        p.tracks[0].locked = true
        let before = p
        p.remove(Set(main(p).map(\.id)))
        p.trim(main(p)[0].id, .trailing, by: -10)
        p.move(main(p)[0].id, to: nil, start: 500)
        p.setSpeed(main(p)[0].id, 3)
        p.split(at: 30, ids: [])
        #expect(p == before)
        p.magnet = false
        p.tracks[0].clips[1].start = 130
        p.magnet = true
        p.normalize()
        #expect(main(p).map(\.start) == [0, 130], "the magnet does not pull at a locked track")
    }

    @Test func timecodes() { #expect(timecode(30 * 3661 + 7, .r30) == "01:01:01:07") }

    @Test func frameRatesKeepClipsInPlace() {
        #expect(FrameRate.r23976.frame(1001.0 / 24000 * 7) == 7)
        #expect(FrameRate.r2997.time(30000).seconds == 1001)
        #expect(FrameRate.nearest(23.976024) == .r23976 && FrameRate.nearest(24) == .r24 && FrameRate.nearest(12) == nil)
        var p = project(90, 60)
        p.setRate(.r24)
        #expect(main(p).map(\.start) == [0, 72] && main(p).map(\.duration) == [72, 48])
        p.update(main(p)[0].id) { ($0.fadeIn, $0.fadeOut) = (12, 24) }
        p.setRate(.r30)
        #expect(main(p).map(\.duration) == [90, 60])
        #expect(main(p)[0].fadeIn == 15 && main(p)[0].fadeOut == 30, "fades last as long as before")
    }

    /// Beats half a second apart, 15 frames.
    @Test func beatsStayOnTheSoundTheyCameFrom() throws {
        let times = (0..<200).map { Double($0) / 2 }, song = Media(url: URL(filePath: "/s.wav"), kind: .audio, seconds: 100, hasAudio: true)
        var p = Project(media: [song])
        p.place(Clip(mediaID: song.id, start: 50, duration: 100, sourceIn: 10, beats: Beats()), on: nil)
        let id = p.tracks[1].clips[0].id
        /// On the timeline.
        func beats(_ id: UUID, zoom: Double = 2, in seen: Range<Int>? = nil) -> [Int] { p.clip(id).map { c in c.beatFrames(times, p.rate, zoom: zoom, in: seen ?? 0..<c.duration).map { c.start + $0 } } ?? [] }
        #expect(beats(id) == [55, 70, 85, 100, 115, 130, 145])
        #expect(beats(id, in: 20..<51) == [70, 85, 100], "only what is asked for")
        p.trim(id, .leading, by: 7)
        #expect(beats(id) == [70, 85, 100, 115, 130, 145])
        p.trim(id, .leading, by: -7)
        p.update(id) { $0.beats?.tempo = .half }
        #expect(beats(id) == [70, 100, 130])
        p.update(id) { $0.beats?.tempo = .double }
        #expect(beats(id).prefix(5) == [55, 63, 70, 78, 85])
        p.update(id) { $0.beats = Beats(shift: 0.1) }
        #expect(beats(id).prefix(3) == [58, 73, 88])
        // The parts of a split keep the setting and the beats they had, also when only every second beat counts.
        for tempo in Beats.Tempo.allCases {
            p.update(id) { $0.beats = Beats(tempo: tempo, shift: 0.1) }
            let whole = beats(id), before = p, parts = p.split(at: 95, ids: [id])
            #expect(p.clip(parts[0].right)?.beats == Beats(tempo: tempo, shift: 0.1) && beats(id) + beats(parts[0].right) == whole)
            p = before
        }
        p.update(id) { $0.beats = Beats() }
        p.setSpeed(id, 2)
        #expect(beats(id) == [53, 60, 68, 75, 83, 90, 98])
        p.setSpeed(id, 1)
        p.setRate(.r24)
        #expect(beats(id).prefix(3) == [44, 56, 68])
        p.update(id) { $0.beats?.shown = false }
        #expect(beats(id).isEmpty)
    }

    @Test func crowdedBeatsAreThinned() {
        let times = (0..<20000).map { 0.2 + Double($0) / 2 }, clip = Clip(duration: 300_000, beats: Beats())
        for zoom in [40, 2, 0.5, 0.1, 0.003] {
            let all = clip.beatFrames(times, .r30, zoom: zoom, in: 0..<clip.duration)
            #expect(zip(all, all.dropFirst()).allSatisfy { Double($1 - $0) * zoom >= 7.9 } && Double(all[1] - all[0]) * zoom < max(16.1, 15 * zoom + 0.1))
            #expect(all[0] == 6 && clip.beatFrames(times, .r30, zoom: zoom, in: 100_000..<200_000) == all.filter { 100_000..<200_000 ~= $0 }, "scrolling does not change which")
        }
    }

    @Test func beatsAreSavedWithTheClip() throws {
        let clip = Clip(beats: Beats(tempo: .half, shift: -0.25)), data = try JSONEncoder().encode(clip)
        #expect(try JSONDecoder().decode(Clip.self, from: data) == clip)
        var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["beats"] = nil
        #expect(try JSONDecoder().decode(Clip.self, from: JSONSerialization.data(withJSONObject: old)).beats == nil)
    }

    @Test func opensFilesFromTheFirstVersion() throws {
        let id = UUID(), media = UUID()
        let old = """
        {"name":"Old","ratio":"16:9","magnet":true,"media":[{"id":"\(media)","url":"file:///v.mov","kind":"video","frames":300,"width":1920,"height":1080,"hasAudio":true}],
        "tracks":[{"id":"\(UUID())","kind":"video","isMain":true,"locked":false,"hidden":false,"muted":false,"clips":[{"id":"\(id)","mediaID":"\(media)",
        "start":0,"duration":90,"sourceIn":5,"speed":1,"volume":1,"scale":1,"x":0,"y":0,"rotation":0,"opacity":1,"mirrored":false,"look":"amber","brightness":0,"contrast":0,"saturation":0,"warmth":0}]}]}
        """
        let p = try JSONDecoder().decode(Project.self, from: Data(old.utf8))
        #expect(p.rate == .r30 && p.media[0].seconds == 10 && p.media[0].input == .rec709)
        #expect(p.clip(id)?.sourceIn == 5 && p.clip(id)?.look == .amber && p.clip(id)?.grade == ColorGrade())
    }

    @MainActor @Test func openAndCloseKeepProjectsApart() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let e = Editor()
        e.saveNow()
        #expect(e.file == nil && e.savedAt == nil, "nothing is written without an open project")
        e.open(dir.appending(path: "a.json"))
        e.addText(TextStyle(string: "a"))
        e.open(dir.appending(path: "b.json"))
        #expect(e.project == Project(name: "Untitled", tracks: e.project.tracks) && !e.canUndo && e.selection.isEmpty)
        e.open(dir.appending(path: "a.json"))
        #expect(e.project.tracks[0].clips[0].text?.string == "a")
    }

    @MainActor @Test func aFileImportedTwiceIsOneFile() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")).write(to: url)
        let e = Editor(), both = await e.importFiles([url, url])
        #expect(e.project.media.count == 1 && both.map(\.id) == [e.project.media[0].id, e.project.media[0].id])
    }

    @MainActor @Test func undoRedoAndUnreadableFile() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "project.json")
        try Data("not json".utf8).write(to: file)
        let e = Editor(file: file)
        #expect(e.alert != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.contains("unreadable") })
        e.addText(TextStyle())
        let id = try #require(e.selection.first)
        e.updateSelection("x") { $0.x = 1 }
        e.updateSelection("x") { $0.x = 2 }
        e.undo()
        #expect(e.project.clip(id)?.x == 0, "slider moves share one undo step")
        e.undo()
        #expect(e.project.clip(id) == nil && !e.canUndo)
        e.redo()
        #expect(e.project.clip(id) != nil)
        e.saveNow()
        #expect(Editor(file: file).project == e.project)
    }
}
