import SwiftUI

/// The face of a button that opens a menu, in the look of the buttons beside it. Goes with `faceMenu`.
struct MenuFace: View {
    var title: String?
    var icon: String?
    var kind = KalaButtonStyle.Kind.quiet
    /// Something in the menu is in use.
    var on = false
    var height = 32.0
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        let lit = hovering && enabled
        HStack(spacing: 7) {
            if let icon { Image(systemName: icon) }
            if let title { Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180).fixedSize(horizontal: true, vertical: false); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }
        }
        .fontWeight(kind == .main ? .semibold : .medium).foregroundStyle(kind == .main ? Theme.onAccent : on ? Theme.accent : Theme.text)
        .padding(.horizontal, title == nil || kind == .plain ? 8 : 12).frame(minWidth: 32).frame(height: height)
        .background(kind == .main ? (lit ? Theme.accentHover : Theme.accent) : kind == .quiet ? (lit ? Theme.hover : Theme.control) : lit ? Theme.control : .clear, in: .rect(cornerRadius: Theme.rControl))
        .contentShape(.rect).onHover { hovering = $0 }
    }
}
extension View {
    func faceMenu() -> some View { menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(.link) }
    /// The ground and the text of a sheet: a sheet takes neither from its page.
    func sheetStyle() -> some View { background(Theme.panel).foregroundStyle(Theme.text).font(.system(size: 13)).tint(Theme.accent) }
}

/// One of several in a form: what is chosen, in a field that opens the others.
struct Choice<Value: Hashable>: View {
    let name: String
    @Binding var value: Value
    let options: [(name: String, value: Value)]

    var body: some View {
        LabeledContent(name) {
            Menu { Picker(name, selection: $value) { ForEach(options, id: \.value) { Text($0.name).tag($0.value) } }.pickerStyle(.inline).labelsHidden() } label: {
                HStack(spacing: 8) {
                    Text(options.first { $0.value == value }?.name ?? "").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim)
                }
                .padding(.horizontal, 10).frame(height: 28).background(Theme.control, in: .rect(cornerRadius: Theme.rControl)).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).pointerStyle(.link).accessibilityLabel(name)
        }
    }
}

/// A round word that does something, such as a tag.
struct Chip: View {
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(text).lineLimit(1).truncationMode(.middle).padding(.horizontal, 12).frame(height: 27).background(hovering ? Theme.hover : Theme.control, in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(.pointing).onHover { hovering = $0 }
    }
}

/// One line that tells how something is, with one step at its end.
struct Strip<Content: View>: View {
    var icon: String
    var color = Theme.text
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 10) { Image(systemName: icon).foregroundStyle(color); content }
            .padding(.horizontal, 16).padding(.vertical, 9).frame(maxWidth: .infinity, minHeight: 38, alignment: .leading).background(Theme.header, in: .rect(cornerRadius: Theme.rPanel))
    }
}

/// Puts what does not fit in a line on the next one.
struct Lines: Layout {
    var gap = 6.0
    private func places(_ width: Double, _ views: Subviews) -> (all: [CGRect], size: CGSize) {
        var x = 0.0, y = 0.0, high = 0.0, all: [CGRect] = []
        for view in views {
            let size = view.sizeThatFits(.init(width: width, height: nil))
            if x > 0, x + size.width > width { (x, y, high) = (0, y + high + gap, 0) }
            all.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            (x, high) = (x + size.width + gap, max(high, size.height))
        }
        return (all, CGSize(width: all.map(\.maxX).max() ?? 0, height: y + high))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(proposal.width ?? .infinity, subviews).size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(bounds.width, subviews).all) { view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: .init(place.size)) }
    }
}

/// "1 file", "4,199 files".
func counted(_ n: Int, _ noun: String) -> String { "\(n.formatted(.number.locale(Locale(identifier: "en_US")))) \(noun)\(n == 1 ? "" : "s")" }
