import CoreImage
import ImageIO
import SwiftUI

/// What a feature does, shown instead of told. It fills the space it is given, from a row of the search to the head of a card.
struct FeatureDemo: View {
    let id: String

    var body: some View {
        GeometryReader { area in
            let (w, h) = (area.size.width, area.size.height)
            Group { if let draw = Self.drawings[id] { Canvas { context, size in Self.fit(&context, size); draw(&context) } } else { photo(w, h, line: min(h * 0.16, w * 0.062, 22)) } }
                .frame(width: w, height: h)
        }
        .background(Theme.demo).clipped().accessibilityHidden(true)
    }

    // MARK: Drawn, on a ground of 200 by 100

    private static let vivid = Theme.color(0x00C1CD), film = Theme.color(0x0F5257), sound = Theme.color(0x1D4478), soundWave = Theme.color(0x5B95DA)
    static let drawings: [String: (inout GraphicsContext) -> Void] = [
        "voice": { c in
            bars(&c, wave(1, 22, 26, 34), 8, 4, Theme.demoQuiet)
            c.fill(Path(CGRect(x: 99.25, y: 14, width: 1.5, height: 72)), with: .color(Theme.text))
            bars(&c, wave(1, 22, 2, 52).map { $0 < 16 ? 2 : $0 }, 106, 4, vivid)
        },
        "beats": { c in
            for (x, w) in [(12.0, 58.0), (72, 38), (112, 78)] { box(&c, x, 22, w, 22, film) }
            box(&c, 12, 50, 178, 30, sound)
            bars(&c, wave(3, 42, 4, 18), 15, 4.1, soundWave, 64)
            for x in stride(from: 12.0, through: 172, by: 20) { c.fill(Path(CGRect(x: x - 1, y: 74, width: 2, height: 8)), with: .color(Theme.color(0xFFD60A))) }
            for x in [71.5, 111.5] { c.fill(Path(CGRect(x: x, y: 14, width: 1, height: 74)), with: .color(vivid)) }
        },
        "duck": { c in
            bars(&c, wave(2, 14, 6, 30), 70, 4.4, vivid, 32)
            bars(&c, wave(5, 43, 10, 22).enumerated().map { (14..<28).contains($0) ? $1 * 0.3 : $1 }, 12, 4.1, soundWave, 72)
        },
        "slow": { c in
            for i in 0..<4 { dot(&c, 28 + Double(i) * 48, 32, 8, Theme.demoQuiet) }
            for i in 0..<10 { dot(&c, 28 + Double(i) * 16, 70, 8, vivid.opacity(i % 3 == 0 ? 1 : 0.45)) }
        },
        "tighten": { c in
            for (x, w, cut) in [(12.0, 44.0, false), (60, 22, true), (86, 50, false), (140, 14, true), (158, 30, false)] { box(&c, x, 24, w, 22, cut ? Theme.demoCut : film) }
            for (x, w) in [(12.0, 44.0), (58, 50), (110, 30)] { box(&c, x, 58, w, 22, vivid) }
        },
        "reverse": { c in
            for i in 0..<5 { box(&c, 16 + Double(i) * 35, 26, 29, 36, film.opacity(1 - Double(i) * 0.16)) }
            arrow(&c, from: 150, to: 50, y: 76)
        },
        "tidy": { c in
            for i in 0..<3 { box(&c, 14, 21 + Double(i) * 22, 52, 14, Theme.demoQuiet) }
            arrow(&c, from: 76, to: 102, y: 50)
            c.fill(Path { p in p.addLines([(116, 24), (132, 24), (137, 29), (185, 29), (185, 77), (116, 77)].map { CGPoint(x: $0.0, y: $0.1) }) }, with: .color(film))
            for i in 0..<3 { box(&c, 124, 38 + Double(i) * 11, 52 - Double(i) * 8, 6, Theme.color(0x9FDFE3), 2) }
        },
        "agent": { c in
            box(&c, 64, 16, 122, 24, Theme.hover, 8)
            c.draw(Text("Cut the pauses").font(.system(size: 11)).foregroundStyle(Theme.text), at: CGPoint(x: 74, y: 28), anchor: .leading)
            for (x, w) in [(14.0, 46.0), (62, 34), (98, 60)] { box(&c, x, 58, w, 22, film) }
            let pointer = Path { p in p.addLines([(104, 52), (108.4, 67), (111.8, 61), (118.4, 59.6)].map { CGPoint(x: $0.0, y: $0.1) }); p.closeSubpath() }
            c.fill(pointer, with: .color(vivid))
        },
        "versions": { c in
            c.fill(Path(CGRect(x: 27.25, y: 25, width: 1.5, height: 50)), with: .color(Theme.demoQuiet))
            for (i, version) in [("09:12", 1.0), ("08:40", 0.6), ("Yesterday", 0.4)].enumerated() {
                let y = 25 + Double(i) * 25
                dot(&c, 28, y, 5, i == 0 ? vivid : Theme.demoQuiet)
                box(&c, 44, y - 9, 138, 18, Theme.hover.opacity(version.1), 4)
                c.draw(Text(version.0).font(.system(size: 10.5)).foregroundStyle(Theme.text), at: CGPoint(x: 52, y: y), anchor: .leading)
            }
        },
    ]

