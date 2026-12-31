import Accelerate
import AVFoundation
import CryptoKit
import SoundAnalysis
import os
import Vision

/// A stretch of time in seconds.
struct Span: Codable, Hashable {
    var start, end: Double
    var length: Double { end - start }
}

/// What a video or audio file holds, measured on this Mac. The same numbers describe footage, a reference and the finished timeline.
struct MediaAnalysis: Codable, Hashable {
    var seconds: Double
    /// Width by height of the file, after rotation.
    var aspect = 0.0
    var picture: PictureProfile?
    var sound: SoundProfile?
}

struct Shot: Codable, Hashable {
    var start, end: Double
    /// Change of the picture over half a second, 0 to 1.
    var motion: Double
    /// Fine detail against overall contrast. Only useful to compare shots of one file.
    var sharpness: Double?
    var luma: Double
    /// Size of the picture at the end against the start. 1.1 is a slow push in.
    var zoom = 1.0
    /// This shot starts as an enlarged (over 1) or wider (under 1) view of the one before.
    var punch: Double?
    /// The shots around it show the same picture, so this one is an insert.
    var cutaway = false
    var length: Double { end - start }
}

/// Tones and colour of the picture, 0 to 1 on Rec.709 code values. Black bars and black frames do not count.
struct ColorStats: Codable, Hashable {
    /// Levels under which 5, 50 and 95 percent of the picture lie.
    var black, mid, white: Double
    /// Mean distance between the strongest and weakest channel.
    var saturation: Double
    /// Mean colour difference (Cb, Cr) of the darkest and brightest third. 0 is neutral.
    var shadowCb, shadowCr, highlightCb, highlightCr: Double

    static func tint(_ cb: Double, _ cr: Double) -> (hue: Double, strength: Double) {
        // As HSV hue: 0 red, 60 yellow, 120 green, 180 cyan, 240 blue, 300 magenta.
        let r = 1.5748 * cr, b = 1.8556 * cb, g = -(0.2126 * r + 0.0722 * b) / 0.7152
        let hue = atan2(3.0.squareRoot() * (g - b), 2 * r - g - b) * 180 / .pi
        return ((hue + 360).truncatingRemainder(dividingBy: 360), hypot(cb, cr))
    }
}

struct TextUse: Codable, Hashable {
    /// Share of the moments looked at that show text.
    var share: Double
    /// Of those moments, the share with text in the top, middle and bottom third.
    var top, middle, bottom: Double
    var left, centre, right: Double
    /// Median height of a line as a share of the picture height, and words on screen.
    var height, words: Double
    /// When text is first seen.
    var first: Double?
}

struct PictureProfile: Codable, Hashable {
    /// Seconds between the frames that were looked at. Cuts are exact to this.
    var step: Double
    /// Seconds that were looked at. Less than the file for a link.
    var covered: Double
    var spans: [Span]
    var shots: [Shot]
    var color: ColorStats?
    /// Shape of the picture inside black bars.
    var aspect: Double
    var blacks: [Span]
    var flashes: Int
    var text: TextUse?
}

struct SoundProfile: Codable, Hashable {
    /// Integrated loudness in LUFS and true peak in dBTP, both as in ITU-R BS.1770. nil for silence.
    var loudness, truePeak: Double?
    var channels = 2
    var silences, speech, music: [Span]
    /// Beats per minute, when there is a steady beat.
    var tempo: Double?
    var beats: [Double]
    /// Moments where a sound starts.
    var onsets: [Double]
}

// MARK: Pictures

/// A small RGBA picture.
struct Picture {
    var width, height: Int
    var rgba: [UInt8]
}

/// Collects tones and colour over many small pictures.
struct ColorMeter {
    private var levels = [Double](repeating: 0, count: 256)
    private var saturation = 0.0, pixels = 0.0
    private var shadow = (cb: 0.0, cr: 0.0, n: 0.0), highlight = (cb: 0.0, cr: 0.0, n: 0.0)
    private var columnPeaks: [Float] = []

    /// `luma` belongs to `p`, 0 to 1.
    mutating func add(_ p: Picture, _ luma: [Float]) {
        if columnPeaks.count != p.width { columnPeaks = Array(repeating: 0, count: p.width) }
        var rows: [Int] = []
        for y in 0..<p.height {
            var top: Float = 0
            for x in 0..<p.width { let l = luma[y * p.width + x]; top = max(top, l); columnPeaks[x] = max(columnPeaks[x], l) }
            if top > 0.03 { rows.append(y) }
        }
        let columns = (0..<p.width).filter { columnPeaks[$0] > 0.03 }
        guard !rows.isEmpty, !columns.isEmpty else { return }
        var own = [Int](repeating: 0, count: 256)
        for y in rows { for x in columns { own[Int(luma[y * p.width + x] * 255 + 0.5)] += 1 } }
        let count = rows.count * columns.count
        var sum = 0, low = 0, high = 255
        for (i, n) in own.enumerated() {
            if sum < count / 3 { low = i }
            if sum < count * 2 / 3 { high = i }
            sum += n
            levels[i] += Double(n)
        }
        pixels += Double(count)
        for y in rows { for x in columns {
            let i = y * p.width + x, r = Float(p.rgba[i * 4]) / 255, g = Float(p.rgba[i * 4 + 1]) / 255, b = Float(p.rgba[i * 4 + 2]) / 255, l = luma[i]
            saturation += Double(max(r, g, b) - min(r, g, b))
            let level = Int(l * 255 + 0.5), cb = Double((b - l) / 1.8556), cr = Double((r - l) / 1.5748)
            if level <= low { shadow = (shadow.cb + cb, shadow.cr + cr, shadow.n + 1) }
            if level >= high { highlight = (highlight.cb + cb, highlight.cr + cr, highlight.n + 1) }
        } }
    }

