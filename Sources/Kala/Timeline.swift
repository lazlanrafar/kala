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
    static let ruler: CGFloat = 26, header: CGFloat = 180, lead: CGFloat = 12, gap: CGFloat = 4, edge: CGFloat = 8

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
        /// The arrow that folds or opens all tracks of a kind.
        case fold(TrackKind)
    }

    let project: Project
    let zoom: Double
    let offset: CGPoint
    let size: CGSize
    let rows: TrackSize
    /// Kinds of tracks that share the row of their topmost track.
    let folded: Set<TrackKind>
    /// Track tops in view coordinates.
    let tops: [CGFloat]
    let contentHeight: CGFloat
    /// The top of the main track before scrolling. New tracks grow away from it, so it stays where the user is looking.
    let mainTop: CGFloat

    init(project: Project, zoom: Double, offset: CGPoint, size: CGSize, rows: TrackSize = .medium, folded: Set<TrackKind> = [], mainTop: CGFloat? = nil) {
        (self.project, self.zoom, self.offset, self.size, self.rows) = (project, zoom, offset, size, rows)
        let folded = folded.filter { kind in project.tracks.count { $0.kind == kind && !$0.isMain } > 1 }
        self.folded = folded
        /// The track whose row a folded track shares, or nil when it has its own.
        func host(_ t: Int) -> Int? {
            let track = project.tracks[t]
            return track.isMain || !folded.contains(track.kind) ? nil : project.tracks.firstIndex { $0.kind == track.kind && !$0.isMain }.flatMap { $0 == t ? nil : $0 }
        }
        let hosts = project.tracks.indices.map(host)
        // What a track adds to the height, with the gap after it.
        let steps = project.tracks.indices.map { t -> CGFloat in
            let track = project.tracks[t]
            return hosts[t] != nil ? 0 : (folded.contains(track.kind) && !track.isMain ? Self.fold : Self.height(track, rows)) + Self.gap
        }
        contentHeight = steps.reduce(Self.gap, +)
        let above = steps[..<project.mainIndex].reduce(0, +)
        self.mainTop = mainTop ?? Self.ruler + max(Self.gap, (size.height - Self.ruler - contentHeight) / 2) + above
        var y = self.mainTop - above - offset.y
        var tops: [CGFloat] = []
        for t in steps.indices {
            tops.append(hosts[t].map { tops[$0] } ?? y)
            y += steps[t]
        }
        self.tops = tops
    }

    /// The height of a row that several tracks share.
    static let fold: CGFloat = 26

    func isFolded(_ t: Int) -> Bool { !project.tracks[t].isMain && folded.contains(project.tracks[t].kind) }
    /// The tracks of a kind, without the main track.
    func group(_ kind: TrackKind) -> [Int] { project.tracks.indices.filter { project.tracks[$0].kind == kind && !project.tracks[$0].isMain } }
    /// Whether this track stands for its group: it carries the arrow, and the shared row when that is folded.
    func leads(_ t: Int) -> Bool {
        let group = group(project.tracks[t].kind)
        return group.count > 1 && group[0] == t
    }

    /// How far the tracks can be scrolled up and down, with some air to drop a clip on a new track.
    var reach: ClosedRange<CGFloat> {
        let top = tops[0] + offset.y, bottom = top + contentHeight - Self.gap * 2, air: CGFloat = 24
        guard top < Self.ruler + Self.gap || bottom > size.height - Self.gap else { return 0...0 }
        guard contentHeight > size.height - Self.ruler else { return min(0, top - Self.ruler - air)...max(0, bottom + air - size.height) }
        // With more tracks than fit there is never an empty half of the view.
        return top - Self.ruler - air...max(top - Self.ruler - air, bottom + air - size.height)
    }

    /// Where to scroll so that the main track is in view with room above it, when not all tracks fit.
    var home: CGFloat {
        guard contentHeight > size.height - Self.ruler else { return 0 }
        let main = tops[project.mainIndex] + offset.y, room = size.height - Self.ruler
        return min(max(main - Self.ruler - room * 0.5, reach.lowerBound), reach.upperBound)
    }

    /// Where the main track must be for all tracks to be in view, moved as little as possible. nil when it is fine, or when they do not fit.
    var settled: CGFloat? {
        let top = tops[0] + offset.y, bottom = top + contentHeight - Self.gap * 2
        guard contentHeight <= size.height - Self.ruler else { return nil }
        if top < Self.ruler + Self.gap { return mainTop + Self.ruler + Self.gap - top }
        return bottom > size.height - Self.gap ? mainTop - (bottom - size.height + Self.gap) : nil
    }

    static func height(_ track: Track, _ rows: TrackSize = .medium) -> CGFloat {
        let (main, video, text, audio): (CGFloat, CGFloat, CGFloat, CGFloat) = switch rows {
        case .compact: (46, 20, 20, 20)
        case .small: (46, 40, 22, 32)
        case .medium: (74, 60, 26, 46)
        case .large: (110, 90, 32, 72)
        }
        return switch track.kind { case .video: track.isMain ? main : video; case .text: text; case .audio: audio }
    }

    func height(_ t: Int) -> CGFloat { isFolded(t) ? Self.fold : Self.height(project.tracks[t], rows) }

    func x(_ frame: Int) -> CGFloat { Self.header + Self.lead + CGFloat(Double(frame) * zoom) - offset.x }
    func frame(_ x: CGFloat) -> Int { max(0, Int((Double(x - Self.header - Self.lead + offset.x) / zoom).rounded())) }

    func trackRect(_ t: Int) -> CGRect {
        CGRect(x: Self.header, y: tops[t], width: max(0, size.width - Self.header), height: height(t))
    }

    func rect(_ clip: Clip, track t: Int) -> CGRect {
        if isFolded(t) {
            // Every track keeps a line of its own in the shared row.
            let group = group(project.tracks[t].kind), step = (Self.fold - 4) / CGFloat(group.count), line = CGFloat(group.firstIndex(of: t) ?? 0)
            return CGRect(x: x(clip.start), y: tops[t] + 2 + line * step, width: CGFloat(Double(clip.duration) * zoom), height: max(1.5, step - 1))
        }
        return CGRect(x: x(clip.start), y: tops[t], width: CGFloat(Double(clip.duration) * zoom), height: height(t))
    }

    static func toggles(_ kind: TrackKind) -> [Toggle] {
        switch kind {
        case .video: [.lock, .hide, .mute]
        case .text: [.lock, .hide]
        case .audio: [.lock, .mute]
        }
    }

    func toggleRect(_ toggle: Toggle, track t: Int) -> CGRect {
        let column = CGFloat(Toggle.allCases.firstIndex(of: toggle)!), row = trackRect(t), height = min(24, row.height)
        return CGRect(x: Self.header - 76 + column * 24, y: row.midY - height / 2, width: 24, height: height)
    }

    func foldRect(_ t: Int) -> CGRect { CGRect(x: 0, y: trackRect(t).midY - min(24, height(t)) / 2, width: 20, height: min(24, height(t))) }
    func nameRect(_ t: Int) -> CGRect { CGRect(x: 38, y: trackRect(t).midY - 8, width: Self.header - 38 - (isFolded(t) ? 6 : 78), height: 16) }

    func track(at y: CGFloat) -> Int? {
        tops.indices.first { y >= tops[$0] - Self.gap / 2 && y < tops[$0] + height($0) + Self.gap / 2 }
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
        return CGPoint(x: r.minX + CGFloat(Double(frame) * zoom), y: r.height < 30 ? (row == .place ? r.maxY - 6 : r.minY + 6) : r.maxY - (row == .place ? 9 : 22))
    }

    /// `selected` clips show their fade handles, so only those can be hit. The same goes for keyframes, since a click on any other clip is meant for that clip.
    func hit(_ p: CGPoint, selected: Set<UUID> = []) -> Hit {
        if p.y < Self.ruler {
            if p.x < Self.header { return .header }
            return project.markers.min { abs(x($0.frame) - p.x) < abs(x($1.frame) - p.x) }.flatMap { abs(x($0.frame) - p.x) <= 6 ? .marker($0.id) : nil } ?? .ruler
        }
        guard let t = track(at: p.y) else { return p.x < Self.header ? .header : .empty }
        if p.x < Self.header {
            if leads(t), foldRect(t).contains(p) { return .fold(project.tracks[t].kind) }
            if isFolded(t) { return .header }
            let toggle = Self.toggles(project.tracks[t].kind).first { toggleRect($0, track: t).contains(p) }
            return toggle.map { .toggle(track: t, $0) } ?? .header
        }
        // The lines of a shared row are only to look at.
        if isFolded(t) { return .empty }
        guard let clip = project.tracks[t].clips.first(where: { rect($0, track: t).contains(p) }) else {
            // An edge without a neighbour can be taken from just outside too.
            if !project.tracks[t].locked, let near = project.tracks[t].clips.first(where: { rect($0, track: t).insetBy(dx: -4, dy: 0).contains(p) }) {
                return .clip(near.id, p.x < rect(near, track: t).midX ? .leading : .trailing)
            }
            return .empty
        }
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
        if project.tracks[t].locked || r.width < 12 { return .clip(clip.id, nil) }
        // A third at most, so there is always a middle to drag.
        let edge = min(Self.edge, r.width / 3)
        return .clip(clip.id, p.x < r.minX + edge ? .leading : p.x > r.maxX - edge ? .trailing : nil)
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
        Set(project.tracks.indices.filter { !isFolded($0) }.flatMap { t in project.tracks[t].clips.filter { rect($0, track: t).intersects(area) }.map(\.id) })
    }

    /// Moves `edges` onto the nearest point within 8 points on screen. A beat has to be nearer than any other point. `held` is the edge and point of the last time:
    /// it lets go only after 12, so a clip does not flicker at the border.
    static func snap(_ edges: [Int], to points: Set<Int>, beats: Set<Int> = [], zoom: Double, held: (edge: Int, point: Int)? = nil) -> (shift: Int, line: Int?) {
        if let held, edges.indices.contains(held.edge), case let away = abs(held.point - edges[held.edge]), Double(away) <= 12 / zoom,
           points.contains(held.point) || beats.contains(held.point) && !edges.contains(where: { edge in points.contains { abs($0 - edge) <= away } }) {
            return (held.point - edges[held.edge], held.point)
        }
        var best: (shift: Int, line: Int?) = (0, nil), distance = 8 / zoom
        for targets in [points, beats] { for edge in edges {
            for point in targets where Double(abs(point - edge)) <= distance {
                if best.line != nil, Double(abs(point - edge)) == distance { continue }
                distance = Double(abs(point - edge))
                best = (point - edge, point)
            }
        } }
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
    func zoomToFit() { canvas?.fit() }
    /// The selected clips in view.
    func zoomToSelection() { canvas?.fit(selection) }
    /// The zoom and place before the latest jump.
    func zoomBack() { canvas?.goBack() }
    /// Brings the playhead to the pointer, without a click.
    func playheadToPointer() { canvas?.seekToPointer() }
    /// Scrolls to clips, only when none of them can be seen.
    func reveal(_ ids: Set<UUID>) { canvas?.reveal(ids) }
}