    /// The whole width is always seen. In a low space the drawing grows until its middle fills the height.
    private static func fit(_ c: inout GraphicsContext, _ size: CGSize) {
        let scale = min(size.width / 200, size.height / 76)
        c.translateBy(x: (size.width - 200 * scale) / 2, y: (size.height - 100 * scale) / 2)
        c.scaleBy(x: scale, y: scale)
    }
    private static func box(_ c: inout GraphicsContext, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color, _ corner: Double = 3) {
        c.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: corner), with: .color(color))
    }
    private static func dot(_ c: inout GraphicsContext, _ x: Double, _ y: Double, _ r: Double, _ color: Color) { c.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(color)) }
    private static func bars(_ c: inout GraphicsContext, _ heights: [Double], _ x: Double, _ step: Double, _ color: Color, _ middle: Double = 50) {
        for (i, h) in heights.enumerated() { box(&c, x + Double(i) * step, middle - h / 2, step * 0.6, h, color, 1) }
    }
    private static func arrow(_ c: inout GraphicsContext, from: Double, to: Double, y: Double) {
        let back = from < to ? -7.0 : 7
        c.stroke(Path { p in
            p.move(to: CGPoint(x: from, y: y)); p.addLine(to: CGPoint(x: to, y: y))
            p.addLines([CGPoint(x: to + back, y: y - 6), CGPoint(x: to, y: y), CGPoint(x: to + back, y: y + 6)])
        }, with: .color(vivid), style: StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round))
    }
    private static func wave(_ seed: Double, _ count: Int, _ base: Double, _ swing: Double) -> [Double] {
        (0..<count).map { i in
            let x = Double(i), beat = sin(x * 1.7 + seed), breath = cos(x * 0.41 + seed)
            return base + swing * abs(beat * breath)
        }
    }

    // MARK: On photos

    /// `line` is the size of words on the picture.
    @ViewBuilder private func photo(_ w: Double, _ h: Double, line: Double) -> some View {
        switch id {
        case "video":
            VStack(spacing: 0) {
                pic("dusk", w, h * 0.62)
                VStack(spacing: h * 0.03) {
                    HStack(spacing: w * 0.015) { ForEach([("dusk", 0.35), ("surf", 0.22), ("shore", 0.31)], id: \.0) { name, share in strip(name, w * share, h * 0.17) } }
                    RoundedRectangle(cornerRadius: min(4, h * 0.03)).fill(Self.sound).frame(width: w * 0.585, height: h * 0.1).frame(width: w * 0.91, alignment: .leading)
                }
                .frame(width: w, height: h * 0.38).overlay(alignment: .leading) { Theme.text.frame(width: w < 100 ? 1 : 2).offset(x: w * 0.43) }
            }
        case "photos":
            ZStack(alignment: .leading) {
                pic("rice", w, h, .fresh)
                pic("rice", w, h, .dull).mask(alignment: .leading) { Rectangle().frame(width: w / 2) }
                seam(w)
            }
        case "find":
            VStack(spacing: 2) {
                HStack(spacing: 2) { pic("beach", w / 2 - 1, h / 2 - 1); pic("street", w / 2 - 1, h / 2 - 1).opacity(0.3) }
                HStack(spacing: 2) { pic("coffee", w / 2 - 1, h / 2 - 1).opacity(0.3); pic("dusk", w / 2 - 1, h / 2 - 1) }
            }
            .overlay {
                HStack(spacing: line * 0.55) { Image(systemName: "magnifyingglass"); Text("sunset at the beach").lineLimit(1).fixedSize(); Spacer(minLength: 0) }
                    .font(.system(size: line * 0.95)).foregroundStyle(.white).padding(line * 0.65).frame(width: w * 0.88).background(.black.opacity(0.8), in: .rect(cornerRadius: line * 0.45))
            }
        case "captions":
            pic("shore", w, h).overlay(alignment: .bottom) {
                Text("we stayed \(Text("until").foregroundStyle(Theme.color(0x4ADE80))) dark").font(.system(size: line * 1.15, weight: .heavy)).foregroundStyle(.white)
                    .shadow(color: .black, radius: 1, y: 1).shadow(color: .black, radius: 2).lineLimit(1).fixedSize().padding(.bottom, h * 0.12)
            }
        case "noise":
            ZStack(alignment: .leading) {
                pic("street", w, h, .bright)
                Image(decorative: Self.grain, scale: 2).resizable(resizingMode: .tile).opacity(0.5).frame(width: w / 2)
                seam(w)
            }
        case "color":
            // One picture, with another look on each third.
            ZStack(alignment: .leading) {
                pic("city", w, h)
                pic("city", w, h, .vivid).mask(alignment: .leading) { Rectangle().frame(width: w / 3).padding(.leading, w / 3) }
                pic("city", w, h, .grey).mask(alignment: .leading) { Rectangle().frame(width: w / 3 + 1).padding(.leading, w * 2 / 3) }
            }
        case "split": HStack(spacing: 2) { pic("surf", w / 2 - 1, h); pic("wave", w / 2 - 1, h) }
        case "looks":
            HStack(spacing: 2) { pic("field", (w - 4) * 0.444, h, .warm); pic("garden", (w - 4) * 0.278, h, .warm); pic("temple", (w - 4) * 0.278, h, .warm) }
                .overlay(alignment: .bottomLeading) {
                    Image(systemName: "square.on.square").font(.system(size: line)).foregroundStyle(Theme.onAccent).padding(line * 0.35).background(Theme.accent, in: .rect(cornerRadius: line * 0.3)).padding(line * 0.6)
                }
        case "similar":
            HStack(spacing: 2) { pic("beach", (w - 4) * 0.428, h).overlay { Rectangle().strokeBorder(Theme.accent, lineWidth: w < 100 ? 1.5 : 3) }; pic("dusk", (w - 4) * 0.286, h); pic("shore", (w - 4) * 0.286, h) }
        case "tags":
            pic("wave", w, h).overlay(alignment: .bottomLeading) {
                HStack(spacing: line * 0.4) {
                    ForEach(["laut", "ombak"], id: \.self) { tag in
                        HStack(spacing: line * 0.3) { Text(tag); Image(systemName: "checkmark") }.font(.system(size: line * 0.85, weight: .medium)).foregroundStyle(.white).fixedSize()
                            .padding(.horizontal, line * 0.7).padding(.vertical, line * 0.2).background(.black.opacity(0.8), in: .capsule)
                    }
                }
                .padding(line * 0.6)
            }
        default: Theme.demo
        }
    }

    private func pic(_ name: String, _ w: Double, _ h: Double, _ look: Pictures.Look = .plain) -> some View {
        Group { if let image = Pictures.image(name, side: max(w, h), look) { Image(decorative: image, scale: 1).resizable().scaledToFill() } else { Theme.demoQuiet } }.frame(width: max(w, 0), height: max(h, 0)).clipped()
    }
    private func seam(_ w: Double) -> some View { Rectangle().fill(.white).frame(width: w < 100 ? 1 : 2).offset(x: w / 2 - 1) }
    private func strip(_ name: String, _ w: Double, _ h: Double) -> some View {
        HStack(spacing: 0) { ForEach(0..<3, id: \.self) { _ in pic(name, w / 3, h) } }.clipShape(.rect(cornerRadius: min(4, h * 0.2)))
            .overlay { RoundedRectangle(cornerRadius: min(4, h * 0.2)).strokeBorder(Self.film, lineWidth: w < 40 ? 0.5 : 2) }
    }

    /// Always the same grain, as in dark footage.
    private static let grain: CGImage = {
        var seed: UInt32 = 7
        let side = 128
        var dots = (0..<side * side).flatMap { _ -> [UInt8] in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let alpha = UInt8(seed >> 16 & 255) / 2, light = seed >> 24 > 127 ? alpha : 0
            return [light, light, light, alpha]
        }
        return CGContext(data: &dots, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }()
}

