import Foundation

extension Project {
    /// Moves what is attached to the main track after that track has changed. `before` is the project before the edit.
    /// Clips that the edit itself moved stay where it put them.
    mutating func relink(from before: Project) {
        let old = before.tracks[before.mainIndex].clips, new = tracks[mainIndex].clips
        func shape(_ clips: [Clip]) -> [[Int]] { clips.map { [$0.start, $0.duration, $0.sourceIn] } }
        guard linked, rate == before.rate, old.map(\.id) != new.map(\.id) || shape(old) != shape(new) else { return }
        let known = Set(old.map(\.id)), fresh = new.filter { !known.contains($0.id) }
        func byID(_ clips: [Clip]) -> [UUID: Clip] { Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        let now = byID(new), earlier = byID(before.tracks.filter { !$0.isMain }.flatMap(\.clips))

        /// The picture at `frame` before the edit.
        func anchor(_ frame: Int) -> Clip? {
            // Halving, since every title and overlay asks this on every step of a drag.
            var low = 0, high = old.count
            while low < high {
                let middle = (low + high) / 2
                if old[middle].start <= frame { low = middle + 1 } else { high = middle }
            }
            return low > 0 && frame < old[low - 1].end ? old[low - 1] : nil
        }

        /// Where the picture shown at `frame` before the edit is now. nil when nothing was there or it is gone.
        func moved(_ frame: Int) -> Int? {
            guard let anchor = anchor(frame) else { return nil }
            // A held frame has no moments of its own to look for.
            if anchor.frozen {
                let parts = [now[anchor.id]].compactMap { $0 } + fresh.filter { $0.frozen && $0.mediaID == anchor.mediaID && $0.sourceIn == anchor.sourceIn }
                var rest = frame - anchor.start
                for part in parts {
                    if rest < part.duration { return part.start + rest }
                    rest -= part.duration
                }
                return parts.last.map { $0.end - 1 }
            }
            let source = Double(anchor.sourceIn) + Double(frame - anchor.start) * anchor.speed
            let same = now[anchor.id]
            // The right part of a split has a new id.
            let parts = [same].compactMap { $0 } + fresh.filter { $0.mediaID == anchor.mediaID }
            if let home = parts.first(where: { Double($0.sourceIn) <= source && source < Double($0.sourceIn + $0.sourceLength) }) {
                return home.start + Int(((source - Double(home.sourceIn)) / home.speed).rounded())
            }
            return same.map { source < Double($0.sourceIn) ? $0.start : $0.end - 1 }
        }

        for t in tracks.indices where !tracks[t].isMain && !tracks[t].locked {
            for c in tracks[t].clips.indices {
                let clip = tracks[t].clips[c]
                // Voice and music carry the time of the video themselves, so long sounds stay.
                if tracks[t].kind == .audio, clip.duration > rate.nominal * 5 { continue }
                guard earlier[clip.id]?.start == clip.start, let start = moved(clip.start) else { continue }
                tracks[t].clips[c].start = start
                // Captions follow speech that now plays faster or slower.
                if !clip.wordTimes.isEmpty, let was = anchor(clip.start), let here = now[was.id], here.speed != was.speed {
                    let end = Double(was.sourceIn - here.sourceIn) + Double(clip.end - was.start) * was.speed
                    tracks[t].clips[c].duration = max(1, here.start + Int((end / here.speed).rounded()) - start)
                    tracks[t].clips[c].wordTimes = clip.wordTimes.map { $0 * was.speed / here.speed }
                }
            }
        }
        normalize()
    }
}