// MARK: View

final class TimelineCanvas: NSView {
    private enum Drag {
        case scrub
        case scrollbar(grab: CGFloat)
        /// The scroll bar of the tracks.
        case rows(grab: CGFloat)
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
            case .scrub, .scrollbar, .rows, .marquee: nil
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
    private var change: ((inout Project) -> Void)? { didSet { drawn = nil } }
    /// The project as `change` makes it. Kept, since it is needed several times for one step of a drag.
    private var drawn: Project?
    private(set) var snapLine: Int?
    /// The edge and point that hold each other, until the pointer is 12 points away.
    private var latch: (edge: Int, point: Int)?
    /// N is down, so nothing snaps for now.
    private var loose = false
    /// The drag has gone beyond the reach of its starting point.
    private var left = false
    private(set) var line = StickyLine(.off)
    /// Where the pointer has the playhead, in points from the start of the timeline. Command moves it slower than the hand.
    private var scrubbed: CGFloat = 0
    private var scrubTime = 0.0
    private var scrubSpeed: CGFloat = 0
    /// The clips that hang on the pointer, with their places before the drag. A file or card from outside has only its size.
    private var lifted: [(clip: Clip?, track: Int, rect: CGRect)] = []
    /// The clips of the change that are not drawn as clips but as the places where they will land.
    private(set) var slots: Set<UUID> = []
    /// Option was down at the latest step of a move, so it makes copies.
    private var copying = false
    /// The clip whose file has no more frames at the edge that is pulled.
    private(set) var limit: (clip: UUID, edge: Edge)?
    /// The clip or cut a card of the library would go to.
    private var aim: UUID?
    /// How far clips still are from their new places, and when they started.
    private var slides: [UUID: (from: CGFloat, at: CFTimeInterval)] = [:]
    /// The main track on its way to a new height.
    private var rise: (from: CGFloat, at: CFTimeInterval)?
    private var mainTop: CGFloat?
    private var mover: CADisplayLink?
    /// The direction of the scroll gesture under way. A finger never moves in a perfectly straight line.
    private var axis: Axis?
    /// Whether the playhead could be seen at its last move. Playback turns the page only then, so it never takes the view away from the user.
    private var headSeen = true
    private var wasPlaying = false
    private var views: [(zoom: Double, x: CGFloat)] = []
    private var landing: CGFloat?
    private var openFile: URL?
    /// How far a roll, slip or fade has gone.
    private(set) var badge: String?
    /// What a click without a drag does to the selection.
    private var click: (() -> Void)?
    private var edgeScroll: Timer?
    private(set) var missing: Set<UUID> = []
    private var checkedMedia: [Media] = []
    private var lastZoom: Double
    private var zoomAnchor: CGFloat?
    private let playhead = CAShapeLayer()
    /// The playhead itself, on a line around it that the light theme needs over dark clips.
    private let needle = CAShapeLayer()
    let glow = CAShapeLayer()
    /// The line under the pointer while the preview axis is on.
    private let skim = CALayer()
    /// Called when clips may have moved on screen.
    var moved: () -> Void = {}

