import AppKit
import AVFoundation
import CoreImage
import Observation
import UniformTypeIdentifiers

enum Stick: String, CaseIterable { case off = "Off", light = "Light", strong = "Strong" }
enum TrackSize: String, CaseIterable { case compact = "Compact", small = "Small", medium = "Medium", large = "Large" }

/// The one command layer. Mouse, menus and later the agent all change the project through here.
@MainActor @Observable
final class Editor {
    private(set) var project = Project()
    var selection: Set<UUID> = []
    var snapping = true
    /// The player shows the frame under the pointer in the timeline.
    var skimming = false
    /// The split tool: a click cuts the clip under the pointer.
    var blade = false
    /// How much the dragged playhead holds at cuts.
    var stick = UserDefaults.standard.string(forKey: "stick").flatMap(Stick.init) ?? .light { didSet { UserDefaults.standard.set(stick.rawValue, forKey: "stick") } }
    /// The trackpad taps when something snaps or reaches its end.
    var haptics = UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true { didSet { UserDefaults.standard.set(haptics, forKey: "haptics") } }
    /// The timeline and the player go where the agent works, unless the user is busy in the app.
    var followsAgent = UserDefaults.standard.object(forKey: "followsAgent") as? Bool ?? true { didSet { UserDefaults.standard.set(followsAgent, forKey: "followsAgent") } }
    /// When the user last clicked, typed or scrolled in the app.
    @ObservationIgnored var usedAt = Date.distantPast
    var trackSize = UserDefaults.standard.string(forKey: "trackSize").flatMap(TrackSize.init) ?? .medium { didSet { UserDefaults.standard.set(trackSize.rawValue, forKey: "trackSize") } }
    /// Kinds of tracks that share one thin row for now. The main track never does.
    var folded: Set<TrackKind> = []
    /// The height that Compact goes back to.
    @ObservationIgnored private var roomy = TrackSize.medium
    /// The timeline on screen. Commands that need to know where things are go through it.
    @ObservationIgnored weak var canvas: TimelineCanvas?
    /// The part of the editor to show next. The view it belongs to takes it over once and clears it.
    var place: Feature.Spot?
    /// The clip in the crop window.
    var cropping: UUID?
    /// Timeline zoom in points per frame.
    var zoom = 2.0
    var savedAt: Date?
    var alert: String?
    let preview = Preview()
    let beats = BeatFinder()
    let agent = AgentState()
    /// Clips the user is dragging or trimming right now. Agent edits to these are refused.
    @ObservationIgnored var held: Set<UUID> = []
    /// Stays when another project is opened, so clips can go from one to the other.
    private(set) var copied: Copied?

    /// One undoable step: the project before it, the agent turn that made it (nil is the user), and what it did.
    private typealias Step = (before: Project, turn: Int?, name: String)
    @ObservationIgnored private var undoStack: [Step] = []
    @ObservationIgnored private var redoStack: [Step] = []
    /// The latest agent turn. The session raises it for every message.
    @ObservationIgnored var turn = 0 { didSet { canUndoTurn = undoStack.contains { $0.turn == turn } } }
    /// Puts text that is still being typed into the project. Set while a field holds back its text.
    @ObservationIgnored var finishTyping: (() -> Void)?
    /// Runs when the project closes, before it is cleared.
    @ObservationIgnored var onClose: (() -> Void)?
    /// True while the project still holds edits from the latest agent turn.
    private(set) var canUndoTurn = false
    @ObservationIgnored private var lastEdit: (key: String, at: Date, press: Int)?
    /// Counts the mouse presses in the app: each one starts its own undo step.
    @ObservationIgnored var press = 0
    /// Whether the mouse is down. Asked, not followed: a slider keeps the release to itself.
    @ObservationIgnored var pressed = { NSEvent.pressedMouseButtons & 1 == 1 }
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// The project as it is on disk. nil when there is no file yet.
    @ObservationIgnored private var saved: Project?
    /// The open project file. nil while the home page is showing.
    private(set) var file: URL?
    private(set) var canUndo = false
    private(set) var canRedo = false

    /// The clip the inspector shows.
    var selected: Clip? { selection.count == 1 ? selection.first.flatMap(project.clip) : nil }

    init(file: URL? = nil) {
        if let file { open(file) }
    }

    // MARK: Commands

