import AVFoundation
import Observation
import Vision

/// Finds the way of one face through the part of a file that a clip uses.
enum FaceTracker {
    /// Centre and width as in `FacePoint`.
    struct Face: Hashable {
        var x, y, w: Double
        var angle = 0.0
        /// From the pose of the body, for a head that is turned away. Its width is a guess.
        var guessed = false
    }

    struct Moment {
        var t: Double
        var faces: [Face]
    }

    /// Longer gaps than this are not bridged.
    static let bridge = 0.5

    // MARK: Looking

    /// Vision and the reader block their thread, so they stay off Swift's shared threads.
    private static let queue = DispatchQueue(label: "faces", qos: .userInitiated)
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    private static func away<T: Sendable>(_ work: @escaping @Sendable (Flag) throws -> T) async throws -> T {
        let stop = Flag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in queue.async { done.resume(with: Result { try work(stop) }) } }
        } onCancel: { stop.set() }
    }

    /// Every face from `start` to `end` of the ungraded file, up to 30 times a second.
    static func look(at media: Media, from start: Double, to end: Double, report: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [Moment] {
        guard media.kind != .audio, FileManager.default.isReadableFile(atPath: media.url.path) else { throw EngineError("\(media.name) cannot be read.") }
        if media.kind == .image {
            return try await away { _ in [Moment(t: start, faces: try faces(VNImageRequestHandler(url: media.url), expected: 1, tall: media.height / max(media.width, 1)))] }
        }
        let asset = AVURLAsset(url: media.url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw EngineError("\(media.name) has no picture.") }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let orientation: CGImagePropertyOrientation = switch (transform.a.rounded(), transform.b.rounded()) {
        case (0, 1): .right
        case (0, -1): .left
        case (-1, 0): .down
        default: .up
        }
        return try await away { stop in
            let reader = try AVAssetReader(asset: asset), shrink = min(1, 1280 / max(size.width, size.height))
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey as String: Int(size.width * shrink / 2) * 2, kCVPixelBufferHeightKey as String: Int(size.height * shrink / 2) * 2,
            ])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, start), preferredTimescale: 60000), end: CMTime(seconds: end, preferredTimescale: 60000))
            guard reader.startReading() else { throw reader.error ?? EngineError("\(media.name) cannot be read.") }
            defer { reader.cancelReading() }
            var moments: [Moment] = [], next = -Double.infinity
            while let sample = output.copyNextSampleBuffer() {
                if stop.isSet { throw CancellationError() }
                let t = sample.presentationTimeStamp.seconds
                guard t >= next, let picture = sample.imageBuffer else { continue }
                next = t + 1.0 / 30 - 0.004
                try autoreleasepool {
                    let handler = VNImageRequestHandler(cvPixelBuffer: picture, orientation: orientation)
                    moments.append(Moment(t: t, faces: try faces(handler, expected: max(1, moments.last?.faces.count ?? 1), tall: media.height / max(media.width, 1))))
                }
                report(min(1, (t - start) / max(end - start, 0.001)))
            }
            if reader.status == .failed { throw reader.error ?? EngineError("\(media.name) cannot be read.") }
            return moments
        }
    }

    /// `tall` is the height of the picture as a share of its width.
    private static func faces(_ handler: VNImageRequestHandler, expected: Int, tall: Double) throws -> [Face] {
        let request = VNDetectFaceRectanglesRequest()
        try handler.perform([request])
        var faces = (request.results ?? []).filter { $0.confidence > 0.4 }.map {
            Face(x: $0.boundingBox.midX, y: 1 - $0.boundingBox.midY, w: $0.boundingBox.width, angle: -(($0.roll?.doubleValue ?? 0) * 180 / .pi))
        }
        guard faces.count < expected else { return faces }
        let bodies = VNDetectHumanBodyPoseRequest()
        try handler.perform([bodies])
        for body in bodies.results ?? [] {
            func points(_ names: [VNHumanBodyPoseObservation.JointName]) -> [CGPoint] {
                names.compactMap { try? body.recognizedPoint($0) }.filter { $0.confidence > 0.3 }.map(\.location)
            }
            let head = points([.nose, .leftEye, .rightEye, .leftEar, .rightEar]), ears = points([.leftEar, .rightEar]), neck = points([.neck])
            guard !head.isEmpty else { continue }
            let x = head.map(\.x).reduce(0, +) / Double(head.count), y = head.map(\.y).reduce(0, +) / Double(head.count)
            func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, (a.y - b.y) * tall) }
            let w = max(ears.count == 2 ? distance(ears[0], ears[1]) * 1.1 : 0, neck.first.map { distance($0, CGPoint(x: x, y: y)) * 0.8 } ?? 0)
            guard w > 0.01, !faces.contains(where: { hypot($0.x - x, ($0.y - 1 + y) * tall) < $0.w }) else { continue }
            faces.append(Face(x: x, y: 1 - y, w: w, guessed: true))
        }
        return faces
    }

    // MARK: Following

    /// Follows one face both ways from the moment nearest to `at`: the one closest to `near`, or the largest that is not in `taken`.
    /// `start` and `end` are the source seconds of the clip.
    static func follow(_ moments: [Moment], near: CGPoint? = nil, at: Double, taken: [CGPoint] = [], start: Double, end: Double, tall: Double) -> [FacePoint] {
        func free(_ face: Face) -> Bool { !taken.contains { hypot($0.x - face.x, ($0.y - face.y) * tall) < face.w * 0.7 } }
        let order = moments.indices.sorted { abs(moments[$0].t - at) < abs(moments[$1].t - at) }
        // A real face is a better start than a guess.
        guard let first = order.first(where: { moments[$0].faces.contains { free($0) && !$0.guessed } }) ?? order.first(where: { moments[$0].faces.contains(where: free) }) else { return [] }
        let choice = moments[first].faces.filter { free($0) && (!$0.guessed || !moments[first].faces.contains { !$0.guessed }) }
        let face = near.map { p in choice.min { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) }! } ?? choice.max { $0.w < $1.w }!
        let single = moments.allSatisfy { $0.faces.count <= 1 }

        var found = [Face?](repeating: nil, count: moments.count)
        found[first] = face
        for way in [Array(moments.indices.suffix(from: first + 1)), moments.indices.prefix(upTo: first).reversed()] {
            var last = face, speed = CGVector.zero, missed = 0
            for i in way {
                let ahead = Double(min(missed + 1, 4)), x = last.x + speed.dx * ahead, y = last.y + speed.dy * ahead
                func far(_ f: Face) -> Double { min(hypot(f.x - x, (f.y - y) * tall), hypot(f.x - last.x, (f.y - last.y) * tall)) }
                let like = moments[i].faces.filter { $0.guessed || (0.5...2).contains($0.w / last.w) }
                // The search widens for a moment. After that, only the same place counts, because it could be someone else.
                let reach = last.w * (missed <= 15 ? 0.7 + 0.08 * Double(missed) : 1)
                var hit = like.min { far($0) < far($1) }.flatMap { far($0) <= reach ? $0 : nil }
                // With one person in the whole clip there is no one to mix up, for example after a cut.
                if hit == nil, single, missed > 2 { hit = moments[i].faces.first { !$0.guessed } }
                guard var new = hit else { missed += 1; continue }
                if new.guessed { (new.w, new.angle) = (last.w, last.angle) }
                let part = 1 / Double(missed + 1)
                speed = far(new) > last.w ? .zero : CGVector(dx: (speed.dx + (new.x - last.x) * part) / 2, dy: (speed.dy + (new.y - last.y) * part) / 2)
                (last, missed, found[i]) = (new, 0, new)
            }
        }

        // Runs without a long gap or a jump, each smoothed and thinned out on its own.
        var runs: [[FacePoint]] = []
        for (moment, face) in zip(moments, found) {
            guard let face else { continue }
            let point = FacePoint(t: moment.t, x: face.x, y: face.y, w: face.w, angle: face.angle)
            if let last = runs.last?.last, point.t - last.t <= bridge, hypot(point.x - last.x, (point.y - last.y) * tall) <= last.w * 2.5 { runs[runs.count - 1].append(point) }
            else { runs.append([point]) }
        }
        var result: [FacePoint] = []
        for run in runs.map({ thinned(smoothed($0), tall) }) {
            if var last = result.last {
                // Lost: stay put, then go to the new place at once.
                last.lost = run[0].t - last.t > bridge
                result[result.count - 1] = last
                last.lost = false
                last.t = max(last.t + 0.001, run[0].t - 0.02)
                result.append(last)
            }
            result += run
        }
        if var head = result.first, head.t - start > bridge {
            (head.t, head.lost) = (start, true)
            result.insert(head, at: 0)
        }
        if let tail = result.last, moments.count > 1, end - tail.t > bridge { result[result.count - 1].lost = true }
        return result
    }

    private static func smoothed(_ run: [FacePoint]) -> [FacePoint] {
        run.indices.map { i in
            var sum = (x: 0.0, y: 0.0, w: 0.0, angle: 0.0, all: 0.0)
            // The same reach on both sides, so the scribble does not run behind or ahead.
            let reach = min(3, i, run.count - 1 - i)
            for j in i - reach...i + reach {
                let part = Double(reach + 1 - abs(i - j)), p = run[j]
                sum = (sum.x + p.x * part, sum.y + p.y * part, sum.w + p.w * part, sum.angle + p.angle * part, sum.all + part)
            }
            func short(_ v: Double) -> Double { (v / sum.all * 10000).rounded() / 10000 }
            return FacePoint(t: (run[i].t * 1000).rounded() / 1000, x: short(sum.x), y: short(sum.y), w: short(sum.w), angle: short(sum.angle))
        }
    }

    /// Drops the points that a straight line gives as well, so a project file stays small.
    private static func thinned(_ run: [FacePoint], _ tall: Double) -> [FacePoint] {
        guard run.count > 2 else { return run }
        let ends = [run[0], run[run.count - 1]]
        let errors = run.map { p -> Double in
            let line = ends.place(at: p.t)!
            return max(hypot(p.x - line.x, (p.y - line.y) * tall) / p.w, abs(p.w - line.w) / p.w, abs(p.angle - line.angle) / 100)
        }
        let worst = errors.indices.max { errors[$0] < errors[$1] }!
        guard errors[worst] > 0.03 else { return ends }
        return thinned(Array(run[...worst]), tall).dropLast() + thinned(Array(run[worst...]), tall)
    }

    /// The faces on the picture `clip` shows at source second `at`, each with a small picture to choose from. Largest first.
    static func portraits(of clip: Clip, in project: Project, at: Double) async throws -> [(centre: CGPoint, picture: CGImage)] {
        guard let media = project.media(clip.mediaID), let moment = try await look(at: media, from: at - 0.05, to: at + 0.1).min(by: { abs($0.t - at) < abs($1.t - at) }) else { return [] }
        let picture: CGImage
        if media.kind == .image {
            guard let file = CGImageSourceCreateWithURL(media.url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(file, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1920] as CFDictionary) else { return [] }
            picture = image
        } else {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: media.url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1920, height: 1920)
            (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
            picture = try await generator.image(at: CMTime(seconds: moment.t, preferredTimescale: 60000)).image
        }
        let width = Double(picture.width), height = Double(picture.height)
        return moment.faces.sorted { $0.w > $1.w }.compactMap { face in
            let side = face.w * width * 1.6
            return picture.cropping(to: CGRect(x: face.x * width - side / 2, y: face.y * height - side / 2, width: side, height: side)).map { (CGPoint(x: face.x, y: face.y), $0) }
        }
    }

    // MARK: Clips

    /// The scribble of `clip` with the way of a face. Corrections of the user are kept. `near` is a point of the picture at source second `at`.
    static func followed(_ effect: Effect, of clip: Clip, in project: Project, near: CGPoint? = nil, at: Double,
                         report: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Effect {
        guard let media = project.media(clip.mediaID) else { throw EngineError("The clip has no picture.") }
        let start = clip.seconds(at: 0, project.rate), end = clip.seconds(at: clip.duration, project.rate), tall = media.height / max(media.width, 1)
        let moments = try await look(at: media, from: start, to: end, report: report)
        let others = clip.effects.filter { $0.kind == .scribble && $0.id != effect.id && !$0.track.isEmpty }.map { $0.place(at: at) }.map { CGPoint(x: $0.x, y: $0.y) }
        let track = follow(moments, near: near, at: at, taken: near == nil ? others : [], start: start, end: end, tall: tall)
        guard !track.isEmpty else { throw EngineError("No face was found in this clip. Drag the scribble to its place in the player.") }
        var effect = effect
        let own = effect.track.filter(\.fixed)
        effect.track = own.reduce(into: track) { $0.correct($1) }
        return effect
    }
}

