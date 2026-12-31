import Foundation

/// What "Paste Attributes" can carry over.
struct Attributes: OptionSet, Hashable {
    let rawValue: Int
    static let placement = Attributes(rawValue: 1), color = Attributes(rawValue: 2), effects = Attributes(rawValue: 4)
    static let sound = Attributes(rawValue: 8), text = Attributes(rawValue: 16), speed = Attributes(rawValue: 32)
    static let all: Attributes = [.placement, .color, .effects, .sound, .text, .speed]
    static let named: [(name: String, value: Attributes)] = [
        ("Position, Size and Opacity", .placement), ("Color", .color), ("Effects", .effects), ("Volume, Clean Voice and Fades", .sound), ("Text Style", .text), ("Speed", .speed),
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

    /// Restores what belongs together after an edit: linkage, detached sound, word times and fade lengths.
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
        if tracks.contains(where: { $0.clips.contains { !$0.wordTimes.isEmpty } }) {
            let texts = Dictionary(before.tracks.filter { $0.kind == .text }.flatMap(\.clips).map { ($0.id, $0.text?.string) }, uniquingKeysWith: { a, _ in a })
            for t in tracks.indices {
                for c in tracks[t].clips.indices where !tracks[t].clips[c].wordTimes.isEmpty {
                    if let old = texts[tracks[t].clips[c].id] ?? nil, old != tracks[t].clips[c].text?.string { tracks[t].clips[c].retime(from: old) }
                }
            }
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
                             volume: picture.volume, cleanVoice: picture.cleanVoice, fadeIn: picture.fadeIn, fadeOut: picture.fadeOut, audioOnly: true)
            update(picture.id) { ($0.volume, $0.cleanVoice) = (0, nil) }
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
            for picture in silent { update(picture.id) { ($0.volume, $0.cleanVoice, $0.fadeIn, $0.fadeOut) = (sound.volume, sound.cleanVoice, sound.fadeIn, sound.fadeOut) } }
            remove([sound.id])
        }
    }

    // MARK: Needless cuts

    /// Clips whose end is a cut where nothing was taken out: the next clip goes on with the same file, frame and look.
    /// The timeline reads this on every redraw.
    var joinable: Set<UUID> {
        var ids: Set<UUID> = []
        for t in tracks.indices where !tracks[t].locked {
            for c in tracks[t].clips.indices.dropLast() where joins(t, c) { ids.insert(tracks[t].clips[c].id) }
        }
        return ids
    }

    func joins(_ id: UUID) -> Bool { locate(id).map { !tracks[$0.track].locked && $0.clip + 1 < tracks[$0.track].clips.count && joins($0.track, $0.clip) } ?? false }

    private func joins(_ t: Int, _ c: Int) -> Bool {
        // By index, and the numbers first: they rule out nearly every cut without copying a clip.
        guard tracks[t].clips[c].mediaID != nil, tracks[t].clips[c].mediaID == tracks[t].clips[c + 1].mediaID, tracks[t].clips[c].end == tracks[t].clips[c + 1].start,
              tracks[t].clips[c].source(at: tracks[t].clips[c].duration) == tracks[t].clips[c + 1].sourceIn else { return false }
        let left = tracks[t].clips[c]
        var right = tracks[t].clips[c + 1]
        guard left.fadeOut == 0, right.fadeIn == 0, right.transition == nil, left.motion == left.motion(from: 0, rate), right.motion == left.motion(from: left.duration, rate) else { return false }
        // These begin again with each clip, so the cut shows.
        guard left.effects.allSatisfy({ [.pixelate, .chromaKey, .cutout].contains($0.kind) || $0.held != nil }) else { return false }
        right.shiftKeys(left.duration, rate)
        // Rolling and trimming leave tiny differences in the times.
        for k in right.keys.indices where k < left.keys.count && abs(right.keys[k].t - left.keys[k].t) < 1e-6 { right.keys[k].t = left.keys[k].t }
        for k in right.colorKeys.indices where k < left.colorKeys.count && abs(right.colorKeys[k].t - left.colorKeys[k].t) < 1e-6 { right.colorKeys[k].t = left.colorKeys[k].t }
        for e in right.effects.indices where e < left.effects.count { right.effects[e].id = left.effects[e].id }
        (right.id, right.start, right.duration, right.sourceIn, right.motion) = (left.id, left.start, left.duration, left.sourceIn, left.motion)
        (right.fadeIn, right.fadeOut, right.transition) = (left.fadeIn, left.fadeOut, left.transition)
        return left == right
    }

    /// Makes one clip again of `id` and the one after it.
    mutating func join(_ id: UUID) {
        guard joins(id), let (t, c) = locate(id) else { return }
        let right = tracks[t].clips.remove(at: c + 1)
        tracks[t].clips[c].duration += right.duration
        tracks[t].clips[c].fadeOut = right.fadeOut
    }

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
        carry(ids, lead: lead, to: trackID, start: start, newTrackAt: newTrackAt, copies: false)
    }

    /// The same with copies, while the clips stay where they are. Returns the ids of the copies.
    mutating func duplicate(_ ids: Set<UUID>, lead: UUID, to trackID: UUID?, start: Int, newTrackAt: Int? = nil) -> Set<UUID> {
        carry(ids, lead: lead, to: trackID, start: start, newTrackAt: newTrackAt, copies: true)
    }

    @discardableResult
    private mutating func carry(_ ids: Set<UUID>, lead: UUID, to trackID: UUID?, start: Int, newTrackAt: Int?, copies: Bool) -> Set<UUID> {
        guard let at = locate(lead), !tracks[at.track].locked else { return [] }
        let before = tracks[at.track].clips[at.clip]
        var all = free(ids.union([lead])).filter { $0.track == at.track || !packs($0.track) }
        let moving = Set(all.map(\.clip.id))
        if copies {
            let plain = Dictionary(uniqueKeysWithValues: copy(moving)!.clips.map { ($0.id, $0) })
            all = all.map { t, clip in
                var clip = plain[clip.id]!
                clip.id = UUID()
                return (t, clip)
            }
        } else {
            for t in tracks.indices { tracks[t].clips.removeAll { moving.contains($0.id) } }
        }
        let made = Set(all.map(\.clip.id))
        if all.count == 1 {
            all[0].clip.start = start
            place(all[0].clip, on: trackID, newTrackAt: newTrackAt)
            return made
        }
        let rows = tracks.map(\.id), group = all.filter { $0.track == at.track }.map(\.clip), rest = all.filter { $0.track != at.track }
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
        return made
    }

    /// Lets clips of the packed main track change places with the clip beside them.
    mutating func swap(_ ids: Set<UUID>, right: Bool) {
        let m = mainIndex, row = tracks[m].clips.indices
        for c in right ? Array(row.reversed()) : Array(row) where ids.contains(tracks[m].clips[c].id) {
            let next = right ? c + 1 : c - 1
            if row.contains(next), !ids.contains(tracks[m].clips[next].id) { tracks[m].clips.swapAt(c, next) }
        }
        normalize()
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
    /// Every clip on an unlocked track that ends at `frame` or earlier.
    func clips(to frame: Int) -> Set<UUID> { Set(tracks.filter { !$0.locked }.flatMap(\.clips).filter { $0.end <= frame }.map(\.id)) }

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
            if which.contains(.speed), source(clip) != nil, model.mediaID != nil { if clip.speed != model.speed { setSpeed(clip.id, model.speed) }; update(clip.id) { $0.smooth = model.smooth } }
            update(clip.id) { c in
                if which.contains(.placement), sees, !model.audioOnly, !c.adjustment, !model.adjustment {
                    (c.scale, c.x, c.y, c.rotation, c.opacity, c.mirrored, c.motion, c.keys) = (model.scale, model.x, model.y, model.rotation, model.opacity, model.mirrored, model.motion, model.keys)
                    if c.text == nil, model.text == nil { (c.crop, c.corners) = (model.crop, model.corners) }
                }
                if which.contains(.color), sees { (c.look, c.grade, c.colorKeys) = (model.look, model.grade, model.colorKeys) }
                if which.contains(.effects), sees { if model.mediaID != nil, c.mediaID != nil { c.denoise = model.denoise }; c.effects = model.effects.map { var e = $0; e.id = UUID(); if !c.frozen { e.held = nil }; return e } }
                if which.contains(.sound) {
                    if hears, model.text == nil, !c.frozen { (c.volume, c.cleanVoice) = (model.volume, model.cleanVoice) }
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

    /// Where the picture at the playhead went when an edit shifted the packed main track. nil to stay: it did not move, or it was taken out.
    func playhead(_ frame: Int, from before: Project) -> Int? {
        if rate != before.rate { return Int((Double(frame) * rate.fps / before.rate.fps).rounded()) }
        guard magnet || before.magnet else { return nil }
        let old = before.tracks[before.mainIndex].clips, new = tracks[mainIndex].clips
        func under(_ clips: [Clip]) -> Int? { clips.indices.first { clips[$0].start <= frame && frame < clips[$0].end } }
        guard let was = under(old).map({ old[$0] }) else { return nil }
        func moment(_ c: Clip) -> Double { Double(c.sourceIn) + (c.frozen ? 0 : Double(frame - c.start) * c.speed) }
        let now = moment(was), here = under(new).map { new[$0] }, home = new.indices.first { new[$0].id == was.id }.map { new[$0] }
        // The same picture is still here, as after a split or a freeze.
        if let here, here.mediaID == was.mediaID, abs(moment(here) - now) < 1 { return nil }
        func shows(_ c: Clip) -> Bool { c.mediaID == was.mediaID && Double(c.sourceIn) <= now && now < Double(c.sourceIn + max(c.sourceLength, 1)) }
        if let home {
            // A slip shows another part in the same place, and a reversed clip plays another file.
            if home.mediaID != was.mediaID || (home.start, home.duration, home.speed) == (was.start, was.duration, was.speed) { return nil }
            // Something was put in right at the playhead, or the clip before it got longer, and that is what one wants to see.
            if frame == was.start, let here, old.first(where: { $0.id == here.id }).map({ $0.end == frame && $0.start == here.start }) ?? (here.start == frame) { return nil }
            if was.frozen { return frame - was.start < home.duration ? home.start + frame - was.start : nil }
        }
        // The other part of a split, or the clip that this one became part of again. Not another use of the same footage.
        guard let part = home.flatMap({ shows($0) ? $0 : nil }) ?? new.first(where: { c in shows(c) && !old.contains { $0.id == c.id && shows($0) } }) else { return nil }
        return part.start + (part.frozen ? 0 : Int(((now - Double(part.sourceIn)) / part.speed).rounded()))
    }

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

    // MARK: Names for undo

    /// What made `next` out of this project, for "Undo ..." in the menu.
    func changeName(to next: Project) -> String {
        func byID(_ p: Project) -> [UUID: Clip] { Dictionary(p.tracks.flatMap(\.clips).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        func named(_ verb: String, _ clips: [Clip]) -> String {
            let noun = clips.allSatisfy(\.caption) ? "Caption" : clips.allSatisfy { $0.text != nil } ? "Text" : clips.allSatisfy(\.adjustment) ? "Adjustment Layer" : "Clip"
            return clips.count == 1 || noun == "Text" ? "\(verb) \(noun)" : "\(verb) \(clips.count) \(noun)s"
        }
        let old = byID(self), new = byID(next)
        let added = new.values.filter { old[$0.id] == nil }, removed = old.values.filter { new[$0.id] == nil }
        let pairs = old.values.compactMap { a in new[a.id].flatMap { a == $0 ? nil : (a, $0) } }
        func any(_ differ: (Clip, Clip) -> Bool) -> Bool { pairs.contains { differ($0.0, $0.1) } }
        func contains(_ whole: Clip, _ part: Clip) -> Bool {
            whole.mediaID == part.mediaID && whole.text == part.text && whole.sourceIn <= part.sourceIn && part.sourceIn < whole.sourceIn + max(whole.sourceLength, 1)
        }

        if !added.isEmpty {
            if added.contains(where: { still in still.frozen && !old.values.contains { $0.frozen && $0.mediaID == still.mediaID } }) { return "Freeze Frame" }
            if added.allSatisfy(\.audioOnly), any({ $0.volume > 0 && $1.volume == 0 }) { return "Detach Audio" }
            let cut = removed + pairs.filter { $0.0.duration != $0.1.duration }.map(\.0)
            if added.allSatisfy({ part in cut.contains { contains($0, part) } }) {
                if cut.map(\.duration).reduce(0, +) == (added + cut.compactMap { new[$0.id] }).map(\.duration).reduce(0, +) { return "Split" }
                return added.count == 1 && removed.count == 1 ? "Delete Left" : "Cut Out Parts"
            }
            return named("Add", added)
        }
        if !removed.isEmpty {
            if removed.allSatisfy(\.audioOnly), any({ $0.volume == 0 && $1.volume > 0 }) { return "Reattach Audio" }
            if removed.allSatisfy({ gone in pairs.contains { !contains($0.0, gone) && contains($0.1, gone) } }) { return "Join Clips" }
            return named("Delete", removed)
        }

        if rate != next.rate { return "Change Frame Rate" }
        if ratio != next.ratio { return "Change Ratio" }
        if magnet != next.magnet { return next.magnet ? "Turn On Magnet" : "Turn Off Magnet" }
        if linked != next.linked { return next.linked ? "Turn On Linkage" : "Turn Off Linkage" }
        if ducking != next.ducking { return next.ducking ? "Turn On Ducking" : "Turn Off Ducking" }

        if any({ $0.mediaID != $1.mediaID }) { return "Reverse" }
        if any({ $0.speed != $1.speed }) { return "Change Speed" }
        let trimmed = pairs.filter { $0.0.duration != $0.1.duration || $0.0.sourceIn != $0.1.sourceIn }
        if !trimmed.isEmpty {
            if trimmed.allSatisfy({ $0.0.duration == $0.1.duration }) { return "Slip" }
            return trimmed.count == 2 && trimmed.map(\.0.duration).reduce(0, +) == trimmed.map(\.1.duration).reduce(0, +) ? "Roll" : "Trim"
        }
        let kinds: [(name: String, differ: (Clip, Clip) -> Bool)] = [
            ("Change Text", { $0.text != $1.text }), ("Change Transition", { $0.transition != $1.transition }), ("Change Effects", { $0.effects != $1.effects }),
            ("Change Color", { $0.look != $1.look || $0.grade != $1.grade || $0.colorKeys != $1.colorKeys }), ("Change Volume", { $0.volume != $1.volume }), ("Clean Voice", { $0.cleanVoice != $1.cleanVoice }), ("Reduce Noise", { $0.denoise != $1.denoise }), ("Smooth Slow Motion", { $0.smooth != $1.smooth }),
            ("Change Fade", { ($0.fadeIn, $0.fadeOut) != ($1.fadeIn, $1.fadeOut) }), ("Crop", { ($0.crop, $0.corners) != ($1.crop, $1.corners) }), ("Mirror", { $0.mirrored != $1.mirrored }),
            ("Change Opacity", { $0.opacity != $1.opacity }), ("Change Animation", { $0.motion != $1.motion || $0.wordsOver != $1.wordsOver }), ("Change Keyframes", { $0.keys != $1.keys }),
            ("Change Beats", { $0.beats != $1.beats }), ("Rotate", { $0.rotation != $1.rotation }), ("Change Size", { $0.scale != $1.scale }), ("Change Position", { ($0.x, $0.y) != ($1.x, $1.y) }),
        ]
        let found = kinds.filter { any($0.differ) }.map(\.name)
        if found.count == 1 { return found[0] }
        if !found.isEmpty { return Set(found).isSubset(of: ["Rotate", "Change Size", "Change Position"]) ? "Transform" : pairs.count == 1 ? "Change Clip" : "Change Clips" }
        if !pairs.isEmpty || tracks.map({ $0.clips.map(\.id) }) != next.tracks.map({ $0.clips.map(\.id) }) { return "Move" }

        for (a, b) in zip(tracks, next.tracks) {
            if a.locked != b.locked { return b.locked ? "Lock Track" : "Unlock Track" }
            if a.hidden != b.hidden { return b.hidden ? "Hide Track" : "Show Track" }
            if a.muted != b.muted { return b.muted ? "Mute Track" : "Unmute Track" }
            if a.name != b.name { return "Rename Track" }
        }
        if markers != next.markers { return next.markers.count > markers.count ? "Add Marker" : next.markers.count < markers.count ? "Delete Marker" : "Change Marker" }
        if media != next.media { return next.media.count > media.count ? "Import" : next.media.count < media.count ? "Remove Media" : "Change Media" }
        if reference != next.reference { return next.reference == nil ? "Remove Reference" : "Add Reference" }
        return name != next.name ? "Rename Project" : "Change"
    }
}