    init(editor: Editor) {
        self.editor = editor
        lastZoom = editor.zoom
        openFile = editor.file
        super.init(frame: .zero)
        editor.canvas = self
        wantsLayer = true
        clipsToBounds = true
        playhead.actions = ["position": NSNull(), "hidden": NSNull(), "path": NSNull()]
        playhead.zPosition = 1
        needle.actions = ["path": NSNull()]
        playhead.addSublayer(needle)
        layer?.addSublayer(playhead)
        glow.lineWidth = 2
        glow.opacity = 0
        glow.actions = ["path": NSNull()]
        layer?.addSublayer(glow)
        skim.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        skim.isHidden = true
        layer?.addSublayer(skim)
        dress()
        registerForDraggedTypes([.fileURL, LibraryCard.type])
        visuals.onUpdate = { [weak self] in self?.needsDisplay = true }
        NotificationCenter.default.addObserver(self, selector: #selector(recheckMedia), name: NSApplication.didBecomeActiveNotification, object: nil)
        recheckMedia()
        observeProject()
        observePlayhead()
        observeAgent()
        observeAgentPlace()
        userIsBusy = { [weak editor] in NSApp.isActive && Date.now.timeIntervalSince(editor?.usedAt ?? .distantPast) < 3 }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Timeline")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { dress() }

    /// Takes the colours of the appearance, once for all drawing until it changes.
    private func dress() {
        paint = Theme.isDark(effectiveAppearance) ? .dark : .light
        paintPlayhead()
        playhead.fillColor = paint.halo?.cgColor
        glow.fillColor = AgentCursorView.color.withAlphaComponent(0.18).cgColor
        glow.strokeColor = paint.agent.cgColor
        skim.backgroundColor = paint.skim.cgColor
        needsDisplay = true
    }

    private func paintPlayhead() { needle.fillColor = (line.caught == nil ? paint.mark : paint.accent).cgColor }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: State

    /// The project as it will be when the current drag ends. Built on the live project, so other edits are never lost.
    var shown: Project {
        guard let change else { return editor.project }
        if let drawn { return drawn }
        var project = editor.project
        change(&project)
        project.settle(from: editor.project)
        // The edge of a packed clip stays under the pointer. The gap closes on release.
        if case .trim(let id, .leading, _) = drag, let at = project.locate(id), project.packs(at.track), let clip = project.clip(id), let old = editor.project.clip(id) {
            project = editor.project
            (project.tracks[at.track].clips[at.clip], project.tracks[at.track].clips[at.clip].start) = (clip, old.end - clip.duration)
        }
        drawn = project
        return project
    }

    /// A drag is under way. Keys that would change what it does wait for it.
    var isDragging: Bool { drag != nil }

    private func layout(_ project: Project) -> TimelineLayout {
        if mainTop == nil { mainTop = TimelineLayout(project: editor.project, zoom: editor.zoom, offset: offset, size: bounds.size, rows: editor.trackSize, folded: editor.folded).mainTop }
        var top = mainTop!
        if let rise { top += rise.from * (1 - Self.ease(rise.at)) }
        return TimelineLayout(project: project, zoom: editor.zoom, offset: offset, size: bounds.size, rows: editor.trackSize, folded: editor.folded, mainTop: top)
    }

    // MARK: Movement

    private static let slideTime = 0.14
    /// 0 to 1, fast at first.
    private static func ease(_ start: CFTimeInterval) -> CGFloat {
        let t = min(max((CACurrentMediaTime() - start) / slideTime, 0), 1)
        return 1 - pow(1 - t, 3)
    }

    /// How far a clip still is from its place.
    private func slide(_ id: UUID) -> CGFloat { slides[id].map { $0.from * (1 - Self.ease($0.at)) } ?? 0 }

    /// Lets clips that got a new place slide there, so the eye can follow them. The clip in the hand never does.
    private func slide(from old: Project, to new: Project) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, old.tracks != new.tracks else { return }
        let l = layout(new), now = CACurrentMediaTime(), room = TimelineLayout.header...max(bounds.width, TimelineLayout.header)
        var places: [UUID: CGFloat] = [:]
        for clip in old.tracks.flatMap(\.clips) { places[clip.id] = l.x(clip.start) }
        for clip in new.tracks.flatMap(\.clips) where !slots.contains(clip.id) {
            guard let from = places[clip.id] else { continue }
            let to = l.x(clip.start), away = from + slide(clip.id) - to
            guard abs(from - to) > 0.5 else { continue }
            // Small steps, as of a nudge, and what cannot be seen on the way need no movement.
            if abs(away) > 4, room.overlaps(min(from, to)...(max(from, to) + CGFloat(Double(clip.duration) * editor.zoom))) { slides[clip.id] = (away, now) } else { slides[clip.id] = nil }
        }
        if !slides.isEmpty { move() }
    }

    private func move() {
        guard mover == nil, window != nil else { return }
        mover = displayLink(target: self, selector: #selector(step))
        mover?.add(to: .main, forMode: .common)
    }

    @objc private func step() {
        let now = CACurrentMediaTime()
        slides = slides.filter { now - $0.value.at < Self.slideTime }
        if let rise, now - rise.at >= Self.slideTime { self.rise = nil }
        if slides.isEmpty, rise == nil {
            mover?.invalidate()
            mover = nil
        }
        placeGlow()
        needsDisplay = true
    }

    /// Brings tracks into view that a change put outside, when all of them fit.
    private func settleRows() {
        guard drag == nil, let to = layout(editor.project).settled, let top = mainTop, abs(to - top) > 0.5 else { return }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            rise = (top - to, CACurrentMediaTime())
            move()
        }
        mainTop = to
    }

    private func observeProject() {
        withObservationTracking {
            _ = (editor.project, editor.selection, editor.zoom, editor.trackSize, editor.blade, editor.folded, editor.beats.states)
        } onChange: { [weak self] in
            Task { @MainActor in self?.projectChanged() }
        }
    }

    private var lastProject: Project?
    private lazy var lastRows = editor.trackSize

    private func projectChanged() {
        observeProject()
        drawn = nil
        let opened = editor.file != openFile
        if opened || editor.trackSize != lastRows {
            (openFile, mainTop, slides, rise, views) = (editor.file, nil, [:], nil, [])
            lastProject = nil
            offset.y = layout(editor.project).home
        }
        lastRows = editor.trackSize
        if editor.zoom != lastZoom {
            slides = [:]
            // Keep the pointer still, or the playhead, or the middle.
            let old = TimelineLayout(project: editor.project, zoom: lastZoom, offset: offset, size: bounds.size)
            let head = old.x(editor.preview.frame)
            let anchor = zoomAnchor ?? (head >= TimelineLayout.header && head <= bounds.width ? head : (TimelineLayout.header + bounds.width) / 2)
            let origin = TimelineLayout.header + TimelineLayout.lead
            offset.x = landing ?? (anchor - origin + offset.x) / lastZoom * editor.zoom - (anchor - origin)
            lastZoom = editor.zoom
        } else if let last = lastProject { slide(from: last, to: editor.project) }
        lastProject = editor.project
        (zoomAnchor, landing) = (nil, nil)
        if editor.project.media != checkedMedia { recheckMedia() }
        if let id = drag?.clip { if editor.project.clip(id) == nil { cancelDrag() } else if dragging { updateDrag() } }
        refresh()
        settleRows()
        // A project opens where it was left.
        if opened { showPlayhead() }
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

    /// Whether the user is doing something here right now. Work in another window, such as Terminal, does not count.
    var userIsBusy: () -> Bool = { false }

    private func observeAgentPlace() {
        withObservationTracking {
            _ = (editor.agent.pointer, editor.agent.status)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.observeAgentPlace()
                if self.editor.agent.status == .idle { return self.leaveAgent() }
                // The view gets there before the change, like the cursor.
                switch self.editor.agent.pointer?.target {
                case .clip(let id), .clipTime(let id, _): self.goAlong([id])
                default: break
                }
            }
        }
    }

    /// The moment of the agent's latest change that the player shows. The playhead stays where the user left it.
    private var shownForAgent: Int?

    /// Brings what the agent works on into view, no further than needed.
    private func goAlong(_ ids: Set<UUID>, show: Bool = false) {
        guard editor.followsAgent, drag == nil, !editor.preview.isPlaying, !userIsBusy(),
              let first = ids.compactMap(editor.project.clip).min(by: { $0.start < $1.start }), let at = editor.project.locate(first.id) else { return }
        reveal(ids)
        let r = layout(editor.project).rect(first, track: at.track), top = TimelineLayout.ruler + TimelineLayout.gap, bottom = bounds.height - 14
        if r.minY < top { offset.y -= top - r.minY + 30 } else if r.maxY > bottom { offset.y += r.maxY - bottom + 30 }
        if r.minY < top || r.maxY > bottom { refresh() }
        // Half a second in, a title has flown in.
        guard show, editor.project.tracks[at.track].kind != .audio else { return }
        shownForAgent = first.start + min(first.duration / 2, editor.project.rate.nominal / 2)
        editor.preview.peek(shownForAgent)
    }

    private func leaveAgent() {
        guard shownForAgent != nil else { return }
        shownForAgent = nil
        editor.preview.peek(nil)
    }

    /// Outlines the clips the agent just changed, for a second.
    private func highlight() {
        goAlong(editor.agent.touched.clips, show: true)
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

    /// Where a track is drawn right now.
    func top(of track: UUID) -> CGFloat? {
        let project = shown
        return project.tracks.firstIndex { $0.id == track }.map { layout(project).tops[$0] }
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        guard window == nil else { return }
        cancelDrag()
        mover?.invalidate()
        (mover, slides, rise) = (nil, [:], nil)
    }

    private func observePlayhead() {
        withObservationTracking {
            _ = (editor.preview.frame, editor.preview.isPlaying)
        } onChange: { [weak self] in
            Task { @MainActor in self?.playheadMoved() }
        }
    }

    private func playheadMoved() {
        observePlayhead()
        // Pressing play asks for the playhead, wherever the view is.
        if editor.preview.isPlaying != wasPlaying { (wasPlaying, headSeen) = (editor.preview.isPlaying, headSeen || editor.preview.isPlaying) }
        if editor.preview.isPlaying, drag == nil, headSeen {
            let x = layout(editor.project).x(editor.preview.frame)
            if x > bounds.width - 20 || x < TimelineLayout.header {
                offset.x += x - TimelineLayout.header - TimelineLayout.lead
                return refresh()
            }
        }
        placePlayhead()
    }

    /// Scrolls to the playhead when it cannot be seen. For keys that move it.
    func showPlayhead() {
        let x = layout(editor.project).x(editor.preview.frame)
        guard x < TimelineLayout.header || x > bounds.width - 20 else { return }
        offset.x += x - (TimelineLayout.header + bounds.width) / 2
        refresh()
    }

    func reveal(_ ids: Set<UUID>) {
        let l = layout(editor.project), spans = ids.compactMap(editor.project.clip).map { (l.x($0.start), l.x($0.end)) }
        guard let first = spans.map(\.0).min(), !spans.contains(where: { $0.1 > TimelineLayout.header && $0.0 < bounds.width }) else { return }
        offset.x += first - TimelineLayout.header - (bounds.width - TimelineLayout.header) / 3
        refresh()
    }

    /// The whole project, or some clips with a little room around them.
    func fit(_ ids: Set<UUID>? = nil) {
        let clips = (ids ?? []).compactMap(editor.project.clip), view = bounds.width - TimelineLayout.header - TimelineLayout.lead
        guard let from = ids == nil ? 0 : clips.map(\.start).min(), let to = ids == nil ? editor.project.duration : clips.map(\.end).max(), to > from else { return }
        let zoom = ids == nil ? TimelineView.zoomToFit(frames: to, width: bounds.width) : min(max(view * 0.8 / Double(to - from), TimelineView.zoomRange.lowerBound), TimelineView.zoomRange.upperBound)
        if ids == nil, abs(zoom - editor.zoom) < zoom * 0.001 { return goBack() }
        views = views.suffix(20) + [(editor.zoom, offset.x)]
        go(zoom, ids == nil ? 0 : Double(from) * zoom - view * 0.1)
    }

    func goBack() { views.popLast().map { go($0.zoom, $0.x) } }

    private func go(_ zoom: Double, _ x: CGFloat) {
        if zoom == editor.zoom {
            offset.x = x
            return refresh()
        }
        landing = x
        editor.zoom = zoom
    }

    func seekToPointer() {
        guard let window else { return }
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(p), p.x >= TimelineLayout.header { editor.preview.seek(layout(editor.project).frame(p.x)) }
    }

    private func refresh() {
        let l = layout(editor.project)
        offset.x = min(max(0, offset.x), scrollWidth - (bounds.width - TimelineLayout.header))
        offset.y = min(max(l.reach.lowerBound, offset.y), l.reach.upperBound)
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
        headSeen = x >= TimelineLayout.header && x <= bounds.width
    }

    override func setFrameSize(_ size: NSSize) {
        let first = bounds.width == 0 && size.width > 0
        defer {
            if first {
                offset.y = layout(editor.project).home
                showPlayhead()
            }
        }
        if size.height != bounds.height { mainTop = nil }
        super.setFrameSize(size)
        let path = CGMutablePath()
        path.addRoundedRect(in: CGRect(x: -5, y: 6, width: 10, height: 14), cornerWidth: 3, cornerHeight: 3)
        path.addRect(CGRect(x: -0.5, y: 18, width: 1, height: max(0, size.height - 18)))
        needle.path = path
        playhead.path = path.copy(strokingWithWidth: 1.5, lineCap: .butt, lineJoin: .miter, miterLimit: 2)
        refresh()
    }

    @objc private func recheckMedia() {
        let media = editor.project.media
        checkedMedia = media
        visuals.retry()
        editor.beats.retry()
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
        if let bar = rowBar, bar.insetBy(dx: -4, dy: 0).contains(downAt) {
            drag = .rows(grab: downAt.y - bar.minY)
            return
        }
        click = nil
        let frame = l.frame(downAt.x), hit = l.hit(downAt, selected: editor.selection)
        if editor.blade, case .clip(let id, _) = hit { return cut(id, at: bladeFrame(downAt.x)) }
        switch hit {
        case .marker(let id):
            guard let marker = editor.project.markers.first(where: { $0.id == id }) else { return }
            if event.clickCount == 2 { nameMarker(marker, editor) } else { scrub(from: l.x(marker.frame), event) }
        case .ruler:
            // On its handle the playhead stays where it is, a few points beside the pointer.
            let head = l.x(editor.preview.frame)
            scrub(from: abs(head - downAt.x) <= 7 ? head : downAt.x, event)
        case .empty:
            let adding = event.modifierFlags.isDisjoint(with: [.shift, .command]) ? [] : editor.selection
            drag = .marquee(adding: adding)
            editor.selection = adding
            editor.preview.seek(frame)
        case .toggle(let t, let toggle): flip(toggle, track: editor.project.tracks[t].id)
        case .fold(let kind): editor.fold(kind)
        case .header: if event.clickCount == 2, let t = l.track(at: downAt.y) { rename(t) }
        case .fade(let id, let edge): drag = .fade(id, edge)
        case .key(let id, let row, let frame):
            drag = .key(id, row, from: frame)
            click = { [editor] in if let clip = editor.project.clip(id) { editor.preview.seek(clip.start + frame) } }
        case .clip(let id, let edge):
            let flags = event.modifierFlags, locked = editor.project.locate(id).map { editor.project.tracks[$0.track].locked } ?? true
            if flags.contains([.command, .option]), edge == nil {
                if !editor.selection.contains(id) { editor.selection = [id] }
                if !locked { drag = .slip(id) }
                return
            }
            if !flags.isDisjoint(with: [.shift, .command]) {
                let toggle = { [editor] in _ = editor.selection.formSymmetricDifference([id]) }
                guard flags.contains(.command), let left = rollable(id, edge) else { return toggle() }
                click = toggle
                drag = .roll(left, from: frame)
                return
            }
            // A click on one of several selected clips picks it, a drag moves all of them.
            let several = editor.selection.contains(id) && editor.selection.count > 1
            if !several { editor.selection = [id] }
            // The player then shows the clip that was picked. Option picks it and leaves the playhead.
            let seeks = !flags.contains(.option)
            click = { [editor] in
                if several { editor.selection = [id] }
                if seeks, !editor.preview.isPlaying, let clip = editor.project.clip(id) { editor.preview.seek(min(max(frame, clip.start), clip.end - 1)) }
            }
            guard !locked, let clip = editor.project.clip(id) else { return }
            drag = edge.map { .trim(id, $0, from: frame) } ?? .move(id, grab: frame - clip.start)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let last = pointer
        pointer = convert(event.locationInWindow, from: nil)
        copying = event.modifierFlags.contains(.option)
        switch drag {
        case .scrub:
            let step = pointer.x - last.x, slow = event.modifierFlags.contains(.command), time = event.timestamp - scrubTime
            if time > 0 { scrubSpeed = scrubSpeed * 0.6 + 0.4 * abs(step) / time }
            scrubTime = event.timestamp
            scrubbed += slow ? step / 4 : step
            follow(slow: slow)
            dragging = dragging || abs(pointer.x - downAt.x) > 3
            if dragging { scrollAtEdge() }
        case .scrollbar(let grab):
            let view = bounds.width - TimelineLayout.header
            offset.x = (pointer.x - grab - TimelineLayout.header) / view * scrollWidth
            refresh()
        case .rows(let grab):
            let reach = layout(editor.project).reach, room = bounds.height - TimelineLayout.ruler
            offset.y = reach.lowerBound + (pointer.y - grab - TimelineLayout.ruler) / room * (reach.upperBound - reach.lowerBound + room)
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
        let change = dragging ? change : nil, click = dragging ? nil : click, copies = copying && change != nil && !lifted.isEmpty, known = editor.project
        let before = shown, hung = lifted.compactMap { item in item.clip.map { ($0.id, item.rect.minX + pointer.x - downAt.x) } }
        let held = snapLine != nil
        cancelDrag()
        if let change {
            // Clips go on from where they are on screen: neighbours have made room already, and the one in the hand settles.
            lastProject = before
            editor.edit { change(&$0) }
            if copies { editor.selection = Set(editor.project.tracks.flatMap(\.clips).map(\.id).filter { known.clip($0) == nil }) }
            if !held, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let l = layout(editor.project)
                for (id, x) in hung { if let clip = editor.project.clip(id), !copies { slides[id] = (x - l.x(clip.start), CACurrentMediaTime()) } }
                move()
            }
        }
        click?()
    }

    // MARK: Playhead

    private func scrub(from x: CGFloat, _ event: NSEvent) {
        drag = .scrub
        line = StickyLine(editor.stick)
        (scrubbed, scrubTime, scrubSpeed) = (x - TimelineLayout.header - TimelineLayout.lead + offset.x, event.timestamp, 0)
        // A press goes exactly there. Only a drag holds at cuts.
        _ = line.place(scrubbed, speed: .infinity, targets: [])
        editor.preview.seek(Int((scrubbed / editor.zoom).rounded()))
    }

    /// Moves the playhead to where the drag has it.
    private func follow(slow: Bool) {
        let before = line.caught
        var x = max(0, scrubbed)
        if slow || loose { line.forget() } else {
            let project = editor.project, picked = editor.selection.compactMap(project.clip)
            let frames = Set(project.cuts + [project.duration] + project.markers.map(\.frame) + picked.flatMap { [$0.start, $0.end] })
            x = line.place(x, speed: scrubSpeed, targets: frames.sorted().map { CGFloat($0) * editor.zoom })
        }
        editor.preview.seek(Int((x / editor.zoom).rounded()))
        guard line.caught != before else { return }
        if line.caught != nil { tap() }
        paintPlayhead()
        // The edges it holds at light up.
        needsDisplay = true
    }

    /// One short tap of the trackpad. Never while something stays held.
    private func tap() {
        if editor.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .drawCompleted) }
    }

    // MARK: Split tool

    /// Where the split tool cuts for a pointer at `x`: at the playhead or a marker when one is near.
    private func bladeFrame(_ x: CGFloat) -> Int {
        let frame = layout(editor.project).frame(x)
        guard editor.snapping else { return frame }
        return frame + TimelineLayout.snap([frame], to: Set(editor.project.markers.map(\.frame) + [editor.preview.frame]), zoom: editor.zoom).shift
    }

    private func cut(_ id: UUID, at frame: Int) {
        guard let clip = editor.project.clip(id), clip.start < frame, frame < clip.end else { return }
        editor.edit { $0.cut(at: frame, ids: [id]) }
    }

    /// Scrolls while a drag is held at an edge of the view.
    private func scrollAtEdge() {
        func push(_ p: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { p > high - 24 ? min(p - high + 24, 40) / 2 : p < low + 24 ? max(p - low - 24, -40) / 2 : 0 }
        // The playhead is moved from the ruler, which is above the tracks.
        func down() -> CGFloat { if case .scrub = drag { 0 } else { push(pointer.y, TimelineLayout.ruler, bounds.height) } }
        guard edgeScroll == nil, push(pointer.x, TimelineLayout.header, bounds.width) != 0 || down() != 0 else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.dragging else { return timer.invalidate() }
                let step = CGPoint(x: push(self.pointer.x, TimelineLayout.header, self.bounds.width), y: down())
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
        (latch, limit, aim, lifted, slots, loose, copying, left) = (nil, nil, nil, [], [], false, false, false)
        badge = nil
        line.forget()
        paintPlayhead()
        editor.preview.hideEdge()
        editor.preview.peek(nil)
        stopEdgeScroll()
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, drag != nil {
            // The clips go back to where they were.
            let before = shown
            cancelDrag()
            slide(from: before, to: editor.project)
        } else if event.charactersIgnoringModifiers?.lowercased() == "n", drag != nil {
            guard !loose else { return }
            loose = true
            if dragging { updateDrag() }
        } else if event.keyCode == 53, editor.blade { editor.blade = false } else { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        guard event.charactersIgnoringModifiers?.lowercased() == "n", loose else { return super.keyUp(with: event) }
        loose = false
        if dragging { updateDrag() }
    }

    /// Snaps edges to points, holds on a little, and taps when something new is caught.
    /// `moved` is how far the pointer has the edges from where they were.
    private func snap(_ edges: [Int], to points: (edges: Set<Int>, beats: Set<Int>), moved: Int) -> Int {
        guard editor.snapping, !loose else {
            latch = nil
            return 0
        }
        // What the clip already touched would hold it back at the start, so that counts only once it has left.
        left = left || Double(abs(moved)) * editor.zoom > 12
        let touched = left ? [] : edges.map { $0 - moved }
        let found = TimelineLayout.snap(edges, to: points.edges.subtracting(touched), beats: points.beats.subtracting(touched), zoom: editor.zoom, held: latch)
        snapLine = found.line
        let new = found.line.flatMap { point in edges.firstIndex { $0 + found.shift == point }.map { (edge: $0, point: point) } }
        if let new, new.point != latch?.point { tap() }
        latch = new
        return found.shift
    }

    private func snapPoints(without ids: Set<UUID> = []) -> (edges: Set<Int>, beats: Set<Int>) {
        (Set(editor.project.tracks.flatMap(\.clips).filter { !ids.contains($0.id) }.flatMap { [$0.start, $0.end] } + editor.project.markers.map(\.frame) + [0, editor.preview.frame]), beats(without: ids))
    }

    /// The beats on screen, in frames of the timeline.
    private func beats(without ids: Set<UUID>) -> Set<Int> {
        let project = editor.project, l = layout(project)
        // A clip that is moved takes its beats along. Those of a trimmed clip stay, so it can start on one.
        let moving = if case .move = drag { ids } else { Set<UUID>() }
        var found: Set<Int> = []
        for t in project.tracks.indices where project.tracks[t].kind == .audio && !l.isFolded(t) && l.trackRect(t).maxY > TimelineLayout.ruler && l.trackRect(t).minY < bounds.height {
            for c in project.tracks[t].clips.indices where project.tracks[t].clips[c].beats != nil && !moving.contains(project.tracks[t].clips[c].id) {
                let clip = project.tracks[t].clips[c]
                found.formUnion(beats(on: clip, project.media(clip.mediaID), in: l.rect(clip, track: t)).map { clip.start + $0 })
            }
        }
        return found
    }

    /// The beats that a clip drawn at `r` shows, in frames since its start.
    private func beats(on clip: Clip, _ media: Media?, in r: CGRect) -> [Int] {
        guard clip.beats?.shown == true, let media, !missing.contains(media.id) else { return [] }
        let from = max(0, Int((TimelineLayout.header - r.minX) / editor.zoom)), to = min(clip.duration, Int((bounds.width - r.minX) / editor.zoom) + 1)
        return clip.beatFrames(editor.beats.times(media), editor.project.rate, zoom: editor.zoom, in: from..<max(from, to))
    }

    /// Turns the pointer position into a change of the current project.
    private func updateDrag() {
        let project = editor.project, l = layout(project), before = shown
        let frame = l.frame(pointer.x)
        snapLine = nil
        needsDisplay = true
        switch drag {
        case .move(let id, let grab):
            guard let at = project.locate(id), let clip = project.clip(id) else { return cancelDrag() }
            let target = l.dropTarget(y: pointer.y, kind: project.tracks[at.track].kind, moving: id)
            var start = max(0, frame - grab)
            let along = editor.selection.filter { id in project.locate(id).map { !project.tracks[$0.track].locked } ?? false }.union([id]), clips = along.compactMap(project.clip)
            if project.magnet, target.track == project.tracks[project.mainIndex].id {
                // On the packed track only the order counts, and the pointer shows it better than the clip's edge.
                start = frame
                latch = nil
            } else {
                start += snap(clips.flatMap { [$0.start, $0.end] }.map { $0 + start - clip.start }, to: snapPoints(without: copying ? [] : along), moved: start - clip.start)
            }
            lifted = clips.map { clip in let t = project.locate(clip.id)!.track; return (clip, t, l.rect(clip, track: t)) }
            let copying = copying
            change = { p in
                if copying { _ = p.duplicate(along, lead: id, to: target.track, start: start, newTrackAt: target.newTrackAt) } else { p.move(along, lead: id, to: target.track, start: start, newTrackAt: target.newTrackAt) }
            }
            let now = shown
            slots = copying ? Set(now.tracks.flatMap(\.clips).map(\.id).filter { project.clip($0) == nil }) : along
            badge = target.track == project.tracks[project.mainIndex].id && project.magnet ? nil : timecode(max(0, start), project.rate)
            slide(from: before, to: now)
        case .trim(let id, let edge, let from):
            guard let clip = project.clip(id) else { return cancelDrag() }
            var delta = frame - from
            delta += snap([(edge == .leading ? clip.start : clip.end) + delta], to: snapPoints(without: [id]), moved: delta)
            change = { $0.trim(id, edge, by: delta) }
            guard let now = shown.clip(id) else { return }
            slide(from: before, to: shown)
            let room = project.room(clip, edge), grown = now.duration - clip.duration, over = (edge == .leading ? -delta : delta) >= room && room < .max && grown == room
            if over, limit == nil { tap() }
            limit = over ? (id, edge) : nil
            badge = over ? "End of the file, " + seconds(now.duration) : signed(grown) + ", " + seconds(now.duration)
            showEdge(now, edge)
        case .roll(let id, let from):
            guard let clip = project.clip(id), let next = project.neighbour(after: id) else { return cancelDrag() }
            var delta = frame - from
            delta += snap([clip.end + delta], to: snapPoints(without: [id, next.id]), moved: delta)
            change = { $0.roll(id, by: delta) }
            guard let left = shown.clip(id), let right = shown.clip(next.id) else { return }
            badge = "Roll " + signed(left.duration - clip.duration)
            editor.preview.showEdge(copying ? right : left, copying ? .leading : .trailing, in: shown)
        case .slip(let id):
            guard let clip = project.clip(id) else { return cancelDrag() }
            // Without `frame`, which stops at zero.
            let delta = Int((Double(pointer.x - downAt.x) / editor.zoom).rounded())
            change = { $0.slip(id, by: delta) }
            guard let now = shown.clip(id) else { return }
            badge = "Slip " + signed(now.sourceIn - clip.sourceIn)
            editor.preview.showEdge(now, .leading, in: shown)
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
            let to = frame + snap([frame], to: snapPoints(), moved: frame - clip.start - from)
            change = { p in let rate = p.rate; p.update(id) { $0.moveKey(row, from: from, to: to - $0.start, rate) } }
            badge = timecode(min(max(to, clip.start), clip.end - 1), project.rate)
        case .marquee(let adding):
            editor.selection = adding.union(l.clips(in: marquee))
        default: break
        }
    }

    /// The player shows the frame at the edge. With Option, the one on the other side of the cut.
    private func showEdge(_ clip: Clip, _ edge: Edge) {
        let project = shown
        if copying, let at = editor.project.locate(clip.id) {
            let row = editor.project.tracks[at.track].clips, other = at.clip + (edge == .leading ? -1 : 1)
            if row.indices.contains(other), edge == .leading ? row[other].end == row[at.clip].start : row[at.clip].end == row[other].start {
                return editor.preview.showEdge(row[other], edge == .leading ? .trailing : .leading, in: editor.project)
            }
        }
        if project.source(clip) != nil, project.trackKind(for: clip) == .video { return editor.preview.showEdge(clip, edge, in: project) }
        // Text and stills look the same everywhere, so the moment on the timeline tells more.
        if project.trackKind(for: clip) != .audio { editor.preview.peek(edge == .leading ? clip.start : clip.end - 1) }
    }

    private func seconds(_ frames: Int) -> String { String(format: "%.1f s", editor.project.rate.time(frames).seconds) }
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
        guard !editor.preview.isPlaying, bounds.contains(p), p.x >= TimelineLayout.header else { return look(at: nil) }
        // The split tool always shows the frame it would cut at.
        let l = layout(editor.project)
        if editor.blade, case .clip = l.hit(p) { look(at: l.x(bladeFrame(p.x))) } else { look(at: editor.skimming ? p.x : nil) }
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
        if dragging, copying != event.modifierFlags.contains(.option) {
            copying.toggle()
            if case .scrub = drag {} else { updateDrag() }
        }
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
    private static let bladeCursor = cursor("scissors")
    private static let slipCursor = cursor("rectangle.and.arrow.up.right.and.arrow.down.left")

    private func point(at p: CGPoint, _ flags: NSEvent.ModifierFlags) {
        guard bounds.contains(p) else { return }
        let project = editor.project
        let cursor: NSCursor = switch layout(project).hit(p, selected: editor.selection) {
        case .clip where editor.blade: Self.bladeCursor
        case .clip(let id, .some(let edge)): flags.contains(.command) && rollable(id, edge) != nil ? Self.rollCursor : .columnResize(directions: project.ways(id, edge))
        case .clip(_, nil) where flags.contains([.option, .command]): Self.slipCursor
        case .clip(_, nil) where flags.contains(.option): .dragCopy
        case .fade, .key, .marker, .fold, .toggle: .pointingHand
        default: .arrow
        }
        cursor.set()
    }

    // MARK: Scroll and zoom

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            return zoom(by: exp(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)), event)
        }
        var (x, y) = (event.scrollingDeltaX, event.scrollingDeltaY)
        guard event.hasPreciseScrollingDeltas else {
            // A wheel turns one way only, so Option turns it sideways.
            if event.modifierFlags.contains(.option), x == 0 { (x, y) = (y, 0) }
            return scroll(by: CGPoint(x: -x * 12, y: -y * 12))
        }
        // One gesture goes one way, with its momentum.
        if event.phase == .began || event.phase == .mayBegin || (event.phase == [] && event.momentumPhase == []) { axis = nil }
        if axis == nil, x != 0 || y != 0 { axis = abs(x) >= abs(y) ? .horizontal : .vertical }
        scroll(by: axis == .vertical ? CGPoint(x: 0, y: -y) : CGPoint(x: -x, y: 0))
    }

