import AVFoundation
import CoreImage
import Observation

/// Plays the project and exports it. Both use the same `Cut` and the same `Compositor`.
@MainActor @Observable
final class Preview {
    /// Playhead position. Changes on every displayed frame, so read it only in small views.
    private(set) var frame = 0
    private(set) var isPlaying = false
    /// -2, -1, 1 or 2. Edits and rebuilds keep it.
    private(set) var speed: Float = 1
    /// Why part of the preview is missing, for example a file that is gone. nil when all is well.
    private(set) var problem: String?
    @ObservationIgnored let player = AVPlayer()
    let voice = VoiceCleaner(), pictures = PictureMaker()
    /// Shows the edge of a clip while it is trimmed, over the normal picture. nil at all other times.
    private(set) var edge: AVPlayer?

    @ObservationIgnored private var project = Project()
    @ObservationIgnored private var sources: [URL: Source] = [:]
    @ObservationIgnored private var built: (timing: Timing, cut: Cut)?
    @ObservationIgnored private var building: (timing: Timing, task: Task<Void, Never>)?
    @ObservationIgnored private var swappedAt = Date.distantPast
    @ObservationIgnored private var seeks = 0
    @ObservationIgnored private var seeking = false
    /// The frame under the pointer, shown instead of the one at the playhead.
    private(set) var peeked: Int?
    @ObservationIgnored private var sound: [CMPersistentTrackID: VolumeCurve] = [:]
    @ObservationIgnored private var listening = false
    /// AVPlayer needs its time observer kept, and removed before the player goes away.
    @ObservationIgnored private var observers: [Any] = []

    isolated deinit {
        player.removeTimeObserver(observers[0])
        NotificationCenter.default.removeObserver(observers[1])
    }

