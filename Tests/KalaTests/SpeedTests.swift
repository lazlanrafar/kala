import AppKit
import AVFoundation
import SwiftUI
import Testing
@testable import Kala

/// Times of the work behind one step of a drag, a scroll or a slider. Runs when KALA_MEASURE is set; use a release build.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KALA_MEASURE"] != nil))
struct SpeedTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    /// `count` clips of ten files on the main track, 100 overlays, 300 captions, 50 sounds and a long voice.
    func project(_ count: Int, ratio: Ratio = .wide) -> Project {
        var p = Project(ratio: ratio)
        p.media = (0..<10).map { Media(url: folder.appending(path: "\($0).mov"), kind: .video, seconds: 7200, fps: 30, width: 1920, height: 1080, hasAudio: true) }
        p.media.append(Media(url: folder.appending(path: "voice.wav"), kind: .audio, seconds: 7200, hasAudio: true))
        func clips(_ n: Int, _ every: Int, _ length: Int) -> [Clip] { (0..<n).map { Clip(mediaID: p.media[$0 % 10].id, start: $0 * every, duration: length, sourceIn: $0 * 90) } }
        p.tracks[0].clips = clips(count, 45, 45)
        let end = count * 45
        p.tracks.insert(Track(kind: .video, clips: clips(100, end / 100, 30)), at: 0)
        p.tracks.insert(Track(kind: .text, clips: (0..<300).map { Clip(text: TextStyle(string: "caption number \($0)", font: "Dosis-Bold", size: 84, outline: 0.07), start: $0 * end / 300, duration: 40, caption: true) }), at: 0)
        p.tracks.append(Track(kind: .audio, clips: (0..<50).map { Clip(mediaID: p.media[10].id, start: $0 * end / 50, duration: 20) }))
        p.tracks.append(Track(kind: .audio, clips: [Clip(mediaID: p.media[10].id, start: 0, duration: end)]))
        return p
    }

    func time(_ name: String, _ n: Int = 15, _ work: (Int) -> Void) {
        let times = (0..<n).map { i in ContinuousClock().measure { work(i) } }.sorted()
        print("TIMING \(name): \(String(format: "%.2f", Double(times[n / 2].components.attoseconds) / 1e15 + Double(times[n / 2].components.seconds) * 1000)) ms")
    }

    static func memory() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1e6
    }

    func mouse(_ type: NSEvent.EventType, _ view: NSView, _ p: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test func model() {
        for ratio in [Ratio.wide, .vertical] {
            let p = project(2000, ratio: ratio)
            _ = p.findings()
            time("findings, \(ratio.rawValue)") { _ in _ = p.findings() }
        }
        let p = project(2000), q = { var q = p; q.tracks[2].clips[1000].opacity = 0.5; return q }()
        time("timing value") { _ in _ = Timing(p) }
        time("compare two projects") { _ in _ = p == q }
        time("settle") { _ in var r = q; r.settle(from: p) }
        time("loud beds") { _ in _ = p.loudBeds }
    }

    @Test func timeline() async throws {
        for (count, beats) in [(500, false), (500, true), (2000, false)] {
            let editor = Editor(file: folder.appending(path: "\(count).json"))
            var p = project(count)
            if beats {
                // The long voice shows 128 beats a minute, two hours of them.
                print("TIMING with beats:")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data().write(to: p.media[10].url)
                p.tracks[p.tracks.count - 1].clips[0].beats = Beats()
                editor.beats.states[p.media[10].url] = .found((0..<15360).map { Double($0) * 60 / 128 })
            }
            editor.edit { $0 = p }
            let view = TimelineCanvas(editor: editor), window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1488, height: 380), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            view.frame = CGRect(x: 0, y: 0, width: 1488, height: 380)
            window.contentView = view
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            for (name, zoom) in [("all", TimelineView.zoomToFit(frames: p.duration, width: 1488)), ("some", 2)] {
                editor.zoom = zoom
                try await Task.sleep(for: .milliseconds(300))
                time("draw \(count) clips, \(name) in view") { _ in view.cacheDisplay(in: view.bounds, to: image) }
            }
            let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -40, wheel3: 0)!
            time("scroll \(count)") { _ in view.scrollWheel(with: NSEvent(cgEvent: wheel)!); view.cacheDisplay(in: view.bounds, to: image) }
            editor.zoom = TimelineView.zoomToFit(frames: p.duration, width: 1488)
            try await Task.sleep(for: .milliseconds(300))
            editor.selectAll()
            time("draw \(count) clips, all selected") { _ in view.cacheDisplay(in: view.bounds, to: image) }
            editor.zoom = 2
            try await Task.sleep(for: .milliseconds(300))
            let l = TimelineLayout(project: editor.project, zoom: 2, offset: view.offset, size: view.bounds.size), y = l.trackRect(2).midY
            view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: 600, y: y)))
            view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: 600, y: y)))
            view.mouseDown(with: mouse(.leftMouseDown, view, CGPoint(x: 600, y: y)))
            time("drag one of \(count)") { i in view.mouseDragged(with: mouse(.leftMouseDragged, view, CGPoint(x: 620 + Double(i) * 10, y: y))); view.cacheDisplay(in: view.bounds, to: image) }
            view.mouseUp(with: mouse(.leftMouseUp, view, CGPoint(x: 700, y: y)))
            time("marquee over \(count)", 5) { _ in _ = l.clips(in: CGRect(x: 0, y: 0, width: 1e6, height: 1e6)) }
            time("VoiceOver list of \(count)", 5) { _ in _ = view.accessibilityChildren() }
        }
    }

    /// A slider step in the whole window: the edit, and all the views that follow from it.
    @Test func slider() async throws {
        for (count, lut) in [(500, false), (2000, false), (2000, true)] {
            let editor = Editor(file: folder.appending(path: "s\(count).json"))
            var p = project(count)
            if lut {
                let cube = folder.appending(path: "x.cube")
                try ("LUT_3D_SIZE 2\n" + (0..<8).map { "\($0 & 1) \($0 >> 1 & 1) \($0 >> 2)" }.joined(separator: "\n")).write(to: cube, atomically: true, encoding: .utf8)
                for c in p.tracks[2].clips.indices { p.tracks[2].clips[c].grade.lut = cube }
            }
            editor.edit { $0 = p }
            editor.selection = [p.tracks[2].clips[3].id]
            let view = WindowTests().window(editor, 1500, 940)
            try await Task.sleep(for: .seconds(2))
            time("edit, \(count) clips\(lut ? " with a LUT" : "")") { i in editor.updateSelection("scale") { $0.scale = 1 + Double(i) / 100 } }
            var total: [Double] = []
            for i in 0..<15 {
                let start = ContinuousClock().now
                editor.updateSelection("scale") { $0.scale = 1.5 + Double(i) / 100 }
                await Task.yield()
                view.layoutSubtreeIfNeeded()
                CATransaction.flush()
                await Task.yield()
                total.append((ContinuousClock().now - start) / .milliseconds(1))
            }
            if count == 2000, !lut {
                editor.selection = Set(p.tracks[2].clips.map(\.id))
                time("edit of 2000 selected clips", 5) { i in editor.updateSelection("opacity") { $0.opacity = 0.5 + Double(i) / 100 } }
            }
            print("TIMING slider step in the window, \(count) clips\(lut ? " with a LUT" : ""): \(String(format: "%.2f", total.sorted()[7])) ms")
            editor.close()
        }
    }

    /// Frames per second of the compositor, without the encoder.
    @Test func drawing() async throws {
        let window = WindowTests()
        defer { try? FileManager.default.removeItem(at: window.folder) }
        for size in ["1280x720", "3840x2160"] {
            let url = try window.file("\(size).mp4", "-f", "lavfi", "-i", "testsrc2=s=\(size):r=30:d=8", "-pix_fmt", "yuv420p", "-c:v", "hevc_videotoolbox", "-tag:v", "hvc1", "-b:v", "30M")
            let w = Double(size.split(separator: "x")[0])!, h = Double(size.split(separator: "x")[1])!
            var p = Project(media: [Media(url: url, kind: .video, seconds: 8, fps: 30, width: w, height: h)])
            p.place(Clip(mediaID: p.media[0].id, duration: 240), on: p.tracks[0].id)
            let cut = try await Cut(Timing(p), known: [:])
            for run in 0..<2 {
                let reader = try AVAssetReader(asset: cut.composition)
                let output = AVAssetReaderVideoCompositionOutput(videoTracks: cut.composition.tracks(withMediaType: .video), videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
                output.videoComposition = cut.picture(p)
                reader.add(output)
                reader.startReading()
                let start = ContinuousClock().now
                var frames = 0
                while output.copyNextSampleBuffer() != nil { frames += 1 }
                #expect(reader.status == .completed && cut.missing.isEmpty, "\(String(describing: reader.error)) \(cut.missing)")
                let took = (ContinuousClock().now - start) / .seconds(1)
                if run == 1 { print("TIMING drawing \(size): \(Int(Double(frames) / took)) frames per second") }
            }
        }
    }

    @Test func textMemory() {
        let start = Self.memory()
        for i in 0..<200 { autoreleasepool { _ = TextStyle(string: "a long line of text that\nruns over two lines", size: 100 + Double(i)).image } }
        print("TIMING memory after 200 text sizes: +\(Int(Self.memory() - start)) MB")
        let middle = Self.memory()
        for i in 0..<30 { autoreleasepool { for d in 0..<3 { _ = Scribble.image(d, color: String(format: "#%06X", i * 5000)) } } }
        print("TIMING memory after 30 scribble colours: +\(Int(Self.memory() - middle)) MB")
    }
}