    var stats: ColorStats? {
        guard pixels > 0 else { return nil }
        func level(_ share: Double) -> Double {
            var sum = 0.0
            for (i, n) in levels.enumerated() { sum += n; if sum >= pixels * share { return Double(i) / 255 } }
            return 1
        }
        return ColorStats(black: level(0.05), mid: level(0.5), white: level(0.95), saturation: saturation / pixels,
                          shadowCb: shadow.cb / max(shadow.n, 1), shadowCr: shadow.cr / max(shadow.n, 1),
                          highlightCb: highlight.cb / max(highlight.n, 1), highlightCr: highlight.cr / max(highlight.n, 1))
    }
}

/// Turns a stream of small frames into shots and picture statistics. Files, links and the timeline all go through it.
final class FrameMeter {
    static let width = 160
    private struct Frame {
        var time: Double
        /// 16 x 9 mean colours.
        var tiny: [UInt8]
        /// Mean change against the frame before, and how much the colours changed as a whole.
        var change: Float, colors: Float
        /// Change of the mean colours. Noise and small movement cancel out in it.
        var coarse: Float = 0
        var luma: Float, peak: Float
        /// The first frame of a new part of the video.
        var restart: Bool
    }
    struct Words { var time: Double; var boxes: [CGRect]; var words: Int }

    private var frames: [Frame] = []
    private var last: (luma: [Float], colors: [Float])?
    /// Brightness of the frames beside a possible cut, to compare their framing.
    private(set) var kept: [Int: [Float]] = [:]
    private var size = (w: 0, h: 0)
    private var rowPeaks: [Float] = [], columnPeaks: [Float] = []
    private var color = ColorMeter(), nextColor = 0.0
    private var restart = true
    private var sharp: [(time: Double, value: Double)] = []
    private var words: [Words] = []

    /// Says that the next frame does not follow the last one.
    func jump() { restart = true }
    func add(words w: Words) { words.append(w) }
    func add(sharpness: Double, at time: Double) { sharp.append((time, sharpness)) }