    /// Runs one undoable edit. Edits with the same `key` during one mouse press share one undo step, for sliders.
    /// Without the mouse they do within a second. Keys that start with "drag:" are unique per drag and always merge.
    func edit(_ key: String? = nil, _ change: (inout Project) -> Void) {
        var next = project
        change(&next)
        next.settle(from: project)
        guard next != project else { return }
        let merges = lastEdit.map { last in last.key == key && (last.key.hasPrefix("drag:") || last.press == press && (pressed() || Date.now.timeIntervalSince(last.at) < 1)) } ?? false
        if !merges { undoStack.append((project, nil, project.changeName(to: next))) }
        lastEdit = key.map { ($0, .now, press) }
        redoStack = []
        apply(next)
    }

    /// Runs one agent edit as its own undo step. Throws, and changes nothing, when it would do nothing
    /// or would touch a clip the user is holding.
    func agentEdit(_ change: (inout Project) throws -> Void) throws {
        var next = project
        try change(&next)
        next.settle(from: project)
        guard next != project else { throw AgentError("Nothing changed: the project already looks like that.") }
        // A number that is not finite would make every later save fail.
        guard (try? JSONEncoder().encode(next)) != nil else { throw AgentError("This would put a number into the project that cannot be saved. Nothing was changed.") }
        if let id = held.first(where: { next.clip($0) != project.clip($0) || next.content($0) != project.content($0) }) {
            throw AgentError("The user is moving clip \(id.short) right now, and this would change it. Nothing was changed. Work on something else, then try again.")
        }
        // A copy from before the request, that outlives the undo list.
        if let file, !undoStack.contains(where: { $0.turn == turn }) { try? Version.keep(JSONEncoder().encode(project), of: file, agent: true) }
        undoStack.append((project, turn, "Agent: " + project.changeName(to: next)))
        lastEdit = nil
        redoStack = []
        apply(next)
    }

    func restore(_ version: Version) {
        guard let file else { return }
        do {
            var old = try JSONDecoder().decode(Project.self, from: Data(contentsOf: version.url))
            old.agentPictures = project.agentPictures
            try Version.keep(JSONEncoder().encode(project), of: file)
            guard old != project else { return }
            undoStack.append((project, nil, "Restore Version"))
            (lastEdit, redoStack) = (nil, [])
            apply(old)
        } catch {
            alert = "That version could not be restored. \(error.localizedDescription)"
        }
    }

    /// Files have new places on disk. Every step of the history gets them too: undo must not bring back a path where nothing is.
    func moved(_ places: [String: URL]) {
        guard !places.isEmpty else { return }
        for i in undoStack.indices { undoStack[i].before.relink(moved: places) }
        for i in redoStack.indices { redoStack[i].before.relink(moved: places) }
        var next = project
        next.relink(moved: places)
        guard next != project else { return }
        lastEdit = nil
        preview.forget()
        apply(next)
        saveNow()
    }

    /// The user's answer, not an edit of the video. Every step of the history gets it, so that undo cannot bring an older answer back.
    func setAgentPictures(_ access: PictureAccess) {
        for i in undoStack.indices { undoStack[i].before.agentPictures = access }
        for i in redoStack.indices { redoStack[i].before.agentPictures = access }
        project.agentPictures = access
        agent.question = nil
        saveNow()
    }

    /// What Undo would take back. nil when there is nothing.
    var undoName: String? {
        // The stack is not observed, but no step comes or goes without the project.
        _ = project
        guard let last = undoStack.last else { return nil }
        let count = undoesTurn ? undoStack.count { $0.turn == last.turn } : 1
        return count > 1 ? "Agent: \(count) Changes" : last.name
    }
    var redoName: String? {
        _ = project
        return redoStack.last?.name
    }

    /// Whether the latest step belongs to a finished agent turn. While the turn runs, undo takes back its steps one by one.
    private var undoesTurn: Bool { undoStack.last?.turn.map { $0 != turn || agent.status == .idle } ?? false }

    /// Takes back the latest step, or the whole agent turn when that came last, and selects what came back.
    func undo() {
        let before = project
        if !(undoesTurn && undoWholeTurn()) { undoStep() }
        show(from: before)
    }

    func redo() {
        guard let step = redoStack.popLast() else { return }
        let before = project
        undoStack.append((project, step.turn, step.name))
        lastEdit = nil
        apply(step.before)
        show(from: before)
    }

