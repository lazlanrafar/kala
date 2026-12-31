import AVFoundation
import SwiftUI

/// Which files in the media grid are selected. It works like the Finder.
@MainActor @Observable
final class MediaShelf {
    private(set) var picks: Set<UUID> = []
    /// The files on show, in order.
    @ObservationIgnored var items: [Media] = []
    @ObservationIgnored weak var ground: ShelfGround?
    /// Where Shift-click extends from.
    @ObservationIgnored private var anchor: UUID?

    func click(_ id: UUID, _ keys: NSEvent.ModifierFlags = []) {
        if keys.contains(.shift), let from = items.firstIndex(where: { $0.id == anchor }), let to = items.firstIndex(where: { $0.id == id }) {
            picks = Set(items[min(from, to)...max(from, to)].map(\.id))
            return
        }
        anchor = id
        if keys.contains(.command) { picks.formSymmetricDifference([id]) } else { picks = [id] }
    }

    func pickAll() { picks = Set(items.map(\.id)) }
    func clear() { picks = [] }

    /// What a drag or a menu on this file is about: all selected files when it is one of them.
    func targets(_ media: Media) -> [Media] { picks.contains(media.id) ? items.filter { picks.contains($0.id) } : [media] }
}

/// Behind the cards. It holds the keyboard focus of the grid, and a click on it clears the selection.
final class ShelfGround: NSView {
    var shelf: MediaShelf?
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        shelf?.clear()
    }

    // Before the menu, whose Select All is about the timeline.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, event.charactersIgnoringModifiers == "a" else { return super.performKeyEquivalent(with: event) }
        shelf?.pickAll()
        return true
    }

    struct View: NSViewRepresentable {
        let shelf: MediaShelf
        func makeNSView(context: Context) -> ShelfGround { ShelfGround() }
        func updateNSView(_ view: ShelfGround, context: Context) { (view.shelf, shelf.ground) = (shelf, view) }
    }
}

/// Takes the mouse over one card, since a drag of SwiftUI carries one file and its clicks come late.
final class MediaSurface: NSView, NSDraggingSource {
    var media: Media?
    var shelf: MediaShelf?
    var picture: NSImage?
    var add: () -> Void = {}
    /// How far the pointer is along the card, 0 to 1, or nil when it leaves.
    var hover: (Double?) -> Void = { _ in }
    private var down: NSEvent?

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) { hover(min(max(convert(event.locationInWindow, from: nil).x / max(bounds.width, 1), 0), 1)) }
    override func mouseExited(with event: NSEvent) { hover(nil) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return super.rightMouseDown(with: event) }
        guard let media, let shelf else { return }
        window?.makeFirstResponder(shelf.ground)
        down = event
        if event.clickCount == 2 { return add() }
        // A plain press on a selected file may start a drag of all of them, so that selection waits for the release.
        if !shelf.picks.contains(media.id) || !event.modifierFlags.isDisjoint(with: [.command, .shift]) { shelf.click(media.id, event.modifierFlags) }
    }

    override func mouseUp(with event: NSEvent) {
        if let media, let down, down.clickCount == 1, down.modifierFlags.isDisjoint(with: [.command, .shift]) { shelf?.click(media.id) }
        down = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let media, let shelf, let start = down, hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y) > 3 else { return }
        down = nil
        beginDraggingSession(with: dragItems(shelf.targets(media)), event: start, source: self).draggingFormation = .stack
    }

    func dragItems(_ files: [Media]) -> [NSDraggingItem] {
        files.map { file in
            let item = NSDraggingItem(pasteboardWriter: file.url as NSURL)
            item.setDraggingFrame(CGRect(x: 0, y: 0, width: bounds.width, height: bounds.width / 1.45), contents: picture ?? NSImage(systemSymbolName: "doc", accessibilityDescription: nil))
            return item
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    struct View: NSViewRepresentable {
        let media: Media, shelf: MediaShelf, picture: NSImage?
        let add: () -> Void
        let hover: (Double?) -> Void
        func makeNSView(context: Context) -> MediaSurface { MediaSurface() }
        func updateNSView(_ view: MediaSurface, context: Context) {
            (view.media, view.shelf, view.picture, view.add, view.hover, view.toolTip) = (media, shelf, picture, add, hover, media.url.path)
        }
    }
}

/// The moment of a file under the pointer. Only the newest place is read, so quick movement never queues work.
@MainActor @Observable
final class Skimmer {
    private(set) var seconds = 0.0
    private(set) var image: NSImage?
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var reading = false
    @ObservationIgnored private(set) var reads = 0
    @ObservationIgnored private lazy var generator = {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: media.url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 264, height: 182)
        // Closer than half a point of the card cannot be pointed at.
        let near = CMTime(seconds: media.seconds / 250, preferredTimescale: 600)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (near, near)
        return generator
    }()
    private let media: Media

    init(_ media: Media) { self.media = media }

    func show(_ seconds: Double) {
        self.seconds = seconds
        guard media.kind == .video else { return }
        wanted = seconds
        guard !reading else { return }
        reading = true
        Task {
            while let next = wanted {
                wanted = nil
                reads += 1
                if let picture = try? await generator.image(at: CMTime(seconds: next, preferredTimescale: 600)).image { image = NSImage(cgImage: picture, size: .zero) }
            }
            reading = false
        }
    }

    func stop() {
        wanted = nil
        if reading { generator.cancelAllCGImageGeneration() }
    }
}

/// Parts of a file as bars along its card.
struct PartBars: Shape {
    let parts: [Span]
    let seconds: Double
    func path(in box: CGRect) -> Path {
        var path = Path()
        guard seconds > 0 else { return path }
        for part in parts {
            let from = min(max(part.start / seconds, 0), 1) * box.width, to = min(max(part.end / seconds, 0), 1) * box.width
            // A short part of a long file stays visible.
            path.addRect(CGRect(x: min(from, box.width - 2), y: 0, width: max(2, to - from), height: box.height))
        }
        return path
    }
}