    private func scroll(by step: CGPoint) {
        endNaming()
        let old = offset
        offset = CGPoint(x: old.x + step.x, y: old.y + step.y)
        refresh()
        // The place where a drag began moves along with the content.
        downAt = CGPoint(x: downAt.x - offset.x + old.x, y: downAt.y - offset.y + old.y)
        if case .scrub = drag {
            scrubbed += offset.x - old.x
            follow(slow: false)
        } else if dragging { updateDrag() }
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

    /// The scroll bar of the tracks, when they do not all fit.
    private var rowBar: CGRect? {
        let reach = layout(editor.project).reach, room = bounds.height - TimelineLayout.ruler, total = reach.upperBound - reach.lowerBound + room
        guard total > room + 1 else { return nil }
        return CGRect(x: bounds.width - 9, y: TimelineLayout.ruler + (offset.y - reach.lowerBound) / total * room, width: 5, height: max(24, room * room / total))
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
        if p.x < TimelineLayout.header, let t = l.track(at: p.y) { return headerMenu(t, l) }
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
            ("Join With Next Clip", !editor.project.joinable.isDisjoint(with: editor.selection), { [editor] in let ids = editor.selection; editor.edit { p in ids.intersection(p.joinable).forEach { p.join($0) } } }),
            ("Freeze Frame", editor.freezable != nil, editor.freeze), ("Reverse", free.contains { editor.project.reversal(of: $0) != nil }, { [editor] in Reverser.shared.start(editor) }),
            ("Crop…", editor.croppable != nil, { [editor] in editor.cropping = editor.croppable?.id }), ("Split Screen", editor.project.sharers(editor.selection) != nil, editor.splitScreen), nil,
            (editor.showsBeats == true ? "Hide Beats" : "Show Beats", editor.showsBeats != nil, { [editor] in editor.showBeats(editor.showsBeats != true) }),
            ("Detach Audio", editor.project.canDetach(editor.selection), editor.detachSound), ("Reattach Audio", editor.project.canAttach(editor.selection), editor.attachSound), nil,
            ("Select All to the Right", true, editor.selectToTheRight),
        ])
        result.item(withTitle: "Paste Attributes")?.submenu = menu([("All", true, { [editor] in editor.pasteAttributes(.all) }), nil]
            + Attributes.named.map { item in (item.name, true, { [editor] in editor.pasteAttributes(item.value) }) })
        return result
    }

