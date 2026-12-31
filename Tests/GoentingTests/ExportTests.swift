import AVFoundation
import SwiftUI
import Testing
@testable import Goenting

/// Exports that run while the user goes on. Serialized: they share the encoder.
@Suite(.serialized) @MainActor
final class ExportTests {
    let window = WindowTests()
    var folder: URL { window.folder }
    deinit { try? FileManager.default.removeItem(at: window.folder) }

    /// Red for one second, then `seconds` of blue.
    private func project(_ seconds: Int = 1, size: String = "640x360", source: String? = nil) async throws -> Project {
        var p = Project(name: "Trip")
        for color in ["red", "blue"] {
            p.media.append(try await #require(Editor().importFiles([try window.file(color + ".mp4", "-f", "lavfi", "-i", "\(source.map { $0 + "=" } ?? "color=\(color):")s=\(size):r=30:d=\(seconds + 1)", "-f", "lavfi", "-i", "sine=440:duration=\(seconds + 1)", "-pix_fmt", "yuv420p", "-shortest")]).first))
        }
        p.place(Clip(mediaID: p.media[0].id, duration: 30), on: p.tracks[0].id)
        p.place(Clip(mediaID: p.media[1].id, start: 30, duration: 30 * seconds), on: p.tracks[0].id)
        return p
    }
    private let choice = ExportChoice(preset: .youtube, format: .h264, loudness: false)

    private func ended(_ exporter: Exporter) async throws {
        for _ in 0..<12000 where exporter.target != nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(exporter.target == nil, "the export did not end")
    }

    @Test func editsAndClosingDoNotReachARunningExport() async throws {
        let p = try await project(3), editor = Editor(file: folder.appending(path: "p.json")), exporter = Exporter(), url = folder.appending(path: "out.mp4")
        editor.edit { $0 = p }
        var told: [String] = []
        (exporter.inFront, exporter.notify) = ({ false }, { title, _ in told.append(title) })
        exporter.export(editor.project, editor.preview, choice, to: url)
        #expect(exporter.target == url && exporter.progress == 0)
        exporter.export(Project(), editor.preview, choice, to: folder.appending(path: "second.mp4"))
        #expect(exporter.target == url, "one export at a time")
        // Before the first frame, again while frames are written, and at last the whole project goes.
        editor.edit { $0.tracks[0].clips.swapAt(0, 1); $0.tracks[0].clips[0].start = 0; $0.normalize(); $0.ratio = .vertical }
        for _ in 0..<3000 where (exporter.progress ?? 1) < 0.15 { try await Task.sleep(for: .milliseconds(1)) }
        #expect(exporter.target != nil, "the export was over before the edits")
        editor.edit { for c in $0.tracks[0].clips.indices { $0.tracks[0].clips[c].opacity = 0 } }
        editor.close()
        try await ended(exporter)
        guard case .done(let result)? = exporter.outcome else { Issue.record("\(String(describing: exporter.outcome))"); return }
        #expect(result.url == url && told == ["out.mp4 is ready"])
        let asset = AVURLAsset(url: url), generator = AVAssetImageGenerator(asset: asset)
        #expect(abs(try await asset.load(.duration).seconds - 4) < 0.05)
        for (time, red) in [(0.5, true), (1.5, false), (3.5, false)] {
            let image = NSBitmapImageRep(cgImage: try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image)
            let c = try #require(image.colorAt(x: 960, y: 540))
            #expect(image.pixelsWide == 1920 && (red ? c.redComponent > 0.8 && c.blueComponent < 0.2 : c.blueComponent > 0.8 && c.redComponent < 0.2), "\(time) s: \(c)")
        }
    }

    @Test func failureStaysCancelIsSilentAndBothLeaveTheOldFile() async throws {
        var p = try await project(20)
        let exporter = Exporter(), url = folder.appending(path: "out.mp4"), old = Data("old".utf8)
        try old.write(to: url)
        var told: [String] = []
        exporter.notify = { title, text in told.append(title + ": " + text) }
        exporter.inFront = { true }
        exporter.export(p, Preview(), choice, to: url)
        for _ in 0..<3000 where (exporter.progress ?? 1) < 0.12 { try await Task.sleep(for: .milliseconds(1)) }
        exporter.cancel()
        try await ended(exporter)
        #expect(exporter.outcome == nil && told.isEmpty)
        exporter.export(p, Preview(), choice, to: url)
        try await Task.sleep(for: .milliseconds(300))
        await exporter.stop()
        #expect(exporter.target == nil, "stop waits for the end")

        try FileManager.default.removeItem(at: p.media[1].url)
        exporter.export(p, Preview(), choice, to: url)
        try await ended(exporter)
        guard case .failed(let name, let problem)? = exporter.outcome else { Issue.record("no failure"); return }
        #expect(name == "out.mp4" && problem.contains("blue.mp4") && told.isEmpty, "no notification while the app is in front")
        exporter.inFront = { false }
        p.media[1].url = p.media[0].url.deletingLastPathComponent().appending(path: "also gone.mp4")
        exporter.export(p, Preview(), choice, to: url)
        try await ended(exporter)
        #expect(told.count == 1 && told[0].contains("out.mp4 was not exported") && told[0].contains("also gone.mp4"))
        #expect(try Data(contentsOf: url) == old)
    }

    @Test func timeLeft() {
        #expect(Exporter.left(from: 0.1, to: 0.5, after: 2) == nil, "too early")
        #expect(Exporter.left(from: 0.1, to: 0.105, after: 60) == nil)
        #expect(Exporter.left(from: 0.1, to: 0.4, after: 30).map { abs($0 - 60) < 0.001 } == true)
        #expect([4, 21, 49, 50, 200, 3569, 3600].map(Exporter.text) == ["A few seconds left", "About 30 s left", "About 50 s left", "About 1 min left", "About 3 min left", "About 59 min left", "About 1 h left"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GOENTING_RENDER"] != nil)) func render() async throws {
        let p = try await project(40), editor = Editor(file: folder.appending(path: "bar.json")), exporter = Exporter()
        editor.edit { $0 = p; $0.name = "Holiday in Labuan Bajo, second day at the beach with everyone" }
        editor.saveNow()
        let home = Home(root: folder.appending(path: "home"))
        await home.reload()
        func shot(_ name: String) async throws {
            for (kind, view) in [("editor", AnyView(EditorView(editor: editor, exporter: exporter, session: AgentSession(editor: editor), home: {}))), ("home", AnyView(HomeView(home: home, exporter: exporter, open: { _ in }, create: {})))] {
                let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark)), area = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1124, height: 680), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
                (area.appearance, area.isReleasedWhenClosed, area.contentView) = (NSAppearance(named: .darkAqua), false, host)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(300))
                try window.save(host, "export-\(name)-\(kind)")
            }
        }
        exporter.export(p, Preview(), ExportChoice(preset: .youtube4K, format: .hevc10, loudness: false), to: folder.appending(path: "Holiday in Labuan Bajo.mp4"))
        for _ in 0..<1500 where exporter.target != nil && exporter.left == nil { try await Task.sleep(for: .milliseconds(20)) }
        try await shot("running")
        exporter.cancel()
        try await ended(exporter)
        exporter.outcome = .done(ExportResult(url: folder.appending(path: "Holiday in Labuan Bajo.mp4"), bytes: 184_000_000, loudness: -14, truePeak: -1.2, limited: 7))
        try await shot("done")
        exporter.outcome = .failed("Holiday in Labuan Bajo.mp4", "Export needs these files, but cannot read them: gone.mp4, C0012.MP4")
        try await shot("failed")
    }

    /// GOENTING_ROUNDS repeats the comparison on a longer project and prints how long an export takes alone and while the project plays.
    @Test func playbackGoesOnDuringAnExport() async throws {
        let rounds = ProcessInfo.processInfo.environment["GOENTING_ROUNDS"].flatMap { Int($0) }
        let p = try await project(rounds == nil ? 9 : 59, size: "1920x1080", source: "testsrc2"), preview = Preview(), exporter = Exporter(), url = folder.appending(path: "speed.mp4")
        preview.player.isMuted = true
        preview.sync(p)
        for _ in 0..<500 where preview.player.currentItem?.status != .readyToPlay { try await Task.sleep(for: .milliseconds(10)) }
        /// Plays for `seconds` from the start and counts the frames that were shown.
        func play(_ seconds: Double) async throws -> Int {
            preview.seek(0)
            try await Task.sleep(for: .milliseconds(300))
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil), item = try #require(preview.player.currentItem)
            item.add(output)
            defer { item.remove(output) }
            preview.togglePlay()
            let start = Date.now
            var shown = 0
            while Date.now.timeIntervalSince(start) < seconds {
                let now = item.currentTime()
                if output.hasNewPixelBuffer(forItemTime: now), output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: nil) != nil { shown += 1 }
                try await Task.sleep(for: .milliseconds(4))
            }
            preview.togglePlay()
            return shown
        }
        func export() -> Task<Double, any Error> {
            let start = Date.now
            exporter.export(p, preview, choice, to: url)
            return Task { try await ended(exporter); return Date.now.timeIntervalSince(start) }
        }
        let quiet = try await play(2), running = export()
        for _ in 0..<3000 where (exporter.progress ?? 1) < 0.1 { try await Task.sleep(for: .milliseconds(1)) }
        try #require(exporter.target != nil)
        let shown = try await play(2)
        _ = try await running.value
        #expect(shown > quiet / 2, "\(shown) frames in 2 s, \(quiet) without an export")
        for _ in 0..<(rounds ?? 0) {
            let alone = try await export().value, busy = export()
            var frames: [Int] = []
            while exporter.target != nil { frames.append(try await play(3)) }
            print("TIMING export of a minute: \(alone) s alone, \(try await busy.value) s while playing. Frames in 3 s: \(frames), \(try await play(3)) without an export")
        }
    }
}
