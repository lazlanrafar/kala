import Foundation

/// What "Paste Attributes" can carry over.
struct Attributes: OptionSet, Hashable {
    let rawValue: Int
    static let placement = Attributes(rawValue: 1), color = Attributes(rawValue: 2), effects = Attributes(rawValue: 4)
    static let sound = Attributes(rawValue: 8), text = Attributes(rawValue: 16), speed = Attributes(rawValue: 32)
    static let all: Attributes = [.placement, .color, .effects, .sound, .text, .speed]
    static let named: [(name: String, value: Attributes)] = [
        ("Position, Size and Opacity", .placement), ("Color", .color), ("Effects", .effects), ("Volume and Fades", .sound), ("Text Style", .text), ("Speed", .speed),
    ]
}

/// Copied clips, with what another project needs to take them.
struct Copied {
    var clips: [Clip]
    /// The track each clip came from.
    var home: [UUID: UUID]
    /// Clips from the main track.
    var main: Set<UUID>
    var media: [Media]
    var rate: FrameRate
}

extension Project {
    /// Length of the file behind a clip. nil for text, pictures and frozen frames, which have no end.
    func source(_ clip: Clip) -> Int? { clip.frozen ? nil : media(clip.mediaID).flatMap { $0.kind == .image ? nil : frames($0) } }
    private func free(_ ids: Set<UUID>) -> [(track: Int, clip: Clip)] {
        tracks.indices.filter { !tracks[$0].locked }.flatMap { t in tracks[t].clips.filter { ids.contains($0.id) }.map { (t, $0) } }
    }

    // MARK: After every edit