    private func undoStep() {
        guard let step = undoStack.popLast() else { return }
        redoStack.append((project, step.turn, step.name))
        lastEdit = nil
        apply(step.before)
    }

    /// Leaves the history as if the turn had come last: what the user did during it becomes the step before, and one redo brings the turn back.
    /// False when it is a single step, or when the user has changed all of it since.
    private func undoWholeTurn() -> Bool {
        guard let name = undoName, let turn = undoStack.last?.turn, let first = undoStack.firstIndex(where: { $0.turn == turn }), first < undoStack.count - 1 else { return false }
        let start = undoStack[first].before, next = without(turn).project
        guard next != project else { return false }
        redoStack.append((project, turn, name))
        undoStack.removeSubrange(first...)
        if next != start { undoStack.append((start, nil, start.changeName(to: next))) }
        lastEdit = nil
        apply(next)
        return true
    }

    private func show(from before: Project) {
        let ids = before.touched(by: project)
        guard !ids.isEmpty else { return }
        selection = ids
        reveal(ids)
    }

    /// Undoes the latest step only when this agent turn made it.
    func undoAgentStep() throws {
        guard let last = undoStack.last else { throw AgentError("There is nothing to undo.") }
        guard last.turn == turn else { throw AgentError("The latest change is not yours from this turn, so it was left alone.") }
        guard held.isEmpty else { throw AgentError("The user is moving a clip right now. Try again in a moment.") }
        undoStep()
    }

    /// Takes back every edit of the latest agent turn and keeps what the user did meanwhile.
    /// Returns the clips that stay as they are because the user changed them after the agent.
    @discardableResult
    func undoTurn() -> [Clip] {
        guard canUndoTurn else { return [] }
        let (next, kept) = without(turn), changed = next != project
        // The steps stay in the history as plain steps, so the turn cannot be undone twice.
        for i in undoStack.indices where undoStack[i].turn == turn { undoStack[i].turn = nil }
        if changed { undoStack.append((project, nil, "Take Back Agent Changes")) }
        lastEdit = nil
        redoStack = []
        apply(next)
        return kept
    }

    /// The project without the edits of an agent turn, and the clips that stay because the user changed them after it.
    private func without(_ turn: Int) -> (project: Project, kept: [Clip]) {
        let states = undoStack.map(\.before) + [project], mine = undoStack.indices.filter { undoStack[$0].turn == turn }
        guard mine.count < undoStack.count - mine[0] else { return (states[mine[0]], []) }
        return project.reverting(mine.map { (before: states[$0], after: states[$0 + 1]) })
    }

    private func apply(_ next: Project) {
        let head = preview.isPlaying ? nil : next.playhead(preview.frame, from: project)
        project = next
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        canUndoTurn = undoStack.contains { $0.turn == turn }
        selection = selection.filter { next.clip($0) != nil }
        preview.sync(next, at: head)
        save()
    }

    func split() {
        let frame = preview.frame, ids = selection
        var parts: [(left: UUID, right: UUID)] = []
        edit { parts = $0.cut(at: frame, ids: ids) }
        if !parts.isEmpty { selection = Set(parts.map(\.right)) }
    }

    /// Splits at the playhead and deletes the part before (.leading) or after (.trailing) it.
    func splitAndDelete(_ edge: Edge) {
        let frame = preview.frame, ids = selection
        edit { p in
            let parts = p.cut(at: frame, ids: ids)
            p.remove(Set(parts.map { edge == .leading ? $0.left : $0.right }))
        }
    }

    // MARK: Freeze and adjustment

    /// Holds the frame at the playhead for three seconds: of the selected clip, or of the main track.
    func freeze() {
        let frame = preview.frame, length = project.rate.nominal * 3
        guard let clip = freezable else { return alert = "Put the playhead on a video clip first. Pictures already stand still." }
        var made: UUID?
        edit { made = $0.freeze(clip.id, at: frame, for: length) }
        if let made { selection = [made] }
    }

    /// Whether there is a clip to freeze at all. Unlike `freezable` it does not follow the playhead, so a toolbar can read it.
    var canFreeze: Bool {
        (selection.isEmpty ? project.tracks[project.mainIndex].locked ? [] : project.tracks[project.mainIndex].clips : free).contains { project.source($0) != nil && project.trackKind(for: $0) == .video }
    }

