import Accelerate
import ImageIO
import Vision

/// A tag that may be suggested, and what to look for: English words with commas between them. A word that is also a label of Vision gets its voice too.
struct TagWord: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var look = ""
    private enum CodingKeys: CodingKey { case name, look }

    /// Places, activities and light. No feelings of people: a picture does not prove them.
    static var standard: [TagWord] {
        """
        pantai: beach, shore
        laut: ocean, sea
        gunung: mountain
        hutan: forest, jungle
        sawah: rice field
        air terjun: waterfall
        danau: lake
        sungai: river
        bawah laut: underwater, coral reef
        kota: cityscape, skyscraper
        jalan: street, road
        desa: village
        pasar: market
        toko: storefront, interior shop
        mal: shopping mall
        kafe: cafe
        restoran: restaurant
        makanan: food
        kopi: coffee
        memasak: cooking, kitchen
        rumah: house
        kamar: bedroom
        kantor: office
        candi: temple
        masjid: mosque
        taman: garden, park
        bunga: flower
        hewan: animal
        kucing: cat
        mobil: car
        motor: motorcycle
        kereta: train
        pesawat: airplane
        perahu: boat
        kolam renang: swimming pool
        selancar: surfing
        berkemah: camping, tent
        olahraga: sport
        konser: concert
        tarian: dancing
        pernikahan: wedding
        keramaian: crowd
        malam: night
        matahari terbenam: sunset
        hujan: rain
        kabut: fog
        """.split(separator: "\n").map { line in
            let parts = line.components(separatedBy: ": ")
            return TagWord(name: parts[0], look: parts[1])
        }
    }

    /// Both languages in one line rank better than either alone.
    var question: String { look.isEmpty ? name : name + ", " + look }
    fileprivate var labels: [String] { look.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "_") } }
}

/// Why a file may be of no use. Only told, nothing is done with the file.
struct Flaw: Hashable {
    enum Kind: String { case black, blurred, twin, copy }
    var kind: Kind
    /// Name of the older file it resembles.
    var other: String?

    var text: String {
        switch kind {
        case .black: "Black or one colour"
        case .blurred: "Very blurred"
        case .twin: "Looks like \(other ?? "another file")"
        case .copy: "Same file as \(other ?? "another one")"
        }
    }
}

/// Works out tags and marks from what the index holds: small pictures and vectors. Opens no footage and needs no drive.
struct Suggester: Sendable {
    let store: FootageStore
    /// Waits here between pictures while the Mac is needed for something else.
    var rest: @Sendable () async -> Void = {}

    func words() throws -> [TagWord] {
        guard let text = try store.rows("SELECT value FROM setting WHERE name = 'words'", read: { $0.text(0) }).first ?? nil else { return TagWord.standard }
        return try JSONDecoder().decode([TagWord].self, from: Data(text.utf8))
    }
    func save(_ words: [TagWord]) throws { try store.run("INSERT OR REPLACE INTO setting VALUES ('words', ?)", String(decoding: try JSONEncoder().encode(words), as: UTF8.self)) }

    // MARK: Pictures

    /// Looks at some small pictures that are new. false when there are none.
    func look() async throws -> Bool {
        let new = try store.rows("SELECT p.moment, p.jpeg FROM picture p WHERE NOT EXISTS (SELECT 1 FROM look l WHERE l.moment = p.moment) LIMIT 40") { ($0.int(0), $0.data(1) ?? Data()) }
        for (moment, jpeg) in new {
            await rest()
            try Task.checkCancellation()
            var labels = "", light: Double?, sharp: Double?
            // A picture that cannot be read is noted too, or it would come back forever.
            if let source = CGImageSourceCreateWithData(jpeg as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                labels = Self.labels(image)
                (light, sharp) = Self.judge(image)
            }
            // The file may have been read again meanwhile.
            try store.run("INSERT OR REPLACE INTO look SELECT id, ?, ?, ? FROM moment WHERE id = ?", labels, light, sharp, moment)
        }
        return !new.isEmpty
    }

