import AVFoundation
import Foundation
import Testing
@testable import Kala

@Suite(.serialized) @MainActor
final class PictureWorkTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "kala-picture-\(UUID().uuidString)")
    private let maker: PictureMaker

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        maker = PictureMaker(folder: folder.appending(path: "copies"))
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Five seconds, each frame a little brighter than the one before, so that a picture tells its time.
    private func film(_ name: String = "a.mp4", fps: String = "30") throws -> Media {
        let url = folder.appending(path: name), p = Process()
        (p.executableURL, p.arguments) = (URL(filePath: "/opt/homebrew/bin/ffmpeg"), ["-v", "error", "-y", "-f", "lavfi", "-i", "color=black:s=320x180:r=\(fps):d=5,format=yuv420p,geq=lum='16+N':cb=128:cr=128",
            "-c:v", "libx264", "-qp", "4", "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", url.path])
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
        return Media(url: url, kind: .video, seconds: 5, fps: fps == "24000/1001" ? 23.976 : Double(fps), width: 320, height: 180)
    }

    /// Brightness in the middle of these frames of the timeline.
    private func shades(_ p: Project, _ frames: [Int]) async throws -> [Double] {
        let cut = try await Cut(Timing(p), known: [:])
        #expect(cut.missing.isEmpty)
        let generator = AVAssetImageGenerator(asset: cut.composition)
        (generator.videoComposition, generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (cut.picture(p), .zero, .zero)
        generator.maximumSize = CGSize(width: 160, height: 90)
        var result: [Double] = []
        for frame in frames {
            let image = try await generator.image(at: p.rate.time(frame)).image
            let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image.cropping(to: CGRect(x: 70, y: 40, width: 20, height: 10))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            result.append(Double(context.data!.load(as: UInt8.self)))
        }
        return result
    }

    private func project(_ media: Media, _ clips: [Clip], rate: FrameRate = .r30) -> Project {
        Project(media: [media], tracks: [Track(kind: .video, isMain: true, clips: clips)], rate: rate)
    }

    /// The copy must show the same moment as the original in every frame, or edits would shift when it lands.
    @Test(arguments: ["30", "60", "24000/1001"]) func aCopyKeepsTheTimeOfEveryFrame(_ fps: String) async throws {
        let media = try film(fps: fps)
        var first = Clip(mediaID: media.id, duration: 40, sourceIn: 47), second = Clip(mediaID: media.id, start: 40, duration: 60, sourceIn: 70, speed: 0.5)
        var p = project(media, [first, second])
        second.transition = Transition(kind: .dissolve)
        p.tracks[0].clips[1] = second
        let frames = Array(stride(from: 0, to: 100, by: 3)) + [39, 40, 41, 99], plain = try await shades(p, frames)
        #expect(Set(plain).count > 20)
        (first.denoise, second.denoise) = (0.5, 0.5)
        p.tracks[0].clips = [first, second]
        try await maker.finish(p.pictureParts())
        #expect(Timing(p).tracks.values.joined().allSatisfy { $0.picture != nil })
        #expect(zip(plain, try await shades(p, frames)).allSatisfy { abs($0 - $1) <= 2 })
    }

    @Test(.enabled(if: NoiseStep.isSupported && BetweenStep.supported)) func noiseAndNewFramesWorkTogether() async throws {
        let media = try film(), frames = Array(0..<60)
        var p = project(media, [Clip(mediaID: media.id, duration: 60, sourceIn: 45, speed: 0.5)])
        let plain = try await shades(p, frames)
        (p.tracks[0].clips[0].denoise, p.tracks[0].clips[0].smooth) = (0.7, true)
        try await maker.finish(p.pictureParts())
        #expect(try FileManager.default.contentsOfDirectory(atPath: maker.copies.folder.path).count == 1)
        let worked = try await shades(p, frames)
        #expect(Timing(p).tracks.values.joined().first?.picture != nil && zip(plain, worked).allSatisfy { abs($0 - $1) <= 3 })
        // The film gets brighter all the time, so each frame has a moment of its own only when new ones were made.
        #expect(zip(worked, worked.dropFirst()).allSatisfy { $0 <= $1 } && Set(worked).count > Set(plain).count, "\(Set(plain).count) \(Set(worked).count)")
    }

    @Test func smallTrimsAndSplitsNeedNoNewCopy() async throws {
        let media = try film(), clip = Clip(mediaID: media.id, duration: 60, sourceIn: 45, denoise: 0.5)
        var p = project(media, [clip])
        #expect(p.pictureParts() == [PicturePart(url: media.url, work: PictureWork(noise: 0.5), from: 1, to: 4)])
        try await maker.finish(p.pictureParts())
        let made = try FileManager.default.contentsOfDirectory(atPath: maker.copies.folder.path)
        #expect(made.count == 1)
        p.trim(clip.id, .leading, by: 10)
        p.split(at: 30, ids: [clip.id])
        #expect(p.tracks[0].clips.count == 2 && Timing(p).tracks.values.joined().allSatisfy { $0.picture != nil })
        // Found again by a new start of the app, and another strength is another file.
        let again = PictureMaker(folder: maker.copies.folder)
        try await again.finish(p.pictureParts())
        #expect(try FileManager.default.contentsOfDirectory(atPath: maker.copies.folder.path) == made)
        p.tracks[0].clips[0].denoise = 0.9
        #expect(Timing(p).tracks.values.joined().filter { $0.picture != nil }.count == 1)
    }

    @Test func theEditorPreparesInTheBackgroundAndCancels() async throws {
        let media = try film(), editor = Editor(file: folder.appending(path: "project.json")), clip = Clip(mediaID: media.id, duration: 90)
        editor.preview.pictures.copies.folder = folder.appending(path: "copies")
        editor.edit { $0 = self.project(media, [clip]) }
        editor.selection = [clip.id]
        let pictures = editor.preview.pictures
        editor.updateSelection("noise") { $0.denoise = 0.5 }
        for _ in 0..<100 where pictures.states.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(pictures.state(of: editor.project.pictureParts(of: [clip.id])) != nil)
        editor.undo()
        #expect(pictures.states.isEmpty && editor.project.clip(clip.id)?.denoise == nil)
        editor.redo()
        for _ in 0..<500 where !pictures.states.isEmpty || Timing(editor.project).tracks.values.joined().first?.picture == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(Timing(editor.project).tracks.values.joined().first?.picture != nil && editor.preview.problem == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "copies").path).allSatisfy { !$0.hasPrefix(".") })
    }

    @Test func aFailureIsToldAndTheOriginalStays() async throws {
        let bad = folder.appending(path: "bad.mov")
        try Data("no film".utf8).write(to: bad)
        let p = project(Media(url: bad, kind: .video, seconds: 5, fps: 30), [Clip(duration: 60)])
        var q = p
        q.tracks[0].clips[0].mediaID = p.media[0].id
        q.tracks[0].clips[0].denoise = 0.5
        await #expect(throws: (any Error).self) { try await self.maker.finish(q.pictureParts()) }
        maker.want(q.pictureParts()) {}
        for _ in 0..<200 { if case .failed = maker.state(of: q.pictureParts()) { break }; try await Task.sleep(for: .milliseconds(20)) }
        guard case .failed = maker.state(of: q.pictureParts()) else { Issue.record("no failure"); return }
        maker.forgive()
        #expect(maker.states.isEmpty)
    }

    @Test func oldProjectsAskForNothing() throws {
        let old = #"{"id":"\#(UUID().uuidString)","start":0,"duration":10}"#, clip = try JSONDecoder().decode(Clip.self, from: Data(old.utf8))
        #expect(clip.denoise == nil && !clip.smooth)
    }

    @Test func aNewShotIsFound() {
        let dark = [UInt8](repeating: 30, count: 576), bright = [UInt8](repeating: 90, count: 576)
        #expect(PictureMaker.isCut(dark, bright) && !PictureMaker.isCut(dark, dark.map { $0 + 10 }))
    }
}
