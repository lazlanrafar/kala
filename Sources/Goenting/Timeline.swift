import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TimelineView: NSViewRepresentable {
    let editor: Editor
    let places: AgentPlaces
    func makeNSView(context: Context) -> TimelineCanvas {
        if let view = places.timeline { return view }
        let view = TimelineCanvas(editor: editor)
        places.timeline = view
        view.moved = { [weak places] in places?.moved() }
        return view
    }
    func updateNSView(_ view: TimelineCanvas, context: Context) {}

    static let zoomRange = 0.003...40.0
    /// The zoom that shows the whole project in a timeline `width` points wide.
    static func zoomToFit(frames: Int, width: CGFloat) -> Double {
        let room = Double(width - TimelineLayout.header - TimelineLayout.lead) * 0.95
        return min(max(room / Double(max(frames, 1)), zoomRange.lowerBound), zoomRange.upperBound)
    }
}

// MARK: Geometry

/// Where everything is, for one project, zoom and scroll position. Y grows downwards.
struct TimelineLayout {
    static let ruler: CGFloat = 26, header: CGFloat = 130, lead: CGFloat = 12, gap: CGFloat = 4, edge: CGFloat = 6

    enum Toggle: CaseIterable { case lock, hide, mute }
    enum Hit: Equatable {
        case ruler, empty
        case toggle(track: Int, Toggle)
        case clip(UUID, Edge?)
        case fade(UUID, Edge)
        /// A keyframe, by its frame since the start of the clip.
        case key(UUID, KeyRow, Int)
        case marker(UUID)
        case header
    }

    let project: Project
    let zoom: Double
    let offset: CGPoint
    let size: CGSize
    /// Track tops in view coordinates.
    let tops: [CGFloat]
    let contentHeight: CGFloat

    init(project: Project, zoom: Double, offset: CGPoint, size: CGSize) {
        (self.project, self.zoom, self.offset, self.size) = (project, zoom, offset, size)
        let heights = project.tracks.map(Self.height)
        contentHeight = heights.reduce(0, +) + Self.gap * CGFloat(heights.count + 1)
        var y = Self.ruler + max(Self.gap, (size.height - Self.ruler - contentHeight) / 2) - offset.y
        tops = heights.map { h in defer { y += h + Self.gap }; return y }
    }

    static func height(_ track: Track) -> CGFloat {
        switch track.kind {
        case .video: track.isMain ? 74 : 60
        case .text: 26
        case .audio: 46
        }
    }

    func x(_ frame: Int) -> CGFloat { Self.header + Self.lead + CGFloat(Double(frame) * zoom) - offset.x }
    func frame(_ x: CGFloat) -> Int { max(0, Int((Double(x - Self.header - Self.lead + offset.x) / zoom).rounded())) }

    func trackRect(_ t: Int) -> CGRect {
        CGRect(x: Self.header, y: tops[t], width: max(0, size.width - Self.header), height: Self.height(project.tracks[t]))
    }

    func rect(_ clip: Clip, track t: Int) -> CGRect {
        CGRect(x: x(clip.start), y: tops[t], width: CGFloat(Double(clip.duration) * zoom), height: Self.height(project.tracks[t]))
    }

    static func toggles(_ kind: TrackKind) -> [Toggle] {
        switch kind {
        case .video: [.lock, .hide, .mute]
        case .text: [.lock, .hide]
        case .audio: [.lock, .mute]
        }
    }

    func toggleRect(_ toggle: Toggle, track t: Int) -> CGRect {
        let column = CGFloat(Toggle.allCases.firstIndex(of: toggle)!)
        return CGRect(x: 38 + column * 28, y: trackRect(t).midY - 12, width: 26, height: 24)
    }

    func track(at y: CGFloat) -> Int? {
        tops.indices.first { y >= tops[$0] - Self.gap / 2 && y < tops[$0] + Self.height(project.tracks[$0]) + Self.gap / 2 }
    }

    /// The dot that sets a fade. It sits below the trim edge while there is no fade. nil on clips too small for it.
    func fadeHandle(_ clip: Clip, track t: Int, _ edge: Edge) -> CGPoint? {
        let r = rect(clip, track: t)
        guard r.width >= 44, !project.tracks[t].locked else { return nil }
        let faded = CGFloat(Double(edge == .leading ? clip.fadeIn : clip.fadeOut) * zoom)
        return CGPoint(x: edge == .leading ? r.minX + max(12, faded) : r.maxX - max(12, faded), y: r.minY + 8)
    }

    /// The middle of a keyframe's diamond. Colour has its own row.
    func keyPoint(_ clip: Clip, track t: Int, _ row: KeyRow, _ frame: Int) -> CGPoint {
        let r = rect(clip, track: t)
        return CGPoint(x: r.minX + CGFloat(Double(frame) * zoom), y: r.maxY - (row == .place ? 9 : 22))
    }

    /// `selected` clips show their fade handles, so only those can be hit. The same goes for keyframes, since a click on any other clip is meant for that clip.
    func hit(_ p: CGPoint, selected: Set<UUID> = []) -> Hit {
        if p.y < Self.ruler {
            if p.x < Self.header { return .header }
            return project.markers.min { abs(x($0.frame) - p.x) < abs(x($1.frame) - p.x) }.flatMap { abs(x($0.frame) - p.x) <= 6 ? .marker($0.id) : nil } ?? .ruler
        }
        guard let t = track(at: p.y) else { return p.x < Self.header ? .header : .empty }
        if p.x < Self.header {
            let toggle = Self.toggles(project.tracks[t].kind).first { toggleRect($0, track: t).contains(p) }
            return toggle.map { .toggle(track: t, $0) } ?? .header
        }
        guard let clip = project.tracks[t].clips.first(where: { rect($0, track: t).contains(p) }) else { return .empty }
        let r = rect(clip, track: t)
        if selected.contains(clip.id) {
            for edge in [Edge.leading, .trailing] {
                if let dot = fadeHandle(clip, track: t, edge), hypot(dot.x - p.x, dot.y - p.y) <= 6 { return .fade(clip.id, edge) }
            }
            if !project.tracks[t].locked {
                var near: (hit: Hit, distance: CGFloat)?
                for row in KeyRow.allCases { for frame in clip.keyFrames(row, project.rate) {
                    let dot = keyPoint(clip, track: t, row, frame), distance = abs(dot.x - p.x)
                    if distance <= 6, abs(dot.y - p.y) <= 6, distance < near?.distance ?? 7 { near = (.key(clip.id, row, frame), distance) }
                } }
                if let near { return near.hit }
            }
        }
        if project.tracks[t].locked || r.width < Self.edge * 3 { return .clip(clip.id, nil) }
        return .clip(clip.id, p.x < r.minX + Self.edge ? .leading : p.x > r.maxX - Self.edge ? .trailing : nil)
    }

