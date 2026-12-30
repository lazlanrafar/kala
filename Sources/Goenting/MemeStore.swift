import AppKit
import AVFoundation
import ImageIO
import Observation
import UniformTypeIdentifiers

enum Licence: String, Codable, CaseIterable {
    case free, credit, unclear
    var name: String {
        switch self {
        case .free: "Free to use"
        case .credit: "Credit needed"
        case .unclear: "Rights unclear"
        }
    }
}

/// A meme or a sound. `file` is set once it is in the library, `remote` is where an online result can be fetched.
struct MemeItem: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, CaseIterable { case meme, sound }
    var id: String
    var kind: Kind
    var title: String
    var category: String
    var tags: [String] = []
    var page: URL?
    var author: String?
    var licence = Licence.unclear
    /// The exact licence, for example "CC BY 4.0".
    var terms = ""
    var added = Date.now
    var seconds: Double?
    var favourite = false
    var file: String?
    var remote: URL?
    var thumb: URL?

    func matches(_ search: String) -> Bool {
        let text = ([title, category, author ?? ""] + tags).joined(separator: " ")
        return search.split(separator: " ").allSatisfy { text.localizedCaseInsensitiveContains($0) }
    }
}

struct MemeError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The meme and sound library on this Mac, and the online sources that feed it.
@MainActor @Observable
final class MemeStore {
    typealias Network = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    static let shared = MemeStore(folder: ProjectStore.root.appending(path: "memes"))
    static let own = "Added by you"

    private(set) var items: [MemeItem] = []
    /// The sound that is playing now.
    private(set) var playing: String?
    var problem: String?

    @ObservationIgnored let folder: URL
    @ObservationIgnored private let network: Network
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playback: Task<Void, Never>?
    @ObservationIgnored private var nextRequest: [String: Date] = [:]
    @ObservationIgnored private let heard = NSCache<NSString, NSData>()
    private var index: URL { folder.appending(path: "index.json") }

    init(folder: URL, network: @escaping Network = { try await URLSession.shared.data(for: $0) }) {
        (self.folder, self.network) = (folder, network)
        heard.totalCostLimit = 50 << 20
        guard FileManager.default.fileExists(atPath: index.path) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            items = try decoder.decode([MemeItem].self, from: Data(contentsOf: index))
        } catch {
            // Keep the unreadable list: the next save would overwrite it.
            let aside = folder.appending(path: "index.unreadable-\(Int(Date.now.timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: index, to: aside)
            problem = "The meme list could not be read. It was kept as \(aside.lastPathComponent)."
        }
    }

    // MARK: Library

    func url(_ item: MemeItem) -> URL? {
        item.file.map { folder.appending(path: item.kind.rawValue + "s").appending(path: $0) }
    }

    func update(_ id: String, _ change: (inout MemeItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        save()
    }

    func remove(_ item: MemeItem) {
        do {
            if let url = url(item), FileManager.default.fileExists(atPath: url.path) { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
            items.removeAll { $0.id == item.id }
            save()
        } catch { problem = error.localizedDescription }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(items).write(to: index, options: .atomic)
        } catch { problem = "The meme list could not be saved: \(error.localizedDescription)" }
    }

    /// Copies the user's own files in. Moving GIFs become short videos, because the timeline shows a GIF as a still.
    func addFiles(_ urls: [URL]) async {
        var failed: [String] = []
        for url in urls {
            guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
                  let kind: MemeItem.Kind = type.conforms(to: .audio) ? .sound : type.conforms(to: .image) || type.conforms(to: .movie) ? .meme : nil
            else { failed.append(url.lastPathComponent); continue }
            do {
                let temporary = try temporaryFile(url.pathExtension.lowercased())
                defer { try? FileManager.default.removeItem(at: temporary) }
                try await Task.detached { try FileManager.default.copyItem(at: url, to: temporary) }.value
                let item = MemeItem(id: "own:" + UUID().uuidString, kind: kind, title: url.deletingPathExtension().lastPathComponent, category: Self.own, terms: "Your file")
                try await keep(temporary, as: item)
            } catch { failed.append(url.lastPathComponent) }
        }
        if !failed.isEmpty { problem = "Could not add: " + failed.joined(separator: ", ") }
    }

    /// The file of an item, downloaded into the library first when it is an online result.
    func fetch(_ item: MemeItem) async throws -> URL {
        let item = items.first { $0.id == item.id } ?? item
        if let url = url(item) {
            guard FileManager.default.fileExists(atPath: url.path) else { throw MemeError("\(item.title) is missing from the library folder.") }
            return url
        }
        guard let remote = item.remote else { throw MemeError("\(item.title) has no file.") }
        let (data, type) = try await download(remote, item.kind)
        let temporary = try temporaryFile(type.preferredFilenameExtension ?? remote.pathExtension)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary)
        return try await keep(temporary, as: item)
    }