    private func headerMenu(_ t: Int, _ l: TimelineLayout) -> NSMenu {
        let track = l.project.tracks[t], kind = track.kind, folds = l.group(kind).count > 1 && !track.isMain
        let toggles = TimelineLayout.toggles(kind).map { toggle -> (title: String, enabled: Bool, run: () -> Void)? in
            let name = switch toggle { case .lock: track.locked ? "Unlock" : "Lock"; case .hide: track.hidden ? "Show" : "Hide"; case .mute: track.muted ? "Unmute" : "Mute" }
            return (name, true, { [weak self] in self?.flip(toggle, track: track.id) })
        }
        let group: [(title: String, enabled: Bool, run: () -> Void)?] = [("\(l.isFolded(t) ? "Open" : "Fold") \(kind.rawValue.capitalized) Tracks", folds, { [editor] in editor.fold(kind) })]
        return menu(l.isFolded(t) ? group : [("Rename…", true, { [weak self] in self?.rename(t) }), nil] + toggles + [nil] + group)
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

    /// The clip a dropped file would become. The timeline makes room for it while it is still in the hand.
    private static let guest = UUID()

    private func dropPlace(_ info: NSDraggingInfo, _ url: URL) -> (start: Int, target: (track: UUID?, newTrackAt: Int?), clip: Clip, kind: TrackKind) {
        let project = editor.project, l = layout(project), p = convert(info.draggingLocation, from: nil), media = project.media.first { $0.url == url }
        let kind: TrackKind = UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true ? .audio : .video
        let target = l.dropTarget(y: p.y, kind: kind)
        let length = media.flatMap { $0.kind == .image ? nil : max(1, project.frames($0)) } ?? project.rate.nominal * 5
        var start = l.frame(max(p.x, TimelineLayout.header + TimelineLayout.lead))
        (snapLine, pointer) = (nil, p)
        if project.magnet && target.track == project.tracks[project.mainIndex].id { latch = nil } else { start += snap([start, start + length], to: snapPoints(), moved: .max / 4) }
        var clip = Clip(mediaID: media?.id, start: start, duration: length)
        (clip.id, clip.audioOnly) = (Self.guest, kind == .audio)
        return (start, target, clip, kind)
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { draggingUpdated(info) }

    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        needsDisplay = true
        if let card = LibraryCard(info.draggingPasteboard) { return over(card, info) }
        guard let url = files(info).first else { return [] }
        let before = shown, place = dropPlace(info, url), height = TimelineLayout.height(Track(kind: place.kind), editor.trackSize)
        change = { $0.place(place.clip, on: place.target.track, newTrackAt: place.target.newTrackAt) }
        slots = [Self.guest]
        // The hand holds a small card, since a whole film would cover the timeline.
        lifted = [(nil, 0, CGRect(x: pointer.x - 20, y: pointer.y - height / 2, width: min(160, max(24, CGFloat(Double(place.clip.duration) * editor.zoom))), height: height))]
        downAt = pointer
        slide(from: before, to: shown)
        return .copy
    }

    /// A card shows what it would do: the clip that takes it, the cut, or the place of a new clip.
    private func over(_ card: LibraryCard, _ info: NSDraggingInfo) -> NSDragOperation {
        let l = layout(editor.project)
        pointer = convert(info.draggingLocation, from: nil)
        (aim, snapLine, lifted) = (nil, nil, [])
        let (clip, frame) = target(card, l)
        guard pointer.x >= TimelineLayout.header, editor.accepts(card, on: clip?.id, at: frame) else { return [] }
        switch card {
        case .effect, .filter: aim = clip?.id
        case .transition:
            let project = editor.project, t = clip.flatMap { project.locate($0.id) }?.track ?? project.mainIndex
            snapLine = project.tracks[t].cut(near: frame).flatMap(project.clip)?.start
        case .text, .adjustment:
            if case .text = card { snapLine = snapLine ?? frame }
            lifted = [(nil, 0, CGRect(x: l.x(frame), y: pointer.y - 13, width: CGFloat(Double(editor.project.rate.nominal * 3) * editor.zoom), height: 26))]
            downAt = pointer
        }
        return .copy
    }

    private func target(_ card: LibraryCard, _ l: TimelineLayout) -> (clip: Clip?, frame: Int) {
        var clip: Clip?
        if case .clip(let id, _) = l.hit(pointer) { clip = editor.project.clip(id) }
        let frame = l.frame(max(pointer.x, TimelineLayout.header))
        switch card {
        case .text, .adjustment: return (clip, frame + snap([frame], to: snapPoints(), moved: .max / 4))
        default: return (clip, frame)
        }
    }

    override func draggingExited(_ info: NSDraggingInfo?) {
        let before = shown
        cancelDrag()
        slide(from: before, to: editor.project)
    }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        if let card = LibraryCard(info.draggingPasteboard) {
            pointer = convert(info.draggingLocation, from: nil)
            let (clip, frame) = target(card, layout(editor.project))
            cancelDrag()
            guard editor.accepts(card, on: clip?.id, at: frame) else { return false }
            editor.drop(card, on: clip?.id, at: frame)
            return true
        }
        let urls = files(info)
        guard let first = urls.first else { return false }
        let place = dropPlace(info, first), before = shown
        cancelDrag()
        // The room it made stays open, and the real clip lands in it.
        lastProject = before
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

    /// The colours around the clips, in both themes. Clips keep theirs, with white names.
    private struct Paint {
        static func hex(_ v: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        /// `mark` is the playhead and what is selected, `halo` a line around it where it lies on dark clips.
        let back, band, main, line, dim, accent, mark, agent, skim, bar: NSColor, halo: NSColor?
        /// How much is left of the clips of a hidden track. On a light ground their names need more.
        var faint: CGFloat { halo == nil ? 0.4 : 0.6 }
        let title, quiet, marker, ruler: [NSAttributedString.Key: Any]

        init(back: Int, band: Int, main: Int, line: Int, dim: Int, quiet: Int, accent: Int, mark: Int, agent: NSColor, skim: Int, halo: NSColor?) {
            (self.back, self.band, self.main, self.line, self.dim, self.accent) = (Self.hex(back), Self.hex(band), Self.hex(main), Self.hex(line), Self.hex(dim), Self.hex(accent))
            (self.mark, self.agent, self.skim, self.halo, bar) = (Self.hex(mark), agent, Self.hex(skim), halo, halo == nil ? .white.withAlphaComponent(0.22) : Self.hex(0x85858E).withAlphaComponent(0.6))
            title = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Self.hex(mark)]
            self.quiet = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Self.hex(quiet)]
            marker = [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: Self.hex(accent)]
            ruler = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: Self.hex(dim)]
        }
        static let dark = Paint(back: 0x1B1B1D, band: 0x222225, main: 0x29292D, line: 0x343438, dim: 0x8A8A90, quiet: 0xA8A8AE, accent: 0x00C1CD, mark: 0xFFFFFF, agent: AgentCursorView.color, skim: 0xFFD600, halo: nil)
        static let light = Paint(back: 0xFFFFFF, band: 0xF3F3F5, main: 0xE7E7EB, line: 0xD2D2D8, dim: 0x5F5F67, quiet: 0x5F5F67, accent: 0x00737B, mark: 0x1E1E21, agent: hex(0xC2410C), skim: 0xB57600, halo: .white)