    func add(_ p: Picture, at time: Double) {
        let count = p.width * p.height
        if size != (p.width, p.height) {
            (size, last, restart) = ((p.width, p.height), nil, true)
            (rowPeaks, columnPeaks) = (Array(repeating: 0, count: p.height), Array(repeating: 0, count: p.width))
        }
        var channels = [[Float]](repeating: [Float](repeating: 0, count: count), count: 3), bins = [vImagePixelCount](repeating: 0, count: 1024)
        p.rgba.withUnsafeBytes { bytes in
            let base = bytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
            for c in 0..<3 { vDSP_vfltu8(base + c, 4, &channels[c], 1, vDSP_Length(count)) }
            var image = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes.baseAddress!), height: vImagePixelCount(p.height), width: vImagePixelCount(p.width), rowBytes: p.width * 4)
            bins.withUnsafeMutableBufferPointer { all in
                var tables: [UnsafeMutablePointer<vImagePixelCount>?] = (0..<4).map { all.baseAddress! + $0 * 256 }
                _ = vImageHistogramCalculation_ARGB8888(&image, &tables, vImage_Flags(kvImageNoFlags))
            }
        }
        let luma = vDSP.clip(vDSP.add(vDSP.add(multiplication: (channels[0], Float(0.2126 / 255)), multiplication: (channels[1], Float(0.7152 / 255))), vDSP.multiply(Float(0.0722 / 255), channels[2])), to: 0...1)
        // How much of the picture falls in each of 16 levels per channel.
        let colors = (0..<48).map { i in Float(bins[(i / 16 * 256 + i % 16 * 16)..<(i / 16 * 256 + i % 16 * 16 + 16)].reduce(0, +)) }
        for y in 0..<p.height {
            let row = luma[(y * p.width)..<((y + 1) * p.width)]
            rowPeaks[y] = max(rowPeaks[y], vDSP.maximum(row))
            columnPeaks = vDSP.maximum(columnPeaks, Array(row))
        }
        var tiny = [UInt8](repeating: 0, count: 16 * 9 * 3)
        for ty in 0..<9 { for tx in 0..<16 {
            let rows = (ty * p.height / 9)..<((ty + 1) * p.height / 9), columns = (tx * p.width / 16)..<((tx + 1) * p.width / 16)
            for c in 0..<3 {
                var sum: Float = 0
                for y in rows { sum += vDSP.sum(channels[c][(y * p.width + columns.lowerBound)..<(y * p.width + columns.upperBound)]) }
                tiny[(ty * 16 + tx) * 3 + c] = UInt8(sum / Float(rows.count * columns.count))
            }
        } }
        var change: Float = 0, shift: Float = 0
        if let last, !restart {
            change = vDSP.meanMagnitude(vDSP.subtract(luma, last.luma))
            shift = vDSP.sum(vDSP.absolute(vDSP.subtract(colors, last.colors))) / Float(6 * count)
        }
        // The same picture again, as when 24 frames a second are shown at 60, would hide what is usual motion.
        if last != nil, !restart, change < 0.0004, time - frames[frames.count - 1].time < 0.5 { return }
        let index = frames.count, peak = vDSP.maximum(luma)
        if restart || change > 0.015 || shift > 0.2 {
            if let last { kept[index - 1] = last.luma }
            kept[index] = luma
        }
        frames.append(Frame(time: time, tiny: tiny, change: change, colors: shift, luma: vDSP.mean(luma), peak: peak, restart: restart))
        if !restart { frames[index].coarse = distance(index - 1, index) }
        // Shaky footage changes in every frame. What turns out to be no cut is let go, or an hour of it takes gigabytes.
        let old = index - 7
        if old >= 0, kept[old] != nil, !starts(old), !starts(old + 1) { kept[old] = nil }
        // A few pictures a second say enough about the colours.
        if peak > 0.08, restart || time >= nextColor { color.add(p, luma); nextColor = time + 0.25 }
        (last, restart) = ((luma, colors), false)
    }

    private func distance(_ a: Int, _ b: Int) -> Float {
        vDSP.meanMagnitude(vDSP.subtract(vDSP.integerToFloatingPoint(frames[a].tiny, floatingPointType: Float.self), vDSP.integerToFloatingPoint(frames[b].tiny, floatingPointType: Float.self))) / 255
    }

    /// Whether a frame can start a shot. It looks at six frames on both sides.
    private func starts(_ i: Int) -> Bool {
        let f = frames[i]
        if f.restart { return true }
        guard f.change > 0.02 || f.colors > 0.3 else { return false }
        var near: [Frame] = []
        for j in stride(from: i - 1, through: max(0, i - 6), by: -1) { if frames[j].restart { break }; near.append(frames[j]) }
        for j in stride(from: i + 1, to: min(frames.count, i + 7), by: 1) { if frames[j].restart { break }; near.append(frames[j]) }
        let usual = near.isEmpty ? 0 : near.map(\.change).sorted()[near.count / 2], drift = near.isEmpty ? 0 : near.map(\.coarse).sorted()[near.count / 2]
        // A cut stands out from the motion around it. A pan or a shaking camera does not.
        return f.change > 3.2 * usual + 0.012 || (f.colors > 0.45 && f.change > 1.6 * usual + 0.03) || f.coarse > 5 * drift + 0.06
    }

    /// Frames that start a shot, and the number of flashes.
    private func cuts(_ step: Double) -> (starts: [Int], flashes: Int) {
        var found: [Int] = []
        for i in frames.indices where !frames[i].restart && starts(i) {
            let f = frames[i]
            // One cut spread over two frames by the encoder counts once.
            if let previous = found.last, f.time - frames[previous].time < max(0.07, step * 1.5) {
                if f.change > frames[previous].change { found[found.count - 1] = i }
                continue
            }
            found.append(i)
        }
        // A few frames of something else between two halves of the same shot are a flash or a glitch, not two cuts.
        var flashes = 0, i = 0
        while i + 1 < found.count {
            let a = found[i], b = found[i + 1]
            if frames[b].time - frames[a].time < 0.2, distance(a - 1, b) < max(0.03, distance(a - 1, a) / 3) {
                if frames[a..<b].contains(where: { $0.luma > 0.75 }) { flashes += 1 }
                found.removeSubrange(i...(i + 1))
            } else { i += 1 }
        }
        return ((found + frames.indices.filter { frames[$0].restart }).sorted(), flashes)
    }

    /// How much larger `b` shows the picture of `a`, when both show the same thing.
    static func scale(_ a: [Float], _ b: [Float], _ w: Int, _ h: Int) -> Double? {
        // Points of `b` on a grid, and where they would be in `a` for every size and shift.
        let grid = stride(from: 6, to: h - 5, by: 8).flatMap { y in stride(from: 6, to: w - 5, by: 8).map { (Float($0), Float(y)) } }
        let values = grid.map { b[Int($0.1) * w + Int($0.0)] }
        func fit(_ s: Float, _ dx: Float, _ dy: Float) -> Float {
            let cx = Float(w) / 2, cy = Float(h) / 2
            var n: Float = 0, sa: Float = 0, sb: Float = 0, aa: Float = 0, bb: Float = 0, ab: Float = 0
            for (i, p) in grid.enumerated() {
                let x = cx + (p.0 - cx) / s + dx, y = cy + (p.1 - cy) / s + dy
                guard x >= 0, y >= 0, x < Float(w - 1), y < Float(h - 1) else { continue }
                let xi = Int(x), yi = Int(y), fx = x - Float(xi), fy = y - Float(yi), at = yi * w + xi
                let va = (a[at] * (1 - fx) + a[at + 1] * fx) * (1 - fy) + (a[at + w] * (1 - fx) + a[at + w + 1] * fx) * fy
                n += 1; sa += va; sb += values[i]; aa += va * va; bb += values[i] * values[i]; ab += va * values[i]
            }
            guard n > Float(grid.count) * 0.3 else { return 0 }
            let va = aa - sa * sa / n, vb = bb - sb * sb / n
            return va > n * 1e-4 && vb > n * 1e-4 ? (ab - sa * sb / n) / (va * vb).squareRoot() : 0
        }
        var best: (fit: Float, s: Float, dx: Float, dy: Float) = (fit(1, 0, 0), 1, 0, 0)
        let still = best.fit
        if still > 0.997 { return 1 }
        for i in -12...12 {
            let s = pow(1.05, Float(i)), reach = Float(w) * 0.2 * abs(1 - 1 / s) + 2
            for dx in stride(from: -reach, through: reach, by: max(reach / 3, 1)) { for dy in stride(from: -reach, through: reach, by: max(reach / 3, 1)) {
                let f = fit(s, dx, dy)
                if f > best.fit { best = (f, s, dx, dy) }
            } }
        }
        for step in [Float(0.02), 0.01, 0.005] {
            for ds in [-step, 0, step] { for dx in [-step * 60, 0, step * 60] { for dy in [-step * 60, 0, step * 60] {
                let f = fit(best.s + ds, best.dx + dx, best.dy + dy)
                if f > best.fit { best = (f, best.s + ds, best.dx + dx, best.dy + dy) }
            } } }
        }
        guard best.fit > 0.85 else { return nil }
        return best.fit > still + 0.01 ? Double(best.s) : 1
    }

    /// `end` is where the video ends when the last picture stood still for a while.
    func profile(until end: Double? = nil) -> PictureProfile? {
        guard frames.count > 1 else { return nil }
        let steps = zip(frames, frames.dropFirst()).filter { !$1.restart }.map { $1.time - $0.time }.sorted()
        let step = steps.isEmpty ? 0 : steps[steps.count / 2]
        let (starts, flashes) = cuts(step)
        var shots: [Shot] = [], middles: [Int] = []
        for (n, a) in starts.enumerated() {
            let next = n + 1 < starts.count ? starts[n + 1] : frames.count, z = next - 1
            // Up to the next shot, or one frame past the last one before a jump.
            let end = next < frames.count && !frames[next].restart ? frames[next].time : frames[z].time + step
            let half = max(1, Int((0.5 / max(step, 0.001)).rounded()))
            let changes = stride(from: a, to: z, by: half).map { distance($0, min($0 + half, z)) }
            let near = sharp.filter { $0.time >= frames[a].time && $0.time < end }.map(\.value)
            var shot = Shot(start: frames[a].time, end: end, motion: Double(changes.reduce(0, +)) / Double(max(changes.count, 1)),
                            sharpness: near.isEmpty ? nil : near.reduce(0, +) / Double(near.count),
                            luma: Double(frames[a...z].reduce(0) { $0 + $1.luma }) / Double(z - a + 1))
            let last = z == frames.count - 1 ? self.last?.luma : kept[z]
            if end - frames[a].time >= 0.8, let first = kept[a], let last, let s = Self.scale(first, last, size.w, size.h) { shot.zoom = s }
            if !frames[a].restart, let before = kept[a - 1], let first = kept[a], let s = Self.scale(before, first, size.w, size.h), abs(s - 1) > 0.05 { shot.punch = s }
            shots.append(shot)
            middles.append((a + z) / 2)
        }
        for i in shots.indices.dropFirst().dropLast() where shots[i].length < 6 {
            // The picture before comes back within a few shots.
            guard shots[i].punch == nil, shots[i].luma > 0.02, distance(middles[i], middles[i - 1]) > 0.12 else { continue }
            if (i + 1..<min(i + 5, shots.count)).contains(where: { distance(middles[$0], middles[i - 1]) < 0.06 }) { shots[i].cutaway = true }
        }
        var blacks: [Span] = [], spans: [Span] = []
        for (i, f) in frames.enumerated() {
            if f.restart { spans.append(Span(start: f.time, end: f.time + step)) } else { spans[spans.count - 1].end = f.time + step }
            guard f.peak < 0.05 else { continue }
            // Until the next picture, since the same one is kept only once.
            let end = i + 1 < frames.count && !frames[i + 1].restart ? frames[i + 1].time : f.time + step
            if i > 0, !f.restart, frames[i - 1].peak < 0.05, !blacks.isEmpty { blacks[blacks.count - 1].end = end } else { blacks.append(Span(start: f.time, end: end)) }
        }
        if let end, end > spans[spans.count - 1].end {
            spans[spans.count - 1].end = end
            shots[shots.count - 1].end = end
        }
        let rows = rowPeaks.indices.filter { rowPeaks[$0] > 0.06 }, columns = columnPeaks.indices.filter { columnPeaks[$0] > 0.06 }
        let w = columns.isEmpty ? size.w : columns.last! - columns.first! + 1, h = rows.isEmpty ? size.h : rows.last! - rows.first! + 1
        return PictureProfile(step: step, covered: spans.reduce(0) { $0 + $1.length }, spans: spans, shots: shots, color: color.stats,
                              aspect: Double(w) / Double(h), blacks: blacks, flashes: flashes, text: Self.use(words))
    }

    private static func use(_ samples: [Words]) -> TextUse? {
        guard !samples.isEmpty else { return nil }
        let shown = samples.filter { !$0.boxes.isEmpty }, n = Double(max(shown.count, 1))
        func share(_ test: (CGRect) -> Bool) -> Double { Double(shown.filter { $0.boxes.contains(where: test) }.count) / n }
        func median(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        // Vision counts y from the bottom.
        return TextUse(share: Double(shown.count) / Double(samples.count),
                       top: share { $0.midY > 2 / 3.0 }, middle: share { 1 / 3.0...2 / 3.0 ~= $0.midY }, bottom: share { $0.midY < 1 / 3.0 },
                       left: share { $0.midX < 0.4 }, centre: share { 0.4...0.6 ~= $0.midX }, right: share { $0.midX > 0.6 },
                       height: median(shown.flatMap { $0.boxes.map { Double($0.height) } }), words: median(shown.map { Double($0.words) }), first: shown.first?.time)
    }

    /// Text in a picture of about 640 pixels wide. Only its place and amount are kept.
    static func words(_ handler: VNImageRequestHandler, at time: Double) -> Words {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.03
        try? handler.perform([request])
        let lines = (request.results ?? []).compactMap { line -> (CGRect, Int)? in
            guard let best = line.topCandidates(1).first, best.confidence >= 0.4, best.string.filter(\.isLetter).count > 2 else { return nil }
            return (line.boundingBox, best.string.split(separator: " ").count)
        }
        return Words(time: time, boxes: lines.map(\.0), words: lines.reduce(0) { $0 + $1.1 })
    }
}

