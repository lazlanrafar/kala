import AVFoundation
import Testing
@testable import Goenting

/// The real Claude on generated footage. It uses the account, so it only runs when asked: GOENTING_AGENT is the login folder.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["GOENTING_AGENT"] != nil)) @MainActor
struct LiveAgentTests {
    @Test func usesTheCutTools() async throws {
        UserDefaults.standard.register(defaults: ["claudeConfigDir": ProcessInfo.processInfo.environment["GOENTING_AGENT"]!])
        let folder = FileManager.default.temporaryDirectory.appending(path: "goenting-live-\(UUID().uuidString)")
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
        Reverser.shared.folder = folder.appending(path: "reversed")
        for media in await editor.importFiles(["jalan_kota.mp4", "pantai.mp4"].map { folder.appending(path: $0) }) { editor.add(media) }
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
        UserDefaults.standard.register(defaults: ["claudeConfigDir": ProcessInfo.processInfo.environment["GOENTING_AGENT"]!])
        let editor = Editor(file: FileManager.default.temporaryDirectory.appending(path: "live-\(UUID().uuidString).json"))
        editor.addText(TextStyle(string: "Bali", size: 200))
        let session = AgentSession(editor: editor), start = Date(), id = editor.project.tracks[0].clips[0].id
        session.send("Buat teks Bali masuk dari kiri dalam 0,5 detik, diam di tengah sampai detik 2, lalu keluar ke kanan sambil membesar jadi 2x sampai akhir. Pakai keyframe.")
        while editor.agent.status != .idle, Date().timeIntervalSince(start) < 120 { try await Task.sleep(for: .milliseconds(200)) }
        session.stop()
        for m in editor.agent.messages { print("LIVE \(m.role): \(m.text.replacing("\n", with: " "))") }
        let clip = try #require(editor.project.clip(id)), at = { (f: Int) in clip.placed(at: f, editor.project.rate) }
        print("LIVE \(Int(Date().timeIntervalSince(start))) s, \(clip.keys)")
        #expect(clip.keys.count >= 4 && at(0).x < -500 && abs(at(30).x) < 1 && at(89).x > 500 && at(89).scale > 1.8)
    }
}
