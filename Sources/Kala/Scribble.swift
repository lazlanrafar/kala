import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// The hand-drawn scratches over a face: one zigzag down and up, crossed by one from side to side.
/// Three drawings take turns, as measured in the reference: 4, 4 and 5 frames at 24 fps.
enum Scribble {
    /// The drawing shown `seconds` after the start of the clip. A second scribble on the clip starts one drawing later.
    static func drawing(at seconds: Double, offset: Int = 0) -> Int {
        let step = Int((seconds * 24 + 0.001).rounded(.down)) % 13
        return ((step < 4 ? 0 : step < 8 ? 1 : 2) + offset) % 3
    }

    /// Half the side of a drawing in pixels. A face is rarely larger on a 4K canvas.
    static let half = 768.0
    private static let cache = NSCache<CacheKey, CIImage>()

    /// A drawing with its centre at 0, 0. It stays in pixels: scaled to unit size, Core Image would draw it that small and blur it up.
    static func image(_ drawing: Int, color: String) -> CIImage? {
        struct Look: Hashable { let drawing: Int, color: String }
        let key = CacheKey(Look(drawing: drawing, color: color))
        if let hit = cache.object(forKey: key) { return hit }
        let side = Int(half * 2)
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: half, y: half)
        context.scaleBy(x: half, y: half)
        context.setStrokeColor(TextStyle.cgColor(color))
        context.setLineWidth(0.042)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(path(drawing))
        context.strokePath()
        guard let picture = context.makeImage() else { return nil }
        let image = CIImage(cgImage: picture, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(translationX: -half, y: -half))
        cache.setObject(image, forKey: key)
        return image
    }

    private static func path(_ drawing: Int) -> CGPath {
        // A fixed seed, so every run, preview and export draws the same.
        var seed = UInt64(drawing + 1) &* 0x9E37_79B9_7F4A_7C15
        func random(_ range: ClosedRange<Double>) -> Double {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return range.lowerBound + Double(seed % 10000) / 9999 * (range.upperBound - range.lowerBound)
        }
        /// `count` strokes back and forth along y, moving on along x. Strokes in the middle are the longest.
        func zigzag(_ count: Int, spread: Double, tilt: Double) -> [CGPoint] {
            let turn = CGAffineTransform(rotationAngle: tilt * .pi / 180)
            return (0...count).map { i in
                let across = Double(i) / Double(count) * 2 - 1
                // The turns are uneven: some strokes shoot far out, others stay short, and none are quite parallel.
                let reach = (1 - 0.3 * across * across) * random(0.42...0.98).squareRoot()
                return CGPoint(x: spread * across + random(-0.11...0.11), y: i % 2 == 0 ? reach : -reach).applying(turn)
            }
        }
        let tilt = [-20.0, 7, -34][drawing % 3], down = zigzag(28, spread: 0.36, tilt: tilt)
        var side = zigzag(24, spread: 0.4, tilt: 90 + tilt * 0.4).map { CGPoint(x: $0.x * 0.92, y: $0.y - 0.06) }
        // Carry on from the nearer end, as a hand would.
        func far(_ p: CGPoint) -> Double { hypot(p.x - down[down.count - 1].x, p.y - down[down.count - 1].y) }
        if far(side[side.count - 1]) < far(side[0]) { side.reverse() }
        let line = down + side
        let path = CGMutablePath()
        path.move(to: line[0])
        for (from, to) in zip(line, line.dropFirst()) {
            // A slight bow, as from a wrist.
            let bow = random(-0.04...0.04), middle = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
            path.addQuadCurve(to: to, control: CGPoint(x: middle.x + (to.y - from.y) * bow, y: middle.y - (to.x - from.x) * bow))
        }
        return path
    }
}

extension Effect {
    /// Where the scribble is at `seconds` of the source: on the tracked face, or at the point of the effect.
    func place(at seconds: Double) -> FacePoint {
        track.place(at: seconds) ?? FacePoint(t: seconds, x: x, y: y, w: 0.15)
    }

    /// The scribble on a picture with the extent `box`, moved on by `transform`.
    func scribble(at seconds: Double, step: Double, since start: Double, offset: Int, in box: CGRect, _ transform: CGAffineTransform) -> CIImage? {
        let face = place(at: seconds)
        guard let drawing = Scribble.image(Scribble.drawing(at: start, offset: offset), color: color) else { return nil }
        // The head is higher and wider than the face that Vision reports.
        let half = face.w * box.width * (0.7 + 1.2 * amount), up = face.w * box.width * 0.12
        let place = CGAffineTransform(scaleX: half / Scribble.half, y: half / Scribble.half)
            .concatenating(CGAffineTransform(translationX: 0, y: up))
            .concatenating(CGAffineTransform(rotationAngle: -face.angle * .pi / 180))
            .concatenating(CGAffineTransform(translationX: box.minX + face.x * box.width, y: box.maxY - face.y * box.height))
        let image = drawing.transformed(by: place.concatenating(transform), highQualityDownsample: true)
        // A fast head smears the strokes, as the shutter would.
        let before = self.place(at: seconds - step)
        let way = CGPoint(x: (face.x - before.x) * box.width, y: (before.y - face.y) * box.height)
        let across = way.x * transform.a + way.y * transform.c, down = way.x * transform.b + way.y * transform.d
        guard hypot(way.x, way.y) > face.w * box.width * 0.12 else { return image }
        let blur = CIFilter.motionBlur()
        (blur.inputImage, blur.radius, blur.angle) = (image, Float(hypot(across, down) * 0.25), Float(atan2(down, across)))
        return blur.outputImage ?? image
    }
}
