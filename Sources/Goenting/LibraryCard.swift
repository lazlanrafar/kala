import AppKit

/// A card of the library that can be dragged to the timeline. Files travel as their URL instead.
enum LibraryCard: Codable {
    case text(TextStyle), effect(Effect.Kind), transition(Transition.Kind), filter(Look), adjustment

    static let type = NSPasteboard.PasteboardType("com.lazlanrafar.goenting.card")

    /// The card of the running drag. SwiftUI gives the bytes only when it wants to, and the timeline asks at every move.
    @MainActor private static var carried: LibraryCard?

    @MainActor var provider: NSItemProvider {
        Self.carried = self
        let provider = NSItemProvider(), data = try? JSONEncoder().encode(self)
        provider.registerDataRepresentation(forTypeIdentifier: Self.type.rawValue, visibility: .ownProcess) { done in done(data, nil); return nil }
        return provider
    }

    @MainActor init?(_ pasteboard: NSPasteboard) {
        guard pasteboard.types?.contains(Self.type) == true,
              let card = pasteboard.data(forType: Self.type).flatMap({ try? JSONDecoder().decode(Self.self, from: $0) }) ?? Self.carried else { return nil }
        self = card
    }
}

extension Editor {
    /// Whether a card can land there. The timeline asks this for every move of the pointer.
    func accepts(_ card: LibraryCard, on clip: UUID?, at frame: Int) -> Bool {
        switch card {
        case .text: true
        case .effect(let kind): paintable(clip).map { kind != .scribble || !$0.adjustment } ?? false
        case .filter: paintable(clip) != nil
        case .transition: cut(near: frame, on: clip) != nil
        case .adjustment: frame < project.duration
        }
    }

    /// Puts a card from the library on a clip or at a moment. `clip` is the one under the pointer.
    func drop(_ card: LibraryCard, on clip: UUID?, at frame: Int) {
        guard accepts(card, on: clip, at: frame) else { return }
        switch card {
        case .text(let style): addText(style, at: frame)
        case .effect(let kind):
            selection = [clip!]
            addEffect(kind, to: selection)
        case .filter(let look):
            selection = [clip!]
            // Its own key: two quick drops are two undo steps.
            updateSelection("look-\(UUID())") { $0.look = look }
        case .transition(let kind):
            selection = [cut(near: frame, on: clip)!]
            setTransition(kind, on: selection)
        case .adjustment: addAdjustment(at: frame)
        }
    }

    private func cut(near frame: Int, on clip: UUID?) -> UUID? {
        guard let clip else { return project.tracks[project.mainIndex].cut(near: frame) }
        return project.locate(clip).flatMap { project.tracks[$0.track].cut(near: frame) }
    }

    /// The clip when it is a picture or an adjustment layer that can be changed.
    private func paintable(_ id: UUID?) -> Clip? {
        guard let at = id.flatMap(project.locate), !project.tracks[at.track].locked, case let clip = project.tracks[at.track].clips[at.clip], isPicture(clip) else { return nil }
        return clip
    }

    func isPicture(_ clip: Clip) -> Bool { (clip.mediaID != nil || clip.adjustment) && project.trackKind(for: clip) == .video }

    // MARK: What a click and a drop share

    func addText(_ style: TextStyle, at frame: Int) {
        let clip = Clip(text: style, start: frame, duration: project.rate.nominal * 3)
        edit { $0.place(clip, on: nil) }
        selection = [clip.id]
    }

    func addAdjustment(at frame: Int) {
        var made: UUID?
        edit { made = $0.adjust(from: frame, for: $0.rate.nominal * 5) }
        guard let made else { return alert = "Put the playhead over the video first. An adjustment layer changes the pictures under it." }
        selection = [made]
    }

    func addEffect(_ kind: Effect.Kind, to ids: Set<UUID>) {
        guard kind == .scribble else {
            edit { p in ids.forEach { p.update($0) { $0.effects.append(Effect(kind: kind, amount: kind == .punchIn ? 0.15 : 0.5)) } } }
            return
        }
        // An adjustment layer has no picture with a face to follow.
        for id in ids where project.clip(id)?.adjustment == false {
            let effect = Effect(kind: .scribble, color: "#FFFFFF")
            edit("drag:scribble-\(effect.id)") { $0.update(id) { $0.effects.append(effect) } }
            FaceSearch.shared.start(self, clip: id, effect: effect.id)
        }
    }

    // MARK: Files

    /// Adds files in this order: pictures to the end of the main track, sounds one after the other from the playhead.
    func add(_ files: [Media]) {
        var made: Set<UUID> = [], sound: (track: UUID?, end: Int) = (nil, preview.frame)
        edit { p in
            for media in files {
                var clip = p.take(media)
                clip.start = media.kind == .audio ? sound.end : p.tracks[p.mainIndex].clips.last?.end ?? 0
                p.place(clip, on: media.kind == .audio ? sound.track : p.tracks[p.mainIndex].id)
                if media.kind == .audio { sound = (p.locate(clip.id).map { p.tracks[$0.track].id }, clip.end) }
                made.insert(clip.id)
            }
        }
        selection = made
    }