/// Small pictures with their times burned in, as one JPEG.
func contactSheet(_ tiles: [(image: CGImage, label: String)], columns: Int = 4, width w: Int = 240, text: Double = 13, quality: Double = 0.6) -> Data? {
    guard let first = tiles.first?.image else { return nil }
    let h = max(1, w * first.height / first.width), rows = (tiles.count + columns - 1) / columns
    guard let context = CGContext(data: nil, width: w * columns, height: h * rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    let font = CTFontCreateUIFontForLanguage(.system, text, nil)!
    for (i, tile) in tiles.enumerated() {
        let x = i % columns * w, y = (rows - 1 - i / columns) * h
        context.draw(tile.image, in: CGRect(x: x, y: y, width: w, height: h))
        guard !tile.label.isEmpty else { continue }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: tile.label, attributes: [
            kCTFontAttributeName as NSAttributedString.Key: font, kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(red: 1, green: 1, blue: 0, alpha: 1)]))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: x, y: y, width: Int(CTLineGetTypographicBounds(line, nil, nil, nil)) + 8, height: Int(text * 1.35)))
        context.textPosition = CGPoint(x: x + 4, y: y + 4)
        CTLineDraw(line, context)
    }
    return context.makeImage().flatMap { jpeg($0, quality) }
}