    /// The clip whose frame Freeze would hold.
    var freezable: Clip? {
        let frame = preview.frame, clips = (selection.isEmpty ? project.tracks[project.mainIndex].locked ? [] : project.tracks[project.mainIndex].clips : free)
        return clips.first { $0.start <= frame && frame < $0.end && project.source($0) != nil && project.trackKind(for: $0) == .video }
    }

    /// The single selected picture that can be cropped.
    var croppable: Clip? { free.count == 1 && selection.count == 1 ? free.first { $0.mediaID != nil && project.trackKind(for: $0) == .video } : nil }

    func splitScreen() {
        let ids = selection
        edit { $0.splitScreen(ids) }
    }

    func addAdjustment() { addAdjustment(at: preview.frame) }

    func deleteSelection() {
        let ids = selection
        edit { $0.remove(ids) }
    }

    // MARK: Several clips

    func copySelection() { if let new = project.copy(selection) { copied = new } }

    func cutSelection() {
        copySelection()
        deleteSelection()
    }

    func paste() {
        guard file != nil, let copied else { return }
        paste(copied, at: preview.frame)
    }

    /// Copies the selection right behind itself.
    func duplicate() {
        guard let copy = project.copy(selection) else { return }
        paste(copy, at: copy.clips.map(\.end).max()!)
    }

    private func paste(_ copy: Copied, at frame: Int) {
        var new: Set<UUID> = []
        edit { new = $0.paste(copy, at: frame) }
        selection = new
    }

    func pasteAttributes(_ which: Attributes) {
        guard let model = copied?.clips.first else { return }
        let ids = selection
        edit { $0.paste(which, of: model, to: ids) }
    }

    func selectAll() { selection = project.clips(from: 0) }

    /// From the first selected clip, or from the playhead.
    func selectToTheRight() { selection = project.clips(from: selection.compactMap(project.clip).map(\.start).min() ?? preview.frame) }
    /// Up to the last selected clip, or to the playhead.
    func selectToTheLeft() { selection = project.clips(to: selection.compactMap(project.clip).map(\.end).max() ?? preview.frame) }

    var canJoin: Bool { selected.map { project.joins($0.id) } ?? false }
    func join() { if let selected { edit { $0.join(selected.id) } } }

    func toggleCompact() { if trackSize == .compact { trackSize = roomy } else { (roomy, trackSize) = (trackSize, .compact) } }
    func fold(_ kind: TrackKind) { folded.formSymmetricDifference([kind]) }
    /// Folds every group of tracks, or opens them all when there is nothing left to fold.
    func foldAll() {
        let groups = Set(TrackKind.allCases.filter { kind in project.tracks.count { $0.kind == kind && !$0.isMain } > 1 })
        folded = groups.isSubset(of: folded) ? [] : groups
    }

    func toggleMagnet() { edit { $0.magnet.toggle(); $0.normalize() } }
    func toggleLinkage() { edit { $0.linked.toggle() } }

    func detachSound() {
        let ids = selection
        var made: Set<UUID> = []
        edit { made = $0.detachSound(ids) }
        if !made.isEmpty { selection = made }
    }

    func attachSound() {
        let ids = selection
        edit { $0.attachSound(ids) }
    }

    /// Whether the magnet holds all selected clips. A nudge then swaps them with their neighbour.
    var nudgeSwaps: Bool { !free.isEmpty && project.packs(project.mainIndex) && selection.isDisjoint(with: project.tracks.filter { !$0.isMain && !$0.locked }.flatMap(\.clips).map(\.id)) }

    func nudge(_ frames: Int) {
        let ids = selection, swaps = nudgeSwaps
        edit(swaps ? nil : "nudge") { swaps ? $0.swap(ids, right: frames > 0) : $0.nudge(ids, by: frames) }
    }

    // MARK: Moments

    /// Adds a marker at the playhead. On a marker it returns that one, so that a second press can name it.
    @discardableResult
    func mark() -> (marker: Marker, new: Bool)? {
        guard file != nil else { return nil }
        let frame = preview.frame, count = project.markers.count
        var marker: Marker?
        edit { marker = $0.mark(frame) }
        return marker.map { ($0, project.markers.count > count) }
    }