    init() {
        player.actionAtItemEnd = .pause
        observers.append(player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] now in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying, !self.seeking else { return }
                self.frame = max(0, min(self.project.rate.frame(now.seconds), self.project.duration))
                if self.speed < 0, now.seconds <= 0 { self.stop() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as AnyObject
            MainActor.assumeIsolated {
                // The report of a backward run that reached the start can come after the user pressed play again.
                guard let self, item === self.player.currentItem, (self.speed < 0) == (self.player.currentTime().seconds <= 0) else { return }
                self.stop()
                self.frame = self.speed < 0 ? 0 : self.project.duration
            }
        })
    }

    // MARK: Project

    /// Opened files are known by their path, and another file may be there now.
    func forget() { (sources, built) = ([:], nil) }

    /// `frame` is where the picture at the playhead went. The old picture stays until the new cut is ready.
    func sync(_ project: Project, at frame: Int? = nil) {
        self.project = project
        if let frame { self.frame = min(max(frame, 0), project.duration) }
        if self.frame > project.duration { self.frame = project.duration }
        clean()
        let timing = Timing(project)
        if timing.duration == 0 {
            building?.task.cancel()
            (building, built, problem, isPlaying) = (nil, nil, nil, false)
            player.replaceCurrentItem(with: nil)
        } else if let building {
            // The running build reads the newest visuals when it lands.
            if building.timing != timing { rebuild(timing) }
        } else if let built, built.timing == timing {
            guard let item = player.currentItem else { return }
            problem = problem(built.cut)
            item.videoComposition = built.cut.picture(project)
            // A new mix starts its filters again, so it is only set when the sound has changed.
            let sound = built.cut.sound(project)
            if sound != self.sound { (self.sound, item.audioMix) = (sound, Cut.mix(sound)) }
            listen()
        } else {
            rebuild(timing)
        }
    }

    private func rebuild(_ timing: Timing) {
        building?.task.cancel()
        let known = sources
        // Each swap restarts playback, so a burst of edits while playing would freeze the playhead.
        let wait = isPlaying ? max(0, 1 + swappedAt.timeIntervalSinceNow) : 0
        building = (timing, Task.detached(priority: .userInitiated) { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            let result: Result<Cut, any Error>
            do { result = .success(try await Cut(timing, known: known)) } catch { result = .failure(error) }
            await self?.land(result, timing)
        })
    }

    private func land(_ result: Result<Cut, any Error>, _ timing: Timing) {
        guard building?.timing == timing, !Task.isCancelled else { return }
        building = nil
        switch result {
        case .failure(let error):
            problem = error.localizedDescription
        case .success(let cut):
            sources = cut.sources
            built = (timing, cut)
            problem = problem(cut)
            let item = AVPlayerItem(asset: cut.composition)
            item.audioTimePitchAlgorithm = .spectral
            item.seekingWaitsForVideoCompositionRendering = true
            item.videoComposition = cut.picture(project)
            sound = cut.sound(project)
            item.audioMix = Cut.mix(sound)
            // shortcut: a plain swap may flash while playing, use a second pre-rolled player when agent edits go live
            player.replaceCurrentItem(with: item)
            swappedAt = .now
            seek(frame)
            if isPlaying { player.rate = speed }
            listen()
        }
    }

    /// Until a voice or picture is ready, the original plays.
    private func clean() {
        voice.want(project.voiced) { [weak self] in self.map { $0.sync($0.project) } }
        pictures.want(project.pictureParts()) { [weak self] in self.map { $0.sync($0.project) } }
    }

    /// Tries again to make the pictures that failed.
    func retryPictures() {
        pictures.forgive()
        sync(project)
    }

    /// Tries again to clean these files.
    func cleanAgain(_ files: Set<URL>) {
        voice.forgive(files)
        sync(project)
    }

    /// Finds out in the background where the files speak. The mix is made again when that is known.
    private func listen() {
        let files = project.soundFiles.filter { Hearing.known($0) == nil }
        guard !files.isEmpty, !listening else { return }
        listening = true
        Task { [weak self] in
            var new = false
            for file in files { if await Hearing.shared.of(file) != nil { new = true } }
            guard let self else { return }
            listening = false
            if new { sync(project) }
        }
    }

    private func problem(_ cut: Cut) -> String? {
        let missing = cut.missing.isEmpty ? [] : ["Cannot read: " + cut.missing.joined(separator: ", ")]
        let noisy = Set(project.voiced.filter { if case .failed = voice.states[$0.url] { true } else { false } }.map(\.name)).subtracting(cut.missing).sorted()
        let raw = Set(pictures.states.compactMap { part, state in if case .failed = state { part.url.lastPathComponent } else { nil } }).sorted()
        let all = missing + (raw.isEmpty ? [] : ["The picture could not be prepared in: " + raw.joined(separator: ", ")]) + (noisy.isEmpty ? [] : ["The voice could not be cleaned in: " + noisy.joined(separator: ", ")]) + project.lutProblems
        return all.isEmpty ? nil : all.joined(separator: "\n")
    }

    // MARK: Transport

    func seek(_ frame: Int) {
        self.frame = min(max(frame, 0), project.duration)
        peeked = nil
        show()
    }

    /// Shows another frame while the playhead stays. nil goes back to it.
    func peek(_ frame: Int?) {
        let frame = isPlaying ? nil : frame.map { min(max($0, 0), project.duration) }
        guard frame != peeked else { return }
        peeked = frame
        show()
    }

    private func show() {
        seeks += 1
        guard !seeking else { return }
        seeking = true
        Task {
            // One seek in flight. Loose while the target keeps moving, exact once it settles.
            var loose = false
            while true {
                let rate = project.rate, request = seeks, slack = loose ? rate.time(5) : .zero
                await player.seek(to: rate.time(peeked ?? self.frame), toleranceBefore: slack, toleranceAfter: slack)
                if seeks != request { loose = true } else if loose { loose = false } else { break }
            }
            seeking = false
            // An item that was still loading refuses to play backwards and leaves the player paused.
            if isPlaying, player.rate == 0 { player.rate = speed }
        }
    }

    // MARK: Edge of a trim

    @ObservationIgnored private var strips: [UUID: AVPlayer] = [:]
    @ObservationIgnored private var loading: Set<UUID> = []
    @ObservationIgnored private var wanted: (clip: UUID, frame: Int)?
    @ObservationIgnored private var showing = false

    /// Shows the first or last frame of a clip while its edge is moved. The clip may already be longer than in the project,
    /// so it gets a player of its own with the whole file.
    func showEdge(_ clip: Clip, _ edge: Edge, in project: Project) {
        guard !isPlaying, let length = project.source(clip), project.trackKind(for: clip) == .video else { return }
        let into = edge == .leading ? 0 : clip.duration - 1
        wanted = (clip.id, Int(Double(clip.source(at: into)) / clip.speed))
        if strips[clip.id] != nil { return seekEdge() }
        guard loading.insert(clip.id).inserted else { return }
        let strip = project.strip(clip, at: into, length: max(1, Int(Double(length) / clip.speed))), known = sources
        Task {
            defer { loading.remove(clip.id) }
            guard let cut = try? await Cut(Timing(strip), known: known), wanted != nil else { return }
            let item = AVPlayerItem(asset: cut.composition)
            item.seekingWaitsForVideoCompositionRendering = true
            item.videoComposition = cut.picture(strip)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            for _ in 0..<100 where item.status == .unknown { try? await Task.sleep(for: .milliseconds(10)) }
            guard item.status == .readyToPlay, wanted != nil else { return }
            strips[clip.id] = player
            seekEdge()
        }
    }

    func hideEdge() {
        guard wanted != nil || edge != nil else { return }
        (strips, wanted, edge) = ([:], nil, nil)
    }

    private func seekEdge() {
        guard !showing else { return }
        showing = true
        Task {
            var done: (clip: UUID, frame: Int)?
            while let now = wanted, now.clip != done?.clip || now.frame != done?.frame, let player = strips[now.clip] {
                await player.seek(to: project.rate.time(now.frame), toleranceBefore: .zero, toleranceAfter: .zero)
                done = now
                // Only now, or it would show black first.
                if wanted != nil, edge !== player { edge = player }
            }
            showing = false
        }
    }

    func togglePlay() { isPlaying ? pause() : play(1) }

    private func stop() {
        isPlaying = false
        player.pause()
    }

    /// The player runs on for a moment, so without the seek an edit at the playhead can be one frame off the picture.
    private func pause() {
        stop()
        seek(frame)
    }

    private func play(_ speed: Float) {
        guard project.duration > 0, speed > 0 || frame > 0 else { return }
        (self.speed, isPlaying) = (speed, true)
        if speed > 0, frame >= project.duration { seek(0) } else if peeked != nil { seek(frame) }
        player.rate = speed
    }

    enum Shuttle { case back, stop, forward }
    /// J, K and L. Twice the same way plays at 2x, the other way turns round.
    func shuttle(_ way: Shuttle) {
        switch way {
        case .stop: pause()
        case .forward: play(isPlaying && speed > 0 ? 2 : 1)
        case .back: play(isPlaying && speed < 0 ? -2 : -1)
        }
    }
}