    /// The track a clip of `kind` lands on at height `y`. Past the first or last track means a new one.
    /// `moving` is the clip being dragged; it stays on its own track when the row does not fit its kind.
    func dropTarget(y: CGFloat, kind: TrackKind, moving: UUID? = nil) -> (track: UUID?, newTrackAt: Int?) {
        let from = moving.flatMap(project.locate)?.track
        let fallback = from.map { project.tracks[$0].id } ?? (kind == .video ? project.tracks[project.mainIndex].id : nil)
        if let t = track(at: y) { return (project.tracks[t].kind == kind ? project.tracks[t].id : fallback, nil) }
        let at = y < tops[0] ? 0 : project.tracks.count
        // A lone clip already on the outermost track would only trade its track for an identical one.
        if let from, !project.tracks[from].isMain, project.tracks[from].clips.count == 1, from == (at == 0 ? 0 : at - 1) { return (fallback, nil) }
        return (nil, at)
    }

    /// Where the agent cursor goes. A moment out of view is held at the nearest edge, and `off` tells its frame.
    /// nil for a clip that does not exist, and for targets outside the timeline.
    func place(_ target: AgentTarget) -> (point: CGPoint, off: Int?)? {
        let left = Self.header, right = max(left, size.width)
        var p: CGPoint, frame: Int
        switch target {
        case .time(let f): (p, frame) = (CGPoint(x: x(f), y: Self.ruler / 2), f)
        case .clip(let id), .clipTime(let id, _):
            guard let at = project.locate(id) else { return nil }
            let clip = project.tracks[at.track].clips[at.clip], r = rect(clip, track: at.track)
            if case .clipTime(_, let f) = target {
                (p, frame) = (CGPoint(x: x(f), y: r.midY), f)
            } else {
                // The middle of the part that can be seen.
                let seen = r.maxX > left && r.minX < right
                (p, frame) = (CGPoint(x: seen ? (max(r.minX, left) + min(r.maxX, right)) / 2 : r.midX, y: r.midY), clip.start)
            }
        case .media, .panel: return nil
        }
        let top = if case .time = target { CGFloat(0) } else { Self.ruler + 6 }
        let held = CGPoint(x: min(max(p.x, left + 4), right - 14), y: min(max(p.y, top), max(top, size.height - 14)))
        let off = p.x < left || p.x > right || p.y < top || p.y > size.height
        return (held, off ? frame : nil)
    }

    /// Clips touched by a rectangle.
    func clips(in area: CGRect) -> Set<UUID> {
        Set(project.tracks.indices.flatMap { t in project.tracks[t].clips.filter { rect($0, track: t).intersects(area) }.map(\.id) })
    }

    /// Moves `edges` onto the nearest point within 8 points on screen.
    static func snap(_ edges: [Int], to points: Set<Int>, zoom: Double) -> (shift: Int, line: Int?) {
        var best: (shift: Int, line: Int?) = (0, nil), distance = 8 / zoom
        for edge in edges {
            for point in points where Double(abs(point - edge)) <= distance {
                if best.line != nil, Double(abs(point - edge)) == distance { continue }
                distance = Double(abs(point - edge))
                best = (point - edge, point)
            }
        }
        return best
    }

    /// Frames between ruler labels, so that labels never touch.
    static func labelStep(zoom: Double, rate: FrameRate) -> Int {
        let fps = rate.nominal
        // Parts of a second only when a whole number of them fills it, or the full seconds get no label.
        let steps = [5, 6, 10, 12, 15].filter { fps % $0 == 0 } + [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600, 7200].map { $0 * fps }
        return steps.first { Double($0) * zoom >= 90 } ?? 14400 * fps
    }

    /// Frames between the small lines: about ten to a label, and always one at the label.
    static func minorStep(_ step: Int) -> Int { [10, 6, 5, 4, 3].first { step % $0 == 0 }.map { step / $0 } ?? 1 }

    static func label(_ frame: Int, _ rate: FrameRate) -> String {
        let fps = rate.nominal, s = frame / fps
        if frame % fps != 0 { return "\(frame % fps)f" }
        return s < 3600 ? String(format: "%02d:%02d", s / 60, s % 60) : String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}

// MARK: Commands for menus and keys

extension Editor {
    func zoom(by factor: Double) { zoom = min(max(zoom * factor, TimelineView.zoomRange.lowerBound), TimelineView.zoomRange.upperBound) }
    /// The whole project in view. A second time goes back to the zoom before.
    func zoomToFit() {}
    /// The selected clips in view.
    func zoomToSelection() {}
    /// The zoom and place before the latest jump.
    func zoomBack() {}
    /// Brings the playhead to the pointer, without a click.
    func playheadToPointer() {}
    /// Scrolls to clips, only when none of them can be seen.
    func reveal(_ ids: Set<UUID>) {}
}

// MARK: View

final class TimelineCanvas: NSView {
    private enum Drag {
        case scrub
        case scrollbar(grab: CGFloat)
        case move(UUID, grab: Int)
        case trim(UUID, Edge, from: Int)
        case roll(UUID, from: Int)
        case slip(UUID)
        case fade(UUID, Edge)
        case key(UUID, KeyRow, from: Int)
        case marquee(adding: Set<UUID>)

        /// The clip the drag is about.
        var clip: UUID? {
            switch self {
            case .move(let id, _), .trim(let id, _, _), .roll(let id, _), .slip(let id), .fade(let id, _), .key(let id, _, _): id
            case .scrub, .scrollbar, .marquee: nil
            }
        }
    }

    private let editor: Editor
    private let visuals = MediaVisuals()
    private(set) var offset = CGPoint.zero
    /// Whatever ends a drag clears it here, so the agent is never locked out of a clip for longer.
    private var drag: Drag? {
        didSet {
            switch drag {
            case .move(let id, _): editor.held = editor.selection.union([id])
            case .roll(let id, _): editor.held = Set([id, editor.project.neighbour(after: id)?.id].compactMap { $0 })
            default: editor.held = Set([drag?.clip].compactMap { $0 })
            }
        }
    }
    private var downAt = CGPoint.zero
    private var pointer = CGPoint.zero
    /// False until the pointer has left the click tolerance.
    private var dragging = false
    var isDragging: Bool { dragging }
    private var change: ((inout Project) -> Void)?
    private var snapLine: Int?
    private var ghosts: [CGRect] = []
    /// How far a roll, slip or fade has gone.
    private var badge: String?
    /// What a click without a drag does to the selection.
    private var click: (() -> Void)?
    private var edgeScroll: Timer?
    private(set) var missing: Set<UUID> = []
    private var checkedMedia: [Media] = []
    private var lastZoom: Double
    private var zoomAnchor: CGFloat?
    private let playhead = CAShapeLayer()
    let glow = CAShapeLayer()
    /// The line under the pointer while the preview axis is on.
    private let skim = CALayer()
    /// Called when clips may have moved on screen.
    var moved: () -> Void = {}