    func name(_ marker: UUID, _ name: String) { edit { p in p.markers.firstIndex { $0.id == marker }.map { p.markers[$0].name = name } } }
    func remove(marker: UUID) { edit { $0.markers.removeAll { $0.id == marker } } }

    enum Stop { case cut, marker }
    func jump(_ stop: Stop, forward: Bool) {
        let frames = stop == .cut ? project.cuts : project.markers.map(\.frame), now = preview.frame
        if let next = forward ? frames.first(where: { $0 > now }) : frames.last(where: { $0 < now }) { go(to: next) }
    }

    /// Moves the playhead by a key or a menu, and brings it into view.
    func go(to frame: Int) {
        preview.seek(frame)
        canvas?.showPlayhead()
    }

    /// Moves and sizes of a clip with keyframes go into the one at the playhead.
    func updateSelection(_ key: String, _ change: (inout Clip) -> Void) {
        // A move of a clip with keys belongs to one frame, and a running playhead would add a key at each.
        if preview.isPlaying, project.tracks.contains(where: { $0.clips.contains { selection.contains($0.id) && $0.moves(change) } }) { preview.togglePlay() }
        let ids = selection, now = preview.frame
        edit(key) { p in
            let rate = p.rate
            // One pass over the tracks: looking up each clip is slow with thousands selected.
            for t in p.tracks.indices where !p.tracks[t].locked {
                for c in p.tracks[t].clips.indices where ids.contains(p.tracks[t].clips[c].id) {
                    let into = now - p.tracks[t].clips[c].start
                    p.tracks[t].clips[c].change(at: into, rate, change)
                }
            }
        }
    }

    /// The place of a clip at the playhead, as the player shows it. Only a clip with keys follows the playhead, and only while it stands still.
    func atPlayhead(_ clip: Clip) -> Clip {
        guard !clip.keys.isEmpty || !clip.colorKeys.isEmpty else { return clip }
        return clip.shown(at: preview.isPlaying ? 0 : min(max(preview.frame - clip.start, 0), clip.duration - 1), project.rate)
    }

    /// Adds a keyframe at the playhead, or takes the one there away.
    func toggleKey(_ clip: Clip, _ row: KeyRow = .place) {
        let into = preview.frame - clip.start, rate = project.rate
        guard (0..<clip.duration).contains(into) else { return }
        if clip.keyFrames(row, rate).contains(into) { return removeKey(clip.id, row, at: into) }
        edit { $0.update(clip.id) { row == .place ? $0.addKey(at: into, rate) : $0.addColorKey(at: into, rate) } }
    }

    func removeKey(_ id: UUID, _ row: KeyRow, at frame: Int) {
        let rate = project.rate
        edit { $0.update(id) { row == .place ? $0.removeKey(at: frame, rate) : $0.removeColorKey(at: frame, rate) } }
    }

    /// Whether any selected clip can be changed.
    var canEditSelection: Bool { project.tracks.contains { !$0.locked && $0.clips.contains { selection.contains($0.id) } } }

    func updateTrack(_ id: UUID, _ change: (inout Track) -> Void) {
        edit { p in p.tracks.firstIndex { $0.id == id }.map { change(&p.tracks[$0]) } }
    }

    /// Adds media to the end of the main track, or to an audio track at the playhead.
    /// Opens the place of a feature and selects the first clip it works on, unless one is selected already. Nothing in the project changes.
    func show(_ feature: Feature) {
        if feature.spot != .timeline { place = feature.spot }
        let project = project, open = project.tracks.filter { !$0.locked }, inspector = Inspector(editor: self)
        func film(_ clip: Clip) -> Bool { project.media(clip.mediaID)?.kind == .video && !clip.audioOnly && !clip.frozen }
        let fits: (Clip) -> Bool = switch feature.id {
        case "voice", "duck", "color": { if case .inspector(let tab) = feature.spot { inspector.tabs(for: [$0]).contains(tab) } else { false } }
        case "beats": { project.trackKind(for: $0) == .audio }
        case "slow", "noise": film
        case "reverse": { project.reversal(of: $0) != nil }
        default: { _ in false }
        }
        guard !free.contains(where: fits), let clip = (open.filter(\.isMain) + open.filter { !$0.isMain }).flatMap(\.clips).first(where: fits) else { return }
        selection = [clip.id]
        if !(clip.start..<clip.end).contains(preview.frame) { go(to: clip.start) }
    }