extension Project {
    /// The whole file behind one clip, looking as the clip does `into` frames after its start, with the stills and adjustments over it.
    /// shortcut: effects that grow over a clip show the amount for the whole file, give them their real length if that is missed.
    func strip(_ clip: Clip, at into: Int, length: Int) -> Project {
        func still(_ c: Clip, _ into: Int) -> Clip {
            var still = c.moved(at: min(max(into, 0), c.duration - 1), rate)
            still.grade = c.graded(at: into, rate)
            (still.keys, still.colorKeys, still.motion, still.transition, still.fadeIn, still.fadeOut) = ([], [], nil, nil, 0, 0)
            (still.start, still.duration, still.wordsOver) = (0, length, 0)
            still.text?.highlight = nil
            return still
        }
        var p = self
        let now = clip.start + into, home = locate(clip.id)?.track
        (p.magnet, p.markers) = (false, [])
        for t in p.tracks.indices {
            if t == home {
                var whole = still(clip, into)
                (whole.sourceIn, whole.volume) = (0, 0)
                p.tracks[t].clips = [whole]
            } else {
                p.tracks[t].clips = t > home ?? 0 ? [] : tracks[t].clips.first { $0.start <= now && now < $0.end && source($0) == nil }.map { [still($0, now - $0.start)] } ?? []
            }
        }
        return p
    }