func jpeg(_ image: CGImage, _ quality: Double) -> Data? {
    let data = NSMutableData()
    guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    return CGImageDestinationFinalize(out) ? data as Data : nil
}

// MARK: Sound

/// Measures 48 kHz float samples as they come in.
final class SoundMeter: NSObject, SNResultsObserving {
    private let channels: Int
    private var loudness: LoudnessMeter
    private var restMono: [Float] = []
    /// Mean square of every 20 ms.
    private var levels: [Double] = []
    private var pending: [Float] = []
    private var spectrum: [Float] = []
    private var flux: [Float] = []
    private let fft = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self)!
    private let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 2048, isHalfWindow: false)
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    private let analyzer: SNAudioStreamAnalyzer
    private var position: AVAudioFramePosition = 0
    private var classes: [(span: Span, speech: Double, music: Double)] = []

    /// How fast the sound is played, against how it was made.
    private let speed: Double

    init(channels: Int, speed: Double = 1) {
        (self.channels, self.speed) = (channels, speed)
        loudness = LoudnessMeter(channels: channels)
        analyzer = SNAudioStreamAnalyzer(format: format)
        super.init()
        if let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) {
            request.overlapFactor = 0.5
            try? analyzer.add(request, withObserver: self)
        }
    }

    func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        func value(_ name: String) -> Double { result.classification(forIdentifier: name)?.confidence ?? 0 }
        classes.append((Span(start: result.timeRange.start.seconds, end: result.timeRange.end.seconds), value("speech"), value("music")))
    }

    func add(_ samples: [Float]) {
        let n = samples.count / channels
        guard n > 0 else { return }
        loudness.add(samples)
        var mono = [Float](repeating: 0, count: n)
        for c in 0..<channels { mono = vDSP.add(multiplication: (LoudnessMeter.channel(c, of: channels, samples), 1 / Float(channels)), mono) }
        // Levels of 20 ms, for pauses.
        restMono += mono
        while restMono.count >= 960 { levels.append(Double(vDSP.meanSquare(restMono[..<960]))); restMono.removeFirst(960) }
        pending += mono
        var at = 0
        while pending.count - at >= 2048 { frame(Array(pending[at..<(at + 2048)])); at += 480 }
        pending.removeFirst(at)
        if let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) {
            buffer.frameLength = AVAudioFrameCount(n)
            mono.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: n) }
            analyzer.analyze(buffer, atAudioFramePosition: position)
            position += AVAudioFramePosition(n)
        }
    }

    /// How much louder each part of the spectrum became, every 10 ms.
    private func frame(_ samples: [Float]) {
        let x = vDSP.multiply(samples, hann)
        var real = [Float](repeating: 0, count: 1024), imaginary = real, size = real
        real.withUnsafeMutableBufferPointer { r in imaginary.withUnsafeMutableBufferPointer { i in
            var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
            x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, 1024) }
            fft.forward(input: split, output: &split)
            vDSP.absolute(split, result: &size)
        } }
        // Bands that widen with frequency, on a log scale.
        var bands: [Float] = [], low = 2
        while low < 700 { let high = max(low + 2, low * 5 / 4); bands.append(log10(1 + 10 * vDSP.mean(size[low..<high]))); low = high }
        flux.append(spectrum.isEmpty ? 0 : zip(bands, spectrum).reduce(0) { $0 + max(0, $1.0 - $1.1) })
        spectrum = bands
    }

    /// Times and tempo come out as at normal speed.
    func profile() -> SoundProfile {
        var p = measured(pause: 0.3 / speed)
        guard speed != 1 else { return p }
        func scaled(_ spans: [Span]) -> [Span] { spans.map { Span(start: $0.start * speed, end: $0.end * speed) } }
        (p.silences, p.speech, p.music) = (scaled(p.silences), scaled(p.speech), scaled(p.music))
        (p.beats, p.onsets, p.tempo) = (p.beats.map { $0 * speed }, p.onsets.map { $0 * speed }, p.tempo.map { $0 / speed })
        return p
    }

    private func measured(pause: Double) -> SoundProfile {
        analyzer.completeAnalysis()
        let loudness = loudness.integrated
        // A pause is quiet for this file, not in absolute terms.
        let floor = min(max((loudness ?? -40) - 22, -60), -35)
        var silences: [Span] = []
        for (i, v) in levels.enumerated() where v <= 0 || 10 * log10(v) < floor {
            let t = Double(i) * 0.02
            if let last = silences.last, t - last.end < 0.011 { silences[silences.count - 1].end = t + 0.02 } else { silences.append(Span(start: t, end: t + 0.02)) }
        }
        let onsets = self.onsets(), (tempo, beats) = pulse()
        func parts(_ path: (Double, Double) -> Double) -> [Span] {
            var result: [Span] = []
            for c in classes where path(c.speech, c.music) > 0.5 {
                // Windows overlap by half. The middle of each is what it speaks for.
                let quarter = c.span.length / 4, span = Span(start: c.span.start < 0.1 ? 0 : c.span.start + quarter, end: c.span.end - quarter)
                if let last = result.last, span.start - last.end < 0.05 { result[result.count - 1].end = span.end } else { result.append(span) }
            }
            return result
        }
        return SoundProfile(loudness: loudness, truePeak: self.loudness.truePeak, channels: channels, silences: silences.filter { $0.length >= pause },
                            speech: parts { s, _ in s }, music: parts { _, m in m }, tempo: tempo, beats: beats, onsets: onsets)
    }

    /// The window is 2048 samples long. A sound shows once it is well inside, found by measuring clicks.
    private static let lead = 0.034

    private func onsets() -> [Double] {
        guard let top = flux.max(), top > 0.3 else { return [] }
        var result: [Double] = []
        for i in flux.indices {
            let near = flux[max(0, i - 4)...min(flux.count - 1, i + 4)], wide = flux[max(0, i - 40)...min(flux.count - 1, i + 40)]
            guard flux[i] == near.max(), flux[i] > 0.12 * top, flux[i] > 2.5 * wide.reduce(0, +) / Float(wide.count) else { continue }
            let t = Double(i) * 0.01 + Self.lead
            if result.last.map({ t - $0 > 0.08 }) ?? true { result.append(t) }
        }
        return result
    }

    /// The steady beat, when there is one.
    private func pulse() -> (Double?, [Double]) {
        guard flux.count > 400, flux.max()! > 0.3 else { return (nil, []) }
        let mean = flux.reduce(0, +) / Float(flux.count), x = flux.map { max(0, $0 - mean) }
        let part = Array(x.prefix(12000)), power = part.reduce(0) { $0 + $1 * $1 }
        guard power > 0 else { return (nil, []) }
        var best: (score: Float, raw: Float, lag: Int) = (0, 0, 0)
        for lag in Int(33 / speed)...Int(100 / speed) {
            var sum: Float = 0
            for i in lag..<part.count { sum += part[i] * max(part[i - lag], part[i - lag + 1], i > lag ? part[i - lag - 1] : 0) }
            let raw = sum / power * Float(part.count) / Float(part.count - lag), off = log2(Float(6000 / Double(lag) / speed) / 120)
            if raw * exp(-0.5 * off * off) > best.score { best = (raw * exp(-0.5 * off * off), raw, lag) }
        }
        guard best.raw > 0.45 else { return (nil, []) }
        // The exact period: the one whose beats land on the most energy.
        var fit: (sum: Float, period: Double, phase: Double) = (0, 0, 0)
        func look(_ flux: [Float], _ period: Double, _ phase: Double) {
            var sum: Float = 0, count: Float = 0, t = phase
            while t < Double(flux.count - 1) { sum += flux[Int(t.rounded())]; count += 1; t += period }
            if sum / count > fit.sum { fit = (sum / count, period, phase) }
        }
        for period in stride(from: Double(best.lag) * 0.96, through: Double(best.lag) * 1.04, by: 0.02) {
            for phase in stride(from: 0, to: period, by: 1) { look(part, period, phase) }
        }
        // Finer over the whole file, or the last beats of a long song are some frames off.
        let rough = fit
        fit.sum = 0
        look(x, rough.period, rough.phase)
        for period in stride(from: rough.period - 0.02, through: rough.period + 0.02, by: 0.001) {
            for phase in stride(from: max(0, rough.phase - 1.5), through: rough.phase + 1.5, by: 0.5) { look(x, period, phase) }
        }
        let beats = stride(from: fit.phase, to: Double(flux.count), by: fit.period).map { $0 * 0.01 + Self.lead }
        return (6000 / fit.period, beats)
    }
}