    func add(_ media: Media) {
        let end = project.tracks[project.mainIndex].clips.last?.end ?? 0
        add(media, on: project.tracks[project.mainIndex].id, at: media.kind == .audio ? preview.frame : end)
    }

    func add(_ media: Media, on track: UUID?, at start: Int, newTrackAt: Int? = nil) {
        var clip = Clip(mediaID: media.id)
        edit { p in
            p.adoptRate(of: media)
            clip.start = start
            clip.duration = media.kind == .image ? p.rate.nominal * 5 : max(1, p.frames(media))
            p.place(clip, on: track, newTrackAt: newTrackAt)
        }
        selection = [clip.id]
    }

    func addText(_ style: TextStyle) { addText(style, at: preview.frame) }

    // MARK: Import

    /// Adds files to the library and returns them. A file that is already there is reused.
    @discardableResult
    func importFiles(_ urls: [URL]) async -> [Media] {
        let opened = file
        var result: [Media] = [], failed: [String] = []
        for url in urls {
            if let known = project.media.first(where: { $0.url == url }) { result.append(known); continue }
            let media = await Self.read(url)
            // Another project may have been opened while the file was read.
            guard file == opened else { return [] }
            if let media { result.append(media) } else { failed.append(url.lastPathComponent) }
        }
        // The same file may have come in twice, or with another import while this one was reading.
        var new: [Media] = []
        result = result.map { media in
            if let known = (project.media + new).first(where: { $0.url == media.url }) { return known }
            new.append(media)
            return media
        }
        if !new.isEmpty { edit { $0.media += new } }
        if !failed.isEmpty { alert = "macOS cannot open: " + failed.joined(separator: ", ") }
        return result
    }

    private static func read(_ url: URL) async -> Media? {
        guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType else { return nil }
        if type.conforms(to: .image) {
            guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
            return Media(url: url, kind: .image, width: image.extent.width, height: image.extent.height)
        }
        let asset = AVURLAsset(url: url)
        guard let (duration, tracks) = try? await asset.load(.duration, .tracks), duration.seconds.isFinite, duration.seconds > 0 else { return nil }
        let audio = tracks.contains { $0.mediaType == .audio }
        guard let video = tracks.first(where: { $0.mediaType == .video }) else {
            return audio ? Media(url: url, kind: .audio, seconds: duration.seconds, hasAudio: true) : nil
        }
        guard let (size, transform, rate) = try? await video.load(.naturalSize, .preferredTransform, .nominalFrameRate) else { return nil }
        let shown = size.applying(transform)
        return Media(url: url, kind: .video, seconds: duration.seconds, fps: Double(rate), width: abs(shown.width), height: abs(shown.height), hasAudio: audio)
    }

    // MARK: File

    /// Opens a project file, or starts an empty project there when it does not exist yet.
    func open(_ url: URL) {
        close()
        file = url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        load(url)
    }

    /// Saves, then clears everything that belongs to the open project.
    func close() {
        guard file != nil else { return }
        if preview.isPlaying { preview.togglePlay() }
        onClose?()
        saveNow()
        leave()
        (project, file, selection, held, saved, savedAt, lastEdit, cropping, place, blade, folded) = (Project(), nil, [], [], nil, nil, nil, nil, nil, false, [])
        (undoStack, redoStack, canUndo, canRedo, canUndoTurn) = ([], [], false, false, false)
        preview.sync(project)
        preview.seek(0)
    }