    /// The same picture for a canvas `scale` times as large.
    func enlarged(by scale: Double) -> Project {
        var p = self
        for t in p.tracks.indices {
            for c in p.tracks[t].clips.indices {
                p.tracks[t].clips[c].x *= scale
                p.tracks[t].clips[c].y *= scale
                p.tracks[t].clips[c].text?.size *= scale
                p.tracks[t].clips[c].motion?.x *= scale
                p.tracks[t].clips[c].motion?.y *= scale
                for k in p.tracks[t].clips[c].keys.indices {
                    p.tracks[t].clips[c].keys[k].x *= scale
                    p.tracks[t].clips[c].keys[k].y *= scale
                }
            }
        }
        return p
    }

    /// Why the .cube files in use cannot be applied, one text per file.
    var lutProblems: [String] {
        Set(tracks.flatMap(\.clips).flatMap { $0.colorKeys.isEmpty ? [$0.grade] : $0.colorKeys.map(\.grade) }.compactMap(\.lut)).sorted { $0.path < $1.path }.compactMap { url in
            do { _ = try CubeFile.cached(url); return nil } catch { return error.localizedDescription }
        }
    }
}

struct EngineError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The part of a project that needs a new composition when it changes. All else is only redrawn.
struct Timing: Hashable, Sendable {
    struct Piece: Hashable {
        var url: URL
        var start, duration, sourceIn: Int
        var speed: Double
        var audioOnly = false
        var frozen = false
        /// Frames of picture a transition needs before the start and after the end.
        var before = 0, after = 0
        /// The two pictures of a transition are on different composition tracks.
        var lane = 0
        /// The same for sound that crosses over.
        var early = 0, late = 0, side = 0
        /// Takes the place of the picture of the file.
        var picture: PictureCopy?
    }
    var rate: FrameRate
    var duration: Int
    /// Without the colour input, which is only drawn.
    var media: Set<Media>
    var tracks: [UUID: [Piece]] = [:]
    /// The parts of cleaned sounds, which play next to the original for all clips of a file. So the strength is only a volume.
    var cleaned: [URL: CleanedVoice]

    init(_ project: Project) {
        rate = project.rate
        duration = project.duration
        cleaned = Dictionary(project.voiced.compactMap { m in VoiceCleaner.known(m.url).map { (m.url, $0) } }, uniquingKeysWith: { a, _ in a })
        let byID = Dictionary(project.media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let clips = project.tracks.flatMap(\.clips)
        media = Set(clips.compactMap { $0.mediaID.flatMap { byID[$0] } }.map { var m = $0; m.input = .rec709; return m })
        for track in project.tracks {
            var pieces: [Piece] = []
            let lanes = track.lanes(rate), sides = track.lanes(rate, sound: true)
            for (c, clip) in track.clips.enumerated() {
                guard let media = clip.mediaID.flatMap({ byID[$0] }), media.kind != .image else { continue }
                let next = Piece(url: media.url, start: clip.start, duration: clip.duration, sourceIn: clip.sourceIn, speed: clip.speed, audioOnly: clip.audioOnly,
                                 frozen: clip.frozen, before: track.blend(into: c, rate)?.before ?? 0, after: track.blend(into: c + 1, rate)?.after ?? 0, lane: lanes[c],
                                 early: track.crossing(into: c, rate)?.before ?? 0, late: track.crossing(into: c + 1, rate)?.after ?? 0, side: sides[c],
                                 picture: project.picturePart(track, c, media).flatMap(PictureMaker.known))
                // A plain split plays the same, so it needs no rebuild.
                if let last = pieces.last, last.url == next.url, last.speed == 1, next.speed == 1, last.lane == next.lane, last.picture == next.picture, !last.frozen, !next.frozen,
                   last.start + last.duration == next.start, last.sourceIn + last.duration == next.sourceIn {
                    pieces[pieces.count - 1].duration += next.duration
                    (pieces[pieces.count - 1].after, pieces[pieces.count - 1].late) = (next.after, next.late)
                } else {
                    pieces.append(next)
                }
            }
            if !pieces.isEmpty { tracks[track.id] = pieces }
        }
    }
}

extension Track {
    /// The transition into clip `c` when its sound crosses over. A plain split plays on instead: the same sound twice would be louder.
    func crossing(into c: Int, _ rate: FrameRate) -> (before: Int, after: Int)? {
        guard c > 0, clips.indices.contains(c), clips[c].transition?.sound == true else { return nil }
        let (a, b) = (clips[c - 1], clips[c])
        return a.mediaID == b.mediaID && a.speed == b.speed && abs(a.sourceIn + a.sourceLength - b.sourceIn) <= 1 ? nil : blend(into: c, rate)
    }

