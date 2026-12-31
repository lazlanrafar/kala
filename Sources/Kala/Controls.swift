import SwiftUI

/// The buttons of the design: one main button in a view, quiet ones beside it, and links in rows. The label is only text or a `Label`.
struct KalaButtonStyle: PrimitiveButtonStyle {
    enum Kind { case main, quiet, plain, link }
    let kind: Kind
    var height = 32.0
    /// What it opens is open: the ground stays.
    var lit = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        // Switched off, the main button looks like the others: its dark label on a pale accent could not be read.
        let on = hovering && enabled, kind = self.kind == .main && !enabled ? .quiet : self.kind
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.labelStyle(KalaLabelStyle()).fontWeight(self.kind == .main ? .semibold : .medium).lineLimit(1)
                .underline(kind == .link && on)
                .foregroundStyle(kind == .main ? Theme.onAccent : kind == .link ? Theme.accent : Theme.text)
                .padding(.horizontal, kind == .link ? 0 : kind == .plain ? 8 : 12).frame(height: kind == .link ? nil : height)
                .background(kind == .main ? (on ? Theme.accentHover : Theme.accent) : kind == .quiet ? (on ? Theme.hover : Theme.control) : kind == .plain && (on || lit) ? Theme.lit : .clear, in: .rect(cornerRadius: Theme.rControl))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).pointerStyle(enabled ? .link : nil).onHover { hovering = $0 }
    }
}
extension PrimitiveButtonStyle where Self == KalaButtonStyle {
    static var main: KalaButtonStyle { KalaButtonStyle(kind: .main) }
    static var quiet: KalaButtonStyle { KalaButtonStyle(kind: .quiet) }
    /// For panels and popovers, where room is short.
    static var small: KalaButtonStyle { KalaButtonStyle(kind: .quiet, height: 24) }
    /// Without a ground until the pointer is on it, for bars.
    static var bare: KalaButtonStyle { KalaButtonStyle(kind: .plain) }
    static var textLink: KalaButtonStyle { KalaButtonStyle(kind: .link) }
}

private struct KalaLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { HStack(spacing: 7) { configuration.icon; configuration.title } }
}

/// The head of a page: its name, one sentence about what it is for, and what can be done, with the main button last.
struct PageHead<Actions: View>: View {
    let title, about: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 24, weight: .semibold)).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                Text(about).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 12)
            actions
        }
        .frame(minHeight: 34)
    }
}
extension PageHead where Actions == EmptyView {
    init(title: String, about: String) { self.init(title: title, about: about) { EmptyView() } }
}

/// The ground of a text field, with the accent around it while it is typed in.
struct FieldStyle: ViewModifier {
    var focused = false
    var height = 32.0
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).padding(.horizontal, 10).frame(height: height).background(Theme.control, in: .rect(cornerRadius: Theme.rControl))
            .overlay { if focused { RoundedRectangle(cornerRadius: Theme.rControl).strokeBorder(Theme.accent) } }
    }
}

/// One of a few, as a row of words or icons.
struct Segments<Value: Hashable>: View {
    let label: String
    let values: [Value]
    @Binding var chosen: Value
    var height = 26.0
    var icon: ((Value) -> String)?
    let name: (Value) -> String

    var body: some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { value in
                Button { chosen = value } label: {
                    Group { if let icon { Image(systemName: icon(value)) } else { Text(name(value)) } }
                        .foregroundStyle(chosen == value ? Theme.text : Theme.dim).padding(.horizontal, 11).frame(height: height)
                        .background { if chosen == value { RoundedRectangle(cornerRadius: 4).fill(Theme.raised).shadow(color: .black.opacity(0.15), radius: 1, y: 1) } }
                        .contentShape(.rect)
                }
                .buttonStyle(.pointing).help(icon == nil ? "" : name(value)).accessibilityLabel(name(value)).accessibilityAddTraits(chosen == value ? .isSelected : [])
            }
        }
        .padding(2).background(Theme.control, in: .rect(cornerRadius: Theme.rControl)).accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

/// Things that need the user, side by side, each with one step.
struct NeedsRow: View {
    struct Need: Identifiable { let id: String; let icon: String; /** Markdown: the number or name is bold. */ let text: LocalizedStringKey; let action: String; let run: () -> Void }
    let needs: [Need]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(needs) { need in
                if need.id != needs.first?.id { Rectangle().fill(Theme.line).frame(width: 1) }
                HStack(spacing: 10) {
                    Image(systemName: need.icon)
                    Text(need.text).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button(need.action, action: need.run).buttonStyle(.textLink)
                }
                .padding(.horizontal, 14).frame(maxWidth: .infinity)
            }
        }
        .frame(height: 38).background(Theme.header, in: .rect(cornerRadius: Theme.rPanel))
    }
}

/// Nothing there yet: what it will look like, why it is empty, and the first step.
struct EmptyPage<Picture: View, Actions: View>: View {
    let title, text: String
    @ViewBuilder let picture: Picture
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            picture
            Text(title).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text(text).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 420)
            actions
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
