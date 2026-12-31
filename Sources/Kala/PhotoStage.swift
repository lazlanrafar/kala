import CoreImage
import SwiftUI

/// The large picture of KALA Photo: always the latest wish, never one that is out of date.
@MainActor @Observable
final class PhotoStage {
    struct Wish: Equatable, Sendable {
        var photo: Photo
        var edit: PhotoEdit
        var decoder: String?
        /// The room on screen, in pixels.
        var room: CGSize
        /// Without the crop, to change it.
        var whole = false
        /// The middle of what is shown at full size, as shares from the top left. nil fits the whole photo.
        var spot: CGPoint?
    }

    struct Shown {
        let url: URL
        /// nil when even the picture of the camera cannot be read.
        let image: CGImage?
        /// nil when the photo cannot be developed.
        let base: PhotoBase?
        let facts: String
        let problem: String?
        /// The size in pixels of the finished photo.
        var size = CGSize.zero
        var whole = false
        /// Only a part, at full size.
        var part = false
    }

    private(set) var shown: Shown?
    @ObservationIgnored private let room = PhotoRoom()
    @ObservationIgnored private var wish: Wish?
    @ObservationIgnored private var work: Task<Void, Never>?
    /// For measurements.
    @ObservationIgnored private(set) var drawn = 0

    func show(_ new: Wish?) {
        guard let new else { return rest() }
        wish = new
        guard work == nil else { return }
        work = Task {
            while let next = wish {
                wish = nil
                let made = await room.draw(next)
                drawn += 1
                // While the user goes on to other photos, an old one would only flash by.
                if wish.map({ $0.photo == next.photo }) ?? true, !Task.isCancelled { shown = made }
            }
            work = nil
        }
    }

    /// Lets go of the photo and everything made for it.
    func rest() {
        (wish, shown) = (nil, nil)
        let last = work
        Task { await last?.value; if wish == nil, work == nil { await room.close() } }
    }

    /// Until no wish is left.
    func settled() async { while let work { await work.value } }
}

/// Draws for the view, away from the main thread, with one photo open at a time.
private actor PhotoRoom {
    private var context: CIContext?
    private var open: (photo: Photo, file: PhotoFile, version: String?, facts: String)?

    func close() { (open, context) = (nil, nil) }

    func draw(_ wish: PhotoStage.Wish) -> PhotoStage.Shown { autoreleasepool { drawn(wish) } }

    private func drawn(_ wish: PhotoStage.Wish) -> PhotoStage.Shown {
        do {

            // The version of an edit is noted after the first save. Then the open file has it already.
            if open?.photo != wish.photo || wish.decoder != nil && open?.version != wish.decoder {
                close()
                let file = try PhotoFile(wish.photo.url, raw: wish.photo.raw, decoder: wish.decoder)
                open = (wish.photo, file, wish.decoder ?? file.version, PhotoFile.facts(wish.photo.url, file.base.size))
            }
            let context = context ?? PhotoFile.context(keeps: true)
            self.context = context
            let file = open!.file, size = PhotoFile.size(file.base.size, wish.edit, whole: wish.whole)
            var scale = 1.0
            if wish.spot == nil {
                // In a few steps: every new scale means reading the photo again, and straightening changes it all the time.
                scale = min(1, pow(2, ceil(log2(min(wish.room.width / size.width, wish.room.height / size.height)) * 4) / 4))
            }
            var image = try file.picture(wish.edit, scale: scale, whole: wish.whole, in: context)
            if let spot = wish.spot {
                let all = image.extent, part = CGSize(width: min(wish.room.width, all.width), height: min(wish.room.height, all.height))
                let x = min(max(spot.x * all.width - part.width / 2, 0), all.width - part.width), y = min(max((1 - spot.y) * all.height - part.height / 2, 0), all.height - part.height)
                image = image.cropped(to: CGRect(x: x.rounded(), y: y.rounded(), width: part.width.rounded(.down), height: part.height.rounded(.down)))
            }
            guard let made = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: PhotoFile.p3, deferred: false) else { throw EngineError("The picture could not be drawn.") }
            return .init(url: wish.photo.url, image: made, base: file.base, facts: open!.facts, problem: nil, size: size, whole: wish.whole, part: wish.spot != nil)
        } catch {
            close()
            let there = FileManager.default.fileExists(atPath: wish.photo.url.path), image = PhotoFile.stored(wish.photo.url, 2048)
            return .init(url: wish.photo.url, image: image, base: nil, facts: "", problem: there ? error.localizedDescription + (image == nil ? "" : " This is the picture the camera stored in it.") : "The file is not there any more.")
        }
    }
}

/// Small pictures for the grid, made in the background and kept while there is room.
@MainActor
final class PhotoThumbs {
    static let shared = PhotoThumbs()
    nonisolated static let size = 480
    private let cache = NSCache<NSString, CGImage>()
    private let stored = OperationQueue(), drawn = OperationQueue()

    init() {
        cache.totalCostLimit = 200_000_000
        (stored.maxConcurrentOperationCount, stored.qualityOfService) = (4, .userInitiated)
        // Developing a RAW file takes much more memory than reading the picture in it.
        (drawn.maxConcurrentOperationCount, drawn.qualityOfService) = (1, .utility)
    }

    private func key(_ photo: Photo, _ edit: PhotoEdit) -> NSString { "\(photo.url.path) \(photo.changed.timeIntervalSince1970) \(photo.bytes) \(edit.hashValue)" as NSString }

    func ready(_ photo: Photo, _ record: PhotoRecord?) -> CGImage? { cache.object(forKey: key(photo, record?.edit ?? PhotoEdit())) }

    /// Throws `CancellationError` when nobody waits for it any more, and another error for a file that cannot be opened.
    func image(_ photo: Photo, _ record: PhotoRecord?) async throws -> CGImage {
        if let image = ready(photo, record) { return image }
        let edit = record?.edit ?? PhotoEdit(), gone = Gone()
        let image = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<CGImage, any Error>) in
                (edit == PhotoEdit() ? stored : drawn).addOperation {
                    if gone.value { return waiting.resume(throwing: CancellationError()) }
                    waiting.resume(with: Result { try autoreleasepool { try PhotoFile.thumbnail(photo, record, Self.size) } })
                }
            }
        } onCancel: { gone.value = true }
        cache.setObject(image, forKey: key(photo, edit), cost: image.bytesPerRow * image.height)
        return image
    }

    private final class Gone: @unchecked Sendable {
        private let lock = NSLock()
        private var gone = false
        var value: Bool {
            get { lock.withLock { gone } }
            set { lock.withLock { gone = newValue } }
        }
    }
}