    private func load(_ file: URL) {
        do {
            project = try JSONDecoder().decode(Project.self, from: Data(contentsOf: file))
            saved = project
            preview.sync(project)
            comeBack()
        } catch {
            // Keep the unreadable file: the next autosave would overwrite it.
            let aside = file.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date.now.timeIntervalSince1970)).json")
            do {
                try FileManager.default.moveItem(at: file, to: aside)
                alert = "The saved project could not be read. It was kept as \(aside.lastPathComponent)."
            } catch {
                // Without an open file nothing is ever saved over it.
                self.file = nil
                alert = "The saved project could not be read. It was left as it is: \(file.path)"
            }
        }
    }

    /// Where projects were left, the latest first. Outside the project file: only looking at a project does not change it.
    private var places: [[String: Any]] {
        get { UserDefaults.standard.array(forKey: "places") as? [[String: Any]] ?? [] }
        set { UserDefaults.standard.set(Array(newValue.prefix(100)), forKey: "places") }
    }

    /// The frames at which projects were left, by the path of their file.
    nonisolated static func left() -> [String: Int] {
        Dictionary((UserDefaults.standard.array(forKey: "places") as? [[String: Any]] ?? []).compactMap { place in (place["file"] as? String).flatMap { file in (place["frame"] as? Int).map { (file, $0) } } }, uniquingKeysWith: { new, _ in new })
    }

    private func leave() {
        guard let file else { return }
        places = [["file": file.path, "frame": preview.frame, "zoom": zoom, "folded": folded.map(\.rawValue)]] + places.filter { $0["file"] as? String != file.path }
    }

    private func comeBack() {
        guard let file, let place = places.first(where: { $0["file"] as? String == file.path }), let frame = place["frame"] as? Int, let old = place["zoom"] as? Double else { return }
        preview.seek(frame)
        folded = Set((place["folded"] as? [String] ?? []).compactMap(TrackKind.init))
        zoom = min(max(old, TimelineView.zoomRange.lowerBound), TimelineView.zoomRange.upperBound)
    }

    private func save() {
        // Half a second after the first unsaved edit, not after the last: a long drag or a busy agent must not hold the save back.
        guard saving == nil else { return }
        saving = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { saveNow() }
        }
    }

    /// Returns whether the project is safe on disk. Only looking at a project does not write it.
    @discardableResult
    func saveNow() -> Bool {
        saving?.cancel()
        saving = nil
        guard let file, project != saved else { return true }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            // The state on disk is kept every ten minutes, before it is replaced.
            if Version.all(of: file).first(where: { !$0.agent }).map({ Date.now.timeIntervalSince($0.date) > 600 }) ?? true, let old = try? Data(contentsOf: file) {
                // Without room for the copy the work itself still goes first.
                try? Version.keep(old, of: file)
            }
            try JSONEncoder().encode(project).write(to: file, options: .atomic)
            (saved, savedAt) = (project, .now)
            return true
        } catch {
            alert = "Autosave failed: \(error.localizedDescription)"
            return false
        }
    }
}

extension Project {
    /// The first video sets the frame rate, so its frames play one to one.
    mutating func adoptRate(of media: Media) {
        if duration == 0, let rate = media.fps.flatMap(FrameRate.nearest) { setRate(rate) }
    }

    struct Content: Hashable {
        var clip: Clip
        var track: UUID
    }

    /// A clip and its track, without the start when that only follows from its neighbours.
    func content(_ id: UUID) -> Content? {
        locate(id).map { content(tracks[$0.track].clips[$0.clip], tracks[$0.track]) }
    }

    private func content(_ clip: Clip, _ track: Track) -> Content {
        var clip = clip
        if track.isMain && magnet { clip.start = 0 }
        return Content(clip: clip, track: track.id)
    }