    /// What Vision is sure of, "beach=2 boat=1": right in at least 9 of 10 cases, or in 7.
    private static func labels(_ image: CGImage) -> String {
        let request = VNClassifyImageRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).filter { $0.confidence > 0.05 && $0.hasMinimumRecall(0.01, forPrecision: 0.7) }
            .map { "\($0.identifier)=\($0.hasMinimumRecall(0.01, forPrecision: 0.9) ? 2 : 1)" }.joined(separator: " ")
    }

    /// The brightest part, 0 to 1, and how steep the edges are: about 1 for a hard edge, near 0 when all is smeared. nil without anything that has an edge, such as fog.
    static func judge(_ image: CGImage) -> (light: Double, sharp: Double?) {
        let (width, height, part) = (image.width, image.height, 16)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return (1, nil) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self), all = (0..<width * height).map { pixels[$0] }.sorted()
        var steep: [Double] = []
        for top in stride(from: 0, to: height - part, by: part) {
            for left in stride(from: 0, to: width - part, by: part) {
                var (low, high, step) = (255, 0, 0)
                for y in top..<top + part {
                    for x in left..<left + part {
                        let v = Int(pixels[y * width + x])
                        (low, high) = (min(low, v), max(high, v))
                        step = max(step, abs(v - Int(pixels[y * width + x + 1])), abs(v - Int(pixels[(y + 1) * width + x])))
                    }
                }
                if high - low > 16 { steep.append(Double(step) / Double(high - low)) }
            }
        }
        // The sharpest tenth counts: a soft background is no fault.
        return (Double(all[all.count * 995 / 1000]) / 255, steep.count < 6 ? nil : steep.sorted()[steep.count * 9 / 10])
    }

    // MARK: Ranking

    /// What the pictures of one file say about each word: likeness to it, and how sure Vision is, 0 to 2.
    struct Seen {
        var likeness: [[Float]] = [], sure: [[UInt8]] = []
    }

    /// At most five words for each file, best first, as places in the list of words. Empty when nothing stands out.
    static func rank(_ files: [Seen]) -> [[(word: Int, score: Double)]] {
        let count = files.first?.likeness.first?.count ?? 0
        guard count > 0 else { return files.map { _ in [] } }
        // A tag must hold for a third of a clip, not for one moment of it.
        func shared<T: Comparable>(_ moments: [[T]]) -> [T] { (0..<count).map { w in moments.map { $0[w] }.sorted(by: >)[(moments.count - 1) / 3] } }
        let likeness = files.map { shared($0.likeness) }, sure = files.map { shared($0.sure) }
        // How far a file stands out from the others. Below a spread of 0.03 all files are alike, and the difference says nothing.
        let apart = (0..<count).map { w in
            let all = likeness.map { $0[w] }, mean = vDSP.mean(all), spread = max(0.03, vDSP.rootMeanSquare(vDSP.add(-mean, all)))
            return all.map { ($0 - mean) / spread }
        }
        return files.indices.map { f in
            let best = (0..<count).map { apart[$0][f] }.max()!
            // Tuned on 80 free photos: alone the vectors must be clear, and may say less where Vision agrees.
            return (0..<count).filter { w in
                let z = apart[w][f], voice = sure[f][w]
                return voice == 2 && z >= 0 || voice == 1 && z >= 1 || z >= 2.7 && z >= best - 1
            }
            .map { ($0, Double(apart[$0][f]) + Double(sure[f][$0])) }.sorted { $0.1 > $1.1 }.prefix(5).map { $0 }
        }
    }

    // MARK: Results

    private static let current = "f.gone = 0 AND \(FootageStore.known) AND f.model IS ?"
    /// Of files with the same hash only the first is looked at. A decision about it holds for all.
    private static let first = "NOT EXISTS (SELECT 1 FROM file c WHERE c.hash = f.hash AND c.id < f.id AND c.gone = 0 AND c.done IN (1, 3) AND c.model IS f.model)"

    /// Changes with everything the results are made of.
    private func state(_ words: [TagWord]) throws -> String {
        let moments = try store.rows("SELECT count(*), max(id) FROM moment") { "\($0.int(0)) \($0.int(1))" }[0], files = try store.rows("SELECT count(*), max(id), sum(gone), sum(done), count(hash), sum(model IS ?) FROM file", [store.model]) { r in (0..<6 as Range<Int32>).map { "\(r.int($0))" }.joined(separator: " ") }[0]
        return "1|\(store.model)|\(moments)|\(files)|" + words.map { $0.name + ":" + $0.look }.joined(separator: "|")
    }

    /// Works out all suggestions and marks again. false when they are up to date. What was accepted or turned down is kept apart and stays.
    func suggest(_ vectors: ([String]) async throws -> [[Float]]) async throws -> Bool {
        var taken: Set<String> = []
        var words = try words().filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty && taken.insert($0.name.lowercased()).inserted }
        let state = try state(words)
        guard try store.rows("SELECT value FROM setting WHERE name = 'suggested'", read: { $0.text(0) }).first != state else { return false }
        await rest()
        // Without pictures there is no need for the model.
        if try store.rows("SELECT 1 FROM look LIMIT 1", read: { _ in }).isEmpty { words = [] }
        let table = words.isEmpty ? [] : try await vectors(words.map(\.question)).flatMap { $0 }, labels = words.map(\.labels), size = FootageModel.size
        var seen: [Int: Seen] = [:], last = 0
        // In parts, so that the panel never waits long for the index.
        while !words.isEmpty {
            let part: [Void] = try store.rows("SELECT m.id, m.file, m.vector, l.labels FROM moment m JOIN file f ON f.id = m.file JOIN look l ON l.moment = m.id WHERE m.id > ? AND m.vector IS NOT NULL AND \(Self.current) AND \(Self.first) ORDER BY m.id LIMIT 1000", [last, store.model]) { r in
                last = r.int(0)
                guard let data = r.data(2), data.count == size * 2 else { return }
                let row = data.withUnsafeBytes { $0.bindMemory(to: Float16.self).map(Float.init) }
                var like = [Float](repeating: 0, count: words.count)
                vDSP_mmul(table, 1, row, 1, &like, 1, vDSP_Length(words.count), 1, vDSP_Length(size))
                let heard = Dictionary((r.text(3) ?? "").split(separator: " ").map { ($0.dropLast(2), UInt8($0.suffix(1)) ?? 0) }, uniquingKeysWith: max)
                seen[r.int(1), default: Seen()].likeness.append(like)
                seen[r.int(1)]!.sure.append(labels.map { names in names.compactMap { heard[$0[...]] }.max() ?? 0 })
            }
            guard !part.isEmpty else { break }
            await rest()
            try Task.checkCancellation()
        }
        let files = seen.keys.sorted(), ranked = Self.rank(files.map { seen[$0]! }), flaws = try flaws()
        try Task.checkCancellation()
        try store.together {
            try store.run("DELETE FROM suggestion")
            try store.run("DELETE FROM flaw")
            for (file, tags) in zip(files, ranked) { for tag in tags { try store.run("INSERT OR IGNORE INTO suggestion SELECT id, ?, ? FROM file WHERE id = ?", words[tag.word].name.trimmingCharacters(in: .whitespaces), tag.score, file) } }
            for (file, kind, other) in flaws { try store.run("INSERT OR IGNORE INTO flaw SELECT id, ?, ? FROM file WHERE id = ?", kind.rawValue, other, file) }
            try store.run("INSERT OR REPLACE INTO setting VALUES ('suggested', ?)", state)
        }
        return true
    }

    private func flaws() throws -> [(Int, Flaw.Kind, Int?)] {
        // Measured on 160 free photos: sharp ones have 0.56 and more, most have under 0.3 when smeared over a hundredth of their width.
        // Reading leaves out pictures of one flat colour, so a video without any was nothing else.
        var result = try store.rows("SELECT f.id, count(l.moment), max(l.light), count(l.sharp), max(l.sharp) FROM file f LEFT JOIN moment m ON m.file = f.id LEFT JOIN look l ON l.moment = m.id WHERE \(Self.current) AND f.kind <> 'audio' AND \(Self.first) GROUP BY f.id", [store.model]) { r -> (Int, Flaw.Kind, Int?)? in
            if r.int(1) == 0 || r.number(2) < 0.12 { return (r.int(0), .black, nil) }
            return r.int(3) * 2 >= r.int(1) && r.int(3) > 0 && r.number(4) < 0.3 ? (r.int(0), .blurred, nil) : nil
        }.compactMap { $0 }
        for group in try store.duplicates() {
            // The same file on another drive is likely a backup.
            for files in group.same ? Array(Dictionary(grouping: group.files, by: \.volume).values) : [group.files] { result += files.dropFirst().map { ($0.id, group.same ? .copy : .twin, files[0].id) } }
        }
        return result
    }
}
