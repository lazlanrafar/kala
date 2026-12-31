import Accelerate
import CoreML
import CryptoKit
import ImageIO

/// Turns pictures and words into vectors that lie close together when they mean the same. Runs on this Mac.
/// EmbeddingGemma 2 by Google in the Core ML conversion of Ray00000, both Apache 2.0. The first load on a Mac takes some seconds.
final class FootageModel: @unchecked Sendable {
    /// Stored with every index: vectors of two models cannot be compared.
    static let version = "embeddinggemma-2 v6.0.2 512"
    /// The first values of a vector are a shorter vector of nearly the same quality.
    static let size = 512

    private let words: Tokenizer, table: Data, scales: Data, codebook: [Float]
    private let text, vision: MLModel

    init(folder: URL) throws {
        words = try Tokenizer(folder.appending(path: "tokenizer.bpe.v1.bin"))
        table = try Data(contentsOf: folder.appending(path: "token_embeddings.lut4"), options: .alwaysMapped)
        scales = try Data(contentsOf: folder.appending(path: "token_embeddings.scales.f16"), options: .alwaysMapped)
        guard table.count == 80 + 262144 * 256, scales.count == 262144 * 32 else { throw EngineError("The search model is damaged. Remove it and download it again.") }
        codebook = table.withUnsafeBytes { raw in (0..<16).map { raw.loadUnaligned(fromByteOffset: 16 + $0 * 4, as: Float.self) } }
        func load(_ name: String, _ function: String) throws -> MLModel {
            let settings = MLModelConfiguration()
            (settings.computeUnits, settings.functionName) = (.cpuAndNeuralEngine, function)
            return try MLModel(contentsOf: folder.appending(path: name + ".mlmodelc"), configuration: settings)
        }
        (text, vision) = (try load("text", "s80"), try load("vision", "tok70"))
    }

    // MARK: Vectors

    func vector(for query: String) throws -> [Float] {
        let ids = [2] + words.ids("task: search result | query: " + query).prefix(78) + [1]
        return try merge(ids.count) { copy in for (row, id) in ids.enumerated() { token(id, copy + row * 512) } }
    }