    init(editor: Editor) {
        self.editor = editor
        lastZoom = editor.zoom
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        playhead.fillColor = NSColor.white.cgColor
        playhead.actions = ["position": NSNull(), "hidden": NSNull(), "path": NSNull()]
        playhead.zPosition = 1
        layer?.addSublayer(playhead)
        glow.fillColor = AgentCursorView.color.withAlphaComponent(0.18).cgColor
        glow.strokeColor = AgentCursorView.color.cgColor
        glow.lineWidth = 2
        glow.opacity = 0
        glow.actions = ["path": NSNull()]
        layer?.addSublayer(glow)
        skim.backgroundColor = NSColor.systemYellow.cgColor
        skim.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        skim.isHidden = true
        layer?.addSublayer(skim)
        registerForDraggedTypes([.fileURL])
        visuals.onUpdate = { [weak self] in self?.needsDisplay = true }
        NotificationCenter.default.addObserver(self, selector: #selector(recheckMedia), name: NSApplication.didBecomeActiveNotification, object: nil)
        recheckMedia()
        observeProject()
        observePlayhead()
        observeAgent()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Timeline")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: State

    /// The project as it will be when the current drag ends. Built on the live project, so other edits are never lost.
    private var shown: Project {
        guard let change else { return editor.project }
        var project = editor.project
        change(&project)
        project.settle(from: editor.project)
        return project
    }

    private func layout(_ project: Project) -> TimelineLayout {
        TimelineLayout(project: project, zoom: editor.zoom, offset: offset, size: bounds.size)
    }

    private func observeProject() {
        withObservationTracking {
            _ = (editor.project, editor.selection, editor.zoom)
        } onChange: { [weak self] in
            Task { @MainActor in self?.projectChanged() }
        }
    }

    private func projectChanged() {
        observeProject()
        if editor.zoom != lastZoom {
            // Keep the pointer still, or the playhead, or the middle.
            let old = TimelineLayout(project: editor.project, zoom: lastZoom, offset: offset, size: bounds.size)
            let head = old.x(editor.preview.frame)
            let anchor = zoomAnchor ?? (head >= TimelineLayout.header && head <= bounds.width ? head : (TimelineLayout.header + bounds.width) / 2)
            let origin = TimelineLayout.header + TimelineLayout.lead
            offset.x = (anchor - origin + offset.x) / lastZoom * editor.zoom - (anchor - origin)
            lastZoom = editor.zoom
        }
        zoomAnchor = nil
        if editor.project.media != checkedMedia { recheckMedia() }
        if let id = drag?.clip { if editor.project.clip(id) == nil { cancelDrag() } else if dragging { updateDrag() } }
        refresh()
    }

    private func observeAgent() {
        withObservationTracking {
            _ = editor.agent.touched
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observeAgent()
                self?.highlight()
            }
        }
    }

    /// Outlines the clips the agent just changed, for a second.
    private func highlight() {
        placeGlow()
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.77, 1]
        fade.duration = 1.3
        glow.add(fade, forKey: "fade")
    }

    private func placeGlow() {
        let l = layout(editor.project), path = CGMutablePath()
        let room = CGRect(x: TimelineLayout.header, y: TimelineLayout.ruler, width: bounds.width - TimelineLayout.header, height: bounds.height - TimelineLayout.ruler)
        for at in editor.agent.touched.clips.compactMap(editor.project.locate) {
            let r = l.rect(editor.project.tracks[at.track].clips[at.clip], track: at.track).intersection(room).insetBy(dx: 1, dy: 1)
            if r.width > 0, r.height > 0 { path.addRoundedRect(in: r, cornerWidth: min(3, r.width / 2), cornerHeight: min(3, r.height / 2)) }
        }
        glow.path = path
    }

    func place(_ target: AgentTarget) -> (point: CGPoint, off: Int?)? { layout(editor.project).place(target) }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { cancelDrag() }
    }

    private func observePlayhead() {
        withObservationTracking {
            _ = editor.preview.frame
        } onChange: { [weak self] in
            Task { @MainActor in self?.playheadMoved() }
        }
    }

    private func playheadMoved() {
        observePlayhead()
        if editor.preview.isPlaying, drag == nil {
            let x = layout(editor.project).x(editor.preview.frame)
            if x > bounds.width - 20 || x < TimelineLayout.header {
                offset.x += x - TimelineLayout.header - TimelineLayout.lead
                return refresh()
            }
        }
        placePlayhead()
    }

    private func refresh() {
        let l = layout(editor.project)
        offset.x = min(max(0, offset.x), scrollWidth - (bounds.width - TimelineLayout.header))
        offset.y = min(max(0, offset.y), max(0, l.contentHeight - (bounds.height - TimelineLayout.ruler)))
        placePlayhead()
        placeGlow()
        needsDisplay = true
        moved()
    }

    /// Width that can be scrolled over: the project plus half a view of free space.
    private var scrollWidth: CGFloat {
        let view = bounds.width - TimelineLayout.header
        return max(view, TimelineLayout.lead + CGFloat(Double(editor.project.duration) * editor.zoom) + view / 2)
    }

    private func placePlayhead() {
        let x = layout(editor.project).x(editor.preview.frame)
        playhead.isHidden = x < TimelineLayout.header
        playhead.position = CGPoint(x: x, y: 0)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        let path = CGMutablePath()
        path.addRoundedRect(in: CGRect(x: -5, y: 6, width: 10, height: 14), cornerWidth: 3, cornerHeight: 3)
        path.addRect(CGRect(x: -0.5, y: 18, width: 1, height: max(0, size.height - 18)))
        playhead.path = path
        refresh()
    }

