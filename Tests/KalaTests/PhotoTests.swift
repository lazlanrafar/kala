import CoreImage
import ImageIO
import simd
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Kala

/// Public sample files, when there are any: set PHOTO_RAW to a folder with RAW files.
private let samples: [URL] = ProcessInfo.processInfo.environment["PHOTO_RAW"].flatMap { FileManager.default.enumerator(at: URL(filePath: $0), includingPropertiesForKeys: nil) }?
    .compactMap { $0 as? URL }.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .rawImage) == true }.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []

@Suite(.serialized) @MainActor
final class PhotoTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "photo-" + UUID().uuidString)
    var shoot: URL { root.appending(path: "Bali") }
    var store: PhotoStore { PhotoStore(root: root.appending(path: "app")) }
    let context = PhotoFile.context(keeps: false)
    let files = FileManager.default

    init() throws { try files.createDirectory(at: shoot, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: root) }

    // MARK: Making and reading files

    /// Four fields of colour: red and green above, blue and grey below.
    static let fields: [[Double]] = [[200, 40, 40], [40, 180, 60], [50, 60, 200], [128, 128, 128]]

    @discardableResult
    func write(_ name: String, _ size: (Int, Int) = (120, 80), space: CFString = CGColorSpace.sRGB, orientation: Int = 1, details: [CFString: Any] = [:], draw: ((CGContext) -> Void)? = nil) throws -> URL {
        let c = CGContext(data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        if let draw { draw(c) } else {
            for (i, color) in Self.fields.enumerated() {
                c.setFillColor(CGColor(colorSpace: c.colorSpace!, components: color.map { $0 / 255 } + [1])!)
                c.fill(CGRect(x: i % 2 * size.0 / 2, y: i < 2 ? size.1 / 2 : 0, width: size.0 / 2, height: size.1 / 2))
            }
        }
        let url = shoot.appending(path: name)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let target = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType(filenameExtension: url.pathExtension)!.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, c.makeImage()!, details.merging([kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 1]) { a, _ in a } as CFDictionary)
        #expect(CGImageDestinationFinalize(target))
        return url
    }

    /// The code value at a place, as shares from the top left, as the file or picture has it in sRGB.
    func value(_ image: CGImage, _ x: Double, _ y: Double) -> SIMD3<Double> {
        var pixel = [Float](repeating: 0, count: 4)
        let picture = CIImage(cgImage: image)
        context.render(picture, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: (x * Double(image.width)).rounded(.down), y: ((1 - y) * Double(image.height)).rounded(.down), width: 1, height: 1), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return SIMD3(Double(pixel[0]), Double(pixel[1]), Double(pixel[2])) * 255
    }

    func image(_ url: URL) throws -> (CGImage, [CFString: Any]) {
        let file = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return (try #require(CGImageSourceCreateImageAtIndex(file, 0, nil)), CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any] ?? [:])
    }

    func photo(_ url: URL) throws -> Photo {
        let v = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        return Photo(url: url, bytes: v.fileSize!, changed: .distantPast, raw: v.contentType!.conforms(to: .rawImage))
    }

    /// The finished photo as a picture in sRGB with 16 bits.
    func developed(_ url: URL, _ edit: PhotoEdit, scale: Double = 1) throws -> CGImage {
        let picture = try PhotoFile(url, raw: photo(url).raw).picture(edit, scale: scale, in: context)
        return try #require(context.createCGImage(picture, from: picture.extent, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, deferred: false))
    }

    func far(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { simd_reduce_max(simd_abs(a - b)) }
    static let middles = [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)]

    func desk() -> PhotoDesk {
        let desk = PhotoDesk(store)
        desk.pressed = { false }
        return desk
    }

    func opened(_ desk: PhotoDesk, _ folder: URL? = nil) async throws {
        desk.open(folder ?? shoot)
        try await wait { !desk.loading }
    }

    func wait(_ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(done())
    }

    // MARK: Developing

    @Test func aNeutralEditChangesNothing() throws {
        for name in ["a.jpg", "b.heic", "c.png", "d.tiff"] {
            // Core Image and ImageIO decode a JPEG with a rounding of their own.
            let url = try write(name), old = try image(url).0, new = try developed(url, PhotoEdit()), near = name == "a.jpg" ? 1.1 : 0.6
            for (x, y) in Self.middles { #expect(far(value(old, x, y), value(new, x, y)) < near, "\(name) \(value(old, x, y)) \(value(new, x, y))") }
            // The colour engine runs here, on settings that cancel out.
            var passed = PhotoEdit()
            passed.grade.pivot = 0.6
            passed.grade.hue = 360
            for (x, y) in Self.middles { #expect(far(value(old, x, y), value(try developed(url, passed), x, y)) < near, "\(name)") }
        }
        // Colours outside sRGB pass too.
        let wide = try write("wide.png", space: CGColorSpace.displayP3), made = try PhotoExport(format: .tiff, wide: true).write(photo(wide), nil, to: root, in: context)
        var turned = PhotoRecord(name: "", bytes: 0)
        turned.edit.grade.hue = 360
        let worked = try PhotoExport(format: .tiff, wide: true).write(photo(wide), turned, to: root, in: context)
        for url in [made, worked] {
            let (picture, _) = try image(url)
            #expect(picture.colorSpace?.name == CGColorSpace.displayP3)
            for (i, (x, y)) in Self.middles.enumerated() {
                var pixel = [Float](repeating: 0, count: 4)
                context.render(CIImage(cgImage: picture), toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: x * 120, y: (1 - y) * 80, width: 1, height: 1), format: .RGBAf, colorSpace: PhotoFile.p3)
                for c in 0..<3 { #expect(abs(Double(pixel[c]) * 255 - Self.fields[i][c]) < 0.6, "\(url.lastPathComponent) \(pixel)") }
            }
        }
    }

    /// The same look and wheels on the same picture give the same numbers as on the timeline, where a photo keeps its sRGB code values.
    @Test func theColoursAreThoseOfTheVideoEditor() throws {
        let url = try write("a.png"), lut = root.appending(path: "warm.cube")
        try "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 0.9 0\n1 0.9 0\n0 0 0.8\n1 0 0.8\n0 0.9 0.8\n1 0.9 0.8\n".write(to: lut, atomically: true, encoding: .utf8)
        var grade = ColorGrade()
        (grade.temperature, grade.contrast, grade.saturation, grade.shadows, grade.lift.r) = (0.3, 1.2, 1.3, 0.2, 0.05)
        var withLUT = grade
        withLUT.lut = lut
        for (grade, look) in [(grade, Look.none), (ColorGrade(), .tealOrange), (withLUT, .faded)] {
            var edit = PhotoEdit(), clip = Clip()
            (edit.grade, edit.look, clip.grade, clip.look) = (grade, look, grade, look)
            let new = try developed(url, edit), wanted = through(ColorWork(clip), Self.fields.map { SIMD3(Float($0[0]), Float($0[1]), Float($0[2])) / 255 })
            for (i, (x, y)) in Self.middles.enumerated() {
                let aim = SIMD3<Double>(wanted[i]).clamped(lowerBound: .zero, upperBound: .one) * 255
                #expect(far(value(new, x, y), aim) < 0.6, "\(look) \(value(new, x, y)) \(aim)")
            }
        }
    }

    @Test func theSlidersDoWhatTheirNamesSay() throws {
        let url = try write("ramp.png", (256, 32)) { c in
            for x in 0..<256 { c.setFillColor(CGColor(srgbRed: Double(x) / 255, green: Double(x) / 255, blue: Double(x) / 255, alpha: 1)); c.fill(CGRect(x: x, y: 0, width: 1, height: 32)) }
        }
        func at(_ code: Double, _ change: (inout PhotoEdit) -> Void) throws -> SIMD3<Double> {
            var edit = PhotoEdit()
            change(&edit)
            return value(try developed(url, edit), (code + 0.5) / 256, 0.5)
        }
        // One stop is twice the light.
        func light(_ v: Double) -> Double { let c = v / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        #expect(abs(light(try at(120) { $0.exposure = 1 }.x) / light(120) - 2) < 0.03)
        #expect(try at(230) { $0.highlights = -1 }.x < 200 && at(60) { $0.highlights = -1 }.x > 59)
        #expect(try at(40) { $0.shadows = 1 }.x > 50 && at(240) { $0.shadows = 1 }.x < 241)
        #expect(try at(200) { $0.contrast = 1 }.x > 220 && at(60) { $0.contrast = 1 }.x < 40)
        let warm = try at(128) { $0.white = .init(temperature: 8000) }, cold = try at(128) { $0.white = .init(temperature: 5000) }, pink = try at(128) { $0.white = .init(tint: 40) }
        #expect(warm.x > warm.z + 10 && cold.z > cold.x + 10 && pink.y < pink.x - 5, "\(warm) \(cold) \(pink)")
        // Tones never turn around: brighter stays brighter.
        for change: (inout PhotoEdit) -> Void in [{ $0.highlights = -1 }, { $0.shadows = 1; $0.highlights = 1 }, { $0.shadows = -1 }] {
            var edit = PhotoEdit()
            change(&edit)
            let made = try developed(url, edit), steps = stride(from: 0, to: 256, by: 4).map { value(made, (Double($0) + 0.5) / 256, 0.5).x }
            #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 <= $1 + 0.3 }, "\(edit) \(steps.map { Int($0) })")
        }
    }

    @Test func sharpnessAndNoiseWorkOnDetailOnly() throws {
        var random = SystemRandomNumberGenerator()
        let url = try write("noise.png", (200, 100)) { c in
            for x in 0..<200 { for y in 0..<100 {
                let v = (x < 100 ? 0.4 : 0.6) + Double.random(in: -0.03...0.03, using: &random)
                c.setFillColor(CGColor(srgbRed: v, green: v, blue: v, alpha: 1)); c.fill(CGRect(x: x, y: y, width: 1, height: 1))
            } }
        }
        func spread(_ image: CGImage) -> Double {
            let all = (0..<60).map { value(image, 0.1 + Double($0 % 10) * 0.03, 0.2 + Double($0 / 10) * 0.1).x }, mean = all.reduce(0, +) / 60
            return (all.reduce(0) { $0 + pow($1 - mean, 2) } / 60).squareRoot()
        }
        let plain = spread(try developed(url, PhotoEdit())), calm = spread(try developed(url, PhotoEdit(noise: 1))), sharp = spread(try developed(url, PhotoEdit(sharpness: 1)))
        #expect(calm < plain * 0.7 && sharp > plain * 1.2, "\(plain) \(calm) \(sharp)")
    }

    // MARK: Orientation, straighten and crop

    @Test func orientationIsFollowed() throws {
        // The camera was turned: the pixels lie on their side, and 6 says to turn them clockwise.
        let url = try write("tall.jpg", orientation: 6), made = try developed(url, PhotoEdit())
        #expect((made.width, made.height) == (80, 120))
        for (place, field) in [((0.25, 0.25), 2), ((0.75, 0.25), 0), ((0.25, 0.75), 3), ((0.75, 0.75), 1)] {
            #expect(far(value(made, place.0, place.1), SIMD3(Self.fields[field][0], Self.fields[field][1], Self.fields[field][2])) < 4)
        }
        let small = try PhotoFile.thumbnail(photo(url), nil, 100, in: context)
        #expect(small.height > small.width && far(value(small, 0.25, 0.25), value(made, 0.25, 0.25)) < 6)
        let (out, details) = try image(PhotoExport().write(photo(url), nil, to: root, in: context))
        #expect((out.width, out.height) == (80, 120) && (details[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
    }

    @Test func cropAndStraighten() throws {
        let url = try write("a.png", (400, 200))
        let part = try developed(url, PhotoEdit(crop: Crop(left: 0.5, top: 0, right: 0.1, bottom: 0.6)))
        #expect((part.width, part.height) == (160, 80) && far(value(part, 0.5, 0.5), SIMD3(40, 180, 60)) < 1)
        for angle in [-45.0, -10, 3, 20, 45] {
            let edit = PhotoEdit(angle: angle), made = try developed(url, edit), wanted = PhotoFile.size(CGSize(width: 400, height: 200), edit)
            #expect(abs(Double(made.width) - wanted.width) <= 1.5 && abs(Double(made.height) - wanted.height) <= 1.5)
            #expect(abs(wanted.width / wanted.height - 2) < 0.001)
            // No corner is empty: each has one of the four colours.
            for (x, y) in [(0.01, 0.02), (0.99, 0.02), (0.01, 0.98), (0.99, 0.98)] {
                let corner = value(made, x, y)
                #expect(Self.fields.contains { far(corner, SIMD3($0[0], $0[1], $0[2])) < 12 }, "\(angle) \(corner)")
            }
        }
        // Clockwise: what was above the middle on the right comes down.
        let turned = try developed(url, PhotoEdit(angle: 20))
        #expect(far(value(turned, 0.95, 0.45), SIMD3(40, 180, 60)) < 2 && far(value(turned, 0.05, 0.55), SIMD3(50, 60, 200)) < 2)
        // The view shows the same part as the export.
        let edit = PhotoEdit(crop: Crop(left: 0.2, top: 0.1, right: 0.3, bottom: 0.2), angle: 7), large = try developed(url, edit), small = try developed(url, edit, scale: 0.5)
        #expect(abs(large.width - small.width * 2) <= 2 && abs(large.height - small.height * 2) <= 2)
        for shape in [0.5, 1, 2.0] { let c = Crop(shape: shape); #expect(abs((1 - c.left - c.right) / (1 - c.top - c.bottom) - shape) < 1e-9 && (c.left == 0 || c.top == 0)) }
    }

    // MARK: Export

    @Test func exportKeepsTheDetailsAndNeverReplaces() throws {
        let url = try write("IMG_1.jpg", (300, 200), orientation: 3, details: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:30 17:45:10", kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifLensModel: "23mm"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Test", kCGImagePropertyTIFFModel: "Camera 1", kCGImagePropertyTIFFCopyright: "Me"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCKeywords: ["beach"], kCGImagePropertyIPTCCity: "Canggu"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 8.65, kCGImagePropertyGPSLatitudeRef: "S", kCGImagePropertyGPSLongitude: 115.13, kCGImagePropertyGPSLongitudeRef: "E"],
        ])
        let before = try Data(contentsOf: url)
        for format in PhotoExport.Format.allCases {
            let out = try PhotoExport(format: format, edge: 150).write(photo(url), nil, to: shoot, in: context), (picture, all) = try image(out)
            #expect(max(picture.width, picture.height) == 150 && picture.bitsPerComponent == (format == .tiff ? 16 : 8) && picture.colorSpace?.name == CGColorSpace.sRGB, "\(format)")
            let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:], iptc = all[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
            #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:12:30 17:45:10" && exif[kCGImagePropertyExifFNumber] as? Double == 2.8 && exif[kCGImagePropertyExifLensModel] as? String == "23mm", "\(format)")
            #expect(tiff[kCGImagePropertyTIFFModel] as? String == "Camera 1" && tiff[kCGImagePropertyTIFFCopyright] as? String == "Me", "\(format)")
            #expect(all[kCGImagePropertyGPSDictionary] == nil && iptc[kCGImagePropertyIPTCCity] == nil, "\(format)")
            #expect((all[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
            if format == .jpeg { #expect(out.lastPathComponent == "IMG_1 (1).jpg" && (iptc[kCGImagePropertyIPTCKeywords] as? [String]) == ["beach"]) }
        }
        let placed = try PhotoExport(location: true).write(photo(url), nil, to: shoot, in: context), gps = try image(placed).1[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        #expect(placed.lastPathComponent == "IMG_1 (2).jpg" && gps?[kCGImagePropertyGPSLatitude] as? Double == 8.65)
        // A small photo is not blown up, and the original is as it was.
        #expect(try image(PhotoExport(edge: 4000).write(photo(url), nil, to: root, in: context)).0.width == 300)
        #expect(try Data(contentsOf: url) == before)
        #expect(try files.contentsOfDirectory(atPath: shoot.path).allSatisfy { !$0.hasPrefix(".") })
    }

    @Test func theSelectionIsExported() async throws {
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try write(name) }
        try Data("no picture".utf8).write(to: shoot.appending(path: "broken.jpg"))
        let desk = desk(), out = root.appending(path: "out")
        try files.createDirectory(at: out, withIntermediateDirectories: true)
        try await opened(desk)
        desk.selectAll()
        desk.export(PhotoExport(), to: out)
        #expect(desk.progress?.total == 4)
        await desk.exported()
        #expect(desk.outcome?.files.map(\.lastPathComponent) == ["a.jpg", "b.jpg", "c.jpg"] && desk.outcome?.failed.count == 1 && desk.progress == nil)
        #expect(try files.contentsOfDirectory(atPath: out.path).sorted() == ["a.jpg", "b.jpg", "c.jpg"])
        // A LUT that is gone would change the picture without a word.
        desk.select(desk.photos[0])
        desk.change("LUT") { $0.grade.lut = self.root.appending(path: "gone.cube") }
        desk.export(PhotoExport(), to: out)
        await desk.exported()
        #expect(desk.outcome?.files.isEmpty == true && desk.outcome?.failed.first?.contains("gone.cube") == true)
    }

    // MARK: Ratings and edits

    @Test func recordsComeBack() async throws {
        for (i, name) in ["a.jpg", "b.jpg", "day 2/c.jpg"].enumerated() { try write(name, (120 + i, 80)) }
        let first = desk()
        try await opened(first)
        #expect(first.photos.map(\.name) == ["a.jpg", "b.jpg", "c.jpg"])
        var edit = PhotoEdit(exposure: 0.7, white: .init(temperature: 5200, tint: -8), highlights: -0.4, shadows: 0.3, contrast: 0.1, sharpness: 0.6, noise: 0.2, look: .amber, crop: Crop(left: 0.1), angle: 2.5)
        edit.grade.gain.r = 1.2
        first.select(first.photos[2])
        first.change("All") { $0 = edit }
        first.rate(4)
        first.flag(.pick)
        #expect(first.saveNow())
        let again = desk()
        try await opened(again)
        let record = again.record(again.photos[2])
        #expect(record.edit == edit && record.stars == 4 && record.flag == .pick && record.hash != nil && record.decoder == nil)
        #expect(again.records.count == 1 && again.recent.map(\.url.lastPathComponent) == ["Bali"])
        // Old and new fields: what is missing takes its default.
        let old = try JSONDecoder().decode(PhotoSheet.self, from: Data(#"{"version": 1, "folder": "/x", "photos": [{"name": "a.jpg", "bytes": 3, "edit": {"exposure": 1}}]}"#.utf8))
        #expect(old.photos[0].edit == PhotoEdit(exposure: 1) && old.photos[0].stars == 0)
        // Only looking writes nothing, and nothing stands next to the photos.
        let sheets = try files.contentsOfDirectory(atPath: store.root.appending(path: "sheets").path)
        #expect(sheets.count == 1 && sheets[0].hasPrefix("day 2-"))
        #expect(Set(try files.subpathsOfDirectory(atPath: shoot.path)) == ["a.jpg", "b.jpg", "day 2", "day 2/c.jpg"])
    }

    @Test func aMovedFileKeepsItsRecord() async throws {
        let url = try write("a.jpg"), same = try write("b.jpg", (100, 80)), desk = desk()
        try await opened(desk)
        desk.select(desk.photos[0])
        desk.rate(5)
        #expect(desk.saveNow())
        let moved = root.appending(path: "Elsewhere/renamed.jpg")
        try files.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: url, to: moved)
        // Another photo with the old name is not the old photo.
        try files.moveItem(at: same, to: url)
        try await opened(desk)
        #expect(desk.record(desk.photos[0]).stars == 0)
        desk.select(desk.photos[0])
        desk.rate(2)
        try await opened(desk, moved.deletingLastPathComponent())
        try await wait { desk.record(desk.photos[0]).stars == 5 }
        // Both are there in the sheet of the first folder.
        #expect(desk.saveNow())
        let sheet = try JSONDecoder().decode(PhotoSheet.self, from: Data(contentsOf: store.file(shoot)))
        #expect(sheet.photos.map(\.stars).sorted() == [2, 5])
    }

    @Test func aDamagedSheetIsKept() async throws {
        try write("a.jpg")
        let file = store.file(shoot), junk = Data("{ not json".utf8)
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try junk.write(to: file)
        let desk = desk()
        try await opened(desk)
        #expect(desk.alert?.contains("could not be read") == true)
        desk.select(desk.photos[0])
        desk.rate(3)
        #expect(desk.saveNow())
        let aside = try #require(try files.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil).first { $0.lastPathComponent.contains("unreadable") })
        #expect(try Data(contentsOf: aside) == junk)
        // One of a newer Kala stays, and is not changed.
        let newer = Data(#"{"version": 99, "folder": "x", "photos": []}"#.utf8)
        try newer.write(to: file)
        try await opened(desk)
        desk.select(desk.photos[0])
        desk.rate(1)
        #expect(desk.record(desk.photos[0]).stars == 0 && desk.saveNow())
        #expect(try Data(contentsOf: file) == newer)
    }

    @Test func undoAndRedo() async throws {
        for name in ["a.jpg", "b.jpg"] { try write(name) }
        let desk = desk()
        try await opened(desk)
        let (a, b) = (desk.photos[0], desk.photos[1])
        desk.select(a)
        var held = true
        desk.pressed = { held }
        for i in 1...10 { desk.change("Exposure", key: "Exposure") { $0.exposure = Double(i) / 10 } }
        held = false
        desk.press += 1
        desk.change("Exposure", key: "Exposure") { $0.exposure = 2 }
        #expect(desk.undoName == "Exposure")
        desk.undo()
        #expect(desk.record(a).edit.exposure == 1)
        desk.undo()
        #expect(desk.record(a).edit == PhotoEdit() && desk.undoName == nil && desk.redoName == "Exposure")
        desk.redo(); desk.redo()
        #expect(desk.record(a).edit.exposure == 2)
        // The same slider of another photo is another step.
        desk.change("Exposure", key: "Exposure") { $0.exposure = 2.1 }
        desk.select(b)
        desk.change("Exposure", key: "Exposure") { $0.exposure = -1 }
        desk.undo()
        #expect(desk.record(b).edit.exposure == 0 && desk.record(a).edit.exposure == 2.1)
        desk.selectAll()
        desk.rate(3)
        desk.undo()
        #expect(desk.record(a).stars == 0 && desk.record(b).stars == 0)
    }

    @Test func settingsArePasted() async throws {
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try write(name) }
        let desk = desk()
        try await opened(desk)
        let photos = desk.photos
        desk.select(photos[1])
        desk.change("x") { $0.white = .init(temperature: 7000); $0.angle = 3 }
        desk.select(photos[0])
        desk.change("x") { $0.exposure = 1; $0.white = .init(temperature: 5000); $0.crop = Crop(left: 0.2); $0.look = .mono }
        desk.copy()
        desk.select(photos[1])
        desk.select(photos[2], adding: true)
        desk.pastesWhite = false
        desk.paste()
        #expect(desk.record(photos[1]).edit == PhotoEdit(exposure: 1, white: .init(temperature: 7000), look: .mono, angle: 3))
        #expect(desk.record(photos[2]).edit == PhotoEdit(exposure: 1, look: .mono))
        desk.undo()
        #expect(desk.record(photos[2]).edit == PhotoEdit() && desk.record(photos[1]).edit.white?.temperature == 7000)
        (desk.pastesWhite, desk.pastesShape) = (true, true)
        desk.paste()
        #expect(desk.record(photos[2]).edit == desk.record(photos[0]).edit)
        // The colours of a clip from the video editor.
        var clip = Clip(look: .night)
        clip.grade.saturation = 0.5
        desk.clip = { clip }
        desk.pasteClip()
        #expect(desk.record(photos[2]).edit.look == .night && desk.record(photos[2]).edit.grade.saturation == 0.5 && desk.record(photos[2]).edit.exposure == 1)
    }

    @Test func ratingFilterAndKeys() async throws {
        for i in 1...6 { try write("\(i).jpg") }
        let desk = desk()
        try await opened(desk)
        func press(_ key: String, _ code: UInt16 = 0) { #expect(desk.handle(key, code)) }
        press("", 124)
        #expect(desk.current?.name == "1.jpg")
        press("p"); press("5"); press("", 124); press("x"); press("", 124); press("3")
        desk.columns = 3
        press("", 125)
        #expect(desk.current?.name == "6.jpg")
        press("", 126)
        desk.mark = .pick
        #expect(desk.shown.map(\.name) == ["1.jpg"])
        desk.mark = .reject
        #expect(desk.shown.map(\.name) == ["2.jpg"])
        (desk.mark, desk.stars) = (.all, 3)
        #expect(desk.shown.map(\.name) == ["1.jpg", "3.jpg"])
        (desk.mark, desk.stars) = (.none, 0)
        #expect(desk.shown.map(\.name) == ["3.jpg", "4.jpg", "5.jpg", "6.jpg"])
        // A photo that leaves the filter makes room for the next.
        desk.select(desk.shown[1])
        press("", 36)
        #expect(desk.large)
        press("x")
        #expect(desk.current?.name == "5.jpg" && desk.shown.count == 3)
        desk.undo()
        #expect(desk.current?.name == "4.jpg")
        press("c")
        #expect(desk.cropping)
        press("", 53)
        #expect(!desk.cropping && desk.large)
        press("", 53)
        #expect(!desk.large)
        desk.mark = .all
        press("p"); press("p")
        #expect(desk.records[desk.photos[3].url]?.flag == nil)
        desk.select(desk.photos[2]); desk.select(desk.photos[5], to: true)
        #expect(desk.targets.count == 4)
    }

    @Test func aFolderThatDisappears() async throws {
        try write("a.jpg"); try write("b.jpg")
        let desk = desk(), away = root.appending(path: "away")
        try await opened(desk)
        desk.select(desk.photos[0])
        desk.large = true
        desk.rate(4)
        #expect(desk.saveNow())
        try files.moveItem(at: shoot, to: away)
        desk.refresh()
        try await wait { desk.missing }
        #expect(!desk.large && !desk.handle("p", 0))
        try files.moveItem(at: away, to: shoot)
        desk.refresh()
        try await wait { !desk.missing }
        #expect(desk.record(desk.photos[0]).stars == 4)
        // One file less, one more.
        try files.removeItem(at: shoot.appending(path: "a.jpg"))
        try write("c.jpg")
        desk.refresh()
        try await wait { !desk.loading }
        #expect(desk.photos.map(\.name) == ["b.jpg", "c.jpg"])
        desk.stage.show(.init(photo: Photo(url: shoot.appending(path: "a.jpg"), bytes: 1, changed: .now, raw: false), edit: PhotoEdit(), room: CGSize(width: 100, height: 100)))
        await desk.stage.settled()
        #expect(desk.stage.shown?.image == nil && desk.stage.shown?.problem?.contains("not there") == true)
        desk.close()
        // Moved for good: the recent entry follows.
        try files.moveItem(at: shoot, to: away)
        desk.open(try #require(desk.recent.first))
        try await wait { !desk.loading }
        #expect(desk.photos.count == 2 && !desk.missing && desk.recent.count == 1)
    }

    @Test func onlyTheLatestWishIsDrawn() async throws {
        let photo = try photo(write("big.jpg", (3000, 2000))), stage = PhotoStage()
        for i in 0..<200 { stage.show(.init(photo: photo, edit: PhotoEdit(exposure: Double(i) / 400), room: CGSize(width: 600, height: 400))) }
        await stage.settled()
        #expect(stage.drawn <= 2)
        let made = try #require(stage.shown?.image), wanted = try developed(photo.url, PhotoEdit(exposure: 199.0 / 400))
        #expect(made.width >= 600 && made.width < 800 && far(value(made, 0.8, 0.8), value(wanted, 0.8, 0.8)) < 2)
        stage.show(nil)
        #expect(stage.shown == nil)
    }

    @Test func pictureForTheGridShowsTheEditAndStopsWhenNobodyWaits() async throws {
        let photo = try photo(write("a.jpg", (900, 600))), thumbs = PhotoThumbs()
        let plain = try await thumbs.image(photo, nil)
        #expect(max(plain.width, plain.height) == PhotoThumbs.size && thumbs.ready(photo, nil) != nil)
        var record = PhotoRecord(name: "a.jpg", bytes: photo.bytes)
        record.edit.look = .mono
        let grey = value(try await thumbs.image(photo, record), 0.2, 0.2)
        #expect(abs(grey.x - grey.z) < 2)
        let gone = Task { try await thumbs.image(photo, PhotoRecord(name: "", bytes: 1, edit: PhotoEdit(exposure: 2))) }
        gone.cancel()
        await #expect(throws: CancellationError.self) { try await gone.value }
    }

    // MARK: RAW

    @Test(.enabled(if: !samples.isEmpty)) func rawFiles() async throws {
        for url in samples {
            let photo = try photo(url), file = try PhotoFile(url, raw: true), small = try file.picture(PhotoEdit(), scale: 0.1, in: context)
            #expect(abs(small.extent.width / small.extent.height - file.base.size.width / file.base.size.height) < 0.02, "\(url.lastPathComponent)")
            #expect(file.base.lost == nil && file.version != nil)
            let camera = try #require(PhotoFile.stored(url, 400))
            #expect((camera.width > camera.height) == (file.base.size.width > file.base.size.height))
            // As shot, said out loud, is as shot. And warmer is warmer.
            let plain = try mean(file.picture(PhotoEdit(), scale: 0.1, in: context)), said = try mean(file.picture(PhotoEdit(white: file.base.white, sharpness: file.base.sharpness, noise: file.base.noise), scale: 0.1, in: context))
            #expect(far(plain, said) < 0.002, "\(url.lastPathComponent) \(plain) \(said)")
            var warmer = file.base.white
            warmer.temperature += 1500
            let warm = try mean(file.picture(PhotoEdit(white: warmer), scale: 0.1, in: context)), bright = try mean(file.picture(PhotoEdit(exposure: 1), scale: 0.1, in: context))
            #expect(warm.x / warm.z > plain.x / plain.z && bright.y > plain.y * 1.2, "\(url.lastPathComponent)")
            // An old version is used again, and one that is gone is told.
            let old = try #require(CIRAWFilter(imageURL: url)?.supportedDecoderVersions.first?.rawValue)
            #expect(try PhotoFile(url, raw: true, decoder: old).version == old && PhotoFile(url, raw: true, decoder: "3").base.lost == "3")
            let written = try store.write([photo: PhotoRecord(name: photo.name, bytes: photo.bytes, edit: PhotoEdit(exposure: 1))], others: [], in: root)
            #expect(written[photo]?.decoder == file.version)
        }
        let out = try PhotoExport(edge: 1600).write(photo(samples[0]), nil, to: root, in: context), (picture, all) = try image(out)
        #expect(max(picture.width, picture.height) == 1600 && ((all[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String)?.isEmpty == false && all[kCGImagePropertyExifDictionary] != nil)
    }

    private func mean(_ image: CIImage) throws -> SIMD3<Double> {
        let filter = CIFilter.areaAverage()
        (filter.inputImage, filter.extent) = (image, image.extent)
        var pixel = [Float](repeating: 0, count: 4)
        context.render(filter.outputImage!, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: PhotoFile.light)
        return SIMD3(Double(pixel[0]), Double(pixel[1]), Double(pixel[2]))
    }

    /// Prints how long a slider takes to show, and the memory with the large file open and closed.
    @Test(.enabled(if: !samples.isEmpty)) func speedAndMemory() async throws {
        func memory() -> Int {
            var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
            _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
            return Int(info.phys_footprint / 1_000_000)
        }
        let stage = PhotoStage(), room = CGSize(width: 2400, height: 1500), start = memory()
        for url in samples {
            let photo = try photo(url)
            func time(_ change: (inout PhotoStage.Wish) -> Void) async -> Int {
                var wish = PhotoStage.Wish(photo: photo, edit: PhotoEdit(), room: room)
                change(&wish)
                let from = ContinuousClock.now
                stage.show(wish)
                await stage.settled()
                return Int((ContinuousClock.now - from) / .milliseconds(1))
            }
            let first = await time { _ in }
            var light: [Int] = [], color: [Int] = [], noise: [Int] = [], angle: [Int] = []
            for i in 1...8 {
                light.append(await time { $0.edit.exposure = Double(i) / 10 })
                color.append(await time { $0.edit.exposure = 0.8; $0.edit.look = .tealOrange; $0.edit.shadows = Double(i) / 10; $0.edit.highlights = -0.5 })
                noise.append(await time { $0.edit.noise = Double(i) / 10 })
                angle.append(await time { $0.edit.angle = Double(i) })
            }
            let full = await time { $0.spot = CGPoint(x: 0.5, y: 0.5) }, pan = await time { $0.spot = CGPoint(x: 0.6, y: 0.5) }
            let size = stage.shown!.size
            print("TIMING \(url.lastPathComponent) \(Int(size.width * size.height / 1e6)) MP: first \(first) ms, exposure \(light.sorted()[4]), colour \(color.sorted()[4]), noise \(noise.sorted()[4]), straighten \(angle.sorted()[4]), full size \(full), pan \(pan), memory \(memory()) MB (start \(start))")
        }
        stage.rest()
        try await Task.sleep(for: .seconds(1))
        print("TIMING memory after closing \(memory()) MB")
        for url in samples {
            let from = ContinuousClock.now
            _ = try PhotoFile.thumbnail(photo(url), nil, PhotoThumbs.size, in: context)
            let middle = ContinuousClock.now
            _ = try PhotoFile.thumbnail(photo(url), PhotoRecord(name: "", bytes: 0, edit: PhotoEdit(exposure: 1)), PhotoThumbs.size, in: context)
            let last = ContinuousClock.now
            _ = try PhotoExport().write(photo(url), PhotoRecord(name: "", bytes: 0, edit: PhotoEdit(exposure: 1, look: .faded)), to: root, in: context)
            print("TIMING \(url.lastPathComponent): grid \((middle - from) / .milliseconds(1)) ms, grid with edit \((last - middle) / .milliseconds(1)) ms, export \((ContinuousClock.now - last) / .milliseconds(1)) ms")
        }
        print("TIMING memory at the end \(memory()) MB")
    }
}