    func vector(for image: CGImage) throws -> [Float] {
        // Sides are whole tiles of 48 pixels, at most 70 tiles, close to the shape of the picture.
        let scale = (70.0 * 48 * 48 / Double(image.width * image.height)).squareRoot()
        var (across, down) = (max(1, Int(Double(image.width) * scale / 48)), max(1, Int(Double(image.height) * scale / 48)))
        while across * down > 70 { if across >= down { across -= 1 } else { down -= 1 } }
        let (width, height, columns) = (across * 48, down * 48, across * 3)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw EngineError("A picture could not be read.") }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)

        let values = try Self.array([1, 630, 768]), places = try Self.array([1, 630, 2]), pool = try Self.array([1, 70, 630])
        let v = Self.floats(values), p = Self.floats(places), w = Self.floats(pool)
        for i in 0..<1260 { p[i] = -1 }
        for patch in 0..<(columns * down * 3) {
            let (x, y) = (patch % columns, patch / columns)
            (p[patch * 2], p[patch * 2 + 1]) = (Float16(x), Float16(y))
            w[(y / 3 * across + x / 3) * 630 + patch] = 1.0 / 9
            for row in 0..<16 {
                let from = pixels + ((y * 16 + row) * width + x * 16) * 4, to = v + patch * 768 + row * 48
                for column in 0..<16 { for c in 0..<3 { to[column * 3 + c] = Float16(from[column * 4 + c]) / 255 } }
            }
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["pixel_values": values, "image_position_ids": places, "pooling_weights": pool])
        guard let soft = try vision.prediction(from: input).featureValue(for: "soft_tokens")?.multiArrayValue else { throw EngineError("The search model gave no answer.") }
        let count = across * down, seen = Self.floats(soft), step = soft.strides[1].intValue
        return try merge(count + 4) { copy in
            token(2, copy)
            token(255999, copy + 512)
            for i in 0..<count { (copy + (i + 2) * 512).update(from: seen + i * step, count: 512) }
            token(258882, copy + (count + 2) * 512)
            token(1, copy + (count + 3) * 512)
        }
    }

    private func merge(_ count: Int, _ fill: (UnsafeMutablePointer<Float16>) -> Void) throws -> [Float] {
        let tokens = try Self.array([1, 80, 512]), mask = try Self.array([1, 80])
        fill(Self.floats(tokens))
        for i in 0..<count { Self.floats(mask)[i] = 1 }
        let input = try MLDictionaryFeatureProvider(dictionary: ["inputs_embeds": tokens, "attention_mask": mask])
        guard let out = try text.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue else { throw EngineError("The search model gave no answer.") }
        let vector = (0..<Self.size).map { Float(Self.floats(out)[$0]) }, length = vDSP.sumOfSquares(vector).squareRoot()
        guard length.isFinite, length > 0 else { throw EngineError("The search model gave no answer.") }
        return vDSP.divide(vector, length)
    }

    private static func array(_ shape: [Int]) throws -> MLMultiArray {
        let a = try MLMultiArray(shape: shape.map { $0 as NSNumber }, dataType: .float16)
        memset(a.dataPointer, 0, a.count * 2)
        return a
    }
    private static func floats(_ a: MLMultiArray) -> UnsafeMutablePointer<Float16> { a.dataPointer.assumingMemoryBound(to: Float16.self) }

    /// The vector of one word piece: 4 bits a value, with a scale for every 32 values.
    private func token(_ id: Int, _ out: UnsafeMutablePointer<Float16>) {
        table.withUnsafeBytes { t in
            scales.withUnsafeBytes { s in
                for i in 0..<512 {
                    let byte = t[80 + id * 256 + i / 2], code = Int(i % 2 == 0 ? byte & 15 : byte >> 4)
                    out[i] = Float16(codebook[code] * Float(s.loadUnaligned(fromByteOffset: (id * 16 + i / 32) * 2, as: Float16.self)) * Float(512).squareRoot())
                }
            }
        }
    }

    // MARK: Word pieces

    /// Byte pair encoding from one small file: 16 numbers, 256 byte ids, (character, id) and (right, left, rank, id) sorted by left, then right.
    struct Tokenizer {
        private let bytes: [Int]
        private var characters: [UInt32: Int] = [:]
        private let merges: [SIMD4<UInt32>]

        init(_ file: URL) throws {
            let data = try Data(contentsOf: file)
            guard data.count > 1088, data.prefix(4) == Data("GMBP".utf8) else { throw EngineError("The search model is damaged. Remove it and download it again.") }
            let n = data.withUnsafeBytes { raw in (0..<raw.count / 4).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) } }
            let single = Int(n[9]), pairs = Int(n[10]), first = Int(n[12]) / 4, second = Int(n[14]) / 4
            guard second + pairs * 4 <= n.count, first + single * 2 <= second else { throw EngineError("The search model is damaged. Remove it and download it again.") }
            bytes = n[16..<272].map(Int.init)
            for i in 0..<single { characters[n[first + i * 2]] = Int(n[first + i * 2 + 1]) }
            merges = (0..<pairs).map { SIMD4(n[second + $0 * 4], n[second + $0 * 4 + 1], n[second + $0 * 4 + 2], n[second + $0 * 4 + 3]) }
        }

        private func merge(_ left: Int, _ right: Int) -> (rank: UInt32, id: Int)? {
            let key = UInt64(left) << 32 | UInt64(right)
            var (low, high) = (0, merges.count)
            while low < high {
                let middle = (low + high) / 2, m = merges[middle], here = UInt64(m[1]) << 32 | UInt64(m[0])
                if here == key { return (m[2], Int(m[3])) }
                if here < key { low = middle + 1 } else { high = middle }
            }
            return nil
        }

        func ids(_ text: String) -> [Int] {
            var ids: [Int] = []
            for c in text.replacing(" ", with: "\u{2581}").unicodeScalars {
                if let id = characters[c.value] { ids.append(id) } else { ids += String(c).utf8.map { bytes[Int($0)] } }
            }
            // Queries are short, so looking at every pair again after each merge costs nothing.
            while let best = zip(ids.indices, ids.indices.dropFirst()).compactMap({ a, b in merge(ids[a], ids[b]).map { ($0.rank, a, $0.id) } }).min(by: { ($0.0, $0.1) < ($1.0, $1.1) }) {
                ids.replaceSubrange(best.1...best.1 + 1, with: [best.2])
            }
            return ids
        }
    }
}

// MARK: Download

