import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

/// What a photo is before any edit.
struct PhotoBase: Equatable {
    /// Upright, in pixels.
    var size: CGSize
    var white = PhotoEdit.White()
    var sharpness = 0.0, noise = 0.0
    /// The RAW version the photo was finished with, when this macOS no longer has it.
    var lost: String?
}

/// An open photo, drawn with any settings. Belongs to one queue or actor at a time.
///
/// Light is linear sRGB without limits. RAW settings are made on the data of the sensor. The tones and the colour work then get
/// sRGB code values: that is what the timeline gives them for a photo, so the same look on the same picture is the same in both.
final class PhotoFile {
    static let light = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    static let code = CGColorSpace(name: CGColorSpace.extendedSRGB)!
    static let p3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// Make one for each photo: a context holds on to gigabytes after large RAW files, also when its caches are cleared.
    /// `keeps` is for a view that draws the same photo again and again.
    static func context(keeps: Bool) -> CIContext {
        CIContext(options: [.workingColorSpace: light, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: keeps, .memoryTarget: 1024])
    }

    let url: URL
    let base: PhotoBase
    private let raw: CIRAWFilter?
    private let full: CIImage?
    /// A picture that is not RAW, at the scale of the view: the large one need not be read for every move of a slider.
    private var small: (scale: Double, image: CIImage)?
    /// The last picture with all colours, before it was turned.
    private var upright: (edit: PhotoEdit, scale: Double, image: CIImage)?

