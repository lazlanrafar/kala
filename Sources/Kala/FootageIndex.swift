import AVFoundation
import CoreImage
import CryptoKit
import ImageIO
import SoundAnalysis
import UniformTypeIdentifiers

/// Reads the user's folders into the index. Files are only read, never changed.
struct FootageIndexer: Sendable {
    let store: FootageStore
    /// Waits here between pictures while the Mac is needed for something else.
    var rest: @Sendable () async -> Void = {}
    /// Words that were said are wanted too.
    var listens = false
    private var support: FootageSupport { FootageSupport(store: store, listens: listens) }

    // MARK: Folders

    /// Small copies that cameras write next to the real files.
    private static let skipped: Set<String> = ["THMBNL", "SUB"]

    /// Finds new, changed, moved and deleted files, and takes what `.kala` knows of them. Reads names and sizes only, and a few megabytes of a file that may be a known one.
    @discardableResult
    func scan(_ volume: Volume, _ path: String) throws -> FootageSupport.Report {
        let root = path.isEmpty ? volume.root : volume.root.appending(path: path), files = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .contentTypeKey]
        var broken = false
        guard (try? files.contentsOfDirectory(atPath: root.path)) != nil,
              let all = files.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in broken = true; return true })
        else { throw EngineError("\(root.lastPathComponent) cannot be read. Check that the drive is connected and that Kala may open the folder (System Settings, Privacy & Security, Files and Folders).") }

        struct Known { var id, bytes: Int; var date: Double; var gone: Bool }
        try store.run("INSERT OR REPLACE INTO volume VALUES (?, ?)", volume.id, volume.name)
        try store.run("INSERT OR IGNORE INTO folder VALUES (?, ?)", volume.id, path)
        var known = Dictionary(uniqueKeysWithValues: try store.rows("SELECT id, path, bytes, date, gone FROM file f WHERE \(FootageStore.inside)", [volume.id, path, path, path]) {
            ($0.text(1)!, Known(id: $0.int(0), bytes: $0.int(2), date: $0.number(3), gone: $0.int(4) == 1))
        })
        for case let url as URL in all {
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isDirectory == true { if Self.skipped.contains(url.lastPathComponent.uppercased()) { all.skipDescendants() }; continue }
            guard v.isRegularFile == true, let type = v.contentType, let bytes = v.fileSize, bytes > 0,
                  let kind = type.conforms(to: .image) ? MediaKind.image : type.conforms(to: .audio) ? .audio : type.conforms(to: .movie) ? .video : nil else { continue }
            // The enumerator may answer with another spelling of the folder, such as /private/tmp.
            guard let here = url.path.range(of: root.path + "/").map({ String(url.path[$0.upperBound...]) }) else { continue }
            let place = path.isEmpty ? here : path + "/" + here, date = (v.contentModificationDate ?? .distantPast).timeIntervalSince1970
            if let old = known.removeValue(forKey: place) {
                if old.bytes == bytes, abs(old.date - date) < 2 {
                    if old.gone { try store.run("UPDATE file SET gone = 0 WHERE id = ?", old.id) }
                } else {
                    try store.together {
                        try store.run("DELETE FROM moment WHERE file = ?", old.id)
                        try store.run("DELETE FROM said WHERE file = ?", old.id)
                        try store.run("DELETE FROM support WHERE file = ?", old.id)
                        try store.run("DELETE FROM glimpse WHERE file = ?", old.id)
                        // Tags stay, and are noted again with the new size and date.
                        try store.run("UPDATE change SET saved = 0 WHERE file = ?", old.id)
                        try store.run("UPDATE file SET bytes = ?, date = ?, hash = NULL, taken = 0, done = 0, gone = 0, problem = NULL WHERE id = ?", bytes, date, old.id)
                    }
                }
                continue
            }
            try add(url, volume, place, kind, bytes, date)
        }
        // A drive that was pulled out in the middle looks like a folder with fewer files.
        guard !broken, files.fileExists(atPath: root.path) else { return .init() }
        // Unless it was found at a new place meanwhile.
        for (place, left) in known where !left.gone { try store.run("UPDATE file SET gone = 1 WHERE id = ? AND path = ?", left.id, place) }
        var report = FootageSupport.Report()
        for folder in Set(try store.rows("SELECT path FROM file f WHERE gone = 0 AND \(FootageStore.inside)", [volume.id, path, path, path]) { ($0.text(0)! as NSString).deletingLastPathComponent }).sorted() {
            // One folder that cannot be read is no reason to stop: its footage is read instead.
            try? support.sync(volume, folder, write: false, &report)
        }
        return report
    }

    /// A file at a new place: moved here, a copy of a known one, or new.
    private func add(_ url: URL, _ volume: Volume, _ path: String, _ kind: MediaKind, _ bytes: Int, _ date: Double) throws {
        let same = try store.rows("SELECT \(FootageStore.fields) FROM file f WHERE bytes = ? AND hash IS NOT NULL AND \(FootageStore.known)", [bytes]) { FootageStore.file($0) }
        let hash = same.isEmpty ? nil : try? Self.hash(url), twins = same.filter { $0.hash == hash }
        let mounted = twins.isEmpty ? [:] : Volume.connected()
        if let moved = twins.first(where: { twin in mounted[twin.volume].map { !FileManager.default.fileExists(atPath: $0.root.appending(path: twin.path).path) } ?? false }) {
            try store.run("UPDATE file SET volume = ?, path = ?, date = ?, gone = 0 WHERE id = ?", volume.id, path, date, moved.id)
            if moved.volume == volume.id { support.moved(moved.id, from: moved.path, to: path, on: volume) } else { try store.run("DELETE FROM support WHERE file = ?", moved.id) }
            return
        }
        try store.together {
            try store.run("INSERT INTO file (volume, path, bytes, date, hash, kind) VALUES (?, ?, ?, ?, ?, ?)", volume.id, path, bytes, date, hash ?? nil, kind.rawValue)
            guard let twin = twins.first?.id else { return }
            // What is known of a file holds for its copy.
            let id = store.lastID
            try store.run("UPDATE file SET (seconds, fps, width, height, camera, profile, taken, speech, done, model) = (SELECT seconds, fps, width, height, camera, profile, taken, speech, done, model FROM file WHERE id = ?) WHERE id = ?", twin, id)
            try store.run("INSERT INTO said SELECT ?, start, end, text FROM said WHERE file = ?", id, twin)
            for moment in try store.rows("SELECT id FROM moment WHERE file = ?", [twin], read: { $0.int(0) }) {
                try store.run("INSERT INTO moment (file, start, end, at, smile, laugh, vector) SELECT ?, start, end, at, smile, laugh, vector FROM moment WHERE id = ?", id, moment)
                try store.run("INSERT INTO picture SELECT ?, jpeg FROM picture WHERE moment = ?", store.lastID, moment)
            }
        }
    }

    /// Size and a megabyte from the start, middle and end. Enough to know a file again, not proof that two are equal.
    static func hash(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url), size = try file.seekToEnd(), part: UInt64 = 1 << 20
        defer { try? file.close() }
        var hash = SHA256()
        hash.update(data: Data("\(size)".utf8))
        for at in size <= 3 * part ? [0] : [0, size / 2, size - part] {
            try file.seek(toOffset: at)
            hash.update(data: try file.read(upToCount: Int(size <= 3 * part ? size : part)) ?? Data())
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Looking

    struct Moment { var start, end, at: Double; var smile = 0; var laugh = 0.0; var vector: Data?; var jpeg: Data? }
    /// Seconds between the pictures that are looked at.
    static let step = 2.0

    /// Everything of one file in one visit, so that a drive can sleep afterwards.
    func look(at id: Int, _ url: URL, model: FootageModel, hear: ((URL, Double) async throws -> [(Double, Double, String)])? = nil) async throws {
        // Its folder may have been taken out of the library a moment ago.
        guard var file = try store.rows("SELECT \(FootageStore.fields) FROM file f WHERE id = ?", [id], read: { FootageStore.file($0) }).first else { return }
        file.hash = try Self.hash(url)
        var moments: [Moment] = [], said: [(Double, Double, String)] = []
        file.taken = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if file.kind == .image {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = Self.small(source) else { throw EngineError("macOS cannot open this picture.") }
            Self.describe(source, &file)
            if file.width == 0 { (file.width, file.height) = (image.width, image.height) }
            moments = [try Self.moment(image, 0, model)]
        } else {
            let asset = AVURLAsset(url: url)
            let (length, tracks) = try await asset.load(.duration, .tracks)
            guard length.seconds.isFinite, length.seconds > 0 else { throw EngineError("macOS cannot open this file.") }
            file.seconds = length.seconds
            try await Self.describe(asset, tracks, url, &file)
            if file.kind == .video { moments = try await pictures(asset, file.seconds, model) }
            if moments.isEmpty { moments = [Moment(start: 0, end: file.seconds, at: 0)] }
            if let track = tracks.first(where: { $0.mediaType == .audio }) {
                let sound = try await Self.sounds(asset, track)
                file.speech = sound.speech
                for i in moments.indices { moments[i].laugh = sound.laughs.filter { $0.start < moments[i].end && $0.end > moments[i].start }.map(\.sure).max() ?? 0 }
                if file.speech, let hear, try store.rows("SELECT 1 FROM said WHERE file = ? LIMIT 1", [id], read: { _ in }).isEmpty { said = try await hear(url, file.seconds) }
            }
        }
        try Task.checkCancellation()
        file.id = id
        try store.learn(file, moments, said, model: store.model)
    }

    /// The facts in the head of a file and one small picture. Needs no model and reads little, so it is there before the file is read.
    static func glance(at file: FootageFile, _ url: URL) async throws -> (file: FootageFile, jpeg: Data?) {
        var file = file, image: CGImage?
        file.taken = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        if file.kind == .image {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw EngineError("macOS cannot open this picture.") }
            describe(source, &file)
            image = PhotoFile.stored(url, 288)
        } else {
            let asset = AVURLAsset(url: url), (length, tracks) = try await asset.load(.duration, .tracks)
            if length.seconds.isFinite { file.seconds = length.seconds }
            try await describe(asset, tracks, url, &file)
            if file.kind == .video {
                let generator = AVAssetImageGenerator(asset: asset), near = CMTime(seconds: 1, preferredTimescale: 600)
                (generator.appliesPreferredTrackTransform, generator.maximumSize) = (true, CGSize(width: 288, height: 288))
                (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (near, near)
                image = try await generator.image(at: CMTime(seconds: min(1, file.seconds / 2), preferredTimescale: 600)).image
            }
        }
        return (file, image.flatMap { jpeg($0, 288, 0.5) })
    }

    private static func describe(_ source: CGImageSource, _ file: inout FootageFile) {
        let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:], tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any], exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any]
        (file.width, file.height) = (p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0)
        file.camera = camera(tiff?[kCGImagePropertyTIFFMake] as? String, tiff?[kCGImagePropertyTIFFModel] as? String)
        if let text = exif?[kCGImagePropertyExifDateTimeOriginal] as? String, let date = exifDate.date(from: text) { file.taken = date }
    }

    private static let exifDate: DateFormatter = {
        let f = DateFormatter()
        (f.locale, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy:MM:dd HH:mm:ss")
        return f
    }()

    private static func camera(_ make: String?, _ model: String?) -> String? {
        guard let model = model?.trimmingCharacters(in: .whitespaces), !model.isEmpty else { return nil }
        guard let make = make?.trimmingCharacters(in: .whitespaces).capitalized, !make.isEmpty, !model.lowercased().hasPrefix(make.lowercased()) else { return model }
        return "\(make) \(model)"
    }

    private static func describe(_ asset: AVURLAsset, _ tracks: [AVAssetTrack], _ url: URL, _ file: inout FootageFile) async throws {
        if let track = tracks.first(where: { $0.mediaType == .video }) {
            let (size, turn, rate, formats) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
            let shown = size.applying(turn)
            (file.width, file.height, file.fps) = (Int(abs(shown.width)), Int(abs(shown.height)), (Double(rate) * 1000).rounded() / 1000)
            let transfer = formats.first.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String } ?? ""
            file.profile = transfer.contains("HLG") ? "HLG" : transfer.contains("2084") ? "PQ" : transfer.localizedCaseInsensitiveContains("log") ? "Log" : "Rec.709"
        }
        let marks = try await asset.load(.metadata)
        func mark(_ ids: AVMetadataIdentifier...) async -> String? {
            for id in ids { if let item = AVMetadataItem.metadataItems(from: marks, filteredByIdentifier: id).first, let text = try? await item.load(.stringValue) { return text } }
            return nil
        }
        file.camera = camera(await mark(.commonIdentifierMake, .quickTimeMetadataMake), await mark(.commonIdentifierModel, .quickTimeMetadataModel))
        if let item = try await asset.load(.creationDate), let date = try? await item.load(.dateValue) { file.taken = date }
        // Sony writes the curve and the camera into a small file next to the clip.
        let sidecar = url.deletingPathExtension().path + "M01.XML"
        if let xml = try? String(contentsOfFile: sidecar, encoding: .utf8) {
            if let curve = xml.firstMatch(of: #/name="CaptureGammaEquation" value="([^"]+)"/#)?.1, curve.contains("log") { file.profile = curve.uppercased() }
            if file.camera == nil, let name = xml.firstMatch(of: #/<Device manufacturer="([^"]+)" modelName="([^"]+)"/#) { file.camera = camera(String(name.1), String(name.2)) }
        }
    }

    private static func small(_ source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 800] as CFDictionary)
    }

    private func pictures(_ asset: AVURLAsset, _ seconds: Double, _ model: FootageModel) async throws -> [Moment] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 800, height: 800)
        // Any frame within a second will do, so mostly whole key frames are read.
        let step = Self.step, near = CMTime(seconds: step / 2, preferredTimescale: 600)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (near, near)
        let times = stride(from: min(step / 2, seconds / 2), to: seconds, by: step).map { CMTime(seconds: $0, preferredTimescale: 600) }
        var moments: [Moment] = [], last: [Float] = [], open = false, failure: (any Error)?
        for await result in generator.images(for: times) {
            await rest()
            try Task.checkCancellation()
            guard case .success(_, let image, let actual) = result else { if case .failure(_, let error) = result { failure = error }; continue }
            let tiny = Self.shades(image), mean = tiny.reduce(0, +) / Float(tiny.count)
            // Black, a lens cap, or one flat colour.
            if tiny.allSatisfy({ abs($0 - mean) < 0.02 }) {
                if open { moments[moments.count - 1].end = actual.seconds }
                open = false
                continue
            }
            if open, actual.seconds - moments[moments.count - 1].start < 8, zip(tiny, last).reduce(0, { $0 + abs($1.0 - $1.1) }) / Float(tiny.count) < 0.03 { continue }
            if open { moments[moments.count - 1].end = actual.seconds }
            (last, open) = (tiny, true)
            moments.append(try Self.moment(image, actual.seconds, model))
        }
        if moments.isEmpty, let failure { throw failure }
        if open { moments[moments.count - 1].end = seconds }
        return moments
    }

    /// 16 by 9 grey values, 0 to 1.
    private static func shades(_ image: CGImage) -> [Float] {
        let context = CGContext(data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 9))
        return (0..<144).map { Float(context.data!.load(fromByteOffset: $0, as: UInt8.self)) / 255 }
    }

    private static func moment(_ image: CGImage, _ at: Double, _ model: FootageModel) throws -> Moment {
        let vector = try model.vector(for: image).map(Float16.init).withUnsafeBytes { Data($0) }
        return Moment(start: at, end: at, at: at, smile: smiles(image), vector: vector, jpeg: jpeg(image, 288, 0.5))
    }

    static func jpeg(_ image: CGImage, _ side: CGFloat, _ quality: Double) -> Data? {
        let scale = min(1, side / CGFloat(max(image.width, image.height))), size = CGSize(width: (CGFloat(image.width) * scale).rounded(), height: (CGFloat(image.height) * scale).rounded())
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let data = NSMutableData()
        guard let small = context.makeImage(), let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, small, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    /// Faces that smile. Vision finds faces but does not say this, so the older detector does.
    static func smiles(_ image: CGImage) -> Int {
        let detector = CIDetector(ofType: CIDetectorTypeFace, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh, CIDetectorMinFeatureSize: 0.05])
        return detector?.features(in: CIImage(cgImage: image), options: [CIDetectorSmile: true]).filter { ($0 as? CIFaceFeature)?.hasSmile == true }.count ?? 0
    }

    // MARK: Listening

    private final class Classes: NSObject, SNResultsObserving {
        static let glad = ["laughter", "baby_laughter", "giggling", "belly_laugh", "chuckle_chortle", "cheering"]
        var laughs: [(start: Double, end: Double, sure: Double)] = [], speech = 0.0, count = 0.0
        func request(_ request: any SNRequest, didProduce result: any SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            func sure(_ name: String) -> Double { result.classification(forIdentifier: name)?.confidence ?? 0 }
            count += 1
            speech += sure("speech")
            let best = Self.glad.map(sure).max()!
            if best > 0.3 { laughs.append((result.timeRange.start.seconds, result.timeRange.end.seconds, best)) }
        }
    }

    private static func sounds(_ asset: AVURLAsset, _ track: AVAssetTrack) async throws -> (laughs: [(start: Double, end: Double, sure: Double)], speech: Bool) {
        try await offThreads { stopped in
            let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, analyzer = SNAudioStreamAnalyzer(format: format), classes = Classes()
            try analyzer.add(try SNClassifySoundRequest(classifierIdentifier: .version1), withObserver: classes)
            var position: AVAudioFramePosition = 0
            try readSamples(asset, [track], stopped: stopped) { samples in
                let n = samples.count / 2
                guard n > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return }
                buffer.frameLength = buffer.frameCapacity
                for i in 0..<n { buffer.floatChannelData![0][i] = (samples[i * 2] + samples[i * 2 + 1]) / 2 }
                analyzer.analyze(buffer, atAudioFramePosition: position)
                position += AVAudioFramePosition(n)
            }
            analyzer.completeAnalysis()
            return (classes.laughs, classes.speech > 0.15 * classes.count)
        }
    }
}