// MARK: Reading

private final class Handover<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }

extension MediaAnalysis {
    typealias Progress = @Sendable (Double) -> Void

    /// Analyses a file, or returns the stored result when the file has not changed.
    static func file(_ url: URL, cache: URL = Self.cache, progress: @escaping Progress = { _ in }) async throws -> MediaAnalysis {
        let store = cache.appending(path: try key(url) + ".json")
        if let data = try? Data(contentsOf: store), let known = try? JSONDecoder().decode(MediaAnalysis.self, from: data) { return known }
        let result = try await measure(AVURLAsset(url: url), progress: progress)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try? JSONEncoder().encode(result).write(to: store, options: .atomic)
        return result
    }

    static let cache = URL.cachesDirectory.appending(path: "Kala/analysis-1")

    /// Size, date and both ends of the file: the same after a rename or on another disk, different after a change.
    static func key(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd(), date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        var hash = SHA256()
        hash.update(data: Data("\(size) \(Int(date?.timeIntervalSince1970 ?? 0))".utf8))
        try file.seek(toOffset: 0)
        hash.update(data: try file.read(upToCount: 65536) ?? Data())
        try file.seek(toOffset: size > 65536 ? size - 65536 : 0)
        hash.update(data: try file.read(upToCount: 65536) ?? Data())
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Reads picture and sound of an asset. With a composition it measures what the timeline shows and plays.
    static func measure(_ asset: AVAsset, visuals: AVVideoComposition? = nil, mix: AVAudioMix? = nil, progress: @escaping Progress = { _ in }) async throws -> MediaAnalysis {
        let (duration, tracks) = try await asset.load(.duration, .tracks)
        let video = tracks.filter { $0.mediaType == .video }, audio = tracks.filter { $0.mediaType == .audio }
        guard duration.seconds > 0, !video.isEmpty || !audio.isEmpty else { throw AgentError("The file has no picture and no sound that macOS can read.") }
        var size = CGSize.zero, turn = CGAffineTransform.identity
        if let visuals { size = visuals.renderSize } else if let track = video.first { (size, turn) = try await track.load(.naturalSize, .preferredTransform) }
        let shown = size.applying(turn), quarter = Int((atan2(turn.b, turn.a) / (.pi / 2)).rounded())
        var channels = 2
        if let format = try await audio.first?.load(.formatDescriptions).first, let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
            channels = visuals == nil && basic.mChannelsPerFrame == 1 ? 1 : 2
        }
        let stop = OSAllocatedUnfairLock(initialState: false), box = Handover((asset, visuals, mix, video, audio))
        return try await withTaskCancellationHandler {
            async let picture = onQueue("picture") { box.value.3.isEmpty ? nil : try readPicture(box.value.0, box.value.3, box.value.1, size, quarter, duration.seconds, progress) { stop.withLock { $0 } } }
            async let sound = onQueue("sound") { box.value.4.isEmpty ? nil : try readSound(box.value.0, box.value.4, box.value.2, channels) { stop.withLock { $0 } } }
            return MediaAnalysis(seconds: duration.seconds, aspect: size == .zero ? 0 : abs(shown.width / shown.height), picture: try await picture, sound: try await sound)
        } onCancel: { stop.withLock { $0 = true } }
    }