    init(_ url: URL, raw isRaw: Bool, decoder: String? = nil) throws {
        self.url = url
        if isRaw {
            guard let raw = CIRAWFilter(imageURL: url), raw.nativeSize.width > 0 else { throw EngineError("macOS cannot develop this RAW file.") }
            var lost: String?
            if let decoder {
                if let version = raw.supportedDecoderVersions.first(where: { $0.rawValue == decoder }) { raw.decoderVersion = version } else { lost = decoder }
            }
            let turned = raw.orientation.rawValue > 4
            base = PhotoBase(size: turned ? CGSize(width: raw.nativeSize.height, height: raw.nativeSize.width) : raw.nativeSize,
                             white: .init(temperature: Double(raw.neutralTemperature), tint: Double(raw.neutralTint)),
                             sharpness: Double(raw.sharpnessAmount), noise: Double(raw.luminanceNoiseReductionAmount), lost: lost)
            (self.raw, full) = (raw, nil)
        } else {
            guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]), !image.extent.isEmpty, !image.extent.isInfinite else { throw EngineError("This file cannot be opened.") }
            base = PhotoBase(size: image.extent.size)
            (raw, full) = (nil, image)
        }
    }

    /// The RAW version this photo is drawn with.
    var version: String? { raw?.decoderVersion.rawValue }
    /// The one macOS uses for a new edit of this file.
    static func decoder(_ url: URL) -> String? { CIRAWFilter(imageURL: url)?.decoderVersion.rawValue }

    /// The photo with its edit. `scale` is below 1 for a view. `whole` leaves the crop out, to change it.
    func picture(_ edit: PhotoEdit, scale: Double = 1, whole: Bool = false, in context: CIContext) throws -> CIImage {
        let scale = min(scale, 1), shape = whole ? PhotoEdit(angle: edit.angle) : edit.shape
        guard edit.angle != 0, scale < 1 else { return Self.cut(try coloured(edit, scale, context), shape) }
        // Core Image would work out the whole RAW picture again for every angle, and keep each one: gigabytes after a few moves.
        var plain = edit
        (plain.crop, plain.angle) = (nil, 0)
        if upright?.edit != plain || upright?.scale != scale { upright = (plain, scale, try fixed(coloured(edit, scale, context), context)) }
        return Self.cut(upright!.image, shape)
    }

    private func coloured(_ edit: PhotoEdit, _ scale: Double, _ context: CIContext) throws -> CIImage {
        var image = try developed(edit, scale, context)
        let tones = ColorGrade(contrast: 1 + edit.contrast / 2, shadows: edit.shadows, highlights: edit.highlights)
        if tones != ColorGrade() || edit.grade != ColorGrade() || edit.look != .none {
            // Without a colour space Core Image hands the kernel the numbers as they are.
            image = image.matchedFromWorkingSpace(to: Self.code) ?? image
            image = ColorWork(tones).apply(to: image)
            image = ColorWork(edit.grade, edit.look).apply(to: image)
            image = image.matchedToWorkingSpace(from: Self.code) ?? image
        }
        return image
    }

    private func developed(_ edit: PhotoEdit, _ scale: Double, _ context: CIContext) throws -> CIImage {
        if let raw {
            raw.scaleFactor = Float(scale)
            raw.exposure = Float(edit.exposure)
            let white = edit.white ?? base.white
            (raw.neutralTemperature, raw.neutralTint) = (Float(white.temperature), Float(white.tint))
            raw.sharpnessAmount = Float(edit.sharpness ?? base.sharpness)
            raw.luminanceNoiseReductionAmount = Float(edit.noise ?? base.noise)
            // Light above white, for Highlights to bring back. All or nothing: every other amount means reading the photo again.
            // With the tones of the phone in the file it would darken the whole picture.
            raw.extendedDynamicRangeAmount = edit.highlights < 0 && !raw.isLocalToneMapSupported ? 1 : 0
            guard let image = raw.outputImage else { throw EngineError("macOS cannot develop this RAW file.") }
            return image
        }
        var image = try sized(scale, context)
        if let noise = edit.noise, noise > 0 {
            let filter = CIFilter.noiseReduction()
            (filter.inputImage, filter.noiseLevel, filter.sharpness) = (image, Float(noise * 0.1), 0)
            image = filter.outputImage?.cropped(to: image.extent) ?? image
        }
        if edit.exposure != 0 {
            let filter = CIFilter.exposureAdjust()
            (filter.inputImage, filter.ev) = (image, Float(edit.exposure))
            image = filter.outputImage ?? image
        }
        if let white = edit.white, white != base.white {
            let filter = CIFilter.temperatureAndTint()
            (filter.inputImage, filter.neutral, filter.targetNeutral) = (image, CIVector(x: white.temperature, y: white.tint), CIVector(x: base.white.temperature, y: base.white.tint))
            image = filter.outputImage ?? image
        }
        if let sharpness = edit.sharpness, sharpness > 0 {
            let filter = CIFilter.sharpenLuminance()
            (filter.inputImage, filter.sharpness, filter.radius) = (image.clampedToExtent(), Float(sharpness), Float(1.7 * scale))
            image = filter.outputImage?.cropped(to: image.extent) ?? image
        }
        return image
    }

    private func sized(_ scale: Double, _ context: CIContext) throws -> CIImage {
        guard let full else { throw EngineError("This file cannot be opened.") }
        if scale == 1 { small = nil; return full }
        if let small, small.scale == scale { return small.image }
        small = (scale, try fixed(Self.shrunk(full, scale), context))
        return small!.image
    }

    /// The picture drawn now, instead of a recipe for it.
    private func fixed(_ image: CIImage, _ context: CIContext) throws -> CIImage {
        guard let made = context.createCGImage(image, from: image.extent, format: .RGBAh, colorSpace: Self.light, deferred: false) else { throw EngineError("The picture could not be drawn.") }
        return CIImage(cgImage: made)
    }

    static func shrunk(_ image: CIImage, _ scale: Double) -> CIImage {
        guard scale < 1 else { return image }
        let filter = CIFilter.lanczosScaleTransform(), size = CGSize(width: max(1, (image.extent.width * scale).rounded()), height: max(1, (image.extent.height * scale).rounded()))
        // Beyond the edge the filter would mix in nothing.
        (filter.inputImage, filter.scale, filter.aspectRatio) = (image.clampedToExtent(), Float(size.height / image.extent.height), Float(size.width / image.extent.width / (size.height / image.extent.height)))
        return (filter.outputImage ?? image).cropped(to: CGRect(origin: .zero, size: size))
    }

    // MARK: Straighten and crop

    /// How much smaller the frame gets, so that a turned picture leaves no empty corner in it.
    static func shrink(_ size: CGSize, _ degrees: Double) -> Double {
        let a = abs(degrees) * .pi / 180, long = max(size.width / size.height, size.height / size.width)
        return 1 / (cos(a) + long * sin(a))
    }

    private static func cut(_ image: CIImage, _ edit: PhotoEdit) -> CIImage {
        guard edit.angle != 0 || edit.crop != nil else { return image }
        var image = image, frame = image.extent
        if edit.angle != 0 {
            let part = shrink(frame.size, edit.angle), middle = CGPoint(x: frame.midX, y: frame.midY)
            image = image.clampedToExtent().transformed(by: CGAffineTransform(translationX: middle.x, y: middle.y).rotated(by: -edit.angle * .pi / 180).translatedBy(x: -middle.x, y: -middle.y), highQualityDownsample: false)
            frame = CGRect(x: middle.x - frame.width * part / 2, y: middle.y - frame.height * part / 2, width: frame.width * part, height: frame.height * part)
        }
        let kept = (edit.crop ?? Crop()).kept(of: frame), corner = CGPoint(x: kept.minX.rounded(), y: kept.minY.rounded())
        let box = CGRect(x: corner.x, y: corner.y, width: max(1, kept.maxX.rounded() - corner.x), height: max(1, kept.maxY.rounded() - corner.y))
        return image.cropped(to: box).transformed(by: CGAffineTransform(translationX: -box.minX, y: -box.minY))
    }

    /// The size in pixels of the finished photo.
    static func size(_ size: CGSize, _ edit: PhotoEdit, whole: Bool = false) -> CGSize {
        let part = shrink(size, edit.angle), crop = whole ? Crop() : edit.crop ?? Crop()
        return CGSize(width: size.width * part * (1 - crop.left - crop.right), height: size.height * part * (1 - crop.top - crop.bottom))
    }

    // MARK: Pictures in the file

    /// The picture a camera stored in the file, upright and at most `size` long. Fast, also for RAW.
    static func stored(_ url: URL, _ size: Int) -> CGImage? {
        guard let file = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        func read(_ how: CFString) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(file, 0, [how: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: size] as [CFString: Any] as CFDictionary)
        }
        let image = read(kCGImageSourceCreateThumbnailFromImageIfAbsent)
        // Many files hold a picture of only 160 points.
        return image.map { max($0.width, $0.height) < size * 2 / 3 } == false ? image : read(kCGImageSourceCreateThumbnailFromImageAlways) ?? image
    }

    /// The photo with its edit, at most `size` long, for the grid.
    static func thumbnail(_ photo: Photo, _ record: PhotoRecord?, _ size: Int) throws -> CGImage {
        if let record, record.edit != PhotoEdit(), let file = try? PhotoFile(photo.url, raw: photo.raw, decoder: record.decoder) {
            let context = context(keeps: false), whole = Self.size(file.base.size, record.edit), scale = min(1, Double(size) / max(whole.width, whole.height))
            if let image = try? file.picture(record.edit, scale: scale, in: context), let made = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: p3, deferred: false) { return made }
        }
        guard let image = stored(photo.url, size) else { throw EngineError("This file cannot be opened.") }
        return image
    }

    /// "24 MP, X-T3, 35 mm, f/2.8, 1/250 s, ISO 400", with what the file tells.
    static func facts(_ url: URL, _ size: CGSize) -> String {
        let all = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        func number(_ key: CFString) -> Double? { (exif[key] as? Double).flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
        let short = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en"))
        return [
            (Double(size.width * size.height) / 1e6).formatted(short) + " MP",
            tiff[kCGImagePropertyTIFFModel] as? String,
            number(kCGImagePropertyExifFocalLength).map { $0.formatted(short) + " mm" },
            number(kCGImagePropertyExifFNumber).map { "f/" + $0.formatted(short) },
            number(kCGImagePropertyExifExposureTime).map { $0 < 0.4 ? "1/\(Int((1 / $0).rounded())) s" : $0.formatted(short) + " s" },
            (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first.map { "ISO \($0)" },
        ].compactMap(\.self).joined(separator: "  ·  ")
    }
}

extension ColorWork {
    init(_ grade: ColorGrade, _ look: Look = .none) {
        var clip = Clip()
        (clip.grade, clip.look) = (grade, look)
        self.init(clip)
    }
}

// MARK: Export

struct PhotoExport: Equatable {
    enum Format: String, CaseIterable {
        case jpeg = "JPEG", heic = "HEIC", tiff = "TIFF (16-bit)"
        var type: UTType { switch self { case .jpeg: .jpeg; case .heic: .heic; case .tiff: .tiff } }
    }
    var format = Format.jpeg
    /// 0 to 1, not for TIFF.
    var quality = 0.9
    /// The longest side in pixels at most. nil keeps the size.
    var edge: Int?
    var wide = false
    var location = false

    /// Writes one finished photo into `folder` under a free name. Never replaces a file.
    func write(_ photo: Photo, _ record: PhotoRecord?, to folder: URL) throws -> URL {
        let edit = record?.edit ?? PhotoEdit(), files = FileManager.default, context = PhotoFile.context(keeps: false)
        if let lut = edit.grade.lut { _ = try CubeFile.cached(lut) }
        let file = try PhotoFile(photo.url, raw: photo.raw, decoder: record?.decoder)
        var image = try file.picture(edit, in: context)
        if let edge { image = PhotoFile.shrunk(image, Double(edge) / max(image.extent.width, image.extent.height)) }
        if format == .jpeg { image = image.composited(over: CIImage(color: .white).cropped(to: image.extent)) }
        guard let made = context.createCGImage(image, from: image.extent, format: format == .tiff ? .RGBA16 : .RGBA8, colorSpace: wide ? PhotoFile.p3 : CGColorSpace(name: CGColorSpace.sRGB)!, deferred: false)
        else { throw EngineError("The picture could not be drawn.") }

        let half = folder.appending(path: ".\(UUID().uuidString).\(format.type.preferredFilenameExtension!)")
        defer { try? files.removeItem(at: half) }
        guard let target = CGImageDestinationCreateWithURL(half as CFURL, format.type.identifier as CFString, 1, nil) else { throw EngineError("Kala cannot write in this folder.") }
        CGImageDestinationAddImage(target, made, details(photo.url) as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw EngineError("The file could not be written. Is there room on the drive?") }
        let name = photo.url.deletingPathExtension().lastPathComponent
        for n in 0... {
            let place = folder.appending(path: (n == 0 ? name : "\(name) (\(n))") + "." + (format == .jpeg ? "jpg" : format.type.preferredFilenameExtension!))
            if files.fileExists(atPath: place.path) { continue }
            do { try files.moveItem(at: half, to: place); return place } catch CocoaError.fileWriteFileExists { continue }
        }
        fatalError()
    }

    /// Date, camera, lens, author and words of the original. The pixels are upright already.
    private func details(_ url: URL) -> [CFString: Any] {
        let old = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        var new: [CFString: Any] = [kCGImagePropertyOrientation: 1, kCGImageDestinationLossyCompressionQuality: quality]
        var tiff = (old[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]).filter {
            // The rest tells how the pixels of the original were stored.
            [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime, kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright, kCGImagePropertyTIFFImageDescription].contains($0.key)
        }
        tiff[kCGImagePropertyTIFFOrientation] = 1
        tiff[kCGImagePropertyTIFFSoftware] = "Kala"
        if format == .tiff { tiff[kCGImagePropertyTIFFCompression] = 5 }
        new[kCGImagePropertyTIFFDictionary] = tiff
        new[kCGImagePropertyExifDictionary] = (old[kCGImagePropertyExifDictionary] as? [CFString: Any])?.filter {
            ![kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace, kCGImagePropertyExifMakerNote, kCGImagePropertyExifCompressedBitsPerPixel, kCGImagePropertyExifComponentsConfiguration].contains($0.key)
        }
        new[kCGImagePropertyExifAuxDictionary] = old[kCGImagePropertyExifAuxDictionary]
        new[kCGImagePropertyIPTCDictionary] = (old[kCGImagePropertyIPTCDictionary] as? [CFString: Any])?.filter {
            location || ![kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCProvinceState, kCGImagePropertyIPTCCountryPrimaryLocationCode, kCGImagePropertyIPTCCountryPrimaryLocationName,
                          kCGImagePropertyIPTCContentLocationCode, kCGImagePropertyIPTCContentLocationName].contains($0.key)
        }
        if location { new[kCGImagePropertyGPSDictionary] = old[kCGImagePropertyGPSDictionary] }
        return new
    }
}