/// The photos in the pictures of the features, see `Pictures/CREDITS.md`.
enum Pictures {
    /// In the app `run.sh` puts them beside the fonts. Tests and `swift run` find them in the module.
    static let folder = (Bundle.main.object(forInfoDictionaryKey: "ATSApplicationFontsPath") == nil ? Bundle.module : .main).url(forResource: "Pictures", withExtension: nil)
    private static let cache = NSCache<NSString, CGImage>()

    enum Look {
        case plain, dull, fresh, bright, vivid, grey, warm
        /// Saturation, contrast, brightness, turn of the hue, and how much stays of red, green and blue.
        fileprivate var values: (Double, Double, Double, Double, CIVector) {
            switch self {
            case .plain: (1, 1, 0, 0, CIVector(x: 1, y: 1, z: 1))
            case .dull: (0.45, 1, 0, 0, CIVector(x: 0.62, y: 0.62, z: 0.62))
            case .fresh: (1.25, 1.05, 0.02, 0, CIVector(x: 1, y: 1, z: 1))
            case .bright: (1, 1.1, 0.06, 0, CIVector(x: 1, y: 1, z: 1))
            case .vivid: (1.5, 1, 0, 0.35, CIVector(x: 1, y: 1, z: 1))
            case .grey: (0, 1.15, 0, 0, CIVector(x: 1, y: 1, z: 1))
            case .warm: (1.3, 1, 0, 0, CIVector(x: 1, y: 0.94, z: 0.8))
            }
        }
    }

    /// Read once small for cards and rows, and once as it is for large places. A look is worked in here, so that nothing is left to do while drawing.
    static func image(_ name: String, side: Double, _ look: Look = .plain) -> CGImage? {
        let small = side <= 240, key = "\(name) \(small) \(look)" as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let source = folder.flatMap({ CGImageSourceCreateWithURL($0.appending(path: name + ".jpg") as CFURL, nil) }),
              var image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: small ? 520 : 1040] as CFDictionary) else { return nil }
        if look != .plain {
            let (saturation, contrast, brightness, hue, light) = look.values
            let result = CIImage(cgImage: image).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation, kCIInputContrastKey: contrast, kCIInputBrightnessKey: brightness]).applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: hue])
                .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: light.x, y: 0, z: 0), "inputGVector": CIVector(x: 0, y: light.y, z: 0), "inputBVector": CIVector(x: 0, y: 0, z: light.z)])
            image = CIContext(options: [.workingColorSpace: NSNull()]).createCGImage(result, from: result.extent, format: .RGBA8, colorSpace: image.colorSpace) ?? image
        }
        cache.setObject(image, forKey: key)
        return image
    }
}