/// Gets the model once, after a click.
@MainActor @Observable
final class FootageDownload {
    struct File { let path: String; let name: String; let bytes: Int; let sha256: String }
    nonisolated static let files = [
        File(path: "processor/tokenizer.bpe.v1.bin", name: "tokenizer.bpe.v1.bin", bytes: 8_393_400, sha256: "cc2958293b3d01044b23704a286d2cc7a23433490b1f96091c406854c945847b"),
        File(path: "lut4-compact/core/token_embeddings.lut4", name: "token_embeddings.lut4", bytes: 67_108_944, sha256: "c27c0b161054da40c15270819b199a7beffcd8236fcee04582f19d0373745f28"),
        File(path: "lut4-compact/core/token_embeddings.scales.f16", name: "token_embeddings.scales.f16", bytes: 8_388_608, sha256: "5dbf1f8edde9d566312b33215fb5d905f9365d030ec928972c8c2d4b2e7cc968"),
        File(path: "lut6/core/text.mlpackage/Data/com.apple.CoreML/model.mlmodel", name: "text.mlpackage/Data/com.apple.CoreML/model.mlmodel", bytes: 4_399_201, sha256: "4525aff6b0e58393f518915020cd2379c0731f82ebae9e743d7d347d879d3b9b"),
        File(path: "lut6/core/text.mlpackage/Data/com.apple.CoreML/weights/weight.bin", name: "text.mlpackage/Data/com.apple.CoreML/weights/weight.bin", bytes: 114_596_224, sha256: "32d1e9ec7469ed24b92061f569fa6f1fa4f4c0e0efc4a81384daef0767e7c616"),
        File(path: "lut6/core/text.mlpackage/Manifest.json", name: "text.mlpackage/Manifest.json", bytes: 617, sha256: "b22d96654fbd88df53874b61122e11eb8b6474d79826fe501b89e396205f5b2e"),
        File(path: "int8/core/vision.mlpackage/Data/com.apple.CoreML/model.mlmodel", name: "vision.mlpackage/Data/com.apple.CoreML/model.mlmodel", bytes: 626_281, sha256: "428703becae0cef59cc611e4ae2a3e69a7b24f54ff3442d66a5a7dcda311ed7e"),
        File(path: "int8/core/vision.mlpackage/Data/com.apple.CoreML/weights/weight.bin", name: "vision.mlpackage/Data/com.apple.CoreML/weights/weight.bin", bytes: 152_760_832, sha256: "b695accb2ff9af572d2e1c661d7ddd8b89105fe6578be70852085ed21735e766"),
        File(path: "int8/core/vision.mlpackage/Manifest.json", name: "vision.mlpackage/Manifest.json", bytes: 617, sha256: "a1007fab8ac8f51dde067312bc20d8b032b1a3ce319497dade2abcd8317c61c2"),
    ]
    nonisolated static let source = URL(string: "https://huggingface.co/Ray00000/EmbeddingGemma-2-CoreML-ANE/resolve/v6.0.2/")!

    /// What is installed without a note is this version: notes came after it. Never change it.
    private nonisolated static let unnoted = "embeddinggemma-2 v6.0.2 512"

    let folder: URL
    private let files: [File], source: URL, version: String
    private(set) var ready = false
    /// 0 to 1 while downloading, nil else.
    private(set) var progress: Double?
    private(set) var problem: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(folder: URL, files: [File] = FootageDownload.files, source: URL = FootageDownload.source, version: String = FootageModel.version) {
        (self.folder, self.files, self.source, self.version) = (folder, files, source, version)
        check()
    }

    var bytes: Int { files.map(\.bytes).reduce(0, +) }
    private nonisolated static let note = "version.txt"
    private var staging: URL { folder.appendingPathExtension("part") }

    private func check() {
        let names = Set(files.map { $0.name.split(separator: "/")[0].replacing(".mlpackage", with: ".mlmodelc") })
        // Another version can have files of the same names.
        let installed = (try? String(contentsOf: folder.appending(path: Self.note), encoding: .utf8)) ?? Self.unnoted
        ready = installed == version && names.allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    }

    func cancel() { task?.cancel() }

    /// Files that were complete before a cancel or a lost connection are not fetched again.
    @discardableResult
    func start() -> Task<Void, Never>? {
        guard task == nil else { return nil }
        (progress, problem) = (0, nil)
        task = Task {
            do {
                var done = 0
                for file in files {
                    let to = staging.appending(path: file.name)
                    if await !Self.fits(to, file) {
                        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                        let (before, total) = (done, bytes)
                        let watch = Watch { part in Task { @MainActor in if self.task != nil { self.progress = (Double(before) + part * Double(file.bytes)) / Double(total) } } }
                        let (temporary, response) = try await URLSession.shared.download(from: source.appending(path: file.path), delegate: watch)
                        defer { try? FileManager.default.removeItem(at: temporary) }
                        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw EngineError("The download failed (server answer \(status)). Try again later.") }
                        guard await Self.fits(temporary, file) else { throw EngineError("The downloaded file is damaged. Try again.") }
                        try? FileManager.default.removeItem(at: to)
                        try FileManager.default.moveItem(at: temporary, to: to)
                    }
                    done += file.bytes
                }
                try await Self.install(staging, into: folder, version: version)
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            (progress, task) = (nil, nil)
            check()
        }
        return task
    }

    /// Prepares the packages for this Mac once, and drops them after.
    nonisolated static func install(_ staging: URL, into folder: URL, version: String) async throws {
        let files = FileManager.default
        for package in try files.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) where package.pathExtension == "mlpackage" {
            let compiled = try await MLModel.compileModel(at: package)
            try files.moveItem(at: compiled, to: package.deletingPathExtension().appendingPathExtension("mlmodelc"))
            try files.removeItem(at: package)
        }
        try Data(version.utf8).write(to: staging.appending(path: note))
        // shortcut: an older model stays next to the new one and takes its space, offer to remove it when there is a second version
        if files.fileExists(atPath: folder.path) { try files.moveItem(at: folder, to: folder.appendingPathExtension("old-" + UUID().uuidString.prefix(8))) }
        try files.moveItem(at: staging, to: folder)
    }

    private nonisolated static func fits(_ url: URL, _ file: File) async -> Bool {
        guard (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int == file.bytes, let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == file.sha256
    }

    private final class Watch: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let report: @Sendable (Double) -> Void
        var watch: NSKeyValueObservation?
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            watch = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted) }
        }
    }
}