    /// The composition track of each clip's picture, or of its sound: it changes at every transition.
    func lanes(_ rate: FrameRate, sound: Bool = false) -> [Int] {
        var lane = 0
        return clips.indices.map { c in
            if (sound ? crossing(into: c, rate) : blend(into: c, rate)) != nil { lane = 1 - lane }
            return lane
        }
    }
}

/// An opened media file.
struct Source: @unchecked Sendable {
    var still: CIImage?
    /// Tracks do not keep their asset alive.
    var asset: AVURLAsset?
    var video, audio: AVAssetTrack?
    var videoRange = CMTimeRange.zero, audioRange = CMTimeRange.zero
    var orientation = CGImagePropertyOrientation.up
    /// Codec, sample rate and channels.
    var audioFormat: [Double] = []

    init?(_ media: Media) async {
        guard FileManager.default.isReadableFile(atPath: media.url.path) else { return nil }
        if media.kind == .image {
            // Decoded once and held: the compositor would otherwise decode the file on every frame.
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 3840] as [CFString: Any]
            guard let file = CGImageSourceCreateWithURL(media.url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(file, 0, options as CFDictionary) else { return nil }
            still = CIImage(cgImage: Self.inSRGB(image) ?? image)
            return
        }
        let asset = AVURLAsset(url: media.url)
        guard let tracks = try? await asset.load(.tracks) else { return nil }
        self.asset = asset
        if let track = tracks.first(where: { $0.mediaType == .video }), media.kind == .video {
            guard let (range, segments, t) = try? await track.load(.timeRange, .segments, .preferredTransform) else { return nil }
            // A picture that starts late has an empty first segment.
            let start = segments.first { !$0.isEmpty }?.timeMapping.target.start ?? range.start
            (video, videoRange) = (track, CMTimeRange(start: start, end: range.end))
            let mirrored = t.a * t.d - t.b * t.c < 0
            orientation = switch (t.a.rounded(), t.b.rounded()) {
            case (0, 1): mirrored ? .leftMirrored : .right
            case (0, -1): mirrored ? .rightMirrored : .left
            case (-1, 0): mirrored ? .upMirrored : .down
            default: mirrored ? .downMirrored : .up
            }
        }
        if let track = tracks.first(where: { $0.mediaType == .audio }) {
            guard let (range, formats) = try? await track.load(.timeRange, .formatDescriptions) else { return nil }
            (audio, audioRange) = (track, range)
            if let format = formats.first?.audioStreamBasicDescription { audioFormat = [Double(format.mFormatID), format.mSampleRate, Double(format.mChannelsPerFrame)] }
        }
        if video == nil && audio == nil { return nil }
    }
}

private extension Source {
    /// The compositor reads raw values, so a photo in Display P3 or Adobe RGB is converted here. sRGB shares its primaries
    /// with Rec.709 and keeps its values, as in Resolve.
    static func inSRGB(_ image: CGImage) -> CGImage? {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        if image.colorSpace?.name == srgb.name { return image }
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: 0, space: srgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context?.makeImage()
    }
}

/// A composition with the timing of a project, and what is needed to draw on it.
struct Cut: @unchecked Sendable {
    let composition: AVComposition
    private(set) var sources: [URL: Source] = [:]
    private(set) var missing: [String] = []
    private let base: CMPersistentTrackID
    private let rate: FrameRate
    private var video: [UUID: [Int: CMPersistentTrackID]] = [:]
    private var audio: [UUID: [Lane: CMPersistentTrackID]] = [:]
    private var cleaned: [URL: [Part: Source]] = [:]

