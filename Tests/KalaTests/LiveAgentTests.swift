import AVFoundation
import Testing
@testable import Kala

/// The real Claude on generated footage. It uses the account, so it only runs when asked: KALA_AGENT is the login folder.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KALA_AGENT"] != nil)) @MainActor
struct LiveAgentTests {
    @Test func usesTheCutTools() async throws {
        UserDefaults.standard.register(defaults: ["claudeConfigDir": ProcessInfo.processInfo.environment["KALA_AGENT"]!])
        let folder = FileManager.default.temporaryDirectory.appending(path: "kala-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, source) in [("jalan_kota", "testsrc2=s=1280x720:r=30:d=6"), ("pantai", "mandelbrot=s=1280x720:r=30,trim=duration=6")] {
            let ffmpeg = Process()
            ffmpeg.executableURL = URL(filePath: "/opt/homebrew/bin/ffmpeg")
            ffmpeg.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", source, "-t", "6", "-pix_fmt", "yuv420p", folder.appending(path: name + ".mp4").path]
            try ffmpeg.run()
            ffmpeg.waitUntilExit()
        }
        let editor = Editor(file: folder.appending(path: "p.json"))
        Reverser.shared.copies.folder = folder.appending(path: "reversed")
        for media in await editor.importFiles(["jalan_kota.mp4", "pantai.mp4"].map { folder.appending(path: $0) }) { editor.add(media) }
        editor.setAgentPictures(.allowed)
        let session = AgentSession(editor: editor), start = Date()
        session.send("Tolong: freeze jalan_kota di detik 3 selama 1 detik, kasih transisi whip pan masuk ke pantai, balik clip pantai jadi mundur, crop pantai 10% di kiri dan kanan, lalu bikin semuanya hitam putih pakai adjustment layer.")
        while editor.agent.status != .idle, Date().timeIntervalSince(start) < 200 { try await Task.sleep(for: .milliseconds(200)) }
        session.stop()
        for m in editor.agent.messages { print("LIVE \(m.role): \(m.text.replacing("\n", with: " "))") }
        let p = editor.project, clips = p.tracks.flatMap(\.clips)
        print("LIVE \(Int(Date().timeIntervalSince(start))) s, \(clips.count) clips, \(p.duration) frames")
        #expect(clips.contains { $0.frozen && $0.duration == 30 } && clips.contains { $0.transition?.kind == .whip && $0.crop != nil })
        #expect(clips.contains { p.media($0.mediaID)?.reversed != nil } && clips.contains { $0.adjustment && $0.look == .mono || $0.adjustment && $0.grade.saturation == 0 })
        let out = folder.appending(path: "out.mp4")
        let result = try await editor.preview.export(p, to: out, preset: .youtube, format: nil, loudness: true) { _ in }
        let made = try await AVURLAsset(url: out).load(.duration).seconds
        print("LIVE exported \(result.bytes) bytes, \(made) s")
        #expect(abs(made - p.rate.time(p.duration).seconds) < 0.05)
    }

    /// Keyframes, and tidying that only suggests.
    @Test func animatesAndSuggestsFolders() async throws {
        UserDefaults.standard.register(defaults: ["claudeConfigDir": ProcessInfo.processInfo.environment["KALA_AGENT"]!])
        let editor = Editor(file: FileManager.default.temporaryDirectory.appending(path: "live-\(UUID().uuidString).json"))
        editor.addText(TextStyle(string: "Bali", size: 200))
        editor.setAgentPictures(.allowed)
        let session = AgentSession(editor: editor), start = Date(), id = editor.project.tracks[0].clips[0].id
        session.send("Buat teks Bali masuk dari kiri dalam 0,5 detik, diam di tengah sampai detik 2, lalu keluar ke kanan sambil membesar jadi 2x sampai akhir. Pakai keyframe.")
        while editor.agent.status != .idle, Date().timeIntervalSince(start) < 120 { try await Task.sleep(for: .milliseconds(200)) }
        session.stop()
        for m in editor.agent.messages { print("LIVE \(m.role): \(m.text.replacing("\n", with: " "))") }
        let clip = try #require(editor.project.clip(id)), at = { (f: Int) in clip.placed(at: f, editor.project.rate) }
        print("LIVE \(Int(Date().timeIntervalSince(start))) s, \(clip.keys)")
        #expect(clip.keys.count >= 4 && at(0).x < -500 && abs(at(30).x) < 1 && at(89).x > 500 && at(89).scale > 1.8)
    }