    /// Clips that differ between two projects, not counting clips that only shifted along a packed main track.
    func changes(to other: Project) -> Set<UUID> {
        func contents(_ p: Project) -> [UUID: Content] {
            Dictionary(p.tracks.flatMap { track in track.clips.map { ($0.id, p.content($0, track)) } }, uniquingKeysWith: { a, _ in a })
        }
        let old = contents(self), new = contents(other)
        return Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }
    }

    /// What to look at after an undo: the clips of `next` that came back, else those that changed.
    /// A clip that only followed others counts when there is nothing else.
    func touched(by next: Project) -> Set<UUID> {
        func byID(_ p: Project) -> [UUID: Clip] { Dictionary(p.tracks.flatMap(\.clips).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        let old = byID(self), new = byID(next), all = moves(to: next).filter { new[$0] != nil }
        let main = Set(next.tracks[next.mainIndex].clips.map(\.id))
        let own = all.filter { id in old[id].map { var c = $0; c.start = new[id]!.start; return c != new[id] } ?? false }
        return [all.filter { old[$0] == nil }, own, all.intersection(main), all].first { !$0.isEmpty } ?? []
    }

    /// The same, plus clips that changed places on the packed main track.
    private func moves(to other: Project) -> Set<UUID> {
        var result = changes(to: other)
        let order = other.tracks[other.mainIndex].clips.map(\.id).difference(from: tracks[mainIndex].clips.map(\.id)).inferringMoves()
        for case .insert(_, let id, .some) in order { result.insert(id) }
        return result
    }

    /// This project without the given agent steps, plus the clips left alone because the user changed them since.
    /// The parts of one split are taken back together or not at all, else footage would show twice.
    func reverting(_ steps: [(before: Project, after: Project)]) -> (Project, kept: [Clip]) {
        // The user may have changed the frame rate since, and frames only compare at the same rate.
        func now(_ p: Project) -> Project {
            var p = p
            if p.rate != rate { p.setRate(rate) }
            return p
        }
        let steps = steps.map { (before: now($0.before), after: now($0.after)) }
        var origin: [UUID: Int] = [:], latest: [UUID: Content?] = [:], touched: Set<UUID> = [], group: [UUID: UUID] = [:]
        func root(_ id: UUID) -> UUID { group[id].map(root) ?? id }
        for (number, step) in steps.enumerated() {
            let ids = step.before.moves(to: step.after)
            for id in ids {
                if origin[id] == nil { origin[id] = number }
                else if step.before.content(id) != latest[id]! { touched.insert(id) }
                latest[id] = .some(step.after.content(id))
                guard step.before.clip(id) == nil, let new = step.after.clip(id) else { continue }
                let parent = step.before.tracks.flatMap(\.clips).first {
                    ids.contains($0.id) && $0.mediaID == new.mediaID && $0.text == new.text
                        && $0.sourceIn <= new.sourceIn && new.sourceIn < $0.sourceIn + max($0.sourceLength, 1)
                }
                if let parent, root(parent.id) != root(id) { group[root(id)] = root(parent.id) }
            }
        }
        for id in origin.keys where content(id) != latest[id]! { touched.insert(id) }
        let blocked = Set(touched.map(root))
        var next = self
        // The user asked for this, so a track they locked is restored too.
        let locked = Set(tracks.filter(\.locked).map(\.id))
        for t in next.tracks.indices { next.tracks[t].locked = false }
        /// A setting goes back when it is still as the agent left it.
        func back<T: Equatable>(_ path: WritableKeyPath<Project, T>) {
            let changes = steps.filter { $0.before[keyPath: path] != $0.after[keyPath: path] }
            if let first = changes.first, changes.last!.after[keyPath: path] == self[keyPath: path] { next[keyPath: path] = first.before[keyPath: path] }
        }
        back(\.ratio)
        back(\.magnet)
        back(\.linked)
        for step in steps.reversed() {
            for new in Set(step.after.markers).subtracting(step.before.markers) {
                guard let i = next.markers.firstIndex(of: new) else { continue }
                if let old = step.before.markers.first(where: { $0.id == new.id }) { next.markers[i] = old } else { next.markers.remove(at: i) }
            }
        }
        let ids = Set(origin.keys.filter { !blocked.contains(root($0)) })
        for t in next.tracks.indices { next.tracks[t].clips.removeAll { ids.contains($0.id) } }
        // From the last step to the first and in timeline order, so each clip finds its old neighbours in place.
        for (number, step) in steps.enumerated().reversed() {
            for track in step.before.tracks {
                for (i, clip) in track.clips.enumerated() where origin[clip.id] == number && ids.contains(clip.id) {
                    guard track.isMain, next.magnet else { next.place(clip, on: track.id); continue }
                    // Only the order counts there, and the frames of the others may have changed.
                    let row = next.tracks[next.mainIndex].clips, left = track.clips[..<i].last { old in row.contains { $0.id == old.id } }
                    next.tracks[next.mainIndex].clips.insert(clip, at: left.flatMap { old in row.firstIndex { $0.id == old.id } }.map { $0 + 1 } ?? 0)
                    next.normalize()
                }
            }
        }
        next.normalize()
        for t in next.tracks.indices { next.tracks[t].locked = locked.contains(next.tracks[t].id) }
        return (next, origin.keys.filter { blocked.contains(root($0)) }.compactMap(clip).sorted { $0.start < $1.start })
    }
}

extension UUID {
    /// The first eight characters, enough to name a clip to the agent.
    var short: String { String(uuidString.prefix(8)).lowercased() }
}
