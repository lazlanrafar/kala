import SwiftUI

extension Clip {
    /// Where the beats of the sound fall, in frames since the start of the clip, as far as they lie in `seen`.
    /// `times` are seconds of the file, in order. Beats less than 8 points apart are thinned to every second, fourth or eighth.
    func beatFrames(_ times: [Double], _ rate: FrameRate, zoom: Double, in seen: Range<Int>) -> [Int] {
        guard let beats, beats.shown, times.count > 1, times[0] < times[times.count - 1] else { return [] }
        let doubled = beats.tempo == .double, count = doubled ? times.count * 2 - 1 : times.count
        /// With double tempo every odd one lies halfway between two that were measured.
        func frame(_ i: Int) -> Int {
            let second = doubled ? (times[i / 2] + times[(i + 1) / 2]) / 2 : times[i]
            return Int((((second + beats.shift) * rate.fps - Double(sourceIn)) / speed).rounded())
        }
        let apart = (times[times.count - 1] - times[0]) / Double(count - 1) * rate.fps / speed * zoom
        // Counted from the first beat of the file, so the same ones stay while scrolling, and in all parts of a split clip.
        var step = beats.tempo == .half ? 2 : 1
        while apart * Double(step) < 8 { step *= 2 }
        var low = 0, high = (count - 1) / step + 1
        while low < high {
            let middle = (low + high) / 2
            if frame(middle * step) < seen.lowerBound { low = middle + 1 } else { high = middle }
        }
        return stride(from: low * step, to: count, by: step).lazy.map(frame).prefix { $0 < seen.upperBound }
    }
}

/// The beats of files, measured in the background when they are first needed. `MediaAnalysis` keeps them on disk.
@MainActor @Observable
final class BeatFinder {
    enum State: Equatable {
        case measuring(Double?), found([Double]), failed
        /// What to say when there are no beats to show.
        var note: String? {
            switch self {
            case .measuring: "Finding beats"
            case .found(let times): times.isEmpty ? "No steady beat" : nil
            case .failed: "Beats could not be read"
            }
        }
    }
    var states: [URL: State] = [:]

    /// Seconds of the file, or nothing yet.
    func times(_ media: Media) -> [Double] {
        let url = media.url
        switch states[url] {
        case .found(let times): return times
        case .measuring, .failed: return []
        case nil: break
        }
        states[url] = .measuring(nil)
        Task {
            do {
                let sound = try await MediaAnalysis.file(url) { part in Task { @MainActor in if case .measuring = self.states[url] { self.states[url] = .measuring(part) } } }.sound
                states[url] = .found(sound?.tempo == nil ? [] : sound?.beats ?? [])
            } catch { states[url] = .failed }
        }
        return []
    }

    /// Forgets failures, for when a missing file or drive is back.
    func retry() { if states.values.contains(.failed) { states = states.filter { $0.value != .failed } } }
}

extension Editor {
    /// Whether all selected sounds show their beats. nil when something else is selected too.
    var showsBeats: Bool? {
        let clips = free
        return clips.isEmpty || clips.contains { project.trackKind(for: $0) != .audio } ? nil : clips.allSatisfy { $0.beats?.shown == true }
    }

    /// Turned off, a clip keeps its corrections for the next time.
    func showBeats(_ on: Bool) {
        updateSelection("beats-\(on)") { clip in
            if on, clip.beats == nil { clip.beats = Beats() }
            clip.beats?.shown = on
        }
    }
}

/// Beats of the selected sounds, and corrections for a tempo that was heard wrong.
struct BeatSection: View {
    let editor: Editor
    let clips: [Clip]

    var body: some View {
        let on = editor.showsBeats == true, fps = editor.project.rate.fps, ids = Set(clips.compactMap(\.mediaID)), media = editor.project.media.filter { ids.contains($0.id) }
        Toggle("Show beats", isOn: Binding(get: { on }, set: editor.showBeats))
            // The timeline asks only for the clips in view.
            .task(id: on ? media.map(\.url) : []) { if on { media.forEach { _ = editor.beats.times($0) } } }
        if on {
            let tempo = clips.differ(\.beats?.tempo) ? nil : clips[0].beats?.tempo
            HStack {
                RowName("Tempo") { set(.normal) }
                Picker("Tempo", selection: Binding(get: { tempo }, set: { if let new = $0 { set(new) } })) {
                    ForEach(Beats.Tempo.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Beats.Tempo?.some($0)) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            HStack {
                RowName("Shift") { editor.updateSelection("beat-shift") { $0.beats?.shift = 0 } }
                // Frames of the timeline, whatever the speed of the clip.
                NumberBox(label: "f", value: Binding(get: { (clips[0].beats?.shift ?? 0) * fps / clips[0].speed }, set: { new in
                    editor.updateSelection("beat-shift") { $0.beats?.shift = min(max(new.rounded() * $0.speed / fps, -1), 1) }
                }), mixed: clips.differ(\.beats?.shift), digits: 0).frame(width: 72).accessibilityLabel("Shift")
                Spacer()
            }
            ForEach(media.filter { editor.beats.states[$0.url]?.note != nil }) { media in
                let state = editor.beats.states[media.url], note = (state?.note ?? "") + (clips.count > 1 ? " in \(media.name)" : "")
                if case .measuring(let part) = state { ProgressView(value: part) { Text(note + (part.map { ", \(Int($0 * 100))%" } ?? "")).monospacedDigit() } } else { Text(note + ".").foregroundStyle(Theme.dim) }
            }
        }
    }

    private func set(_ tempo: Beats.Tempo) { editor.updateSelection("beat-tempo") { $0.beats?.tempo = tempo } }
}