extension FootageStore {
    /// Takes in what was found in a file. Words stay: they do not come from the model, and a changed file has lost them in `scan`.
    func learn(_ file: FootageFile, _ moments: [FootageIndexer.Moment], _ said: [(Double, Double, String)], model: String, again: Bool = false) throws {
        try together {
            try run("DELETE FROM moment WHERE file = ?", file.id)
            for m in moments {
                try run("INSERT INTO moment (file, start, end, at, smile, laugh, vector) VALUES (?, ?, ?, ?, ?, ?, ?)", file.id, m.start, m.end, m.at, m.smile, m.laugh, m.vector)
                if let jpeg = m.jpeg { try run("INSERT INTO picture VALUES (?, ?)", lastID, jpeg) }
            }
            for s in said { try run("INSERT INTO said VALUES (?, ?, ?, ?)", file.id, s.0, s.1, s.2) }
            try run("UPDATE file SET hash = ?, seconds = ?, fps = ?, width = ?, height = ?, camera = ?, profile = ?, taken = ?, speech = ?, done = ?, problem = NULL, model = ? WHERE id = ?",
                    file.hash, file.seconds, file.fps, file.width, file.height, file.camera, file.profile, file.taken, file.speech, again ? 3 : 1, model, file.id)
            try run("DELETE FROM glimpse WHERE file = ?", file.id)
            // What stands in `.kala` is older now.
            try run("DELETE FROM support WHERE file = ?", file.id)
        }
    }
}