    init(_ timing: Timing, known: [URL: Source]) async throws {
        for media in timing.media.sorted(by: { $0.name < $1.name }) {
            if let source = known[media.url] { sources[media.url] = source }
            else if let source = await Source(media) { sources[media.url] = source }
            else { missing.append(media.name) }
            guard let copies = timing.cleaned[media.url] else { continue }
            for url in [copies.voice, copies.rest] { sources[url] = if let source = known[url] { source } else { await Source(Media(url: url, kind: .audio)) } }
            if let voice = sources[copies.voice], let rest = sources[copies.rest] { cleaned[media.url] = [.voice: voice, .rest: rest] } else { missing.append("the cleaned voice of \(media.name)") }
        }
        for copy in Set(timing.tracks.values.joined().compactMap(\.picture)) {
            if let source = known[copy.url] { sources[copy.url] = source } else if let source = await Source(Media(url: copy.url, kind: .video)) { sources[copy.url] = source } else { missing.append("a prepared picture") }
        }
        try Task.checkCancellation()
        rate = timing.rate

        let result = AVMutableComposition()
        func newTrack(_ type: AVMediaType) throws -> AVMutableCompositionTrack {
            guard let track = result.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw EngineError("The timeline has too many tracks.")
            }
            return track
        }
        let (blackAsset, black) = try await Self.black()
        defer { withExtendedLifetime(blackAsset) {} }
        let under = try newTrack(.video)
        try under.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)), of: black, at: .zero)
        under.scaleTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)), toDuration: rate.time(timing.duration))
        base = under.trackID

        for (id, pieces) in timing.tracks {
            try Task.checkCancellation()
            var picture: [Int: AVMutableCompositionTrack] = [:], sound: [Lane: AVMutableCompositionTrack] = [:]
            for piece in pieces {
                guard let source = sources[piece.url] else { continue }
                let copy = if let picture = piece.picture { sources[picture.url] } else { Source?.none }, shift = copy == nil ? .zero : CMTime(seconds: piece.picture!.from, preferredTimescale: 90000)
                if let track = copy?.video ?? source.video, !piece.audioOnly {
                    try Self.insert(piece, timing.rate, of: track, copy?.videoRange ?? source.videoRange, from: shift, into: &picture[piece.lane]) { try newTrack(.video) }
                }
                if let track = source.audio, !piece.frozen {
                    try Self.insert(piece, timing.rate, of: track, source.audioRange, into: &sound[Lane(source, piece.start, piece.speed, piece.side)]) { try newTrack(.audio) }
                    for (part, source) in cleaned[piece.url] ?? [:] {
                        guard let track = source.audio else { continue }
                        try Self.insert(piece, timing.rate, of: track, source.audioRange, into: &sound[Lane(source, piece.start, piece.speed, piece.side, part)]) { try newTrack(.audio) }
                    }
                }
            }
            video[id] = picture.mapValues(\.trackID)
            audio[id] = sound.mapValues(\.trackID)
        }
        composition = result.copy() as! AVComposition
    }

    private enum Part { case original, voice, rest }

    /// The sound of one timeline track is spread over several composition tracks, by what may not share one.
    private struct Lane: Hashable {
        /// The player freezes when the format changes on a track with an audio tap.
        let format: [Double]
        /// Sound that plays faster or slower. macOS stretches it to a slightly wrong length, up to a few ms per clip, and all that
        /// follows on the same track is late by the sum. Four tracks share what is left of that among those clips.
        let stretched: Int
        /// The two sounds of a transition.
        let side: Int
        let part: Part

        init(_ source: Source, _ start: Int, _ speed: Double, _ side: Int, _ part: Part = .original) { (format, stretched, self.side, self.part) = (source.audioFormat, speed == 1 ? 0 : 1 + start % 4, side, part) }
    }

    /// `shift` is the time in the file where `track` begins. `target` is made when there is something to put on it: macOS plays no composition that has an empty track.
    private static func insert(_ piece: Timing.Piece, _ rate: FrameRate, of track: AVAssetTrack, _ available: CMTimeRange, from shift: CMTime = .zero,
                               into target: inout AVMutableCompositionTrack?, new: () throws -> AVMutableCompositionTrack) throws {
        // Many files round the times of their frames, so asking for exactly the start of a frame can give the one before.
        let moment = CMTime(value: 1, timescale: 1000), video = track.mediaType == .video, (before, after) = video ? (piece.before, piece.after) : (piece.early, piece.late)
        let first = rate.time(piece.start - before), end = rate.time(piece.start + piece.duration + after)
        // Exact, not in whole source frames: a composition longer than its instructions does not play, a shorter one ends in black.
        let wanted = CMTimeRange(start: rate.time(piece.sourceIn) - shift + (video ? moment : .zero) - CMTimeMultiplyByFloat64(rate.time(before), multiplier: piece.speed),
                                 duration: CMTimeMultiplyByFloat64(rate.time(before + piece.duration + after), multiplier: piece.speed))
        func place(_ t: CMTime) -> CMTime {
            t <= wanted.start ? first : t >= wanted.end ? end : first + CMTimeMultiplyByFloat64(t - wanted.start, multiplier: 1 / piece.speed)
        }
        func put(_ range: CMTimeRange, _ from: CMTime, _ to: CMTime, stretch: Bool) throws {
            guard range.duration > .zero, to > from else { return }
            let lane = try target ?? new()
            target = lane
            try lane.insertTimeRange(range, of: track, at: from)
            if stretch { lane.scaleTimeRange(CMTimeRange(start: from, duration: range.duration), toDuration: to - from) }
        }
        if piece.frozen {
            let at = max(available.start, min(rate.time(piece.sourceIn) - shift + moment, available.end - moment))
            return try put(CMTimeRange(start: at, duration: moment), first, end, stretch: true)
        }
        let (from, to) = (place(available.start), place(available.end))
        // The picture often starts a little later than the sound, or ends earlier. Its nearest frame stays, as in any player.
        if video { try put(CMTimeRange(start: available.start, duration: moment).intersection(available), first, from, stretch: true) }
        try put(wanted.intersection(available), from, to, stretch: piece.speed != 1)
        if video { try put(CMTimeRange(start: available.end - moment, duration: moment).intersection(available), to, end, stretch: true) }
    }

    /// The compositor instructions and volumes for `project`, which must have the timing this cut was built from.
    func visuals(_ project: Project) -> (AVVideoComposition, AVAudioMix) { (picture(project), Self.mix(sound(project))) }

    /// `scale` 2 draws a 1080 canvas at 4K. Text is drawn larger, not enlarged.
    func picture(_ original: Project, scale: Double = 1) -> AVVideoComposition {
        let project = scale == 1 ? original : original.enlarged(by: scale)
        let media = Dictionary(project.media.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Bottom to top: tracks are stored top to bottom.
        let tracks = project.tracks.reversed().filter { $0.kind != .audio && !$0.hidden }.map { track -> [(from: Int, to: Int, layer: Layer)] in
            let lanes = track.lanes(rate)
            let layers = track.clips.enumerated().map { c, clip -> Layer in
                var layer = Layer(clip: clip, color: ColorWork(clip, media[clip.mediaID ?? clip.id]))
                if let text = clip.text {
                    layer.still = text.image
                } else if let source = clip.mediaID.flatMap({ media[$0] }).flatMap({ sources[$0.url] }) {
                    layer.still = source.still
                    layer.orientation = source.orientation
                    if source.video != nil { layer.trackID = video[track.id]?[lanes[c]] }
                }
                return layer
            }
            func drawn(_ layer: Layer) -> Bool { layer.still != nil || layer.trackID != nil || layer.clip.adjustment }
            return layers.indices.flatMap { c -> [(from: Int, to: Int, layer: Layer)] in
                let clip = layers[c].clip, blend = track.blend(into: c, rate), next = track.blend(into: c + 1, rate)
                var spans = drawn(layers[c]) ? [(from: clip.start + (blend?.after ?? 0), to: clip.end - (next?.before ?? 0), layer: layers[c])] : []
                if let blend, let transition = clip.transition {
                    var layer = layers[c]
                    layer.blend = Blend(kind: transition.kind, start: clip.start - blend.before, length: blend.before + blend.after, under: [layers[c - 1]].filter(drawn))
                    spans.insert((clip.start - blend.before, clip.start + blend.after, layer), at: 0)
                }
                return spans.filter { $0.from < $0.to }
            }
        }
        let end = project.duration
        let cuts = Set(tracks.joined().flatMap { [$0.from, $0.to] } + [0, end]).sorted()
        var next = Array(repeating: 0, count: tracks.count)
        let instructions = zip(cuts, cuts.dropFirst()).map { from, to in
            let layers = tracks.indices.compactMap { t -> Layer? in
                while next[t] < tracks[t].count, tracks[t][next[t]].to <= from { next[t] += 1 }
                guard next[t] < tracks[t].count, tracks[t][next[t]].from <= from else { return nil }
                return tracks[t][next[t]].layer
            }
            return Instruction(CMTimeRange(start: rate.time(from), end: rate.time(to)), layers: layers, rate: rate, base: base)
        }
        var settings = AVVideoComposition.Configuration()
        settings.customVideoCompositorClass = Compositor.self
        settings.instructions = instructions
        settings.frameDuration = rate.time(1)
        settings.renderSize = CGSize(width: project.ratio.size.width * scale, height: project.ratio.size.height * scale)
        settings.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        settings.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        settings.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        return AVVideoComposition(configuration: settings)
    }

    /// How loud each audio track is over time.
    func sound(_ project: Project) -> [CMPersistentTrackID: VolumeCurve] {
        let ducked = project.ducks()
        let media = Dictionary(project.media.map { ($0.id, $0.url) }, uniquingKeysWith: { a, _ in a })
        return project.tracks.reduce(into: [:]) { result, track in
            let sides = track.lanes(rate, sound: true)
            var clips: [Lane: [Clip]] = [:], cross: [UUID: VolumeCurve.Cross] = [:]
            for (c, original) in track.clips.enumerated() {
                var clip = original
                guard let url = clip.mediaID.flatMap({ media[$0] }), let source = sources[url] else { continue }
                // Never the original together with its voice: at another speed macOS stretches each in its own way, and the same sound twice cancels itself.
                let share = clip.cleanVoice ?? 0
                for (part, source) in cleaned[url] ?? [:] {
                    clip.volume = share == 0 ? 0 : part == .voice ? original.volume : original.volume * (1 - share)
                    clips[Lane(source, clip.start, clip.speed, sides[c], part), default: []].append(clip)
                }
                clip.volume = share > 0 && cleaned[url] != nil ? 0 : original.volume
                clips[Lane(source, clip.start, clip.speed, sides[c]), default: []].append(clip)
                // Only as far as the file has sound, or it would stop in the middle of its fade.
                let first = (rate.time(clip.sourceIn) - source.audioRange.start).seconds / clip.speed, last = (source.audioRange.end - rate.time(clip.sourceIn)).seconds / clip.speed - rate.time(clip.duration).seconds
                func seconds(_ frames: Int, _ room: Double) -> Double { min(rate.time(frames).seconds, max(0, room)) }
                let into = track.crossing(into: c, rate).map { (seconds($0.before, first), rate.time($0.after).seconds) }, out = track.crossing(into: c + 1, rate).map { (rate.time($0.before).seconds, seconds($0.after, last)) }
                if into != nil || out != nil { cross[clip.id] = VolumeCurve.Cross(into: into, out: out) }
            }
            for (lane, id) in audio[track.id] ?? [:] { result[id] = track.muted ? VolumeCurve(points: [(0, 0)]) : VolumeCurve(clips[lane] ?? [], rate, ducked, cross) }
        }
    }

    static func mix(_ sound: [CMPersistentTrackID: VolumeCurve]) -> AVAudioMix {
        let mix = AVMutableAudioMix()
        mix.inputParameters = sound.map { id, curve in
            let input = AVMutableAudioMixInputParameters()
            input.trackID = id
            input.audioTapProcessor = curve.tap
            return input
        }
        return mix
    }

    /// One second of black that is stretched under the timeline.
    private static func black() async throws -> (AVURLAsset, AVAssetTrack) {
        let file = URL.cachesDirectory.appending(path: "Kala/black.mov")
        func open() async -> (AVURLAsset, AVAssetTrack)? {
            let asset = AVURLAsset(url: file)
            return (try? await asset.loadTracks(withMediaType: .video).first).map { (asset, $0) }
        }
        if let black = await open() { return black }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = file.deletingLastPathComponent().appending(path: "\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: temporary, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EngineError("Could not prepare the preview.") }
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { throw EngineError("Could not prepare the preview.") }
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer)!, 0, CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for tenth in [CMTimeValue(0), 5] {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: tenth, timescale: 10))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? EngineError("Could not prepare the preview.") }
        _ = try FileManager.default.replaceItemAt(file, withItemAt: temporary)
        guard let black = await open() else { throw EngineError("Could not prepare the preview.") }
        return black
    }
}