extension [FacePoint] {
    func place(at t: Double) -> FacePoint? {
        guard let first, let last else { return nil }
        if t <= first.t { return first }
        if t >= last.t { return last }
        var low = 0, high = count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if self[middle].t <= t { low = middle } else { high = middle }
        }
        let a = self[low], b = self[high], part = b.t > a.t ? (t - a.t) / (b.t - a.t) : 1
        func mix(_ path: KeyPath<FacePoint, Double>) -> Double { a[keyPath: path] + (b[keyPath: path] - a[keyPath: path]) * part }
        return FacePoint(t: t, x: mix(\.x), y: mix(\.y), w: mix(\.w), angle: mix(\.angle))
    }

    /// Puts a place set by the user into the track. On a followed stretch it blends in and out over 0.3 s, on a lost one it is the new way.
    mutating func correct(_ point: FacePoint) {
        var point = point
        point.fixed = true
        let reach = 0.3
        guard let first, let last else { self = [point]; return }
        if let i = lastIndex(where: { $0.t <= point.t }), self[i].lost, point.t - self[i].t > 0.05 {
            self[i].lost = false
            // The scribble waited here until the face was back. The new way replaces that.
            if i + 1 < count, !self[i + 1].fixed, self[i + 1].x == self[i].x, self[i + 1].y == self[i].y { remove(at: i + 1) }
        } else {
            let edges = [point.t - reach, point.t + reach].filter { $0 > first.t && $0 < last.t }.compactMap { place(at: $0) }
            let near = filter { $0.fixed && abs($0.t - point.t) < reach && $0.t != point.t }
            removeAll { abs($0.t - point.t) < reach }
            for edge in edges where !near.contains(where: { ($0.t < point.t) == (edge.t < point.t) }) { append(edge) }
            append(contentsOf: near)
        }
        removeAll { $0.t == point.t }
        append(point)
        sort { $0.t < $1.t }
    }

    /// Source seconds between `start` and `end` where no face was found or searched.
    func lostParts(from start: Double, to end: Double) -> [ClosedRange<Double>] {
        guard let first, let last else { return [] }
        var parts = indices.dropLast().filter { self[$0].lost }.map { self[$0].t...self[$0 + 1].t }
        if first.t - start > FaceTracker.bridge { parts.insert(start...first.t, at: 0) }
        if end - last.t > FaceTracker.bridge { parts.append(last.t...end) }
        return parts.compactMap { $0.lowerBound < end && $0.upperBound > start ? Swift.max($0.lowerBound, start)...Swift.min($0.upperBound, end) : nil }
    }
}