    @objc private func recheckMedia() {
        let media = editor.project.media
        checkedMedia = media
        visuals.retry()
        // Off the main thread: a sleeping external drive can take seconds to answer.
        Task {
            let gone = await Task.detached { Set(media.filter { !FileManager.default.fileExists(atPath: $0.url.path) }.map(\.id)) }.value
            missing = gone
            needsDisplay = true
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        look(at: nil)
        downAt = convert(event.locationInWindow, from: nil)
        pointer = downAt
        dragging = false
        let l = layout(editor.project)
        if let bar = scrollbar, bar.insetBy(dx: 0, dy: -4).contains(downAt) {
            drag = .scrollbar(grab: downAt.x - bar.minX)
            return
        }
        click = nil
        switch l.hit(downAt, selected: editor.selection) {
        case .marker(let id):
            guard let marker = editor.project.markers.first(where: { $0.id == id }) else { return }
            if event.clickCount == 2 { nameMarker(marker, editor) } else { drag = .scrub; editor.preview.seek(marker.frame) }
        case .ruler:
            drag = .scrub
            editor.preview.seek(l.frame(downAt.x))
        case .empty:
            let adding = event.modifierFlags.isDisjoint(with: [.shift, .command]) ? [] : editor.selection
            drag = .marquee(adding: adding)
            editor.selection = adding
            editor.preview.seek(l.frame(downAt.x))
        case .toggle(let t, let toggle): flip(toggle, track: editor.project.tracks[t].id)
        case .header: break
        case .fade(let id, let edge): drag = .fade(id, edge)
        case .key(let id, let row, let frame):
            drag = .key(id, row, from: frame)
            click = { [editor] in if let clip = editor.project.clip(id) { editor.preview.seek(clip.start + frame) } }
        case .clip(let id, let edge):
            if !event.modifierFlags.isDisjoint(with: [.shift, .command]) {
                let toggle = { [editor] in _ = editor.selection.formSymmetricDifference([id]) }
                guard event.modifierFlags.contains(.command), let left = rollable(id, edge) else { return toggle() }
                click = toggle
                drag = .roll(left, from: l.frame(downAt.x))
                return
            }
            // A click on one of several selected clips picks it, a drag moves all of them.
            if editor.selection.contains(id), editor.selection.count > 1 { click = { [editor] in editor.selection = [id] } } else { editor.selection = [id] }
            guard let at = editor.project.locate(id), !editor.project.tracks[at.track].locked, let clip = editor.project.clip(id) else { return }
            let frame = l.frame(downAt.x)
            if event.modifierFlags.contains(.option), edge == nil {
                drag = .slip(id)
                return
            }
            drag = edge.map { .trim(id, $0, from: frame) } ?? .move(id, grab: frame - clip.start)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        switch drag {
        case .scrub: editor.preview.seek(layout(editor.project).frame(max(pointer.x, TimelineLayout.header)))
        case .scrollbar(let grab):
            let view = bounds.width - TimelineLayout.header
            offset.x = (pointer.x - grab - TimelineLayout.header) / view * scrollWidth
            refresh()
        case .move, .trim, .roll, .slip, .fade, .key, .marquee:
            dragging = dragging || hypot(pointer.x - downAt.x, pointer.y - downAt.y) > 3
            if dragging {
                updateDrag()
                needsDisplay = true
                scrollAtEdge()
            }
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let change = dragging ? change : nil, click = dragging ? nil : click
        cancelDrag()
        if let change { editor.edit { change(&$0) } }
        click?()
    }

    /// Scrolls while a drag is held at an edge of the view.
    private func scrollAtEdge() {
        func push(_ p: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { p > high - 24 ? min(p - high + 24, 40) / 2 : p < low + 24 ? max(p - low - 24, -40) / 2 : 0 }
        guard edgeScroll == nil, push(pointer.x, TimelineLayout.header, bounds.width) != 0 || push(pointer.y, TimelineLayout.ruler, bounds.height) != 0 else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.dragging else { return timer.invalidate() }
                let step = CGPoint(x: push(self.pointer.x, TimelineLayout.header, self.bounds.width), y: push(self.pointer.y, TimelineLayout.ruler, self.bounds.height))
                if step == .zero { return self.stopEdgeScroll() }
                self.scroll(by: step)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        edgeScroll = timer
    }

    private func stopEdgeScroll() {
        edgeScroll?.invalidate()
        edgeScroll = nil
    }

    /// The left clip of the cut at this edge, when both sides can be rolled.
    private func rollable(_ id: UUID, _ edge: Edge?) -> UUID? {
        let p = editor.project
        guard let edge, let at = p.locate(id), !p.tracks[at.track].locked else { return nil }
        if edge == .trailing { return p.neighbour(after: id).map { _ in id } }
        return p.tracks[at.track].clips.first { p.neighbour(after: $0.id)?.id == id }?.id
    }

    private func cancelDrag() {
        drag = nil
        dragging = false
        change = nil
        click = nil
        snapLine = nil
        ghosts = []
        badge = nil
        stopEdgeScroll()
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, drag != nil { cancelDrag() } else { super.keyDown(with: event) }
    }

    private func snapPoints(without ids: Set<UUID> = []) -> Set<Int> {
        Set(editor.project.tracks.flatMap(\.clips).filter { !ids.contains($0.id) }.flatMap { [$0.start, $0.end] } + editor.project.markers.map(\.frame) + [0, editor.preview.frame])
    }

    /// Turns the pointer position into a change of the current project.
    private func updateDrag() {
        let project = editor.project, l = layout(project)
        let frame = l.frame(pointer.x)
        snapLine = nil
        switch drag {
        case .move(let id, let grab):
            guard let at = project.locate(id), let clip = project.clip(id) else { return cancelDrag() }
            let target = l.dropTarget(y: pointer.y, kind: project.tracks[at.track].kind, moving: id)
            var start = max(0, frame - grab)
            let along = editor.selection.filter { id in project.locate(id).map { !project.tracks[$0.track].locked } ?? false }.union([id]), clips = along.compactMap(project.clip)
            if project.magnet, target.track == project.tracks[project.mainIndex].id {
                // On the packed track only the order counts, and the pointer shows it better than the clip's edge.
                start = frame
            } else if editor.snapping {
                let snap = TimelineLayout.snap(clips.flatMap { [$0.start, $0.end] }.map { $0 + start - clip.start }, to: snapPoints(without: along), zoom: editor.zoom)
                start += snap.shift
                snapLine = snap.line
            }
            ghosts = clips.map { l.rect($0, track: project.locate($0.id)!.track).offsetBy(dx: pointer.x - downAt.x, dy: $0.id == id ? pointer.y - downAt.y : 0) }
            change = { $0.move(along, lead: id, to: target.track, start: start, newTrackAt: target.newTrackAt) }
        case .trim(let id, let edge, let from):
            guard let at = project.locate(id), let clip = project.clip(id) else { return cancelDrag() }
            var delta = frame - from
            let packed = project.magnet && project.tracks[at.track].isMain
            if editor.snapping, !(packed && edge == .leading) {
                let snap = TimelineLayout.snap([(edge == .leading ? clip.start : clip.end) + delta], to: snapPoints(without: [id]), zoom: editor.zoom)
                delta += snap.shift
                snapLine = snap.line
            }
            change = { $0.trim(id, edge, by: delta) }
        case .roll(let id, let from):
            guard let clip = project.clip(id), let next = project.neighbour(after: id) else { return cancelDrag() }
            var delta = frame - from
            if editor.snapping {
                let snap = TimelineLayout.snap([clip.end + delta], to: snapPoints(without: [id, next.id]), zoom: editor.zoom)
                delta += snap.shift
                snapLine = snap.line
            }
            change = { $0.roll(id, by: delta) }
            badge = "Roll " + signed((shown.clip(id)?.duration ?? 0) - clip.duration)
        case .slip(let id):
            guard let clip = project.clip(id) else { return cancelDrag() }
            // Without `frame`, which stops at zero.
            let delta = Int((Double(pointer.x - downAt.x) / editor.zoom).rounded())
            change = { $0.slip(id, by: delta) }
            badge = "Slip " + signed((shown.clip(id)?.sourceIn ?? 0) - clip.sourceIn)
        case .fade(let id, let edge):
            guard let clip = project.clip(id) else { return cancelDrag() }
            let length = edge == .leading ? frame - clip.start : clip.end - frame
            // The handle rests 12 points in, so a small pull back means no fade.
            let fade = Double(length) * editor.zoom < 12 ? 0 : length
            change = { $0.setFade(id, edge, fade) }
            let now = shown.clip(id).map { edge == .leading ? $0.fadeIn : $0.fadeOut } ?? 0
            badge = String(format: "Fade %.1f s", project.rate.time(now).seconds)
        case .key(let id, let row, let from):
            guard let clip = project.clip(id), clip.keyFrames(row, project.rate).contains(from) else { return cancelDrag() }
            var to = frame
            if editor.snapping {
                let snap = TimelineLayout.snap([to], to: snapPoints(), zoom: editor.zoom)
                to += snap.shift
                snapLine = snap.line
            }
            change = { p in let rate = p.rate; p.update(id) { $0.moveKey(row, from: from, to: to - $0.start, rate) } }
            badge = timecode(min(max(to, clip.start), clip.end - 1), project.rate)
        case .marquee(let adding):
            editor.selection = adding.union(l.clips(in: marquee))
        default: break
        }
    }

    private func signed(_ frames: Int) -> String { (frames > 0 ? "+" : "") + "\(frames) f" }

    private var marquee: CGRect { CGRect(x: min(downAt.x, pointer.x), y: min(downAt.y, pointer.y), width: abs(pointer.x - downAt.x), height: abs(pointer.y - downAt.y)) }

    private func flip(_ toggle: TimelineLayout.Toggle, track: UUID) {
        editor.updateTrack(track) {
            switch toggle {
            case .lock: $0.locked.toggle()
            case .hide: $0.hidden.toggle()
            case .mute: $0.muted.toggle()
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        point(at: p, event.modifierFlags)
        look(at: editor.skimming && !editor.preview.isPlaying && bounds.contains(p) && p.x >= TimelineLayout.header ? p.x : nil)
    }

    override func mouseExited(with event: NSEvent) { look(at: nil) }

    /// Shows the frame under the pointer in the player, or the playhead's again.
    private func look(at x: CGFloat?) {
        let frame = x.map { layout(editor.project).frame($0) }.flatMap { $0 < editor.project.duration ? $0 : nil }
        editor.preview.peek(frame)
        skim.isHidden = frame == nil
        if let x { skim.frame = CGRect(x: x, y: 0, width: 1, height: bounds.height) }
    }

    override func flagsChanged(with event: NSEvent) {
        if let window, drag == nil { point(at: convert(window.mouseLocationOutsideOfEventStream, from: nil), event.modifierFlags) }
        super.flagsChanged(with: event)
    }

    private static func cursor(_ symbol: String) -> NSCursor {
        let style = NSImage.SymbolConfiguration(pointSize: 18, weight: .bold).applying(.init(paletteColors: [.white]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(style) else { return .resizeLeftRight }
        let shadowed = NSImage(size: NSSize(width: image.size.width + 6, height: image.size.height + 6), flipped: false) { box in
            let shadow = NSShadow()
            (shadow.shadowColor, shadow.shadowBlurRadius) = (.black, 3)
            shadow.set()
            image.draw(in: box.insetBy(dx: 3, dy: 3))
            return true
        }
        return NSCursor(image: shadowed, hotSpot: NSPoint(x: shadowed.size.width / 2, y: shadowed.size.height / 2))
    }
    private static let rollCursor = cursor("arrowtriangle.left.and.line.vertical.and.arrowtriangle.right")
    private static let slipCursor = cursor("rectangle.and.arrow.up.right.and.arrow.down.left")

    private func point(at p: CGPoint, _ flags: NSEvent.ModifierFlags) {
        guard bounds.contains(p) else { return }
        let cursor: NSCursor = switch layout(editor.project).hit(p, selected: editor.selection) {
        case .clip(let id, .some(let edge)): flags.contains(.command) && rollable(id, edge) != nil ? Self.rollCursor : .resizeLeftRight
        case .clip(_, nil) where flags.contains(.option): Self.slipCursor
        case .fade, .key, .marker: .pointingHand
        default: .arrow
        }
        cursor.set()
    }

    // MARK: Scroll and zoom

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            return zoom(by: exp(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)), event)
        }
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        scroll(by: CGPoint(x: -event.scrollingDeltaX * step, y: -event.scrollingDeltaY * step))
    }

    private func scroll(by step: CGPoint) {
        let old = offset
        offset = CGPoint(x: old.x + step.x, y: old.y + step.y)
        refresh()
        // The place where a drag began moves along with the content.
        downAt = CGPoint(x: downAt.x - offset.x + old.x, y: downAt.y - offset.y + old.y)
        if dragging { updateDrag() }
    }

    override func magnify(with event: NSEvent) { zoom(by: 1 + event.magnification, event) }

    private func zoom(by factor: Double, _ event: NSEvent) {
        zoomAnchor = max(convert(event.locationInWindow, from: nil).x, TimelineLayout.header)
        editor.zoom = min(max(editor.zoom * factor, TimelineView.zoomRange.lowerBound), TimelineView.zoomRange.upperBound)
    }

    private var scrollbar: CGRect? {
        let view = bounds.width - TimelineLayout.header, total = scrollWidth
        guard total > view + 1 else { return nil }
        return CGRect(x: TimelineLayout.header + offset.x / total * view, y: bounds.height - 9, width: max(24, view * view / total), height: 5)
    }

    // MARK: Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let l = layout(editor.project), p = convert(event.locationInWindow, from: nil), hit = l.hit(p)
        if case .key(let id, let row, let frame) = l.hit(p, selected: editor.selection) {
            return menu([("Delete Keyframe", true, { [editor] in editor.removeKey(id, row, at: frame) })])
        }
        if case .marker(let id) = hit, let marker = editor.project.markers.first(where: { $0.id == id }) {
            return menu([("Name…", true, { [editor] in nameMarker(marker, editor) }), ("Delete Marker", true, { [editor] in editor.remove(marker: id) })])
        }
        guard case .clip(let id, _) = hit else {
            return hit == .empty ? menu([("Paste", editor.copied != nil, editor.paste), ("Select All to the Right", true, editor.selectToTheRight)]) : nil
        }
        if !editor.selection.contains(id) { editor.selection = [id] }
        let frame = editor.preview.frame, free = editor.free, open = !free.isEmpty
        let cuts = free.contains { $0.start < frame && frame < $0.end }
        if let media = editor.project.clip(id)?.mediaID, missing.contains(media) {
            return menu([("Find Files…", true, { [editor] in Task { await Relinker.run(editor) } }), ("Delete", open, editor.deleteSelection)])
        }
        let result = menu([
            ("Split", cuts, editor.split), ("Delete", open, editor.deleteSelection),
            ("Delete left", cuts, { [editor] in editor.splitAndDelete(.leading) }), ("Delete right", cuts, { [editor] in editor.splitAndDelete(.trailing) }), nil,
            ("Cut", open, editor.cutSelection), ("Copy", true, editor.copySelection), ("Duplicate", true, editor.duplicate), ("Paste Attributes", open && editor.copied != nil, {}), nil,
            ("Freeze Frame", editor.freezable != nil, editor.freeze), ("Reverse", free.contains { editor.project.reversal(of: $0) != nil }, { [editor] in Reverser.shared.start(editor) }),
            ("Crop…", editor.croppable != nil, { [editor] in editor.cropping = editor.croppable?.id }), ("Split Screen", editor.project.sharers(editor.selection) != nil, editor.splitScreen), nil,
            ("Detach Audio", editor.project.canDetach(editor.selection), editor.detachSound), ("Reattach Audio", editor.project.canAttach(editor.selection), editor.attachSound), nil,
            ("Select All to the Right", true, editor.selectToTheRight),
        ])
        result.item(withTitle: "Paste Attributes")?.submenu = menu([("All", true, { [editor] in editor.pasteAttributes(.all) }), nil]
            + Attributes.named.map { item in (item.name, true, { [editor] in editor.pasteAttributes(item.value) }) })
        return result
    }

    private final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func perform() { run() }
    }

    /// nil makes a separator.
    private func menu(_ items: [(title: String, enabled: Bool, run: () -> Void)?]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in items {
            guard let entry else { menu.addItem(.separator()); continue }
            let item = menu.addItem(withTitle: entry.title, action: #selector(Action.perform as (Action) -> () -> Void), keyEquivalent: ""), action = Action(entry.run)
            item.target = action
            // The menu item does not keep its target alive.
            item.representedObject = action
            item.isEnabled = entry.enabled
        }
        return menu
    }

    // MARK: File drops

    private func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func dropPlace(_ info: NSDraggingInfo, _ url: URL) -> (start: Int, target: (track: UUID?, newTrackAt: Int?), kind: TrackKind) {
        let project = editor.project, l = layout(project), p = convert(info.draggingLocation, from: nil)
        let kind: TrackKind = UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true ? .audio : .video
        let target = l.dropTarget(y: p.y, kind: kind)
        var start = l.frame(max(p.x, TimelineLayout.header + TimelineLayout.lead))
        snapLine = nil
        if editor.snapping, !(project.magnet && target.track == project.tracks[project.mainIndex].id) {
            let snap = TimelineLayout.snap([start], to: snapPoints(), zoom: editor.zoom)
            start += snap.shift
            snapLine = snap.line
        }
        return (start, target, kind)
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { draggingUpdated(info) }

    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let url = files(info).first else { return [] }
        let place = dropPlace(info, url), l = layout(editor.project)
        let frames = editor.project.media.first { $0.url == url }.map { $0.kind == .image ? editor.project.rate.nominal * 5 : editor.project.frames($0) } ?? editor.project.rate.nominal * 5
        let t = editor.project.tracks.firstIndex { $0.id == place.target.track }
        let height: CGFloat = t.map { l.trackRect($0).height } ?? (place.kind == .audio ? 46 : 60)
        let y = t.map { l.tops[$0] } ?? convert(info.draggingLocation, from: nil).y - height / 2
        ghosts = [CGRect(x: l.x(place.start), y: y, width: max(8, CGFloat(Double(frames) * editor.zoom)), height: height)]
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ info: NSDraggingInfo?) { cancelDrag() }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let urls = files(info)
        guard let first = urls.first else { return false }
        let place = dropPlace(info, first)
        cancelDrag()
        Task {
            var (track, newTrackAt) = place.target, start = place.start
            for media in await editor.importFiles(urls) {
                editor.add(media, on: track, at: start, newTrackAt: newTrackAt)
                // The next file goes right after this one, on the track it ended up on.
                guard let id = editor.selection.first, let at = editor.project.locate(id) else { continue }
                track = editor.project.tracks[at.track].id
                start = editor.project.tracks[at.track].clips[at.clip].end
                newTrackAt = nil
            }
        }
        return true
    }

    // MARK: Drawing

    private enum Paint {
        static func hex(_ v: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        static let back = hex(0x1B1B1D), band = hex(0x222225), main = hex(0x29292D), line = hex(0x343438), dim = hex(0x8A8A90)
        static let adjustment = hex(0x5A3D86), video = hex(0x0F5257), videoWave = hex(0x2E8C91), text = hex(0x9A4B3A), audio = hex(0x1D4478), audioWave = hex(0x5B95DA)
        static let missing = hex(0x8E2430), accent = hex(0x00C1CD)
        static let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white]
        static let marker: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: accent]
        static let ruler: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: dim]
    }

    private static var symbols: [String: NSImage] = [:]
    private static func symbol(_ name: String, _ color: NSColor) -> NSImage? {
        let key = "\(name)\(color.hash)"
        if let image = symbols[key] { return image }
        let style = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular).applying(.init(paletteColors: [color]))
        symbols[key] = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(style)
        return symbols[key]
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let project = shown, l = layout(project)
        Paint.back.setFill()
        bounds.fill()

        context.saveGState()
        context.clip(to: CGRect(x: TimelineLayout.header, y: TimelineLayout.ruler, width: bounds.width, height: bounds.height))
        for t in project.tracks.indices {
            let band = l.trackRect(t)
            guard band.maxY > TimelineLayout.ruler, band.minY < bounds.height else { continue }
            (project.tracks[t].isMain ? Paint.main : Paint.band).setFill()
            band.fill()
            context.saveGState()
            if project.tracks[t].hidden || (project.tracks[t].kind == .audio && project.tracks[t].muted) { context.setAlpha(0.4) }
            for clip in project.tracks[t].clips {
                let r = l.rect(clip, track: t)
                if r.maxX > TimelineLayout.header, r.minX < bounds.width { draw(clip, in: r, track: t, l, context) }
            }
            for (c, clip) in project.tracks[t].clips.enumerated() where clip.transition != nil {
                guard let blend = project.tracks[t].blend(into: c, project.rate) else { continue }
                let from = l.x(clip.start - blend.before), to = max(from + 14, l.x(clip.start + blend.after))
                guard to > TimelineLayout.header, from < bounds.width else { continue }
                let box = CGRect(x: from, y: band.midY - 9, width: to - from, height: 18)
                NSColor.white.withAlphaComponent(0.85).setFill()
                NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
                if let icon = Self.symbol("rectangle.2.swap", .black) { icon.draw(in: CGRect(x: box.midX - 6, y: box.midY - 5, width: 12, height: 10), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
            }
            context.restoreGState()
        }
        for ghost in ghosts {
            NSColor.white.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: ghost, xRadius: 4, yRadius: 4).fill()
        }
        if let snapLine {
            Paint.accent.setFill()
            CGRect(x: l.x(snapLine) - 0.5, y: TimelineLayout.ruler, width: 1, height: bounds.height).fill()
        }
        if case .marquee = drag, dragging {
            Paint.accent.withAlphaComponent(0.15).setFill()
            Paint.accent.setStroke()
            let box = NSBezierPath(rect: marquee)
            box.fill()
            box.stroke()
        }
        if let badge {
            let text = " \(badge) " as NSString, size = text.size(withAttributes: Paint.label)
            let box = CGRect(x: min(pointer.x + 14, bounds.width - size.width - 4), y: max(pointer.y - 26, TimelineLayout.ruler + 2), width: size.width, height: size.height + 4)
            NSColor.black.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            text.draw(at: CGPoint(x: box.minX, y: box.minY + 2), withAttributes: Paint.label)
        }
        context.restoreGState()

        drawRuler(l)
        drawHeaders(project, l)
        if let scrollbar {
            NSColor.white.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: scrollbar, xRadius: 2.5, yRadius: 2.5).fill()
        }
    }

