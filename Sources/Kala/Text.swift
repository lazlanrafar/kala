import CoreImage
import CoreText
import Foundation

/// NSCache needs object keys.
final class CacheKey: NSObject {
    let value: AnyHashable
    init(_ value: some Hashable) { self.value = AnyHashable(value) }
    override var hash: Int { value.hashValue }
    override func isEqual(_ object: Any?) -> Bool { (object as? CacheKey)?.value == value }
}

/// The bundled fonts, all under the SIL Open Font License.
enum Fonts {
    /// In the app, macOS registers them at launch (ATSApplicationFontsPath). Tests and `swift run` need this.
    static let register: Void = {
        guard Bundle.main.object(forInfoDictionaryKey: "ATSApplicationFontsPath") == nil,
              let files = Bundle.module.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") else { return }
        CTFontManagerRegisterFontURLs(files as CFArray, .process, true, nil)
    }()

    /// Menu names and PostScript names.
    static let all: [(name: String, id: String)] = {
        register
        return [
            ("Dosis Bold", "Dosis-Bold"), ("Dosis ExtraBold", "Dosis-ExtraBold"), ("Reenie Beanie", "ReenieBeanie"), ("Nanum Pen Script", "NanumPen-Regular"),
            ("Covered By Your Grace", "CoveredByYourGrace"), ("Caveat Bold", "CaveatRoman-Bold"),
            ("Helvetica", "Helvetica"), ("Helvetica Bold", "Helvetica-Bold"), ("Avenir Heavy", "Avenir-Heavy"), ("Didot Bold", "Didot-Bold"),
            ("Bradley Hand", "BradleyHandITCTT-Bold"), ("Noteworthy", "Noteworthy-Bold"), ("Chalkduster", "Chalkduster"), ("Snell Roundhand", "SnellRoundhand-Bold"),
        ]
    }()
}

extension TextStyle {
    /// Captions with a picture for each word would otherwise fill the memory of a long talk.
    private static let cache = { let cache = NSCache<CacheKey, CIImage>(); cache.totalCostLimit = 256 << 20; return cache }()
    /// The first highlight colour. No caption style has it as its own.
    static let highlighted = "#4ADE80"

    var words: [Substring] { string.split(whereSeparator: \.isWhitespace) }

    /// The text as a transparent image, centred per line. nil when there is nothing to draw.
    var image: CIImage? { image(words: nil) }

    /// With `words`, only that many are visible. They stay where they are in the whole text. Word `lit` has the highlight colour.
    func image(words: Int?, lit: Int? = nil) -> CIImage? {
        struct Look: Hashable { let style: TextStyle, words, lit: Int? }
        let key = CacheKey(Look(style: self, words: words, lit: lit)), all = self.words
        if let hit = Self.cache.object(forKey: key) { return hit }
        Fonts.register
        let plain = plain
        func framesetter(_ paint: [CFString: Any], lit: Int? = nil) -> CTFramesetter {
            let text = NSMutableAttributedString(attributedString: CFAttributedStringCreate(nil, string as CFString, plain.merging(paint) { $1 } as CFDictionary))
            if let lit, let highlight, all.indices.contains(lit) {
                text.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: Self.cgColor(highlight), range: NSRange(all[lit].startIndex..<all[lit].endIndex, in: string))
            }
            if let words, let next = all.dropFirst(words).first {
                let hidden = NSRange(next.startIndex..., in: string), clear = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
                text.addAttributes([kCTForegroundColorAttributeName, kCTStrokeColorAttributeName].reduce(into: [:]) { $0[NSAttributedString.Key($1 as String)] = clear }, range: hidden)
            }
            return CTFramesetterCreateWithAttributedString(text)
        }
        let setter = framesetter([kCTForegroundColorAttributeName: Self.cgColor(color)], lit: lit)
        let (fit, pad) = measure(setter)
        let width = Int((fit.width + pad * 2).rounded(.up)), height = Int((fit.height + pad * 2).rounded(.up))
        guard fit.width > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let box = CGRect(x: pad, y: pad, width: fit.width.rounded(.up), height: fit.height.rounded(.up))
        func draw(_ setter: CTFramesetter) {
            CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box, transform: nil), nil), context)
        }
        if outline > 0 {
            // Behind the letters, and twice as wide because half of a stroke lies inside them. Unit: percent of the font size.
            context.setLineJoin(.round)
            draw(framesetter([kCTStrokeWidthAttributeName: outline * 200, kCTStrokeColorAttributeName: Self.cgColor(outlineColor)]))
        }
        draw(setter)
        guard let image = context.makeImage().map({ CIImage(cgImage: $0) }) else { return nil }
        Self.cache.setObject(image, forKey: key, cost: width * height * 4)
        return image
    }

    /// The size of `image`, without drawing it. Laying out hundreds of captions would otherwise take seconds.
    var extent: CGSize {
        Fonts.register
        let (fit, pad) = measure(CTFramesetterCreateWithAttributedString(CFAttributedStringCreate(nil, string as CFString, plain as CFDictionary)))
        return fit.width > 0 ? CGSize(width: (fit.width + pad * 2).rounded(.up), height: (fit.height + pad * 2).rounded(.up)) : .zero
    }

    private var plain: [CFString: Any] {
        var alignment = CTTextAlignment.center
        let paragraph = withUnsafeBytes(of: &alignment) {
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: $0.count, value: $0.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
        return [kCTFontAttributeName: CTFontCreateWithName(font as CFString, size, nil), kCTParagraphStyleAttributeName: paragraph]
    }

    /// The text's own size, and the room around it.
    private func measure(_ setter: CTFramesetter) -> (fit: CGSize, pad: CGFloat) {
        let limit = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        // Handwriting fonts draw outside their line box.
        return (CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, limit, nil), size * (0.3 + outline))
    }

    static func cgColor(_ color: String) -> CGColor {
        let v = UInt32(color.dropFirst(color.hasPrefix("#") ? 1 : 0), radix: 16) ?? 0xFFFFFF
        return CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}
