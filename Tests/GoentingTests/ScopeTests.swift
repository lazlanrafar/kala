import AVFoundation
import SwiftUI
import Testing
@testable import Goenting

struct ScopeTests {
    /// A frame whose left and right halves are two flat Y'CbCr colours, in 10-bit codes.
    func frame(_ left: (Int, Int, Int), _ right: (Int, Int, Int), width: Int = 1920, height: Int = 1080) -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, nil, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 {
            let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!, row = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            for y in 0..<height / (plane + 1) {
                let line = (base + y * row).assumingMemoryBound(to: UInt16.self)
                for x in 0..<width {
                    let c = x < width / 2 ? left : right
                    line[x] = UInt16(plane == 0 ? c.0 : x % 2 == 0 ? c.1 : c.2) << 6
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    /// Bins with counts, as (column, row).
    func filled(_ scope: Scope, _ buffer: CVPixelBuffer) throws -> Set<[Int]> {
        let counts = try #require(scope.counts(buffer)), width = scope.size.width
        return Set(counts.indices.filter { counts[$0] > 0 }.map { [$0 % width, $0 / width] })
    }

    @Test func rgbMatchesRec709() {
        #expect(Scope.rgb(64, 512, 512) == SIMD3(64, 64, 64))
        #expect(Scope.rgb(940, 512, 512) == SIMD3(940, 940, 940))
        // 100 percent red, blue and yellow in ITU-R BT.709 10-bit codes.
        for (code, rgb) in [((250, 409, 960), SIMD3(940, 64, 64)), ((127, 960, 471), SIMD3(64, 64, 940)), ((877, 64, 553), SIMD3(940, 940, 64))] {
            let c = Scope.rgb(code.0, code.1, code.2)
            for i in 0..<3 { #expect(abs(c[i] - rgb[i]) <= 2, "\(code) \(c)") }
        }
        #expect(Scope.rgb(1023, 1023, 1023).max() == 1023 && Scope.rgb(0, 0, 0).min() == 0)
        let red = Scope.chroma(1, 0, 0)
        #expect(abs(red.cb - 409.3) < 0.2 && abs(red.cr - 960) < 0.01)
    }

    @Test func waveformAndParadePlaceLevels() throws {
        let buffer = frame((64, 512, 512), (940, 512, 512))
        let wave = try filled(.waveform, buffer)
        #expect(Set(wave.filter { $0[0] < 240 }.map { $0[1] }) == [16] && Set(wave.filter { $0[0] >= 240 }.map { $0[1] }) == [235])
        for ratio in Ratio.allCases {
            let all = try filled(.waveform, frame((500, 512, 512), (500, 512, 512), width: Int(ratio.size.width), height: Int(ratio.size.height)))
            #expect(Set(all.map { $0[0] }).count == 480, "no empty columns in \(ratio.rawValue)")
        }
        let red = try filled(.parade, frame((250, 409, 960), (250, 409, 960)))
        #expect(Set(red.filter { $0[0] < 480 }.map { $0[1] }) == [235])
        #expect(red.filter { $0[0] >= 480 }.allSatisfy { abs($0[1] - 16) <= 1 })
    }

    @Test func vectorscopeAndHistogram() throws {
        #expect(try filled(.vectorscope, frame((500, 512, 512), (250, 409, 960))) == [[128, 128], [102, 240]])
        #expect(try filled(.histogram, frame((64, 512, 512), (940, 512, 512))) == [[16, 0], [235, 0], [16, 1], [235, 1], [16, 2], [235, 2]])
    }

    @Test func smallSizesAndOtherFormats() throws {
        for (w, h) in [(64, 64), (816, 1920), (3840, 2160)] {
            let buffer = frame((500, 512, 512), (600, 512, 512), width: w, height: h)
            for scope in Scope.allCases { #expect(scope.image(buffer) != nil) }
        }
        var other: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &other)
        #expect(Scope.waveform.counts(other!) == nil)
    }

    @Test func resolveNumbers() {
        let g = ColorGrade()
        #expect(Units.contrast.shown(g.contrast) == 1 && Units.contrast.shown(g.pivot) == 0.435)
        #expect(Units.saturation.shown(g.saturation) == 50 && Units.hue.shown(g.hue) == 50 && Units.offset.shown(g.offset.r) == 25)
        #expect(Units.hue.shown(180) == 100 && Units.temperature.stored(-4000) == -1)
        for u in [Units.contrast, .saturation, .hue, .temperature, .percent, .wheel, .offset] { #expect(abs(u.stored(u.shown(0.3)) - 0.3) < 1e-12) }
    }

    @Test func balanceKeepsBrightnessAndPosition() {
        for p in [CGPoint(x: 0.1, y: 0.2), CGPoint(x: -0.3, y: 0.05), .zero] {
            let c = Balance.rgb(p), back = Balance.point(c + 0.4)
            #expect(abs(Balance.luma(c)) < 1e-12)
            #expect(abs(back.x - p.x) < 1e-12 && abs(back.y - p.y) < 1e-12)
        }
        #expect(Balance.rgb(CGPoint(x: 0, y: 1)).x > 0, "up is red")
    }

    @Test func costPerFrame() throws {
        for (w, h) in [(1920, 1080), (3840, 2160)] {
            let buffer = frame((300, 480, 540), (700, 530, 500), width: w, height: h)
            for scope in Scope.allCases {
                let times = (0..<10).map { _ in ContinuousClock().measure { _ = scope.image(buffer) } }.sorted()
                print("TIMING \(scope.rawValue) \(w)x\(h): \(times[5])")
            }
        }
    }

    /// The frames come from a real player item, paused, after a visual edit, and after a swap of the item.
    @MainActor @Test func feedFollowsThePlayer() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let editor = Editor(file: dir.appending(path: "p.json")), feed = ScopeFeed(.waveform)
        editor.addText(TextStyle(string: "■", size: 900))
        let run = Task { await feed.run(editor.preview.player) }
        func change(from old: CGImage?) async throws {
            for _ in 0..<300 where feed.image === old { try await Task.sleep(for: .milliseconds(20)) }
            #expect(feed.image !== old && feed.image != nil)
        }
        try await change(from: nil)
        var last = feed.image
        editor.updateSelection("opacity") { $0.opacity = 0.5 }
        try await change(from: last)
        // Let a late frame of the last edit arrive before the next change.
        try await Task.sleep(for: .milliseconds(300))
        last = feed.image
        feed.scope = .vectorscope
        try await change(from: last)
        #expect(feed.image?.width == 256)
        try await Task.sleep(for: .milliseconds(300))
        last = feed.image
        editor.addText(TextStyle(string: "A"))
        try await change(from: last)
        run.cancel()
        await run.value
        #expect(editor.preview.player.currentItem?.outputs.isEmpty == true, "hidden scopes leave nothing behind")
    }
}