    /// AVAssetReader blocks while it reads and closes, so it stays off Swift's shared threads.
    private static func onQueue<T: Sendable>(_ name: String, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in DispatchQueue(label: "analysis." + name, qos: .utility).async { done.resume(with: Result(catching: work)) } }
    }

    private static func readPicture(_ asset: AVAsset, _ tracks: [AVAssetTrack], _ visuals: AVVideoComposition?, _ size: CGSize, _ quarter: Int, _ seconds: Double,
                                    _ progress: Progress, _ stopped: () -> Bool) throws -> PictureProfile? {
        let reader = try AVAssetReader(asset: asset)
        // The decoder scales, so that 4K costs little more than HD. 640 wide is enough to find text.
        let w = 640, h = max(2, Int((640 * size.height / size.width / 2).rounded()) * 2)
        let settings: [String: any Sendable] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h]
        let output: AVAssetReaderOutput
        if let visuals {
            let composed = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: settings)
            composed.videoComposition = visuals
            output = composed
        } else { output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: settings) }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AgentError("macOS cannot read the picture of this file.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? AgentError("macOS cannot read the picture of this file.") }
        let meter = FrameMeter()
        var nextText = -1.0, nextSharp = -1.0
        while let sample = output.copyNextSampleBuffer() {
            if stopped() { reader.cancelReading(); throw CancellationError() }
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            autoreleasepool {
                if let small = small(buffer, quarter) { meter.add(small, at: time) }
                if time >= nextSharp { nextSharp = time + 0.2; meter.add(sharpness: sharpness(buffer), at: time) }
                if time >= nextText {
                    nextText = time + 1
                    let up: CGImagePropertyOrientation = switch (quarter + 4) % 4 { case 1: .right; case 2: .down; case 3: .left; default: .up }
                    meter.add(words: FrameMeter.words(VNImageRequestHandler(cvPixelBuffer: buffer, orientation: up), at: time))
                    progress(min(time / seconds, 1))
                }
            }
        }
        guard reader.status == .completed else { throw reader.error ?? AgentError("The file could not be read to the end.") }
        return meter.profile()
    }

    /// 160 pixels wide and upright. `part` is the area to look at, in pixels.
    static func small(_ buffer: CVPixelBuffer, _ quarter: Int, part: CGRect? = nil) -> Picture? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let part = part ?? CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)), w = Int(part.width), h = Int(part.height)
        var from = vImage_Buffer(data: CVPixelBufferGetBaseAddress(buffer)! + Int(part.minY) * CVPixelBufferGetBytesPerRow(buffer) + Int(part.minX) * 4, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        let sideways = quarter % 2 != 0
        // The upright picture is 160 wide, so a turned one is 160 high before turning.
        let sw = sideways ? max(16, FrameMeter.width * w / h) : FrameMeter.width, sh = sideways ? FrameMeter.width : max(16, FrameMeter.width * h / w)
        var pixels = [UInt8](repeating: 0, count: sw * sh * 4), turned = pixels
        let rw = sideways ? sh : sw, rh = sideways ? sw : sh
        let ok = pixels.withUnsafeMutableBytes { p in turned.withUnsafeMutableBytes { t in
            var to = vImage_Buffer(data: p.baseAddress, height: vImagePixelCount(sh), width: vImagePixelCount(sw), rowBytes: sw * 4)
            var upright = vImage_Buffer(data: t.baseAddress, height: vImagePixelCount(rh), width: vImagePixelCount(rw), rowBytes: rw * 4)
            guard vImageScale_ARGB8888(&from, &to, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return false }
            // vImage counts quarter turns the other way round.
            guard vImageRotate90_ARGB8888(&to, &upright, UInt8((4 - (quarter + 4) % 4) % 4), [0, 0, 0, 0], vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return false }
            return vImagePermuteChannels_ARGB8888(&upright, &upright, [2, 1, 0, 3], vImage_Flags(kvImageNoFlags)) == kvImageNoError
        } }
        return ok ? Picture(width: rw, height: rh, rgba: turned) : nil
    }

    /// Strength of fine detail in the green channel against its contrast.
    static func sharpness(_ buffer: CVPixelBuffer, part: CGRect? = nil) -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let part = part ?? CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let w = Int(part.width), h = Int(part.height), row = CVPixelBufferGetBytesPerRow(buffer)
        let p = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self) + Int(part.minY) * row + Int(part.minX) * 4
        var detail = 0.0, sum = 0.0, squares = 0.0, n = 0.0
        for y in stride(from: 1, to: h - 1, by: 4) { for x in stride(from: 1, to: w - 1, by: 4) {
            let i = y * row + x * 4 + 1, v = Int(p[i]), d = 4 * v - Int(p[i - 4]) - Int(p[i + 4]) - Int(p[i - row]) - Int(p[i + row])
            detail += Double(d * d); sum += Double(v); squares += Double(v * v); n += 1
        } }
        let contrast = squares / n - sum * sum / n / n
        return contrast < 4 ? 0 : (detail / n / contrast).squareRoot()
    }

    private static func readSound(_ asset: AVAsset, _ tracks: [AVAssetTrack], _ mix: AVAudioMix?, _ channels: Int, _ stopped: () -> Bool) throws -> SoundProfile? {
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        let output: AVAssetReaderOutput
        if mix != nil {
            let mixed = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
            (mixed.audioMix, mixed.audioTimePitchAlgorithm) = (mix, .spectral)
            output = mixed
        } else { output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: settings) }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AgentError("macOS cannot read the sound of this file.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? AgentError("macOS cannot read the sound of this file.") }
        let meter = SoundMeter(channels: channels)
        while let sample = output.copyNextSampleBuffer() {
            if stopped() { reader.cancelReading(); throw CancellationError() }
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var data = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count * 4, destination: &data)
            autoreleasepool { meter.add(data) }
        }
        guard reader.status == .completed else { throw reader.error ?? AgentError("The sound could not be read to the end.") }
        return meter.profile()
    }
}
