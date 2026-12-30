import Foundation
import Testing
@testable import Goenting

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
