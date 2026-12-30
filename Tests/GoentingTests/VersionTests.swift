import Foundation
import Testing
@testable import Goenting

@MainActor struct VersionTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func thinsOutByAge() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // One every five minutes for ten days, newest first.
        let all = (0..<2880).map { Version(url: URL(filePath: "/\($0)"), date: now - Double($0) * 300, agent: false) }
        let kept = Version.kept(all), ages = kept.map { now.timeIntervalSince($0.date) }
        #expect(kept.count >= 14 && kept.count <= 24 && kept.contains(all[0]))
        #expect(ages.contains { $0 > 3 * 86400 } && ages.filter { $0 <= 3600 }.count >= 5)
        let agent = (0..<15).map { Version(url: URL(filePath: "/a\($0)"), date: now - Double($0), agent: true) }
        #expect(Version.kept(agent).count == 10)
    }

    @Test func savesKeepTheOldStateAndRestoreCanBeUndone() throws {
        let folder = try folder(), file = folder.appending(path: "p.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let e = Editor(file: file)
        e.addText(TextStyle(string: "first"))
        e.saveNow()
        #expect(Version.all(of: file).isEmpty, "there was nothing to keep yet")
        e.addText(TextStyle(string: "second"))
        e.saveNow()
        e.addText(TextStyle(string: "third"))
        e.saveNow()
        let versions = Version.all(of: file)
        #expect(versions.count == 1, "not one for every save")
        let now = e.project
        e.restore(versions[0])
        #expect(e.project.tracks.flatMap(\.clips).compactMap(\.text?.string) == ["first"])
        e.undo()
        #expect(e.project == now)
    }

    @Test func lookingThroughOldVersionsKeepsTheNewestWork() throws {
        let folder = try folder(), file = folder.appending(path: "p.json"), now = Date.now
        defer { try? FileManager.default.removeItem(at: folder) }
        let e = Editor(file: file)
        for day in 1...2 { try Version.keep(JSONEncoder().encode(Project(name: "\(day) days old")), of: file, now: now - Double(day) * 86400) }
        e.edit { $0.name = "newest" }
        for old in Version.all(of: file) {
            e.restore(old)
            usleep(2000)
        }
        e.close()
        let names = try Version.all(of: file).map { try JSONDecoder().decode(Project.self, from: Data(contentsOf: $0.url)).name }
        #expect(names.contains("newest"))
    }

    @Test func savesEvenWhenTheCopyFails() throws {
        let folder = try folder(), file = folder.appending(path: "p.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let e = Editor(file: file)
        #expect(e.saveNow())
        try Data().write(to: folder.appending(path: ".versions"))
        e.edit { $0.name = "new" }
        #expect(e.saveNow() && e.alert == nil)
        #expect(try JSONDecoder().decode(Project.self, from: Data(contentsOf: file)).name == "new")
    }

    @Test func aFailedSaveIsReportedAndLookingNeedsNone() throws {
        let folder = try folder(), file = folder.appending(path: "p.json")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        Editor(file: file).saveNow()
        let before = try Data(contentsOf: file), date = Date(timeIntervalSince1970: 1000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let e = Editor(file: file)
        #expect(e.saveNow() && e.alert == nil)
        #expect(ProjectStore(folder: folder).date(file) == date, "looking is not an edit")
        e.edit { $0.name = "new" }
        #expect(!e.saveNow() && e.alert != nil && e.project.name == "new")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(try Data(contentsOf: file) == before)
        #expect(e.saveNow())
    }

    @Test func anAgentTurnLeavesOneCopyFromBefore() throws {
        let folder = try folder(), file = folder.appending(path: "p.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let e = Editor(file: file)
        e.addText(TextStyle(string: "mine"))
        let before = e.project
        e.turn = 1
        try e.agentEdit { $0.name = "a" }
        try e.agentEdit { $0.name = "b" }
        let copies = Version.all(of: file).filter(\.agent)
        #expect(copies.count == 1)
        #expect(try JSONDecoder().decode(Project.self, from: Data(contentsOf: copies[0].url)) == before)
    }

    @Test func constantEditsAreSavedOnTheWay() async throws {
        let folder = try folder(), file = folder.appending(path: "p.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let e = Editor(file: file)
        for i in 0..<15 {
            e.edit { $0.name = "\(i)" }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(e.savedAt != nil, "a crash during a long drag must not lose all of it")
        try await Task.sleep(for: .milliseconds(1500))
        #expect(try JSONDecoder().decode(Project.self, from: Data(contentsOf: file)).name == "14", "the last edit is saved too")
    }
}