    /// Restores what belongs together after an edit: linkage, detached sound and fade lengths.
    mutating func settle(from before: Project) {
        struct Place: Equatable { var id: UUID; var start, duration, sourceIn: Int; var speed: Double }
        func places(_ clips: [Clip]) -> [Place] { clips.map { Place(id: $0.id, start: $0.start, duration: $0.duration, sourceIn: $0.sourceIn, speed: $0.speed) } }
        // Most edits leave every picture where it was, and then there is nothing to follow.
        let sounds = places(videoClips) == places(before.videoClips) ? [] : detached(before)
        let moving = Set(sounds.map(\.clip.id))
        for t in Set(sounds.map(\.track)) { tracks[t].clips.removeAll { moving.contains($0.id) } }
        let rows = sounds.isEmpty ? [] : tracks
        // A slip shows another part of the file in the same place, so nothing attached to it moves.
        func spans(_ p: Project) -> [Place] { places(p.tracks[p.mainIndex].clips.map { var c = $0; (c.sourceIn, c.speed) = (0, 1); return c }) }
        if spans(self) != spans(before) { relink(from: before) }
        if !sounds.isEmpty {
            // Relinking drops tracks that are empty for a moment.
            for (t, row) in rows.enumerated() where !row.isMain && !tracks.contains(where: { $0.id == row.id }) && sounds.contains(where: { $0.track == t }) {
                var row = row
                row.clips = []
                tracks.insert(row, at: min(max(t, mainIndex + 1), tracks.count))
            }
            let known = Set(before.tracks.flatMap(\.clips).map(\.id)), now = Dictionary(videoClips.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // Splitting and deleting the left part in one edit leaves a picture with a new id.
            let fresh = videoClips.filter { !known.contains($0.id) }
            put(sounds.map { (follow($0.clip, $0.pictures, now, fresh), rows[$0.track].id) })
        }
        for t in tracks.indices {
            for c in tracks[t].clips.indices where tracks[t].clips[c].fadeIn + tracks[t].clips[c].fadeOut > tracks[t].clips[c].duration {
                tracks[t].clips[c].fadeIn = min(tracks[t].clips[c].fadeIn, tracks[t].clips[c].duration)
                tracks[t].clips[c].fadeOut = min(tracks[t].clips[c].fadeOut, tracks[t].clips[c].duration - tracks[t].clips[c].fadeIn)
            }
        }
    }

    // MARK: Detached sound

    private func overlap(_ a: Clip, _ b: Clip) -> Int { min(a.sourceIn + a.sourceLength, b.sourceIn + b.sourceLength) - max(a.sourceIn, b.sourceIn) }

    /// The clips of all video tracks that can run in step with a sound.
    private var videoClips: [Clip] { tracks.filter { $0.kind == .video }.flatMap(\.clips).filter { !$0.frozen } }

    /// The file and the frame at which it would begin. Clips in step share it, but for rounding.
    struct Sync: Hashable {
        var media: UUID?, speed: Double, zero: Int
        init(_ clip: Clip) { (media, speed, zero) = (clip.mediaID, clip.speed, Int((Double(clip.start) - Double(clip.sourceIn) / clip.speed).rounded(.down))) }
    }
    /// All pictures, for `pictures(of:in:)`.
    var syncs: [Sync: [Clip]] { Dictionary(grouping: videoClips, by: Sync.init) }

    /// The pictures a detached sound runs in step with, the one it shares most with first.
    func pictures(of sound: Clip, in syncs: [Sync: [Clip]]) -> [Clip] {
        (-1...1).flatMap { near in
            var sync = Sync(sound)
            sync.zero += near
            return syncs[sync] ?? []
        }.filter { p in
            p.mediaID == sound.mediaID && p.speed == sound.speed && overlap(p, sound) > 0
                && abs(Double(sound.start - p.start) - Double(sound.sourceIn - p.sourceIn) / p.speed) <= (p.speed == 1 ? 0 : 1) // room for rounding
        }.sorted { overlap($0, sound) > overlap($1, sound) }
    }

    /// After a change of frame rate. Rounding each number alone can part a detached sound from its picture by a frame.
    mutating func tie(_ sound: UUID, to picture: UUID) {
        guard let picture = clip(picture), let at = locate(sound) else { return }
        let ahead = Double(tracks[at.track].clips[at.clip].start - picture.start) * picture.speed
        tracks[at.track].clips[at.clip].sourceIn = max(0, picture.sourceIn + Int(ahead.rounded()))
    }

    private func sounds(of ids: Set<UUID>) -> [Clip] {
        let syncs = syncs
        return tracks.filter { $0.kind == .audio && !$0.locked }.flatMap(\.clips).filter { s in
            s.audioOnly && (ids.contains(s.id) || pictures(of: s, in: syncs).contains { ids.contains($0.id) })
        }
    }

    /// Detached sounds that ran with a picture before the edit, and that the edit itself left alone.
    private func detached(_ before: Project) -> [(track: Int, clip: Clip, pictures: [Clip])] {
        guard linked, rate == before.rate else { return [] }
        let earlier = Dictionary(before.tracks.filter { $0.kind == .audio }.flatMap(\.clips).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), syncs = before.syncs
        return tracks.indices.filter { tracks[$0].kind == .audio && !tracks[$0].locked }.flatMap { t in
            tracks[t].clips.compactMap { s in
                guard s.audioOnly, let old = earlier[s.id], (old.start, old.duration, old.sourceIn, old.speed) == (s.start, s.duration, s.sourceIn, s.speed) else { return nil }
                let pictures = before.pictures(of: s, in: syncs)
                return pictures.isEmpty ? nil : (t, s, pictures)
            }
        }
    }

    /// The sound at the place and speed that keep it in step with its picture. It stays put when the picture is gone.
    private func follow(_ sound: Clip, _ pictures: [Clip], _ now: [UUID: Clip], _ fresh: [Clip]) -> Clip {
        let old = pictures.first { now[$0.id] != nil }
        // A reversed picture plays another file, where the times of the sound mean nothing.
        if let old, now[old.id]?.mediaID != sound.mediaID { return sound }
        guard let picture = old.flatMap({ now[$0.id] }) ?? fresh.first(where: { $0.mediaID == sound.mediaID && overlap($0, sound) > 0 }) else { return sound }
        if let old, (old.start, old.sourceIn, old.speed) == (picture.start, picture.sourceIn, picture.speed) { return sound }
        var sound = sound
        let length = sound.sourceLength
        if picture.speed != sound.speed {
            sound.speed = picture.speed
            sound.duration = max(1, Int((Double(length) / picture.speed).rounded()))
        }
        sound.start = picture.start + Int((Double(sound.sourceIn - picture.sourceIn) / picture.speed).rounded())
        return sound
    }

    func canDetach(_ ids: Set<UUID>) -> Bool { !detachable(ids).isEmpty }
    func canAttach(_ ids: Set<UUID>) -> Bool {
        let sounds = sounds(of: ids), syncs = sounds.isEmpty ? [:] : syncs
        return sounds.contains { !pictures(of: $0, in: syncs).isEmpty }
    }
    private func detachable(_ ids: Set<UUID>) -> [Clip] {
        free(ids).map(\.clip).filter { clip in clip.volume > 0 && !clip.audioOnly && !clip.frozen && media(clip.mediaID).map { $0.kind == .video && $0.hasAudio } ?? false }
    }

    /// Gives the sound of video clips its own clip and silences the picture. Trimming either one alone then makes a J or L cut.
    @discardableResult
    mutating func detachSound(_ ids: Set<UUID>) -> Set<UUID> {
        var made: Set<UUID> = []
        for picture in detachable(ids) {
            let sound = Clip(mediaID: picture.mediaID, start: picture.start, duration: picture.duration, sourceIn: picture.sourceIn, speed: picture.speed,
                             volume: picture.volume, fadeIn: picture.fadeIn, fadeOut: picture.fadeOut, audioOnly: true)
            update(picture.id) { $0.volume = 0 }
            // Voice gets its own track, right under the pictures, not a place between the music.
            let home = tracks.first { $0.kind == .audio && !$0.locked && $0.clips.allSatisfy { $0.audioOnly && ($0.end <= sound.start || $0.start >= sound.end) } }?.id
            place(sound, on: home, newTrackAt: home == nil ? mainIndex + 1 : nil)
            made.insert(sound.id)
        }
        return made
    }

    /// Gives the pictures their own sound back and removes the detached clips.
    mutating func attachSound(_ ids: Set<UUID>) {
        let syncs = syncs
        for sound in sounds(of: ids) {
            let silent = pictures(of: sound, in: syncs).filter { p in !tracks[locate(p.id)!.track].locked }
            guard !silent.isEmpty else { continue }
            for picture in silent { update(picture.id) { ($0.volume, $0.fadeIn, $0.fadeOut) = (sound.volume, sound.fadeIn, sound.fadeOut) } }
            remove([sound.id])
        }
    }

    // MARK: Needless cuts

    /// Clips whose end is a cut where nothing was taken out: the next clip goes on with the same file, frame and look.
    var joinable: Set<UUID> { [] }
    /// Makes one clip again of `id` and the one after it.
    mutating func join(_ id: UUID) {}

    // MARK: Roll and slip

    /// The clip that starts where `id` ends, on the same track.
    func neighbour(after id: UUID) -> Clip? {
        locate(id).flatMap { at in
            let clips = tracks[at.track].clips
            return at.clip + 1 < clips.count && clips[at.clip + 1].start == clips[at.clip].end ? clips[at.clip + 1] : nil
        }
    }

    /// Moves the cut after `id`. One side gets longer and the other shorter, so nothing else moves.
    mutating func roll(_ id: UUID, by delta: Int) {
        guard let (t, c) = locate(id), !tracks[t].locked, var right = neighbour(after: id) else { return }
        var left = tracks[t].clips[c]
        var high = right.duration - 1, low = 1 - left.duration
        if let source = source(left) { high = min(high, max(0, Int(Double(source - left.sourceIn) / left.speed) - left.duration)) }
        if source(right) != nil { low = max(low, -Int(Double(right.sourceIn) / right.speed)) }
        let d = min(max(delta, low), high)
        left.duration += d
        right.shiftKeys(-d, rate)
        right.start += d
        right.duration -= d
        if source(right) != nil { right.sourceIn = max(0, right.sourceIn + Int((Double(d) * right.speed).rounded())) }
        (tracks[t].clips[c], tracks[t].clips[c + 1]) = (left, right)
    }

    /// Shows another part of the file in the same place. Dragging right brings earlier frames in, as if the film was pulled along.
    /// A detached sound that runs with the picture slips with it.
    mutating func slip(_ id: UUID, by delta: Int) {
        guard let at = locate(id), !tracks[at.track].locked, let clip = clip(id), source(clip) != nil else { return }
        let all = [clip] + (linked && !clip.audioOnly ? sounds(of: [id]) : [])
        var d = -Int((Double(delta) * clip.speed).rounded())
        for c in all { d = min(max(d, -c.sourceIn), max(0, source(c)! - c.sourceIn - c.sourceLength)) }
        for c in all { update(c.id) { $0.sourceIn += d } }
    }

    // MARK: Several clips

    /// Puts clips on their tracks where they fit, and on other tracks of their kind where they do not.
    private mutating func put(_ list: [(clip: Clip, track: UUID?)]) {
        var left: [(clip: Clip, track: UUID?)] = []
        let list = list.map { item in
            var clip = item.clip
            if clip.start < 0, source(clip) != nil {
                // Nothing can play before the start, so sound loses its head there, or it would run late.
                let lost = min(-clip.start, clip.duration - 1)
                clip.sourceIn += Int((Double(lost) * clip.speed).rounded())
                clip.duration -= lost
                clip.shiftKeys(-lost, rate)
            }
            clip.start = max(0, clip.start)
            return (clip: clip, track: item.track)
        }
        for (clip, id) in list.sorted(by: { $0.clip.start < $1.clip.start }) {
            if let t = tracks.firstIndex(where: { $0.id == id }), tracks[t].kind == trackKind(for: clip), !tracks[t].locked, !packs(t),
               tracks[t].clips.allSatisfy({ clip.end <= $0.start || clip.start >= $0.end }) {
                tracks[t].clips.append(clip)
            } else {
                left.append((clip, id))
            }
        }
        normalize()
        for (clip, id) in left { place(clip, on: id) }
    }

    /// Puts clips in the packed main track at `frame`, in their order. Returns how far the first one moved.
    private mutating func insert(_ clips: [Clip], at frame: Int) -> Int {
        let m = mainIndex, at = tracks[m].clips.filter { $0.start + $0.duration / 2 < frame }.count
        tracks[m].clips.insert(contentsOf: clips, at: at)
        var cursor = 0
        for c in tracks[m].clips.indices {
            tracks[m].clips[c].start = cursor
            cursor = tracks[m].clips[c].end
        }
        return tracks[m].clips[at].start - clips[0].start
    }

    /// Moves clips together. `lead` is the one under the pointer: clips from its track go where it goes, the others keep their tracks
    /// and their distance. Clips that the magnet holds stay, unless the lead is one of them.
    mutating func move(_ ids: Set<UUID>, lead: UUID, to trackID: UUID?, start: Int, newTrackAt: Int? = nil) {
        guard let at = locate(lead), !tracks[at.track].locked else { return }
        let before = tracks[at.track].clips[at.clip]
        let all = free(ids.union([lead])).filter { $0.track == at.track || !packs($0.track) }
        if all.count == 1 { return move(lead, to: trackID, start: start, newTrackAt: newTrackAt) }
        let rows = tracks.map(\.id), moving = Set(all.map(\.clip.id))
        let group = all.filter { $0.track == at.track }.map(\.clip), rest = all.filter { $0.track != at.track }
        for t in tracks.indices { tracks[t].clips.removeAll { moving.contains($0.id) } }
        var home = trackID, list: [(clip: Clip, track: UUID?)] = [], delta: Int
        if newTrackAt == nil, let trackID, trackID == tracks[mainIndex].id, magnet, !tracks[mainIndex].locked {
            let first = group[0].start
            _ = insert(group, at: start)
            delta = clip(group[0].id)!.start - first
        } else {
            delta = max(start - before.start, -all.map(\.clip.start).min()!)
            if let newTrackAt {
                let track = Track(kind: tracks[at.track].kind)
                tracks.insert(track, at: track.kind == .audio ? min(max(newTrackAt, mainIndex + 1), tracks.count) : min(newTrackAt, mainIndex))
                home = track.id
            }
            list = group.map { ($0, home) }
        }
        list += rest.map { ($0.clip, rows[$0.track]) }
        put(list.map { item in
            var clip = item.clip
            clip.start += delta
            return (clip, item.track)
        })
    }

    /// Shifts clips by a few frames on their own tracks. Does nothing when one of them would hit a neighbour or is held by the magnet.
    mutating func nudge(_ ids: Set<UUID>, by delta: Int) {
        let all = free(ids).filter { !packs($0.track) }, moving = Set(all.map(\.clip.id))
        let still = tracks.map { $0.clips.filter { !moving.contains($0.id) } }
        guard all.allSatisfy({ t, clip in clip.start + delta >= 0 && still[t].allSatisfy { clip.end + delta <= $0.start || clip.start + delta >= $0.end } }) else { return }
        for t in Set(all.map(\.track)) {
            for c in tracks[t].clips.indices where moving.contains(tracks[t].clips[c].id) { tracks[t].clips[c].start += delta }
        }
    }

    /// Every clip on an unlocked track that starts at `frame` or later.
    func clips(from frame: Int) -> Set<UUID> { Set(tracks.filter { !$0.locked }.flatMap(\.clips).filter { $0.start >= frame }.map(\.id)) }

    // MARK: Copy and paste

    func copy(_ ids: Set<UUID>) -> Copied? {
        let all = tracks.flatMap { track in track.clips.filter { ids.contains($0.id) }.map { (track, $0) } }
        guard !all.isEmpty else { return nil }
        let used = Set(all.compactMap(\.1.mediaID))
        let clips = all.map { track, clip in
            var clip = clip
            // A transition needs the clip it comes from.
            if !track.clips.contains(where: { $0.end == clip.start && ids.contains($0.id) }) { clip.transition = nil }
            return clip
        }
        return Copied(clips: clips.sorted { $0.start < $1.start }, home: Dictionary(uniqueKeysWithValues: all.map { ($0.1.id, $0.0.id) }),
                      main: Set(all.filter(\.0.isMain).map(\.1.id)), media: media.filter { used.contains($0.id) }, rate: rate)
    }

    /// Adds copies that start at `frame` and keep their distance. Returns their ids.
    @discardableResult
    mutating func paste(_ copied: Copied, at frame: Int) -> Set<UUID> {
        var known: [UUID: UUID] = [:]
        for item in copied.media {
            if let same = media.first(where: { $0.id == item.id || $0.url == item.url }) { known[item.id] = same.id } else { media.append(item); known[item.id] = item.id }
        }
        let change = rate.fps / copied.rate.fps
        func moved(_ f: Int) -> Int { Int((Double(f) * change).rounded()) }
        let clips = copied.clips.map { old -> (clip: Clip, home: UUID?, main: Bool) in
            var clip = old
            clip.id = UUID()
            clip.mediaID = old.mediaID.flatMap { known[$0] }
            (clip.start, clip.duration, clip.sourceIn) = (moved(old.start), max(1, moved(old.end) - moved(old.start)), moved(old.sourceIn))
            (clip.fadeIn, clip.fadeOut) = (moved(old.fadeIn), moved(old.fadeOut))
            let main = copied.main.contains(old.id)
            return (clip, main ? tracks[mainIndex].id : copied.home[old.id], main)
        }
        let packed = magnet && !tracks[mainIndex].locked ? clips.filter(\.main).map(\.clip) : []
        let delta = packed.isEmpty ? frame - clips[0].clip.start : insert(packed, at: frame)
        put(clips.filter { packed.isEmpty || !$0.main }.map { item in
            var clip = item.clip
            clip.start += delta
            return (clip, item.home)
        })
        if copied.rate != rate {
            let new = Dictionary(uniqueKeysWithValues: zip(copied.clips.map(\.id), clips.map(\.clip.id))), syncs = Dictionary(grouping: copied.clips.filter { !$0.audioOnly }, by: Sync.init)
            for sound in copied.clips where sound.audioOnly { if let picture = pictures(of: sound, in: syncs).first { tie(new[sound.id]!, to: new[picture.id]!) } }
        }
        return Set(clips.map(\.clip.id))
    }

    mutating func paste(_ which: Attributes, of model: Clip, to ids: Set<UUID>) {
        for (t, clip) in free(ids) where clip.id != model.id {
            let sees = tracks[t].kind != .audio, hears = tracks[t].kind != .text
            // First, since a change of speed moves keyframes, and the pasted ones have their times already.
            if which.contains(.speed), source(clip) != nil, model.mediaID != nil, clip.speed != model.speed { setSpeed(clip.id, model.speed) }
            update(clip.id) { c in
                if which.contains(.placement), sees, !model.audioOnly, !c.adjustment, !model.adjustment {
                    (c.scale, c.x, c.y, c.rotation, c.opacity, c.mirrored, c.motion, c.keys) = (model.scale, model.x, model.y, model.rotation, model.opacity, model.mirrored, model.motion, model.keys)
                    if c.text == nil, model.text == nil { (c.crop, c.corners) = (model.crop, model.corners) }
                }
                if which.contains(.color), sees { (c.look, c.grade, c.colorKeys) = (model.look, model.grade, model.colorKeys) }
                if which.contains(.effects), sees { c.effects = model.effects.map { var e = $0; e.id = UUID(); if !c.frozen { e.held = nil }; return e } }
                if which.contains(.sound) {
                    if hears, model.text == nil, !c.frozen { c.volume = model.volume }
                    (c.fadeIn, c.fadeOut) = (min(model.fadeIn, c.duration), min(model.fadeOut, max(0, c.duration - model.fadeIn)))
                }
                if which.contains(.text), let words = c.text?.string, var style = model.text {
                    style.string = words
                    c.text = style
                }
            }
        }
    }

    // MARK: Fades and cuts

    mutating func setFade(_ id: UUID, _ edge: Edge, _ frames: Int) {
        update(id) { clip in
            switch edge {
            case .leading: clip.fadeIn = min(max(frames, 0), clip.duration - clip.fadeOut)
            case .trailing: clip.fadeOut = min(max(frames, 0), clip.duration - clip.fadeIn)
            }
        }
    }

    /// A split without a fade at the new cut.
    mutating func cut(at frame: Int, ids: Set<UUID>) -> [(left: UUID, right: UUID)] {
        let parts = split(at: frame, ids: ids)
        for part in parts {
            update(part.left) { $0.fadeOut = 0 }
            update(part.right) { $0.fadeIn = 0 }
        }
        return parts
    }

    /// Adds an adjustment layer over every picture. Layers share the top track when they fit.
    /// It ends with the video at the latest, and there is none after that: a layer alone would only show black.
    mutating func adjust(from start: Int, for duration: Int) -> UUID? {
        guard start < self.duration else { return nil }
        let layer = Clip(start: start, duration: max(1, min(duration, self.duration - start)), adjustment: true), top = tracks.firstIndex { $0.kind == .video }!
        let shared = !tracks[top].isMain && !tracks[top].locked && tracks[top].clips.allSatisfy { $0.adjustment && (layer.end <= $0.start || $0.end <= layer.start) }
        place(layer, on: shared ? tracks[top].id : nil, newTrackAt: shared ? nil : top)
        return layer.id
    }

    // MARK: Split screen

    /// The pictures that can share the screen, from the main track up: two to four that run at the same moment.
    func sharers(_ ids: Set<UUID>) -> [Clip]? {
        let clips = tracks.reversed().flatMap { track in track.kind == .video && !track.locked ? track.clips.filter { ids.contains($0.id) && media($0.mediaID).map { $0.width > 0 && $0.height > 0 } ?? false } : [] }
        guard (2...4).contains(clips.count), clips.count == ids.count, clips.map(\.start).max()! < clips.map(\.end).min()! else { return nil }
        return clips
    }

    /// Puts pictures beside each other, each cropped to fill its part: two or three in a row along the long side, four in a square. The main track comes first.
    mutating func splitScreen(_ ids: Set<UUID>) {
        guard let clips = sharers(ids) else { return }
        let canvas = ratio.size, wide = canvas.width >= canvas.height
        let (across, down) = clips.count == 4 ? (2, 2) : wide ? (clips.count, 1) : (1, clips.count)
        let cell = CGSize(width: canvas.width / Double(across), height: canvas.height / Double(down))
        for (i, clip) in clips.enumerated() {
            let media = media(clip.mediaID)!, shape = (cell.width / cell.height) / (media.width / media.height)
            // What is left of the picture has the shape of the cell.
            let side = max(0, 1 - shape) / 2, edge = max(0, 1 - 1 / shape) / 2
            let kept = CGSize(width: media.width * (1 - 2 * side), height: media.height * (1 - 2 * edge))
            update(clip.id) { c in
                // A picture that fades in stays visible.
                c.opacity = (c.stops.map(\.opacity) + [c.motion?.opacity ?? 0]).max()!
                (c.crop, c.motion, c.keys, c.rotation) = (side + edge > 0 ? Crop(left: side, top: edge, right: side, bottom: edge) : nil, nil, [], 0)
                c.scale = cell.width / kept.width / Clip.fit(kept, in: canvas)
                (c.x, c.y) = ((Double(i % across) + 0.5) * cell.width - canvas.width / 2, canvas.height / 2 - (Double(i / across) + 0.5) * cell.height)
            }
        }
    }

    // MARK: Freeze

    /// Holds the frame at `frame` for `duration` frames. What comes after moves back. Returns the new clip.
    @discardableResult
    mutating func freeze(_ id: UUID, at frame: Int, for duration: Int) -> UUID? {
        guard let at = locate(id), !tracks[at.track].locked, let clip = clip(id), source(clip) != nil, trackKind(for: clip) == .video, clip.start <= frame, frame < clip.end else { return nil }
        let into = frame - clip.start
        var plain = clip
        // Its fades would leave the held picture dark.
        (plain.fadeIn, plain.fadeOut) = (0, 0)
        var still = plain.moved(at: into, rate)
        (still.id, still.start, still.duration, still.sourceIn, still.frozen, still.volume) = (UUID(), frame, max(1, duration), clip.source(at: into), true, 0)
        (still.motion, still.keys, still.grade, still.colorKeys) = (nil, [], clip.graded(at: into, rate), [])
        for e in still.effects.indices where still.effects[e].held == nil { still.effects[e].held = Effect.Held(time: Double(into) / rate.fps, progress: EffectMoment.progress(into, clip.duration)) }
        // Detached sound waits with its picture. At the first frame there is nothing to cut, and it follows like in any other edit.
        let later = into > 0 && linked ? sounds(of: [id]).filter { $0.id != id && $0.end > frame }.map { sound -> (clip: Clip, track: UUID?) in
            let home = tracks[locate(sound.id)!.track].id
            guard sound.start < frame else { return (sound, home) }
            let right = cut(at: frame, ids: [sound.id])[0].right
            return (self.clip(right)!, home)
        } : []
        if into > 0 { _ = cut(at: frame, ids: [id]); still.transition = nil } else { update(id) { $0.transition = nil } }
        tracks[at.track].clips.insert(still, at: at.clip + (into > 0 ? 1 : 0))
        // On a free track later clips only move as far as they must.
        for c in tracks[at.track].clips.indices.dropFirst(at.clip + (into > 0 ? 2 : 1)) {
            tracks[at.track].clips[c].start = max(tracks[at.track].clips[c].start, tracks[at.track].clips[c - 1].end)
        }
        for (sound, _) in later { let at = locate(sound.id)!; tracks[at.track].clips.remove(at: at.clip) }
        put(later.map { item in
            var sound = item.clip
            sound.start += still.duration
            return (sound, item.track)
        })
        normalize()
        return still.id
    }

    // MARK: Moments

    /// Cuts of the main track, or of everything while it is empty.
    var cuts: [Int] {
        let clips = tracks[mainIndex].clips.isEmpty ? tracks.flatMap(\.clips) : tracks[mainIndex].clips
        return Set(clips.flatMap { [$0.start, $0.end] } + [0]).sorted()
    }

    /// Adds a marker, or returns the one that is already there.
    @discardableResult
    mutating func mark(_ frame: Int) -> Marker {
        if let marker = markers.first(where: { $0.frame == frame }) { return marker }
        let marker = Marker(frame: frame)
        markers.append(marker)
        markers.sort { $0.frame < $1.frame }
        return marker
    }
}

// TEMP until the keys branch is merged
extension Project {
    mutating func duplicate(_ ids: Set<UUID>, lead: UUID, to track: UUID?, start: Int, newTrackAt: Int?) -> Set<UUID> {
        guard let copy = copy(ids), let first = clip(lead) else { return [] }
        return paste(copy, at: copy.clips.map(\.start).min()! + start - first.start)
    }
}