    private func draw(_ clip: Clip, in full: CGRect, track t: Int, _ l: TimelineLayout, _ context: CGContext) {
        // One point of air between neighbours, except on slivers that would vanish.
        let r = CGRect(x: full.minX, y: full.minY, width: max(1, full.width - (full.width > 3 ? 1 : 0)), height: full.height)
        let media = l.project.media(clip.mediaID), selected = editor.selection.contains(clip.id)
        let gone = clip.text == nil && !clip.adjustment && (media == nil || missing.contains(media!.id))
        let shape = CGPath(roundedRect: r, cornerWidth: min(4, r.width / 4), cornerHeight: 4, transform: nil)
        context.saveGState()
        context.addPath(shape)
        context.clip()
        let color = gone ? Paint.missing : clip.text != nil ? Paint.text : clip.adjustment ? Paint.adjustment : l.project.trackKind(for: clip) == .audio ? Paint.audio : Paint.video
        color.setFill()
        r.fill()
        let seen = r.intersection(CGRect(x: TimelineLayout.header, y: r.minY, width: bounds.width - TimelineLayout.header, height: r.height))
        if !gone, let media {
            if media.kind == .audio || clip.audioOnly {
                drawWave(clip, media, in: CGRect(x: r.minX, y: r.minY + 17, width: r.width, height: r.height - 19), seen, Paint.audioWave, context)
            } else {
                let sounds = media.hasAudio && !clip.frozen, wave: CGFloat = sounds ? 14 : 3
                drawThumbnails(clip, media, in: CGRect(x: r.minX, y: r.minY + 17, width: r.width, height: r.height - 17 - wave), seen)
                if sounds {
                    drawWave(clip, media, in: CGRect(x: r.minX, y: r.maxY - wave + 1, width: r.width, height: wave - 2), seen, Paint.videoWave, context)
                }
            }
        }
        // What a fade takes away is darkened.
        let shade = CGMutablePath()
        for (edge, frames) in [(r.minX, clip.fadeIn), (r.maxX, -clip.fadeOut)] where frames != 0 {
            shade.addLines(between: [CGPoint(x: edge, y: r.maxY), CGPoint(x: edge, y: r.minY), CGPoint(x: edge + CGFloat(Double(frames) * editor.zoom), y: r.minY)])
            shade.closeSubpath()
        }
        context.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        context.addPath(shade)
        context.fillPath()
        for row in KeyRow.allCases { for frame in clip.keyFrames(row, l.project.rate) {
            let p = l.keyPoint(clip, track: t, row, frame), (x, y) = (p.x, p.y), diamond = CGMutablePath()
            diamond.addLines(between: [CGPoint(x: x - 5, y: y), CGPoint(x: x, y: y - 5), CGPoint(x: x + 5, y: y), CGPoint(x: x, y: y + 5)])
            diamond.closeSubpath()
            context.addPath(diamond)
            context.setFillColor((row == .place ? NSColor.white : .systemOrange).cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.drawPath(using: .fillStroke)
        } }
        // The name stays readable while the clip's start is scrolled out of view.
        if seen.width > 20 {
            let name = gone ? "Media not found" : clip.text?.string.replacingOccurrences(of: "\n", with: " ") ?? (clip.adjustment ? "Adjustment" : clip.frozen ? "Freeze  " + (media?.name ?? "") : media?.name ?? "")
            let text = clip.text != nil ? "T  " + name : seen.width > 150 && !gone ? name + "   " + timecode(clip.duration, editor.project.rate) : name
            let y = clip.text != nil ? r.midY - 7 : r.minY + 2
            // Room for the fade dot of a selected clip.
            let inset: CGFloat = selected && l.fadeHandle(clip, track: t, .leading) != nil ? 20 : 5
            (text as NSString).draw(with: CGRect(x: seen.minX + inset, y: y, width: seen.width - inset - (inset > 5 ? inset : 3), height: 14),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: Paint.label)
        }
        context.restoreGState()
        if selected {
            NSColor.white.setStroke()
            let border = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
            border.lineWidth = 2
            border.stroke()
            for edge in [Edge.leading, .trailing] {
                guard let dot = l.fadeHandle(clip, track: t, edge) else { continue }
                let circle = NSBezierPath(ovalIn: CGRect(x: dot.x - 4, y: dot.y - 4, width: 8, height: 8))
                NSColor.white.setFill()
                circle.fill()
                NSColor.black.setStroke()
                circle.stroke()
            }
        }
    }

    private func drawThumbnails(_ clip: Clip, _ media: Media, in r: CGRect, _ seen: CGRect) {
        guard media.height > 0, seen.width > 4 else { return }
        let width = min(max(r.height * media.width / media.height, 12), 240)
        let seconds = clip.frozen ? 0 : Double(width) / editor.zoom * clip.speed / editor.project.rate.fps
        // Power of two steps, so nearby zoom levels share thumbnails.
        let step = max(1, Int(pow(2, ceil(log2(max(seconds, 1))))))
        var i = Int((seen.minX - r.minX) / width)
        while r.minX + CGFloat(i) * width < seen.maxX {
            let x = r.minX + CGFloat(i) * width
            let source = Double(clip.sourceIn) / editor.project.rate.fps + Double(i) * seconds
            visuals.thumbnail(media, second: Int(source) / step * step)?
                .draw(in: CGRect(x: x, y: r.minY, width: width, height: r.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            i += 1
        }
    }

    private func drawWave(_ clip: Clip, _ media: Media, in r: CGRect, _ seen: CGRect, _ color: NSColor, _ context: CGContext) {
        guard seen.width > 4, let peaks = visuals.waveform(media), !peaks.isEmpty else { return }
        let bar: CGFloat = 2, perPoint = clip.speed / editor.zoom / editor.project.rate.fps * Double(MediaVisuals.peakRate)
        let first = Double(clip.sourceIn) / editor.project.rate.fps * Double(MediaVisuals.peakRate)
        var bars: [CGRect] = []
        // Bars sit on a grid from the clip's start, so they do not shimmer while scrolling.
        var x = r.minX + ((seen.minX - r.minX) / bar).rounded(.down) * bar
        while x < seen.maxX {
            let from = Int(first + Double(x - r.minX) * perPoint), to = max(from + 1, Int(first + Double(x - r.minX + bar) * perPoint))
            guard from < peaks.count else { break }
            let top = min(1, CGFloat(peaks[from..<min(to, peaks.count)].max() ?? 0) / 255 * CGFloat(clip.volume))
            let h = max(1, top * r.height)
            bars.append(CGRect(x: x, y: r.maxY - h, width: bar - 0.8, height: h))
            x += bar
        }
        color.setFill()
        context.fill(bars)
    }

    private func drawRuler(_ l: TimelineLayout) {
        Paint.back.setFill()
        CGRect(x: 0, y: 0, width: bounds.width, height: TimelineLayout.ruler).fill()
        let step = TimelineLayout.labelStep(zoom: editor.zoom, rate: editor.project.rate), minor = TimelineLayout.minorStep(step)
        // The names of markers, which the time labels leave free.
        let names = l.project.markers.enumerated().compactMap { i, marker -> (text: NSString, room: CGRect)? in
            let x = l.x(marker.frame), end = i + 1 < l.project.markers.count ? l.x(l.project.markers[i + 1].frame) - 8 : bounds.width
            guard !marker.name.isEmpty, x >= TimelineLayout.header - 6, x < bounds.width else { return nil }
            let text = marker.name as NSString, width = min(text.size(withAttributes: Paint.marker).width + 4, end - x - 7)
            return width > 14 ? (text, CGRect(x: x + 7, y: 1, width: width, height: 14)) : nil
        }
        var frame = l.frame(TimelineLayout.header) / step * step
        Paint.line.setFill()
        while l.x(frame) < bounds.width {
            let x = l.x(frame), major = frame % step == 0
            if x >= TimelineLayout.header {
                (major ? Paint.dim : Paint.line).setFill()
                CGRect(x: x, y: 6, width: 1, height: major ? 11 : 4).fill()
                if major {
                    let label = TimelineLayout.label(frame, editor.project.rate) as NSString, end = x + 4 + label.size(withAttributes: Paint.ruler).width
                    if !names.contains(where: { $0.room.minX < end && x < $0.room.maxX }) { label.draw(at: CGPoint(x: x + 4, y: 5), withAttributes: Paint.ruler) }
                }
            }
            frame += minor
        }
        for marker in l.project.markers {
            let x = l.x(marker.frame)
            guard x >= TimelineLayout.header - 6, x < bounds.width else { continue }
            let flag = NSBezierPath()
            flag.move(to: CGPoint(x: x - 5, y: 1))
            for p in [CGPoint(x: x + 5, y: 1), CGPoint(x: x + 5, y: 9), CGPoint(x: x, y: 14), CGPoint(x: x - 5, y: 9)] { flag.line(to: p) }
            flag.close()
            Paint.accent.setFill()
            flag.fill()
        }
        for name in names {
            Paint.back.setFill()
            name.room.fill()
            name.text.draw(with: name.room, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: Paint.marker)
        }
    }

    private func drawHeaders(_ project: Project, _ l: TimelineLayout) {
        Paint.back.setFill()
        CGRect(x: 0, y: 0, width: TimelineLayout.header, height: bounds.height).fill()
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        CGRect(x: 0, y: TimelineLayout.ruler, width: TimelineLayout.header, height: bounds.height).clip()
        for (t, track) in project.tracks.enumerated() {
            let r = l.trackRect(t)
            guard r.maxY > TimelineLayout.ruler, r.minY < bounds.height else { continue }
            (track.isMain ? Paint.main : Paint.band).setFill()
            CGRect(x: 0, y: r.minY, width: TimelineLayout.header - 2, height: r.height).fill()
            let kind = switch track.kind { case .video: "play.rectangle"; case .audio: "music.note"; case .text: "textformat" }
            icon(kind, Paint.dim, at: CGPoint(x: 22, y: r.midY))
            for toggle in TimelineLayout.toggles(track.kind) {
                let (name, on) = switch toggle {
                case .lock: (track.locked ? "lock.fill" : "lock.open", track.locked)
                case .hide: (track.hidden ? "eye.slash" : "eye", track.hidden)
                case .mute: (track.muted ? "speaker.slash" : "speaker.wave.2", track.muted)
                }
                let box = l.toggleRect(toggle, track: t)
                icon(name, on ? Paint.accent : .white, at: CGPoint(x: box.midX, y: box.midY))
            }
        }
    }

    private func icon(_ name: String, _ color: NSColor, at p: CGPoint) {
        guard let image = Self.symbol(name, color) else { return }
        let s = image.size
        image.draw(in: CGRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    // MARK: Accessibility

    private final class Element: NSAccessibilityElement {
        var press: () -> Void = {}
        override func accessibilityPerformPress() -> Bool { press(); return true }
    }

    private func element(_ role: NSAccessibility.Role, _ label: String, _ rect: CGRect, _ press: @escaping () -> Void) -> Element {
        let e = Element()
        e.setAccessibilityRole(role)
        e.setAccessibilityLabel(label)
        e.setAccessibilityParent(self)
        if let window { e.setAccessibilityFrame(window.convertToScreen(convert(rect, to: nil))) }
        e.press = press
        return e
    }

    override func accessibilityChildren() -> [Any]? {
        let project = editor.project, l = layout(project)
        let markers = project.markers.map { marker in
            element(.button, "Marker \(marker.name), \(timecode(marker.frame, project.rate))", CGRect(x: l.x(marker.frame) - 6, y: 0, width: 12, height: 14)) { [weak self] in
                self?.editor.preview.seek(marker.frame)
            }
        }
        return markers + project.tracks.enumerated().flatMap { t, track -> [Element] in
            let title = track.isMain ? "Main track" : "\(track.kind.rawValue.capitalized) track \(t + 1)"
            let toggles = TimelineLayout.toggles(track.kind).map { toggle in
                let (name, on) = switch toggle { case .lock: ("Lock", track.locked); case .hide: ("Hide", track.hidden); case .mute: ("Mute", track.muted) }
                let e = element(.checkBox, "\(name) \(title)", l.toggleRect(toggle, track: t)) { [weak self] in self?.flip(toggle, track: track.id) }
                e.setAccessibilityValue(on ? 1 : 0)
                return e
            }
            let clips = track.clips.map { clip in
                let name = clip.text?.string ?? project.media(clip.mediaID)?.name ?? "Media not found"
                let e = element(.button, "\(name), \(title), starts \(timecode(clip.start, editor.project.rate)), lasts \(timecode(clip.duration, editor.project.rate))",
                                l.rect(clip, track: t)) { [weak self] in self?.editor.selection = [clip.id] }
                e.setAccessibilitySelected(editor.selection.contains(clip.id))
                return e
            }
            return toggles + clips
        }
    }
}
