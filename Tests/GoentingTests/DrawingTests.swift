import AppKit
import AVFoundation
import CoreImage
import Testing
@testable import Goenting

/// The edges and the shape of pictures on the canvas.
@MainActor
struct DrawingTests {
    let context = CIContext(options: [.workingFormat: CIFormat.RGBAf, .workingColorSpace: NSNull()])

    /// Brightness along the middle row and column of the canvas, for a white picture on black.
    func white(_ size: CGSize, _ clip: Clip, _ ratio: Ratio) -> (row: [Float], column: [Float]) {
        let canvas = CGRect(origin: .zero, size: ratio.size), w = Int(canvas.width), h = Int(canvas.height)
        let image = Compositor.draw(Layer(clip: clip), CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size)), on: canvas, at: 15, .r30)
        var out = [SIMD4<Float>](repeating: .zero, count: w * h)
        context.render(image.composited(over: CIImage(color: .black).cropped(to: canvas)), toBitmap: &out, rowBytes: w * 16, bounds: canvas, format: .RGBAf, colorSpace: nil)
        return ((0..<w).map { out[h / 2 * w + $0].x }, (0..<h).map { out[$0 * w + w / 2].x })
    }

    @Test func picturesFillTheCanvasUpToItsEdges() {
        var turned = Clip(duration: 30, rotation: 90)
        turned.scale = 16.0 / 9
        // 854x480 and 1366x768 are what the web calls 16:9.
        for (size, ratio, clip) in [(CGSize(width: 854, height: 480), Ratio.wide, Clip(duration: 30)), (CGSize(width: 1366, height: 768), .wide, Clip(duration: 30)),
                                    (CGSize(width: 640, height: 360), .wide, Clip(duration: 30)), (CGSize(width: 12000, height: 6750), .wide, Clip(duration: 30)),
                                    (CGSize(width: 854, height: 480), .wide, Clip(duration: 30, effects: [Effect(kind: .slowZoom)])), (CGSize(width: 720, height: 1280), .wide, turned)] {
            let (row, column) = white(size, clip, ratio)
            #expect([row[0], row.last!, column[0], column.last!].allSatisfy { abs($0 - 1) < 0.002 }, "\(size): \(row[0]) \(row.last!) \(column[0]) \(column.last!)")
        }
        // 640x360 on 2.67:1 is exactly 1280 wide.
        let row = white(CGSize(width: 640, height: 360), Clip(duration: 30), .ultra).row
        #expect(row[319] == 0 && abs(row[320] - 1) < 0.002, "\(row[318...321])")
        // Other shapes keep their bars.
        #expect(Clip.fit(CGSize(width: 1920, height: 1080), in: Ratio.ultra.size) == 720.0 / 1080)
        #expect(Clip.fit(CGSize(width: 1920, height: 1088), in: Ratio.wide.size) == 1080.0 / 1088)
    }

    @Test func pixelsThatAreNotSquareKeepTheirShape() async throws {
        let files = WindowTests(), editor = Editor()
        defer { try? FileManager.default.removeItem(at: files.folder) }
        let url = try files.file("hdv.mp4", "-f", "lavfi", "-i", "color=white:s=1440x1080:r=30:d=1,setsar=4/3", "-pix_fmt", "yuv420p")
        let media = try #require(await editor.importFiles([url]).first)
        #expect(media.width == 1920)
        let p = Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: [Clip(mediaID: media.id, duration: 20)])])
        let cut = try await Cut(Timing(p), known: [:]), generator = AVAssetImageGenerator(asset: cut.composition)
        generator.videoComposition = cut.picture(p)
        let image = NSBitmapImageRep(cgImage: try await generator.image(at: CMTime(value: 5, timescale: 30)).image)
        #expect(try #require(image.colorAt(x: 20, y: 540)).redComponent > 0.9, "the picture reaches the left side")
    }

    @Test func turnedClipsAlignByWhatIsSeen() throws {
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, width: 1920, height: 1080), p = Project(media: [media])
        let size = try #require(shownSize(of: Clip(mediaID: media.id, scale: 0.5, rotation: 90), in: p))
        #expect(abs(size.width - 540) < 0.01 && abs(size.height - 960) < 0.01)
    }
}