    /// Puts a file, or a part of it, at the playhead. On the main track that makes room, and the playhead goes on to its end for the next one.
    func insert(_ media: Media, _ part: Span?) {
        let frame = preview.frame
        var id: UUID?
        edit { p in
            var clip = p.take(media, part)
            clip.start = frame
            if media.kind == .audio { p.place(clip, on: nil) } else { p.insert(clip, at: frame) }
            id = clip.id
        }
        guard let clip = id.flatMap(project.clip) else { return }
        selection = [clip.id]
        if media.kind != .audio { preview.seek(clip.end) }
    }

    func unused(_ files: [Media]) -> [Media] {
        let used = project.usedParts
        return files.filter { used[$0.id] == nil }
    }

    /// Takes files out of the project. Files in the timeline stay.
    func remove(_ files: [Media]) {
        let ids = Set(unused(files).map(\.id))
        edit { $0.media.removeAll { ids.contains($0.id) } }
    }

    /// I, O, E and X while the pointer is over a file in the library. Returns whether the key was used.
    func libraryKey(_ key: String) -> Bool {
        let library = LibraryRanges.shared
        guard let at = library.pointer, let media = project.media(at.media), media.kind != .image else { return false }
        let old = library.ranges[media.id]
        switch key {
        case "i": library.set(Span(start: at.seconds, end: old.map { $0.end > at.seconds ? $0.end : media.seconds } ?? media.seconds), media)
        case "o": library.set(Span(start: old.map { $0.start < at.seconds ? $0.start : 0 } ?? 0, end: at.seconds), media)
        case "x": library.ranges[media.id] = nil
        case "e": insert(media, old)
        default: return false
        }
        return true
    }
}

/// The parts of files marked with I and O, for as long as the app is open, and the place under the pointer.
@MainActor @Observable
final class LibraryRanges {
    static let shared = LibraryRanges()
    var ranges: [UUID: Span] = [:]
    /// Not observed: it changes with every move, and only the next key needs it.
    @ObservationIgnored var pointer: (media: UUID, seconds: Double)?

    fileprivate func set(_ range: Span, _ media: Media) { if range.length > 0 { ranges[media.id] = range } }
}

extension Project {
    /// A clip of a file, or of a part of it. The first video sets the frame rate.
    mutating func take(_ media: Media, _ part: Span? = nil) -> Clip {
        adoptRate(of: media)
        guard media.kind != .image else { return Clip(mediaID: media.id, duration: rate.nominal * 5) }
        let length = max(1, frames(media)), from = min(part.map { rate.frame($0.start) } ?? 0, length - 1)
        return Clip(mediaID: media.id, duration: max(1, min(part.map { rate.frame($0.end) } ?? length, length) - from), sourceIn: from)
    }

    /// Puts a clip on the main track exactly at `frame`. A clip there is split, and what comes after moves back.
    mutating func insert(_ clip: Clip, at frame: Int) {
        guard !tracks[mainIndex].locked else { return place(clip, on: nil) }
        // A freeze makes the same room, and takes detached sound along.
        if let under = tracks[mainIndex].clips.first(where: { $0.start < frame && frame < $0.end }), let room = freeze(under.id, at: frame, for: clip.duration), let (t, c) = locate(room) {
            tracks[t].clips[c] = clip
            return normalize()
        }
        _ = cut(at: frame, ids: [])
        let main = mainIndex, at = tracks[main].clips.firstIndex { $0.start >= frame } ?? tracks[main].clips.count
        tracks[main].clips.insert(clip, at: at)
        // On a free track later clips only move as far as they must.
        for c in tracks[main].clips.indices.dropFirst(at + 1) { tracks[main].clips[c].start = max(tracks[main].clips[c].start, tracks[main].clips[c - 1].end) }
        normalize()
    }

    /// The parts of each file that the timeline shows or plays, in seconds of the file.
    var usedParts: [UUID: [Span]] {
        var parts: [UUID: [Span]] = [:]
        for track in tracks { for clip in track.clips { if let id = clip.mediaID { parts[id, default: []].append(Span(start: Double(clip.sourceIn) / rate.fps, end: Double(clip.sourceIn + clip.sourceLength) / rate.fps)) } } }
        return parts
    }
}

extension Track {
    /// Whether clip `c` can come in with a transition.
    func opens(_ c: Int) -> Bool {
        kind == .video && !locked && c > 0 && clips[c - 1].end == clips[c].start && !clips[c].adjustment && !clips[c - 1].adjustment
    }
    /// The clip that starts at the cut nearest to `frame`.
    func cut(near frame: Int) -> UUID? { clips.indices.filter(opens).min { abs(clips[$0].start - frame) < abs(clips[$1].start - frame) }.map { clips[$0].id } }
}
