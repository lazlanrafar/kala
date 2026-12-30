import AppKit
import AVFoundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Goenting

/// Answers from memory, so no test touches the network.
private final class FakeNetwork: @unchecked Sendable {
    var answers: [String: (status: Int, type: String, data: Data)] = [:]
    private(set) var requests: [URLRequest] = []
    private let lock = NSLock()

    func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
        lock.withLock { requests.append(request) }
        let url = request.url!.absoluteString
        guard let hit = answers.first(where: { url.contains($0.key) })?.value else { throw URLError(.cannotFindHost) }
        return (hit.data, HTTPURLResponse(url: request.url!, statusCode: hit.status, httpVersion: nil, headerFields: ["Content-Type": hit.type])!)
    }
}

@Suite(.serialized) @MainActor
struct MemeTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "memes-" + UUID().uuidString)
    private let net = FakeNetwork()
    private func store() -> MemeStore { MemeStore(folder: folder) { [net] in try net.answer($0) } }
    private func clean() { try? FileManager.default.removeItem(at: folder) }
    private func leftovers() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: ".downloads").path)) ?? [] }

    private func gif(frames: Int) throws -> Data {
        let data = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil))
        for i in 0..<frames {
            let context = CGContext(data: nil, width: 61, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(i == 0 ? CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1) : CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 61, height: 40))
            CGImageDestinationAddImage(target, context.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 0.5]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(target))
        return data as Data
    }

    private func tone(_ seconds: Double) throws -> Data {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(48000 * seconds))!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![0][i] = sin(Float(i) * 0.05) * 0.5 }
        do { let out = try AVAudioFile(forWriting: file, settings: format.settings); try out.write(from: buffer) }
        return try Data(contentsOf: file)
    }

    private let audio = """
    {"result_count":3,"results":[
    {"id":"a","title":"Ding","url":"https://cdn.test/a.wav","license":"cc0","license_version":"1.0","creator":"Ana","foreign_landing_url":"https://site.test/a","duration":900,"tags":[{"name":"bell"}]},
    {"id":"b","title":"Dong","url":"https://cdn.test/b.wav","license":"by","license_version":"4.0","creator":"Budi","foreign_landing_url":"https://site.test/b","duration":1200,"tags":null},
    {"id":"c","title":"No","url":"https://cdn.test/c.wav","license":"by-nc","duration":1}]}
    """
    private let page = """
    <div class="instant"><button class="small-button" onclick="play('/media/sounds/vine-boom.mp3', 'loader-1', 'vine-boom-sound-70972')" title="x"></button>
    <a href="/en/instant/vine-boom-sound-70972/" class="instant-link link-secondary">Tom &amp; Jerry &#39;BOOM&#39;</a></div>
    <div class="instant"><button onclick="play('/media/sounds/b.mp3', 'l', 'b-2')"></button><a href="/en/instant/b-2/" class="instant-link link-secondary">Bruh</a></div>
    """

    @Test func readsTheSources() throws {
        let sounds = try MemeStore.openverse(Data(audio.utf8), .sound)
        #expect(sounds.map(\.licence) == [.free, .credit], "non-commercial results are left out")
        #expect(sounds[0].seconds == 0.9 && sounds[0].tags == ["bell"] && sounds[1].terms == "CC BY 4.0")
        let instants = MemeStore.myInstants(page)
        #expect(instants.map(\.title) == ["Tom & Jerry 'BOOM'", "Bruh"] && instants.map(\.id) == ["myinstants:vine-boom-sound-70972", "myinstants:b-2"])
        #expect(instants[0].remote?.absoluteString == "https://www.myinstants.com/media/sounds/vine-boom.mp3" && instants[0].licence == .unclear)
        #expect(MemeStore.myInstants("<html></html>").isEmpty)
        let memes = try MemeStore.imgflip(Data(#"{"success":true,"data":{"memes":[{"id":"1","name":"Drake ","url":"https://i.imgflip.com/a.jpg","width":1},{"id":"2","name":"Pop","url":"https://i.imgflip.com/b.mp4"}]}}"#.utf8))
        #expect(memes.map(\.category) == ["Pictures", "Moving"] && memes[0].title == "Drake")
    }

    @Test func searchSurvivesAFailingSourceAndSaysNothingAboutTheUser() async {
        defer { clean() }
        net.answers = ["api.openverse.org": (429, "application/json", Data()), "myinstants.com": (200, "text/html", Data(page.utf8))]
        let s = store()
        #expect(await s.search("vine boom", .sound, freeOnly: false).count == 2)
        #expect(s.problem?.contains("limit") == true)
        for request in net.requests {
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "Mozilla/5.0 (compatible; MemeLibrary/1.0)")
            #expect(!request.httpShouldHandleCookies && request.url!.scheme == "https")
        }
        let before = net.requests.count
        _ = await s.search("vine boom", .sound, freeOnly: true)
        #expect(net.requests.count == before + 1 && net.requests.last?.url?.host() == "api.openverse.org", "free only never asks sources with unclear rights")
    }

    @Test func fetchKeepsGoodFilesAndRefusesBadOnes() async throws {
        defer { clean() }
        let items = try MemeStore.openverse(Data(audio.utf8), .sound), s = store()
        net.answers = ["a.wav": (200, "audio/wav", try tone(0.9)), "b.wav": (200, "text/html", Data(repeating: 65, count: 900))]
        async let one = s.fetch(items[0]), two = s.fetch(items[0])
        let (first, second) = try await (one, two)
        #expect(first == second && s.items.count == 1 && abs((s.items[0].seconds ?? 0) - 0.9) < 0.01)
        #expect(FileManager.default.fileExists(atPath: first.path) && first.deletingLastPathComponent().lastPathComponent == "sounds")
        await #expect(throws: (any Error).self) { try await s.fetch(items[1]) }
        net.answers["b.wav"] = (200, "audio/wav", Data(repeating: 65, count: 900))
        await #expect(throws: (any Error).self) { try await s.fetch(items[1]) }
        #expect(s.items.count == 1 && leftovers().isEmpty)
        s.update(items[0].id) { $0.favourite = true }
        let again = store()
        #expect(again.items.count == 1 && again.items[0].favourite && again.url(again.items[0]) == first)
    }

    @Test func unreadableListIsKept() throws {
        defer { clean() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: folder.appending(path: "index.json"))
        let s = store()
        #expect(s.items.isEmpty && s.problem != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.contains("unreadable") })
    }

    @Test func movingGIFsBecomeVideosAndMemesLandAboveTheVideo() async throws {
        defer { clean() }
        let source = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        let moving = source.appending(path: "Dance party.gif"), still = source.appending(path: "still.gif"), text = source.appending(path: "notes.txt"), sound = source.appending(path: "beep.wav")
        try gif(frames: 4).write(to: moving)
        try gif(frames: 1).write(to: still)
        try Data("hi".utf8).write(to: text)
        try tone(1).write(to: sound)
        let s = store()
        await s.addFiles([moving, still, text, sound])
        #expect(s.items.map(\.title) == ["Dance party", "still", "beep"] && s.problem?.contains("notes.txt") == true)
        #expect(FileManager.default.fileExists(atPath: moving.path), "the user's file stays")
        #expect(s.items[0].file?.hasSuffix(".mp4") == true && abs((s.items[0].seconds ?? 0) - 2) < 0.05 && s.items[1].file?.hasSuffix(".gif") == true)
        #expect(leftovers().isEmpty)

        let editor = Editor(file: source.appending(path: "project.json"))
        editor.addText(TextStyle())
        editor.edit { p in p.tracks[p.mainIndex].clips = [Clip(text: TextStyle(), duration: 300)] }
        editor.preview.seek(40)
        for item in s.items { await s.add(item, to: editor) }
        let p = editor.project
        #expect(p.tracks[p.mainIndex].clips.count == 1, "the main track is left alone")
        let memes = p.tracks[..<p.mainIndex].filter { $0.kind == .video }.flatMap(\.clips), sounds = p.tracks[(p.mainIndex + 1)...].flatMap(\.clips)
        #expect(memes.map(\.start) == [40, 40] && sounds.map(\.start) == [40])
        #expect(s.credits(for: p).contains("Rights unclear") && s.credits(for: p).contains("Dance party"))
        s.update(s.items[0].id) { ($0.licence, $0.author, $0.terms) = (.credit, "Ana", "CC BY 4.0") }
        #expect(s.credits(for: p).hasPrefix("\"Dance party\" by Ana, CC BY 4.0"))
        #expect(s.credits(for: Project()).isEmpty)
    }

    /// Set MEME_RENDER to a folder with a library to get pictures of the panels.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MEME_RENDER"] != nil)) func render() async throws {
        let root = URL(filePath: ProcessInfo.processInfo.environment["MEME_RENDER"]!)
        let s = MemeStore(folder: root.appending(path: "pack")) { _ in throw URLError(.notConnectedToInternet) }
        for (name, tab, effects) in [("memes", LibraryPanel.Tab.stickers, false), ("sounds", .audio, true), ("audio", .audio, false), ("media", .media, false)] {
            let view = NSHostingView(rootView: LibraryPanel(editor: Editor(), memes: s, tab: tab, effects: effects)
                .frame(width: 600, height: 500).background(Theme.panel).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).preferredColorScheme(.dark))
            let window = NSWindow(contentRect: CGRect(x: -3000, y: 0, width: 600, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.orderFrontRegardless()
            try await Task.sleep(for: .seconds(3))
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: root.appending(path: "ui-\(name).png"))
            window.close()
        }
    }
}