/// The searches that run now, so they go on when the user opens another tab.
@MainActor @Observable
final class FaceSearch {
    static let shared = FaceSearch()
    /// 0 to 1 by effect.
    private(set) var running: [UUID: Double] = [:]
    var notes: [UUID: String] = [:]
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    /// Follows a face for one scribble. `near` is a point of the picture at the playhead.
    @discardableResult
    func start(_ editor: Editor, clip id: UUID, effect effectID: UUID, near: CGPoint? = nil) -> Task<Void, Never>? {
        guard let clip = editor.project.clip(id), let effect = clip.effects.first(where: { $0.id == effectID }) else { return nil }
        tasks[effectID]?.cancel()
        (running[effectID], notes[effectID]) = (0, nil)
        let project = editor.project, file = editor.file, frame = editor.preview.frame
        let at = clip.seconds(at: clip.start <= frame && frame < clip.end ? frame - clip.start : 0, project.rate)
        let task = Task {
            do {
                let new = try await FaceTracker.followed(effect, of: clip, in: project, near: near, at: at) { part in
                    Task { @MainActor in if self.running[effectID] != nil { self.running[effectID] = part } }
                }
                if !Task.isCancelled, editor.file == file {
                    // One undo step together with adding the scribble.
                    editor.edit("drag:scribble-\(effectID)") { p in p.update(id) { c in c.effects.firstIndex { $0.id == effectID }.map { c.effects[$0].track = new.track } } }
                }
            } catch is CancellationError {
            } catch { notes[effectID] = error.localizedDescription }
            if !Task.isCancelled { (running[effectID], tasks[effectID]) = (nil, nil) }
        }
        tasks[effectID] = task
        return task
    }

    func cancel(_ effectID: UUID) {
        tasks[effectID]?.cancel()
        (running[effectID], tasks[effectID]) = (nil, nil)
    }
}
