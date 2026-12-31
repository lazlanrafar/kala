import AppKit
import SwiftUI
import Testing
@testable import Goenting

/// Cards of the library: what a drop does, and the media grid. One at a time, since the pointer is shared.
@MainActor @Suite(.serialized)
struct LibraryTests {
    let video = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 10, fps: 30, width: 1920, height: 1080, hasAudio: true)
    let photo = Media(url: URL(filePath: "/p.png"), kind: .image, width: 100, height: 100)
    let song = Media(url: URL(filePath: "/a.m4a"), kind: .audio, seconds: 20, hasAudio: true)

    /// Main track 0-100 and 100-200, a photo over it, a song under it.
    func editor(_ change: (inout Project) -> Void = { _ in }) -> Editor {
        let e = Editor()
        e.edit { p in
            p.media = [video, photo, song]
            let main = p.tracks[0].id
            p.place(Clip(mediaID: video.id, duration: 100), on: main)
            p.place(Clip(mediaID: video.id, start: 100, duration: 100, sourceIn: 150), on: main)
            p.place(Clip(mediaID: photo.id, start: 20, duration: 50), on: nil)
            p.place(Clip(mediaID: song.id, duration: 300), on: nil)
            change(&p)
        }
        return e
    }
    func main(_ e: Editor) -> [Clip] { e.project.tracks[e.project.mainIndex].clips }
    func clip(_ e: Editor, _ media: Media) -> Clip { e.project.tracks.flatMap(\.clips).first { $0.mediaID == media.id }! }

    /// Drops a card and checks that one undo takes all of it back.
    func drop(_ card: LibraryCard, on clip: UUID?, at frame: Int, _ e: Editor, sourceLocation: SourceLocation = #_sourceLocation) {
        let before = e.project
        #expect(e.accepts(card, on: clip, at: frame), sourceLocation: sourceLocation)
        e.drop(card, on: clip, at: frame)
        let after = e.project, selection = e.selection
        #expect(after != before, sourceLocation: sourceLocation)
        e.undo()
        #expect(e.project == before, "one step", sourceLocation: sourceLocation)
        e.redo()
        #expect(e.project == after, sourceLocation: sourceLocation)
        e.selection = selection
    }

    // MARK: Drops

    @Test func aTextLandsAtTheFrame() {
        let e = editor(), style = TextStyle(string: "😂", size: 260)
        drop(.text(style), on: nil, at: 42, e)
        #expect(e.selected?.text == style && e.selected?.start == 42 && e.selected?.duration == 90)
        #expect(Editor().accepts(.text(style), on: nil, at: 0), "also in an empty project")
    }

    @Test func effectsAndFiltersGoOnThePictureUnderThePointer() {
        let e = editor(), layer = { e.addAdjustment(at: 0); return e.selection.first! }()
        for id in [main(e)[1].id, clip(e, photo).id, layer] {
            e.selection = [main(e)[0].id]
            drop(.effect(.punchIn), on: id, at: 0, e)
            #expect(e.selection == [id] && e.selected?.effects.map(\.kind) == [.punchIn] && e.selected?.effects[0].amount == 0.15)
            drop(.filter(.mono), on: id, at: 0, e)
            #expect(e.selected?.look == .mono)
        }
        #expect(main(e)[0].effects.isEmpty && main(e)[0].look == .none, "the clip that was selected stays as it was")
        e.addText(TextStyle(), at: 0)
        for id in [nil, clip(e, song).id, e.selection.first!, UUID()] { for card in [LibraryCard.effect(.shake), .filter(.mono)] { #expect(!e.accepts(card, on: id, at: 0)) } }
        #expect(!e.accepts(.effect(.scribble), on: layer, at: 0), "a layer has no face")
        let before = e.project
        e.drop(.filter(.night), on: clip(e, song).id, at: 0)
        #expect(e.project == before)
        e.edit { p in for t in p.tracks.indices { p.tracks[t].locked = true } }
        #expect(!e.accepts(.filter(.mono), on: main(e)[0].id, at: 0) && !e.accepts(.transition(.wipe), on: nil, at: 100))
    }

    @Test func aScribbleStartsItsFaceSearch() {
        let e = editor(), id = main(e)[0].id
        e.drop(.effect(.scribble), on: id, at: 0)
        let effect = e.project.clip(id)!.effects[0]
        #expect(effect.color == "#FFFFFF" && FaceSearch.shared.running[effect.id] != nil)
        FaceSearch.shared.cancel(effect.id)
    }

    @Test func aTransitionGoesOnTheNearestCut() {
        let e = editor { p in p.place(Clip(mediaID: video.id, start: 200, duration: 60), on: p.tracks[p.mainIndex].id) }
        drop(.transition(.wipe), on: nil, at: 120, e)
        #expect(main(e).map { $0.transition?.kind } == [nil, .wipe, nil] && e.selection == [main(e)[1].id])
        drop(.transition(.push), on: main(e)[1].id, at: 180, e)
        #expect(main(e).map { $0.transition?.kind } == [nil, .wipe, .push])
        e.edit { p in p.tracks[p.mainIndex].clips[2].transition?.seconds = 2 }
        e.drop(.transition(.zoom), on: main(e)[2].id, at: 199)
        #expect(main(e)[2].transition == Transition(kind: .zoom, seconds: 2), "it keeps the length")
        for id in [clip(e, photo).id, clip(e, song).id] { #expect(!e.accepts(.transition(.wipe), on: id, at: 20)) }
        #expect(!Editor().accepts(.transition(.wipe), on: nil, at: 0))
    }

    @Test func anAdjustmentLayerStartsAtTheFrame() {
        let e = editor()
        drop(.adjustment, on: nil, at: 30, e)
        #expect(e.selected?.adjustment == true && e.selected?.start == 30)
        #expect(!e.accepts(.adjustment, on: nil, at: 300) && !Editor().accepts(.adjustment, on: nil, at: 0))
    }

    @Test func cardsTravelOverAPasteboard() throws {
        for card in [LibraryCard.text(TextStyle(string: "a")), .effect(.shake), .transition(.whip), .filter(.amber), .adjustment] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setData(try JSONEncoder().encode(card), forType: LibraryCard.type)
            #expect("\(try #require(LibraryCard(board)))" == "\(card)")
        }
    }

    // MARK: I, O, E and X

    @Test func aRangeIsMarkedAndInserted() {
        let e = editor(), ranges = LibraryRanges.shared, before = main(e)
        defer { ranges.pointer = nil }
        #expect(["i", "o", "e", "x"].allSatisfy { !e.libraryKey($0) }, "no card under the pointer")
        ranges.pointer = (photo.id, 0)
        #expect(!e.libraryKey("i"))
        ranges.pointer = (video.id, 2)
        #expect(!e.libraryKey("q") && e.libraryKey("i") && ranges.ranges[video.id] == Span(start: 2, end: 10))
        ranges.pointer = (video.id, 3)
        #expect(e.libraryKey("o") && ranges.ranges[video.id] == Span(start: 2, end: 3))
        ranges.pointer = (video.id, 5)
        #expect(e.libraryKey("i") && ranges.ranges[video.id] == Span(start: 5, end: 10), "a start after the end lets the end go")
        ranges.pointer = (video.id, 6)
        _ = e.libraryKey("o")
        e.preview.seek(40)
        #expect(e.libraryKey("e"))
        #expect(main(e).map(\.start) == [0, 40, 70, 130] && main(e).map(\.duration) == [40, 30, 60, 100] && main(e)[1].sourceIn == 150, "in the middle of a clip, exactly at the playhead")
        #expect(e.selection == [main(e)[1].id] && e.preview.frame == 70, "the next one goes right after it")
        e.undo()
        #expect(main(e) == before)
        #expect(e.libraryKey("x") && ranges.ranges[video.id] == nil)
        e.preview.seek(100)
        _ = e.libraryKey("e")
        #expect(main(e).map(\.start) == [0, 100, 400] && main(e)[1].duration == 300, "the whole file, on a cut")
        // A sound goes on an audio track and moves nothing.
        (ranges.pointer, ranges.ranges[song.id]) = ((song.id, 1), Span(start: 1, end: 2))
        let pictures = main(e)
        e.preview.seek(500)
        _ = e.libraryKey("e")
        #expect(main(e) == pictures && e.selected?.start == 500 && e.selected?.sourceIn == 30 && e.selected?.duration == 30 && e.preview.frame == 500)
        ranges.ranges[song.id] = nil
    }

    @Test func anInsertMakesRoomWithoutTheMagnetToo() {
        let e = editor { p in p.magnet = false; p.tracks[p.mainIndex].clips[1].start = 150 }
        e.preview.seek(50)
        e.insert(video, Span(start: 0, end: 1))
        #expect(main(e).map(\.start) == [0, 50, 80, 150], "the gap takes it up")
        e.preview.seek(10)
        e.insert(video, Span(start: 0, end: 2))
        #expect(main(e).map(\.start) == [0, 10, 70, 110, 140, 190])
        e.edit { $0.tracks[$0.mainIndex].locked = true }
        let locked = main(e)
        e.insert(video, Span(start: 0, end: 1))
        #expect(main(e) == locked && e.selected != nil)
    }

    @Test func detachedSoundStaysWithItsPictureOnInsert() {
        let e = editor { p in p.remove(Set(p.tracks.filter { !$0.isMain }.flatMap(\.clips).map(\.id))) }
        e.selection = [main(e)[0].id]
        e.detachSound()
        e.preview.seek(40)
        e.insert(video, Span(start: 8, end: 9))
        let sounds = e.project.tracks.first { $0.kind == .audio }!.clips
        #expect(sounds.map(\.start) == [0, 70] && sounds.map(\.sourceIn) == [0, 40] && main(e)[2].sourceIn == 40)
    }

    @Test func anInsertIntoAnEmptyProjectTakesItsFrameRate() {
        let e = Editor(), film = Media(url: URL(filePath: "/f.mov"), kind: .video, seconds: 4, fps: 25)
        e.edit { $0.media = [film] }
        e.insert(film, Span(start: 1, end: 3))
        #expect(e.project.rate == .r25 && main(e).map(\.duration) == [50] && main(e)[0].sourceIn == 25)
    }

    // MARK: Several files

    @Test func filesAreAddedInOrderAsOneStep() {
        let e = editor(), before = e.project
        e.preview.seek(10)
        e.add([video, photo, song, song])
        #expect(main(e).suffix(2).map(\.mediaID) == [video.id, photo.id] && main(e).suffix(2).map(\.start) == [200, 500])
        let sounds = e.project.tracks.flatMap(\.clips).filter { e.selection.contains($0.id) && $0.mediaID == song.id }.map(\.start)
        #expect(sounds == [10, 610] && e.selection.count == 4)
        e.undo()
        #expect(e.project == before)
    }

    @Test func onlyUnusedFilesLeaveTheProject() {
        let e = editor { $0.media.append(Media(url: URL(filePath: "/new.mov"), kind: .video, seconds: 1)) }
        #expect(e.unused(e.project.media).map(\.name) == ["new.mov"])
        e.remove(e.project.media)
        #expect(e.project.media.map(\.id) == [video.id, photo.id, song.id])
    }

    @Test func usedPartsAreSecondsOfTheFile() {
        let e = editor { p in p.tracks[p.mainIndex].clips[1].speed = 1.5 }
        #expect(e.project.usedParts[video.id]!.map(\.start) == [0, 5])
        #expect(abs(e.project.usedParts[video.id]![1].end - 10) < 0.001)
        let path = PartBars(parts: [Span(start: 5, end: 10), Span(start: 9.999, end: 10)], seconds: 10).path(in: CGRect(x: 0, y: 0, width: 100, height: 2))
        #expect(path.boundingRect == CGRect(x: 50, y: 0, width: 50, height: 2) && path.contains(CGPoint(x: 98.5, y: 1)))
    }

    @Test func selectionWorksLikeTheFinder() {
        let shelf = MediaShelf(), files = (0..<6).map { Media(url: URL(filePath: "/\($0).mov"), kind: .video) }
        shelf.items = files
        func picked() -> [Int] { files.indices.filter { shelf.picks.contains(files[$0].id) } }
        shelf.click(files[1].id)
        shelf.click(files[4].id, .shift)
        #expect(picked() == [1, 2, 3, 4])
        shelf.click(files[2].id, .shift)
        #expect(picked() == [1, 2], "from the same start")
        shelf.click(files[5].id, .command)
        shelf.click(files[1].id, .command)
        #expect(picked() == [2, 5] && shelf.targets(files[5]) == [files[2], files[5]] && shelf.targets(files[0]) == [files[0]])
        shelf.items.removeLast()
        #expect(shelf.targets(files[2]) == [files[2]], "a file that a search hides is left alone")
        shelf.click(files[0].id)
        #expect(picked() == [0])
    }

    // MARK: The views

    /// Remembers a drag instead of starting it.
    final class Host<V: SwiftUI.View>: NSHostingView<V> {
        var dragged: [NSDraggingItem] = []
        let session = NSDraggingSession()
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: NSDraggingSource) -> NSDraggingSession {
            dragged = items
            return session
        }
    }

    /// Buttons only listen in a window that is on screen. This one is far outside of it and is never the key window.
    final class Outside: NSWindow { override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame } }

    func show<V: SwiftUI.View>(_ view: V, _ width: Double = 560, _ height: Double = 560) async throws -> Host<some SwiftUI.View> {
        let host = Host(rootView: view.modifier(PanelStyle()).foregroundStyle(Theme.text).font(.system(size: 12)).tint(Theme.accent).environment(\.colorScheme, .dark))
        let window = Outside(contentRect: CGRect(x: -20000, y: -20000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        WindowTests.windows.append(window)
        try await Task.sleep(for: .milliseconds(400))
        return host
    }

    func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) } }

    func event(_ type: NSEvent.EventType, _ point: CGPoint, _ view: NSView, clicks: Int = 1, _ keys: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: keys, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    func shot(_ view: NSView, _ name: String) throws {
        if ProcessInfo.processInfo.environment["GOENTING_RENDER"] != nil { try WindowTests().save(view, name) }
    }

    @Test func theGridSelectsDragsAndSkims() async throws {
        let files = WindowTests()
        defer { try? FileManager.default.removeItem(at: files.folder); LibraryRanges.shared.pointer = nil }
        let e = Editor(), p = try files.project()
        e.edit { $0 = p }
        let film = p.media[0], shelf = MediaShelf(), host = try await show(MediaGrid(editor: e, audio: false, side: { SideButton(name: "Import", active: true) {} }, shelf: shelf))
        let cards = all(MediaSurface.self, in: host).sorted { ($0.convert($0.bounds, to: nil).minY, $1.convert($1.bounds, to: nil).minX) > ($1.convert($1.bounds, to: nil).minY, $0.convert($0.bounds, to: nil).minX) }
        #expect(cards.compactMap(\.media?.id) == [p.media[0].id, p.media[1].id, p.media[3].id])
        func press(_ i: Int, _ keys: NSEvent.ModifierFlags = [], clicks: Int = 1) {
            let middle = CGPoint(x: cards[i].bounds.midX, y: cards[i].bounds.midY)
            #expect(host.hitTest(host.superview!.convert(cards[i].convert(middle, to: nil), from: nil)) === cards[i])
            cards[i].mouseDown(with: event(.leftMouseDown, middle, cards[i], clicks: clicks, keys))
            cards[i].mouseUp(with: event(.leftMouseUp, middle, cards[i], clicks: clicks, keys))
        }
        press(0)
        press(2, .command)
        #expect(shelf.picks == [p.media[0].id, p.media[3].id])
        // The same press can start a drag of both.
        cards[0].mouseDown(with: event(.leftMouseDown, CGPoint(x: 5, y: 5), cards[0]))
        #expect(shelf.picks.count == 2)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects(cards[0].dragItems(shelf.targets(film)).map { $0.item as! NSPasteboardWriting })
        #expect(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] == [p.media[0].url, p.media[3].url])
        cards[0].mouseUp(with: event(.leftMouseUp, CGPoint(x: 5, y: 5), cards[0]))
        #expect(shelf.picks == [film.id], "a plain click ends with one")
        press(2, .shift)
        #expect(shelf.picks.count == 3)
        // Empty space, beside and under the cards.
        for point in [CGPoint(x: 540, y: 500), CGPoint(x: 300, y: 540)] {
            press(1)
            let place = CGPoint(x: point.x, y: host.isFlipped ? point.y : 560 - point.y), under = host.hitTest(host.superview!.convert(place, from: host))
            #expect(under is ShelfGround, "\(point) \(String(describing: under))")
            under?.mouseDown(with: event(.leftMouseDown, place, host))
            #expect(shelf.picks.isEmpty)
        }
        func key(_ text: String) -> NSEvent { NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: host.window!.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)! }
        #expect(host.window!.performKeyEquivalent(with: key("a")) && shelf.picks.count == 3)
        shelf.clear()
        host.window!.makeFirstResponder(nil)
        _ = host.window!.performKeyEquivalent(with: key("a"))
        #expect(shelf.picks.isEmpty, "without the focus it is about the timeline")
        // The menu of a card.
        // SwiftUI holds the menu, so the click has to get past the surface to it.
        #expect(cards[0].menu(for: event(.rightMouseDown, CGPoint(x: 9, y: 9), cards[0])) == nil && host.menu(for: event(.rightMouseDown, CGPoint(x: 9, y: 9), cards[0]))?.items.isEmpty == false)
        // Skim and mark.
        let start = e.project
        cards[0].mouseMoved(with: event(.mouseMoved, CGPoint(x: cards[0].bounds.width * 0.25, y: 40), cards[0]))
        #expect(LibraryRanges.shared.pointer?.media == film.id && abs(LibraryRanges.shared.pointer!.seconds - 5) < 0.1 && e.libraryKey("i"))
        cards[0].mouseMoved(with: event(.mouseMoved, CGPoint(x: cards[0].bounds.width * 0.6, y: 40), cards[0]))
        #expect(e.libraryKey("o") && e.project == start && e.preview.frame == 0)
        press(0)
        try await Task.sleep(for: .milliseconds(1200))
        try shot(host, "grid")
        cards[0].mouseExited(with: event(.mouseMoved, .zero, cards[0]))
        #expect(LibraryRanges.shared.pointer == nil && !e.libraryKey("e"))
        LibraryRanges.shared.ranges[film.id] = nil
        // Double-click adds.
        press(0, clicks: 2)
        #expect(main(e).last?.mediaID == film.id && main(e).count == start.tracks[start.mainIndex].clips.count + 1)
    }

    @Test func quickSkimmingReadsOnlyTheNewestPlace() async throws {
        let files = WindowTests()
        defer { try? FileManager.default.removeItem(at: files.folder) }
        let p = try files.project(), skimmer = Skimmer(p.media[0])
        for i in 0..<200 { skimmer.show(Double(i) / 10) }
        for _ in 0..<100 where skimmer.image == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(skimmer.image != nil && skimmer.reads <= 2 && skimmer.seconds == 19.9)
    }

    func everyCardCanBeDragged() async throws {
        let e = Editor(), memes = MemeStore(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)) { _ in throw MemeError("offline") }
        defer { try? FileManager.default.removeItem(at: memes.folder) }
        for (tab, emoji, at, want) in [(.text, false, CGPoint(x: 70, y: 100), "text"), (.stickers, true, CGPoint(x: 170, y: 130), "text"), (.effects, false, CGPoint(x: 70, y: 130), "effect"), (.transitions, false, CGPoint(x: 70, y: 130), "transition"),
                                       (.filters, false, CGPoint(x: 70, y: 130), "filter"), (.adjustment, false, CGPoint(x: 70, y: 100), "adjustment")] as [(LibraryPanel.Tab, Bool, CGPoint, String)] {
            let host = try await show(LibraryPanel(editor: e, memes: memes, tab: tab, emoji: emoji))
            try shot(host, "cards-\(tab.rawValue)")
            host.window!.orderFrontRegardless()
            defer { host.window!.orderOut(nil) }
            let from = CGPoint(x: at.x, y: host.isFlipped ? at.y : 560 - at.y)
            host.window!.sendEvent(event(.leftMouseDown, from, host))
            for step in 1...6 {
                host.window!.sendEvent(event(.leftMouseDragged, CGPoint(x: from.x + Double(step) * 4, y: from.y), host))
                try await Task.sleep(for: .milliseconds(20))
            }
            host.window!.sendEvent(event(.leftMouseUp, CGPoint(x: from.x + 24, y: from.y), host))
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.writeObjects(host.dragged.compactMap { $0.item as? NSPasteboardWriting })
            let card = LibraryCard(board)
            #expect(card.map { "\($0)".hasPrefix(want) } == true, "\(tab): \(host.dragged.count) \(board.types ?? [])")
        }
        #expect(e.project.duration == 0, "a drag is no click")
    }

    @Test func fiveHundredFilesStaySmooth() async throws {
        let e = Editor()
        e.edit { p in
            p.media = (0..<500).map { Media(url: URL(filePath: "/none/\($0).mov"), kind: .video, seconds: 60, fps: 30, width: 1920, height: 1080) }
            for i in 0..<500 { p.tracks[0].clips.append(Clip(mediaID: p.media[i].id, start: i * 30, duration: 30)) }
        }
        let shelf = MediaShelf(), host = try await show(MediaGrid(editor: e, audio: false, side: {}, shelf: shelf)), clock = ContinuousClock()
        let cards = all(MediaSurface.self, in: host)
        #expect(!cards.isEmpty && cards.count < 100, "only the cards on show exist")
        // What the grid costs after a change, without the change itself.
        func turn(_ change: () -> Void) async -> Duration {
            await Task.yield()
            change()
            return clock.measure { RunLoop.main.run(until: .now); host.layoutSubtreeIfNeeded(); host.displayIfNeeded() }
        }
        var times: [String: [Duration]] = [:]
        for i in 0..<20 {
            for (name, change) in [("pick", { shelf.click(cards[i % 4].media!.id) }), ("edit", { e.edit { $0.markers.append(Marker(frame: i)) } }),
                                   ("skim", { cards[0].hover(Double(i) / 20) })] as [(String, () -> Void)] { times[name, default: []].append(await turn(change)) }
        }
        let middle = times.mapValues { $0.sorted()[10] }
        // Wide limits: this also runs in debug builds on a busy Mac.
        #expect(middle.values.allSatisfy { $0 < .milliseconds(250) }, "\(middle)")
        if ProcessInfo.processInfo.environment["GOENTING_RENDER"] != nil { print("LIBRARY", middle) }
        cards[0].hover(nil)
    }
}

/// It puts windows in front, which takes the keyboard focus from tests that type.
extension TypingTests {
    @MainActor struct CardDragTests {
        @Test func everyCardCanBeDragged() async throws { try await LibraryTests().everyCardCanBeDragged() }
    }
}