    @Test func splitsTheScreenAndGradesOverTime() async throws {
        UserDefaults.standard.register(defaults: ["claudeConfigDir": ProcessInfo.processInfo.environment["KALA_AGENT"]!])
        let editor = Editor(file: FileManager.default.temporaryDirectory.appending(path: "live-\(UUID().uuidString).json"))
        let media = ["kiri", "kanan"].map { Media(url: URL(filePath: "/\($0).mov"), kind: .video, seconds: 20, width: 1920, height: 1080) }
        let left = Clip(mediaID: media[0].id, duration: 120), right = Clip(mediaID: media[1].id, duration: 120)
        editor.edit { $0.media = media; $0.tracks[0].clips = [left]; $0.tracks.insert(Track(kind: .video, clips: [right]), at: 0) }
        editor.setAgentPictures(.allowed)
        let session = AgentSession(editor: editor), start = Date()
        session.send("Jadikan dua clip ini split screen, sudutnya agak membulat, dan warna clip kiri berubah perlahan dari normal jadi hitam putih dari detik 1 sampai detik 3. Jangan lihat frame, filenya kosong.")
        while editor.agent.status != .idle, Date().timeIntervalSince(start) < 60 { try await Task.sleep(for: .milliseconds(200)) }
        session.stop()
        for m in editor.agent.messages { print("LIVE \(m.role): \(m.text.replacing("\n", with: " "))") }
        let a = editor.project.clip(left.id)!, b = editor.project.clip(right.id)!
        print("LIVE \(Int(Date().timeIntervalSince(start))) s, \(a.colorKeys.map { ($0.t, $0.grade.saturation) })")
        #expect(a.x == -480 && b.x == 480 && a.corners > 0 && b.corners > 0)
        #expect(a.graded(at: 29, .r30).saturation == 1 && abs(a.graded(at: 60, .r30).saturation - 0.5) < 0.1 && a.graded(at: 100, .r30).saturation == 0)
    }

    /// Claude Code as the user starts it in Terminal, with the settings that the copied command makes.
    @Test func editsFromTerminal() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "kala-terminal-\(UUID().uuidString)"), start = Date()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = Editor(file: folder.appending(path: "p.json"))
        let media = Media(url: URL(filePath: "/jalan.mov"), kind: .video, seconds: 20, fps: 30, width: 1920, height: 1080)
        editor.edit { $0.media = [media] }
        editor.add(media)
        editor.addText(TextStyle(string: "judul lama", size: 100))
        editor.updateTrack(editor.project.tracks[0].id) { $0.name = "Dompet" }
        editor.setAgentPictures(.allowed)
        let session = AgentSession(editor: editor, folder: folder.appending(path: "a folder"))
        defer { session.link.close() }
        await session.link.turnOn()
        let entry = session.link.command.drop { $0 != "{" }.dropLast().replacing(#"'\''"#, with: "'"), config = folder.appending(path: "mcp.json")
        try Data(#"{"mcpServers":{"kala":\#(entry)}}"#.utf8).write(to: config)
        let claude = Process(), out = Pipe()
        claude.executableURL = AgentSession.find()
        claude.currentDirectoryURL = folder
        claude.arguments = ["-p", "Di Kala: potong video di detik 5 dan 10, hapus bagian tengahnya, ganti teks di track Dompet jadi 'BARU', lalu sembunyikan... maksudku cukup sampai situ.", "--model", "sonnet",
                            "--mcp-config", config.path, "--strict-mcp-config", "--allowedTools", "mcp__kala", "ToolSearch", "--no-session-persistence"]
        var environment = ProcessInfo.processInfo.environment.filter { ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "PATH"].contains($0.key) }
        environment["CLAUDE_CONFIG_DIR"] = (ProcessInfo.processInfo.environment["KALA_AGENT"]! as NSString).expandingTildeInPath
        (claude.environment, claude.standardOutput, claude.standardInput) = (environment, out, FileHandle.nullDevice)
        try claude.run()
        var seen: [(Double, Int)] = []
        while claude.isRunning, Date().timeIntervalSince(start) < 180 {
            let count = editor.project.tracks.flatMap(\.clips).count
            if seen.last?.1 != count { seen.append((Date().timeIntervalSince(start), count)) }
            try await Task.sleep(for: .milliseconds(100))
        }
        if claude.isRunning { claude.terminate() }
        print("LIVE says: \(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).replacing("\n", with: " "))")
        print("LIVE \(Int(Date().timeIntervalSince(start))) s, clips over time \(seen.map { "\(Int($0.0))s:\($0.1)" }), messages \(editor.agent.messages.map(\.text))")
        let main = editor.project.tracks[editor.project.mainIndex].clips
        #expect(main.map(\.duration) == [150, 300] && main.last?.sourceIn == 300)
        #expect(editor.project.tracks[0].clips.first?.text?.string == "BARU")
        #expect(seen.count > 1, "the timeline changed while it worked")
    }
}
