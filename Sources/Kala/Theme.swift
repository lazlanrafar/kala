import SwiftUI

/// The colours and sizes of `designs/kala/theme.css`. Every colour has a dark and a light value and follows the appearance of the window it is drawn in.
enum Theme {
    static let window = pair(0x0C0C0D, 0xE9E9EC), panel = pair(0x1B1B1D, 0xFFFFFF), header = pair(0x262629, 0xF3F3F5), control = pair(0x2F2F33, 0xE7E7EB)
    static let hover = pair(0x3A3A3F, 0xDADAE0), raised = pair(0x4B4B52, 0xFFFFFF), line = pair(0x333338, 0xDCDCE1), edge = pair(0x707078, 0x85858E)
    static let text = pair(0xE6E6E8, 0x1E1E21), dim = pair(0x9A9AA0, 0x5F5F67)
    static let accent = pair(0x00C1CD, 0x00737B), accentHover = pair(0x29D3DD, 0x005F66), onAccent = pair(0x06181A, 0xFFFFFF), accentPale = pair(0x0D3337, 0xD6F0F2)
    static let good = pair(0x5FD08A, 0x1C7A3F), warn = pair(0xFFB04A, 0x955800), bad = pair(0xFF7A70, 0xC0342A)
    /// Ground, quiet parts and what is taken away, in the pictures that show a feature.
    static let demo = pair(0x131315, 0xE4E4E8), demoQuiet = pair(0x5A5A62, 0xA9A9B2), demoCut = pair(0x5A2A2A, 0xE3A6A1)

    /// Under a button of a bar that is pointed at or on, also on the window.
    static let lit = pair(0x2F2F33, 0xDADAE0)
    /// Thin lines between parts of a panel, and wells in it.
    static let seam = Color(nsColor: NSColor(name: nil) { .black.withAlphaComponent(isDark($0) ? 0.4 : 0.1) })
    static let shadow = Color(nsColor: NSColor(name: nil) { .black.withAlphaComponent(isDark($0) ? 0.5 : 0.2) })
    /// The same in both themes: the accent on pictures and clips, and the ground around pictures whose colours are judged.
    static let bright = color(0x00C1CD), stage = color(0x1B1B1D)

    static func isDark(_ look: NSAppearance) -> Bool { look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    /// For AppKit views, which draw with the appearance that is current.
    static func nsPair(_ dark: UInt32, _ light: UInt32) -> NSColor {
        NSColor(name: nil) { isDark($0) ? ns(dark) : ns(light) }
    }
    static func pair(_ dark: UInt32, _ light: UInt32) -> Color { Color(nsColor: nsPair(dark, light)) }
    /// The same in both themes: for what stands on pictures.
    static func color(_ hex: UInt32) -> Color { Color(nsColor: ns(hex)) }
    private static func ns(_ hex: UInt32) -> NSColor { NSColor(srgbRed: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1) }

    /// Corners.
    static let rControl = 5.0, rPicture = 6.0, rPanel = 8.0, rCard = 10.0
}

/// The accent on the controls of the system. A plain colour for each theme: with one that changes by itself, a pop-up button keeps the look of the theme before.
private struct AccentTint: ViewModifier {
    @Environment(\.colorScheme) private var look
    func body(content: Content) -> some View { content.tint(look == .dark ? Theme.bright : Theme.color(0x00737B)) }
}
extension View { func accentTint() -> some View { modifier(AccentTint()) } }

/// What the user chose under View, Theme. It holds for all windows, menus and dialogs of the app.
enum Appearance: String, CaseIterable {
    case dark = "Dark", light = "Light", system = "Match System"
    static let key = "theme"

    var icon: String { switch self { case .dark: "moon"; case .light: "sun.max"; case .system: "display" } }
    static var chosen: Appearance { UserDefaults.standard.string(forKey: key).flatMap(Appearance.init) ?? .dark }

    @MainActor func apply() { NSApp.appearance = switch self { case .dark: NSAppearance(named: .darkAqua); case .light: NSAppearance(named: .aqua); case .system: nil } }
}

/// The three choices, for a menu.
struct ThemePicker: View {
    @AppStorage(Appearance.key) private var theme = Appearance.dark

    var body: some View {
        Picker("Theme", selection: Binding(get: { theme }, set: { theme = $0; $0.apply() })) { ForEach(Appearance.allCases, id: \.self) { Label($0.rawValue, systemImage: $0.icon) } }
    }
}