        static let adjustment = hex(0x5A3D86), video = hex(0x0F5257), videoWave = hex(0x2E8C91), text = hex(0x9A4B3A), audio = hex(0x1D4478), audioWave = hex(0x5B95DA), beat = hex(0xFFD60A)
        static let missing = hex(0x8E2430), bright = hex(0x00C1CD)
        static let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.white]
    }
    private var paint = Paint.dark

    private static var symbols: [String: NSImage] = [:]
    private static func symbol(_ name: String, _ color: NSColor, _ size: CGFloat = 12) -> NSImage? {
        let key = "\(name)\(color.hash)\(size)"
        if let image = symbols[key] { return image }
        let style = NSImage.SymbolConfiguration(pointSize: size, weight: size < 12 ? .bold : .regular).applying(.init(paletteColors: [color]))
        symbols[key] = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(style)
        return symbols[key]
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let project = shown, l = layout(project), joins = project.joinable
        paint.back.setFill()
        bounds.fill()

        context.saveGState()
        context.clip(to: CGRect(x: TimelineLayout.header, y: TimelineLayout.ruler, width: bounds.width, height: bounds.height))
        for t in project.tracks.indices {
            let band = l.trackRect(t)
            guard band.maxY > TimelineLayout.ruler, band.minY < bounds.height else { continue }
            if l.isFolded(t) { drawFolded(t, l); continue }
            (project.tracks[t].isMain ? paint.main : paint.band).setFill()
            band.fill()
            context.saveGState()
            if project.tracks[t].hidden || (project.tracks[t].kind == .audio && project.tracks[t].muted) { context.setAlpha(paint.faint) }
            for (c, clip) in project.tracks[t].clips.enumerated() {
                let r = l.rect(clip, track: t).offsetBy(dx: slide(clip.id), dy: 0)
                guard r.maxX > TimelineLayout.header, r.minX < bounds.width else { continue }
                if slots.contains(clip.id) { drawSlot(r); continue }
                let before = c > 0 ? project.tracks[t].clips[c - 1] : nil
                draw(clip, in: r, track: t, l, context, again: before.map { $0.mediaID == clip.mediaID && $0.end == clip.start && $0.frozen == clip.frozen } ?? false)
                if joins.contains(clip.id) { drawJoin(r) }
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
        for (clip, t, place) in lifted {
            // A snapped clip shows the place it has caught. Up and down it always follows the hand.
            let landed = snapLine == nil ? nil : clip.flatMap { copying ? nil : project.clip($0.id) }.map { l.x($0.start) }
            let r = CGRect(origin: CGPoint(x: landed ?? place.minX + pointer.x - downAt.x, y: place.minY + pointer.y - downAt.y), size: place.size)
            context.saveGState()
            // A blurred shadow or a layer over the whole view would cost several frames at every step.
            for (out, dark) in [(5.0, 0.12), (3, 0.16), (1, 0.25)] {
                NSColor.black.withAlphaComponent(dark).setFill()
                NSBezierPath(roundedRect: r.offsetBy(dx: 0, dy: 3).insetBy(dx: -out, dy: -out), xRadius: 4 + out, yRadius: 4 + out).fill()
            }
            context.setAlpha(0.88)
            context.beginTransparencyLayer(in: r.intersection(bounds), auxiliaryInfo: nil)
            if let clip { draw(clip, in: r, track: t, l, context, hanging: true) } else {
                Paint.video.setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
                NSColor.white.setStroke()
                NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).stroke()
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }
        if let held = snapLine ?? line.caught.map({ Int(($0 / editor.zoom).rounded()) }) {
            paint.accent.setFill()
            if snapLine != nil { CGRect(x: l.x(held) - 0.5, y: TimelineLayout.ruler, width: 1, height: bounds.height).fill() }
            Paint.bright.setFill()
            // The edges it was caught by.
            for t in project.tracks.indices { for clip in project.tracks[t].clips where clip.start == held || clip.end == held {
                let r = l.rect(clip, track: t)
                CGRect(x: clip.start == held ? r.minX : r.maxX - 3, y: r.minY, width: 2, height: r.height).fill()
            } }
        }
        if let limit, let at = project.locate(limit.clip) {
            let r = l.rect(project.tracks[at.track].clips[at.clip], track: at.track)
            NSColor.systemRed.setFill()
            CGRect(x: limit.edge == .leading ? r.minX : r.maxX - 5, y: r.minY, width: 4, height: r.height).fill()
        }
        if let aim, let at = project.locate(aim) {
            Paint.bright.setStroke()
            let box = NSBezierPath(roundedRect: l.rect(project.tracks[at.track].clips[at.clip], track: at.track).insetBy(dx: 1.5, dy: 1.5), xRadius: 3, yRadius: 3)
            box.lineWidth = 3
            box.stroke()
        }
        if case .marquee = drag, dragging {
            paint.accent.withAlphaComponent(0.15).setFill()
            paint.accent.setStroke()
            let box = NSBezierPath(rect: marquee)
            box.fill()
            box.stroke()
        }
        if let badge {
            let text = " \(badge) " as NSString, size = text.size(withAttributes: Paint.label)
            // Above the clip, or it would cover the name and the pictures.
            let top = lifted.first.map { $0.rect.minY + pointer.y - downAt.y } ?? l.track(at: pointer.y).map { l.tops[$0] } ?? pointer.y
            let box = CGRect(x: max(TimelineLayout.header + 4, min(pointer.x - size.width / 2, bounds.width - size.width - 4)), y: max(top - size.height - 8, TimelineLayout.ruler + 2), width: size.width, height: size.height + 4)
            NSColor.black.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            text.draw(at: CGPoint(x: box.minX, y: box.minY + 2), withAttributes: Paint.label)
        }
        context.restoreGState()

        drawRuler(l)
        drawHeaders(project, l)
        if let scrollbar {
            paint.bar.setFill()
            NSBezierPath(roundedRect: scrollbar, xRadius: 2.5, yRadius: 2.5).fill()
        }
        if let rowBar {
            paint.bar.setFill()
            NSBezierPath(roundedRect: rowBar, xRadius: 2.5, yRadius: 2.5).fill()
        }
    }

    /// The clips of a track as lines in the row that its group shares.
    private func drawFolded(_ t: Int, _ l: TimelineLayout) {
        let project = l.project, track = project.tracks[t]
        if l.leads(t) {
            paint.band.setFill()
            l.trackRect(t).fill()
        }
        for clip in track.clips {
            let r = l.rect(clip, track: t).offsetBy(dx: slide(clip.id), dy: 0)
            guard r.maxX > TimelineLayout.header, r.minX < bounds.width else { continue }
            let color = editor.selection.contains(clip.id) ? paint.mark : slots.contains(clip.id) ? paint.accent : clip.text != nil ? Paint.text : clip.adjustment ? Paint.adjustment : track.kind == .audio ? Paint.audioWave : Paint.videoWave
            color.withAlphaComponent(track.hidden || track.kind == .audio && track.muted ? 0.4 : 1).setFill()
            CGRect(x: r.minX, y: r.minY, width: max(1, r.width - 1), height: r.height).fill()
        }
    }

    // MARK: Track names

    private var naming: (field: NSTextField, track: UUID)?

    /// Writes a new name right in the header. An empty one brings the kind and number back.
    private func rename(_ t: Int) {
        let project = editor.project, l = layout(project), track = project.tracks[t]
        guard !l.isFolded(t) else { return }
        let box = l.nameRect(t), field = NSTextField(frame: CGRect(x: box.minX - 4, y: box.midY - 10, width: TimelineLayout.header - box.minX, height: 20))
        field.font = .systemFont(ofSize: 11)
        field.stringValue = project.title(t)
        field.focusRingType = .none
        field.setAccessibilityLabel("Track name")
        field.delegate = self
        naming = (field, track.id)
        addSubview(field)
        window?.makeFirstResponder(field)
        editor.finishTyping = { [weak self] in self?.endNaming() }
    }

    private func endNaming(keep: Bool = true) {
        guard let (field, id) = naming else { return }
        naming = nil
        editor.finishTyping = nil
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.removeFromSuperview()
        guard keep, let t = editor.project.tracks.firstIndex(where: { $0.id == id }), name != editor.project.title(t) else { return }
        editor.updateTrack(id) { $0.name = name.isEmpty ? nil : String(name.prefix(40)) }
    }

    /// Where a clip in the hand will land.
    private func drawSlot(_ r: CGRect) {
        let box = NSBezierPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), xRadius: 3, yRadius: 3)
        paint.accent.withAlphaComponent(0.12).setFill()
        box.fill()
        paint.accent.setStroke()
        box.lineWidth = 1.5
        box.setLineDash([5, 4], count: 2, phase: 0)
        box.stroke()
    }

    /// A cut where nothing was taken out.
    private func drawJoin(_ r: CGRect) {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: r.maxX - 0.5, y: r.minY + 2))
        path.line(to: CGPoint(x: r.maxX - 0.5, y: r.maxY - 2))
        path.setLineDash([3, 3], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(0.8).setStroke()
        path.stroke()
    }

    /// `hanging` in the hand, without handles. `again` right after another part of the same file, so the name is known.
    private func draw(_ clip: Clip, in full: CGRect, track t: Int, _ l: TimelineLayout, _ context: CGContext, hanging: Bool = false, again: Bool = false) {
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
        // A thin clip has room for its name only.
        let thin = r.height < 30
        if !gone, !thin, let media {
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
        let beats = beats(on: clip, media, in: full)
        if !beats.isEmpty {
            Paint.beat.setFill()
            context.fill(beats.map { CGRect(x: full.minX + CGFloat(Double($0) * editor.zoom) - 1, y: r.maxY - (thin ? 5 : 10), width: 2, height: 10) })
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
        if selected, !hanging { for row in KeyRow.allCases { for frame in clip.keyFrames(row, l.project.rate) {
            let p = l.keyPoint(clip, track: t, row, frame), (x, y) = (p.x, p.y), diamond = CGMutablePath()
            diamond.addLines(between: [CGPoint(x: x - 5, y: y), CGPoint(x: x, y: y - 5), CGPoint(x: x + 5, y: y), CGPoint(x: x, y: y + 5)])
            diamond.closeSubpath()
            context.addPath(diamond)
            context.setFillColor((row == .place ? NSColor.white : .systemOrange).cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            context.drawPath(using: .fillStroke)
        } } }
        // The name stays readable while the clip's start is scrolled out of view.
        if seen.width > 20 {
            let name = gone ? "Media not found" : clip.text?.string.replacingOccurrences(of: "\n", with: " ") ?? (clip.adjustment ? "Adjustment" : clip.frozen ? "Freeze  " + (media?.name ?? "") : media?.name ?? "")
            let known = again && !gone && clip.text == nil && !clip.adjustment, note = clip.beats?.shown == true && !gone ? media.flatMap { editor.beats.states[$0.url]?.note } : nil
            let text = if let note { name + "   " + note } else { clip.text != nil ? (seen.width > 90 ? "T  " : "") + name : known ? (seen.width > 44 ? seconds(clip.duration) : "") : seen.width > 150 && !gone ? name + "   " + seconds(clip.duration) : name }
            let y = clip.text != nil || thin ? r.midY - 7 : r.minY + 2
            // Room for the fade dot of a selected clip.
            let inset: CGFloat = selected && !hanging && l.fadeHandle(clip, track: t, .leading) != nil ? 20 : 5
            (text as NSString).draw(with: CGRect(x: seen.minX + inset, y: y, width: seen.width - inset - (inset > 5 ? inset : 3), height: 14),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: Paint.label)
        }
        context.restoreGState()
        if selected {
            paint.mark.setStroke()
            let border = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
            border.lineWidth = 2
            border.stroke()
            if let halo = paint.halo {
                halo.setStroke()
                NSBezierPath(roundedRect: r.insetBy(dx: 2.5, dy: 2.5), xRadius: 2, yRadius: 2).stroke()
            }
            for edge in [Edge.leading, .trailing] where !hanging {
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
        paint.back.setFill()
        CGRect(x: 0, y: 0, width: bounds.width, height: TimelineLayout.ruler).fill()
        let step = TimelineLayout.labelStep(zoom: editor.zoom, rate: editor.project.rate), minor = TimelineLayout.minorStep(step)
        // The names of markers, which the time labels leave free.
        let names = l.project.markers.enumerated().compactMap { i, marker -> (text: NSString, room: CGRect)? in
            let x = l.x(marker.frame), end = i + 1 < l.project.markers.count ? l.x(l.project.markers[i + 1].frame) - 8 : bounds.width
            guard !marker.name.isEmpty, x >= TimelineLayout.header - 6, x < bounds.width else { return nil }
            let text = marker.name as NSString, width = min(text.size(withAttributes: paint.marker).width + 4, end - x - 7)
            return width > 14 ? (text, CGRect(x: x + 7, y: 1, width: width, height: 14)) : nil
        }
        var frame = l.frame(TimelineLayout.header) / step * step
        paint.line.setFill()
        while l.x(frame) < bounds.width {
            let x = l.x(frame), major = frame % step == 0
            if x >= TimelineLayout.header {
                (major ? paint.dim : paint.line).setFill()
                CGRect(x: x, y: 6, width: 1, height: major ? 11 : 4).fill()
                if major {
                    let label = TimelineLayout.label(frame, editor.project.rate) as NSString, end = x + 4 + label.size(withAttributes: paint.ruler).width
                    if !names.contains(where: { $0.room.minX < end && x < $0.room.maxX }) { label.draw(at: CGPoint(x: x + 4, y: 5), withAttributes: paint.ruler) }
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
            paint.accent.setFill()
            flag.fill()
        }
        for name in names {
            paint.back.setFill()
            name.room.fill()
            name.text.draw(with: name.room, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: paint.marker)
        }
    }

    private func drawHeaders(_ project: Project, _ l: TimelineLayout) {
        paint.back.setFill()
        CGRect(x: 0, y: 0, width: TimelineLayout.header, height: bounds.height).fill()
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        CGRect(x: 0, y: TimelineLayout.ruler, width: TimelineLayout.header, height: bounds.height).clip()
        for (t, track) in project.tracks.enumerated() {
            let r = l.trackRect(t)
            guard r.maxY > TimelineLayout.ruler, r.minY < bounds.height else { continue }
            let leads = l.leads(t), shared = l.isFolded(t)
            if shared, !leads { continue }
            (track.isMain ? paint.main : paint.band).setFill()
            CGRect(x: 0, y: r.minY, width: TimelineLayout.header - 2, height: r.height).fill()
            if leads { icon(shared ? "chevron.right" : "chevron.down", paint.mark, at: CGPoint(x: 10, y: r.midY), size: 9) }
            let kind = switch track.kind { case .video: "play.rectangle"; case .audio: "music.note"; case .text: "textformat" }
            icon(kind, paint.dim, at: CGPoint(x: 27, y: r.midY))
            let title = shared ? "\(l.group(track.kind).count) \(track.kind.rawValue) tracks" : project.title(t)
            (title as NSString).draw(with: l.nameRect(t).offsetBy(dx: 0, dy: 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: shared || track.name != nil || track.isMain ? paint.title : paint.quiet)
            if shared { continue }
            for toggle in TimelineLayout.toggles(track.kind) {
                let (name, on) = switch toggle {
                case .lock: (track.locked ? "lock.fill" : "lock.open", track.locked)
                case .hide: (track.hidden ? "eye.slash" : "eye", track.hidden)
                case .mute: (track.muted ? "speaker.slash" : "speaker.wave.2", track.muted)
                }
                let box = l.toggleRect(toggle, track: t)
                icon(name, on ? paint.accent : paint.mark, at: CGPoint(x: box.midX, y: box.midY))
            }
        }
    }

    private func icon(_ name: String, _ color: NSColor, at p: CGPoint, size: CGFloat = 12) {
        guard let image = Self.symbol(name, color, size) else { return }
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
            let title = track.isMain && track.name == nil ? "Main track" : project.title(t)
            let arrow = l.leads(t) ? [element(.button, "\(l.isFolded(t) ? "Open" : "Fold") the \(track.kind.rawValue) tracks", l.foldRect(t)) { [weak self] in self?.editor.fold(track.kind) }] : []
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
            return arrow + (l.isFolded(t) ? [] : toggles) + clips
        }
    }
}

extension Project {
    /// How many frames the file still has beyond an edge. `Int.max` for stills and text.
    func room(_ clip: Clip, _ edge: Edge) -> Int {
        guard let source = source(clip) else { return .max }
        return edge == .leading ? Int(Double(clip.sourceIn) / clip.speed) : max(0, Int(Double(source - clip.sourceIn) / clip.speed) - clip.duration)
    }

    /// The ways an edge can still be pulled.
    func ways(_ id: UUID, _ edge: Edge) -> NSHorizontalDirection.Set {
        guard let at = locate(id) else { return .all }
        let row = tracks[at.track].clips, clip = row[at.clip], before = at.clip > 0 ? row[at.clip - 1].end : 0
        let free = packs(at.track) || (edge == .leading ? clip.start > before : at.clip + 1 >= row.count || row[at.clip + 1].start > clip.end)
        var ways: NSHorizontalDirection.Set = []
        if free, room(clip, edge) > 0 { ways.insert(edge == .leading ? .left : .right) }
        if clip.duration > 1 { ways.insert(edge == .leading ? .right : .left) }
        return ways.isEmpty ? .all : ways
    }
}

extension TimelineCanvas: NSTextFieldDelegate {
    func controlTextDidEndEditing(_ note: Notification) { endNaming() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        endNaming(keep: selector == #selector(NSResponder.insertNewline(_:)))
        window?.makeFirstResponder(self)
        return true
    }
}

extension Project {
    /// What a track is called: its own name, or its kind with a number that grows away from the main track.
    func title(_ t: Int) -> String {
        let track = tracks[t], kind = track.kind
        if let name = track.name { return name }
        if track.isMain { return "Main" }
        let group = tracks.indices.filter { tracks[$0].kind == kind && !tracks[$0].isMain }, place = group.firstIndex(of: t)!
        return "\(kind.rawValue.capitalized) \(kind == .audio ? place + 1 : group.count - place)"
    }
}