    /// Checks that a file opens, then moves it into the library.
    @discardableResult
    private func keep(_ temporary: URL, as item: MemeItem) async throws -> URL {
        var item = item, file = temporary
        if item.kind == .meme, temporary.pathExtension == "gif", let movie = try await Self.movie(fromGIF: temporary) { file = movie }
        defer { if file != temporary { try? FileManager.default.removeItem(at: file) } }
        if UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
            else { throw MemeError("\(item.title) is not a picture macOS can open.") }
        } else {
            let asset = AVURLAsset(url: file)
            guard let (length, tracks) = try? await asset.load(.duration, .tracks), length.seconds > 0,
                  tracks.contains(where: { $0.mediaType == (item.kind == .sound ? .audio : .video) })
            else { throw MemeError("\(item.title) cannot be played on this Mac.") }
            item.seconds = length.seconds
        }
        let slug = item.title.lowercased().split { !$0.isASCII || !($0.isLetter || $0.isNumber) }.joined(separator: "-").prefix(40)
        item.file = "\(slug.isEmpty ? "item" : slug)-\(UUID().uuidString.prefix(8)).\(file.pathExtension)"
        item.added = .now
        let target = url(item)!
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: target)
        // Two quick clicks on one online result must not leave two entries.
        if let known = items.first(where: { $0.id == item.id }), let url = url(known) {
            try? FileManager.default.removeItem(at: target)
            return url
        }
        items.append(item)
        save()
        return target
    }

    private func temporaryFile(_ ext: String) throws -> URL {
        let place = folder.appending(path: ".downloads")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return place.appending(path: UUID().uuidString).appendingPathExtension(ext)
    }

    /// Puts an item on the timeline at the playhead: memes above the video, sounds on an audio track.
    func add(_ item: MemeItem, to editor: Editor) async {
        let frame = editor.preview.frame, file = editor.file
        do {
            let url = try await fetch(item)
            // The user may have opened another project during the download.
            guard editor.file == file, let media = await editor.importFiles([url]).first else { return }
            editor.add(media, on: nil, at: frame)
        } catch { problem = error.localizedDescription }
    }

    /// Credit lines for every library item on the timeline.
    func credits(for project: Project) -> String {
        let used = Set(project.tracks.flatMap(\.clips).compactMap { project.media($0.mediaID)?.url.standardizedFileURL })
        let mine = items.filter { url($0).map { used.contains($0.standardizedFileURL) } == true }
        func lines(_ licence: Licence) -> [String] {
            mine.filter { $0.licence == licence }.map { item in
                (["\"\(item.title)\"" + (item.author.map { " by \($0)" } ?? ""), item.terms, item.page?.absoluteString ?? ""]).filter { !$0.isEmpty }.joined(separator: ", ")
            }
        }
        let credit = lines(.credit), unclear = lines(.unclear)
        var text = credit
        if !unclear.isEmpty { text += (credit.isEmpty ? [] : [""]) + ["Rights unclear, check before you publish:"] + unclear }
        return text.joined(separator: "\n")
    }

    // MARK: Listening

    func togglePlay(_ item: MemeItem) {
        let again = playing == item.id
        stopSound()
        guard !again else { return }
        playing = item.id
        playback = Task {
            do {
                let data: Data
                if let url = url(items.first { $0.id == item.id } ?? item) { data = try Data(contentsOf: url) }
                else if let hit = heard.object(forKey: item.id as NSString) { data = hit as Data }
                else if let remote = item.remote {
                    data = try await download(remote, .sound).data
                    heard.setObject(data as NSData, forKey: item.id as NSString, cost: data.count)
                } else { throw MemeError("\(item.title) has no file.") }
                try Task.checkCancellation()
                let player = try AVAudioPlayer(data: data)
                self.player = player
                player.play()
                try await Task.sleep(for: .seconds(player.duration + 0.05))
                if playing == item.id { stopSound() }
            } catch is CancellationError {
            } catch where Task.isCancelled {
            } catch {
                problem = error.localizedDescription
                if playing == item.id { stopSound() }
            }
        }
    }

    func stopSound() {
        playback?.cancel()
        player?.stop()
        (playback, player, playing) = (nil, nil, nil)
    }

    // MARK: Online

    /// Asks the online sources. One failing source does not hide the results of the others.
    func search(_ words: String, _ kind: MemeItem.Kind, freeOnly: Bool) async -> [MemeItem] {
        var found: [MemeItem] = [], problems: [String] = []
        func ask(_ source: () async throws -> [MemeItem]) async {
            do { found += try await source() } catch { if !Task.isCancelled { problems.append(error.localizedDescription) } }
        }
        await ask { try await openverse(words, kind) }
        if !freeOnly {
            switch kind {
            case .meme:
                for type in ["image", "gif"] {
                    await ask { try Self.imgflip(await get(URL(string: "https://api.imgflip.com/get_memes?type=\(type)")!)).filter { $0.matches(words) } }
                }
            case .sound:
                var url = URLComponents(string: "https://www.myinstants.com/en/search/")!
                url.queryItems = [URLQueryItem(name: "name", value: words)]
                await ask { Self.myInstants(String(decoding: try await get(url.url!), as: UTF8.self)) }
            }
        }
        problem = problems.isEmpty ? nil : problems.joined(separator: "\n")
        let known = Set(items.map(\.id))
        return found.filter { !known.contains($0.id) && (!freeOnly || $0.licence == .free) }
    }

    private func openverse(_ words: String, _ kind: MemeItem.Kind) async throws -> [MemeItem] {
        var url = URLComponents(string: "https://api.openverse.org/v1/\(kind == .sound ? "audio" : "images")/")!
        url.queryItems = [URLQueryItem(name: "q", value: words), URLQueryItem(name: "license", value: "cc0,by"), URLQueryItem(name: "page_size", value: "20")]
        if kind == .sound { url.queryItems!.append(URLQueryItem(name: "length", value: "shortest")) }
        return try Self.openverse(await get(url.url!), kind)
    }

    /// A small picture for an online result.
    func thumbnail(_ item: MemeItem) async -> NSImage? {
        guard let url = item.thumb, let data = try? await get(url) else { return nil }
        return NSImage(data: data)
    }

    private func get(_ url: URL) async throws -> Data { try await response(url).0 }

    /// One request at a time per host, a quarter second apart, without anything about the user or this app.
    private func response(_ url: URL) async throws -> (Data, URLResponse) {
        guard url.scheme == "https", let host = url.host() else { throw MemeError("Only secure addresses are used.") }
        let slot = max(.now, nextRequest[host] ?? .now)
        nextRequest[host] = slot + 0.25
        try await Task.sleep(for: .seconds(max(0, slot.timeIntervalSinceNow)))
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Mozilla/5.0 (compatible; MemeLibrary/1.0)", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        let (data, response) = try await network(request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return (data, response)
        case 429: throw MemeError("\(host) has a daily search limit and it is used up. Try again tomorrow.")
        case let code: throw MemeError("\(host) did not answer as expected\(code.map { " (\($0))" } ?? "").")
        }
    }

    /// Downloads a media file and checks its size and type.
    private func download(_ url: URL, _ kind: MemeItem.Kind) async throws -> (data: Data, type: UTType) {
        let (data, response) = try await response(url)
        guard data.count > 200, data.count <= 30 << 20 else { throw MemeError("The file is empty or larger than 30 MB.") }
        let claimed = response.mimeType.flatMap { UTType(mimeType: $0) }, named = UTType(filenameExtension: url.pathExtension)
        func fits(_ type: UTType?) -> Bool {
            guard let type else { return false }
            return kind == .sound ? type.conforms(to: .audio) : type.conforms(to: .image) || type.conforms(to: .movie)
        }
        guard let type = fits(claimed) ? claimed : claimed == nil || claimed == .data ? named : nil, fits(type)
        else { throw MemeError("The address did not return a \(kind == .sound ? "sound" : "picture or video").") }
        return (data, type)
    }

    // MARK: Reading the sources

    static func openverse(_ data: Data, _ kind: MemeItem.Kind) throws -> [MemeItem] {
        struct Answer: Decodable {
            struct Tag: Decodable { let name: String }
            struct Result: Decodable {
                let id: String, title: String?, url: URL?, license: String
                let creator: String?, foreign_landing_url: URL?, license_version: String?, duration: Double?, thumbnail: URL?, tags: [Tag]?
            }
            let results: [Result]
        }
        return try JSONDecoder().decode(Answer.self, from: data).results.compactMap { r in
            guard ["cc0", "pdm", "by"].contains(r.license), let url = r.url else { return nil }
            let free = r.license != "by"
            return MemeItem(id: "openverse:" + r.id, kind: kind, title: r.title ?? "Untitled", category: "Online", tags: Array((r.tags ?? []).prefix(8).map(\.name)),
                            page: r.foreign_landing_url, author: r.creator, licence: free ? .free : .credit,
                            terms: r.license == "pdm" ? "Public domain" : free ? "CC0" : "CC BY \(r.license_version ?? "")".trimmingCharacters(in: .whitespaces),
                            seconds: kind == .sound ? r.duration.map { $0 / 1000 } : nil, remote: url, thumb: kind == .meme ? r.thumbnail : nil)
        }
    }

    static func imgflip(_ data: Data) throws -> [MemeItem] {
        struct Answer: Decodable {
            struct Meme: Decodable { let id: String, name: String, url: URL }
            struct Memes: Decodable { let memes: [Meme] }
            let data: Memes
        }
        return try JSONDecoder().decode(Answer.self, from: data).data.memes.map {
            let moving = $0.url.pathExtension == "mp4"
            return MemeItem(id: "imgflip:" + $0.id, kind: .meme, title: $0.name.trimmingCharacters(in: .whitespaces), category: moving ? "Moving" : "Pictures",
                            page: URL(string: "https://imgflip.com/meme/\($0.id)"), terms: "Meme template", remote: $0.url, thumb: moving ? nil : $0.url)
        }
    }

    static func myInstants(_ html: String) -> [MemeItem] {
        let sound = #/play\('(/media/sounds/[^'"]+)'[\s\S]*?<a href="(/[^"]+)"\s*class="instant-link[^>]*>([^<]*)</#
        return html.matches(of: sound).compactMap { match in
            guard let remote = URL(string: "https://www.myinstants.com" + match.1), let page = URL(string: "https://www.myinstants.com" + match.2) else { return nil }
            let title = CFXMLCreateStringByUnescapingEntities(nil, String(match.3) as CFString, nil) as String
            return MemeItem(id: "myinstants:" + page.lastPathComponent, kind: .sound, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                            category: "Online", page: page, terms: "Uploaded by a user", remote: remote)
        }
    }

    // MARK: GIF

    /// Turns a moving GIF into a video next to it. nil for a GIF with one frame.
    /// shortcut: transparent parts become black, use HEVC with alpha when the compositor keeps source transparency
    private nonisolated static func movie(fromGIF gif: URL) async throws -> URL? {
        guard let source = CGImageSourceCreateWithURL(gif as CFURL, nil), let first = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw MemeError("The GIF cannot be read.") }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return nil }
        // Video encoders need even sides.
        let width = max(2, first.width / 2 * 2), height = max(2, first.height / 2 * 2)
        let file = gif.deletingPathExtension().appendingPathExtension("mp4")
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MemeError("The GIF cannot be converted.") }
        writer.startSession(atSourceTime: .zero)
        var time = CMTime.zero
        for i in 0..<count {
            try Task.checkCancellation()
            guard let image = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var made: CVPixelBuffer?
            if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
            guard let buffer = made else { throw MemeError("The GIF cannot be converted.") }
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            let area = CGRect(x: 0, y: 0, width: width, height: height)
            context?.setFillColor(.black)
            context?.fill(area)
            context?.draw(image, in: area)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: time) else { throw writer.error ?? MemeError("The GIF cannot be converted.") }
            let facts = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any], timing = facts?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = timing?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0
            // Browsers play a delay under 20 ms as 100 ms.
            time = time + CMTime(seconds: delay < 0.02 ? 0.1 : delay, preferredTimescale: 600)
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: time)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MemeError("The GIF cannot be converted.") }
        return file
    }
}
