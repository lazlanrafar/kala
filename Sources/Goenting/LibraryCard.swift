import AppKit

/// A card of the library that can be dragged to the timeline. Files travel as their URL instead.
enum LibraryCard: Codable {
    case text(TextStyle), effect(Effect.Kind), transition(Transition.Kind), filter(Look), adjustment

    static let type = NSPasteboard.PasteboardType("com.lazlanrafar.goenting.card")

    var provider: NSItemProvider {
        let provider = NSItemProvider(), data = try? JSONEncoder().encode(self)
        provider.registerDataRepresentation(forTypeIdentifier: Self.type.rawValue, visibility: .ownProcess) { done in done(data, nil); return nil }
        return provider
    }

    init?(_ pasteboard: NSPasteboard) {
        guard let data = pasteboard.data(forType: Self.type), let card = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = card
    }
}

extension Editor {
    /// Whether a card can land there. The timeline asks this for every move of the pointer.
    func accepts(_ card: LibraryCard, on clip: UUID?, at frame: Int) -> Bool { false }

    /// Puts a card from the library on a clip or at a moment. `clip` is the one under the pointer.
    func drop(_ card: LibraryCard, on clip: UUID?, at frame: Int) {}

    /// I, O and the insert key while the pointer is over a file in the library. Returns whether the key was used.
    func libraryKey(_ key: String) -> Bool { false }
}
