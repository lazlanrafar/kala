import SwiftUI

/// The part of Kala that something belongs to.
enum Part: String, CaseIterable, Codable { case studio = "Studio", photo = "Photo", archive = "Archive"
    var icon: String { switch self { case .studio: Module.studio.icon; case .photo: Module.photo.icon; case .archive: Module.archive.icon } }
}

/// The state of a piece of work, always shown with its word.
struct WorkState: Hashable {
    enum Kind { case plain, good, warn, bad }
    var kind = Kind.plain
    let text: String
    static let away = WorkState(kind: .warn, text: "Drive not connected")
    var icon: String? { switch kind { case .plain: nil; case .good: "checkmark"; case .warn, .bad: "exclamationmark.triangle" } }
    var color: Color { switch kind { case .plain: Theme.dim; case .good: Theme.good; case .warn: Theme.warn; case .bad: Theme.bad } }
}

/// A piece of work as a card or a row. The form of its picture tells the part before the word does: one frame is a video, three photos are a folder, four frames are moments.
struct WorkCard<Actions: View>: View {
    let part: Part
    let name: String
    /// One for a video, up to three for a folder, up to four for moments. nil while a picture is loaded or when there is none.
    let pictures: [NSImage?]
    var state: WorkState
    /// Such as "2 hours ago".
    let when: String
    var length: String?
    /// Where the playhead was, 0 to 1. Only shown on a large card.
    var played: Double?
    /// The word of the part, where parts are mixed.
    var marked = true
    var asList = false
    /// Fills the height it is given.
    var large = false
    /// Size of the name.
    var title = 13.0
    var selected = false
    let open: () -> Void
    @ViewBuilder let menu: Actions
    @State private var hovering = false

    var body: some View {
        Group {
            if asList { row } else {
                VStack(alignment: .leading, spacing: 7) {
                    Button(action: open) {
                        Group { if large { cover } else { cover.aspectRatio(1.6, contentMode: .fit) } }
                            .overlay(alignment: .topLeading) { if marked { tag { Label(part.rawValue, systemImage: part.icon).labelStyle(TagLabel()) } } }
                            .overlay(alignment: .bottomTrailing) { if let length { tag { Text(length).monospacedDigit() } } }
                            .overlay(alignment: .bottom) { if large, let played { progress(played) } }
                            .clipShape(.rect(cornerRadius: Theme.rPicture))
                            .overlay { if hovering || selected { RoundedRectangle(cornerRadius: Theme.rPicture).strokeBorder(Theme.accent, lineWidth: 2) } }
                            .contentShape(.rect)
                    }
                    .buttonStyle(.pointing).accessibilityLabel("Open \(name)")
                    .overlay(alignment: .topTrailing) { more.padding(6).opacity(hovering ? 1 : 0) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(.system(size: title, weight: .semibold)).lineLimit(1)
                        // On a narrow card the state says more than the time.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) { if !state.text.isEmpty { stateText; if !when.isEmpty { Text("·") } }; Text(when) }
                            if state.text.isEmpty { Text(when) } else { stateText }
                        }
                        .font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
                    }
                }
            }
        }
        .onHover { hovering = $0 }.help([name, when].filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityElement(children: .contain).accessibilityLabel([name, part.rawValue, state.text, when].filter { !$0.isEmpty }.joined(separator: ", "))
        .contextMenu { menu }
    }

    private var row: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                cover.frame(width: 64, height: 40).clipShape(.rect(cornerRadius: 4))
                Text(name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                if marked { Label(part.rawValue, systemImage: part.icon).labelStyle(TagLabel()).foregroundStyle(Theme.dim).frame(width: 90, alignment: .leading) }
                stateText.frame(width: 170, alignment: .leading)
                Text(length ?? "").monospacedDigit().foregroundStyle(Theme.dim).frame(width: 60, alignment: .trailing)
                Text(when).foregroundStyle(Theme.dim).frame(width: 110, alignment: .trailing)
                Color.clear.frame(width: 28)
            }
            .padding(.horizontal, 8).frame(height: 52).background(hovering || selected ? Theme.header : .clear, in: .rect(cornerRadius: Theme.rPicture)).contentShape(.rect)
        }
        .buttonStyle(.pointing).overlay(alignment: .trailing) { more.padding(.trailing, 8).opacity(hovering ? 1 : 0) }
    }

    private var stateText: some View {
        HStack(spacing: 4) { if let icon = state.icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }; Text(state.text).fontWeight(state.kind == .plain ? .regular : .medium) }.foregroundStyle(state.color).lineLimit(1)
    }

    private var cover: some View {
        GeometryReader { area in
            let (w, h) = (area.size.width, area.size.height)
            switch part {
            case .studio: picture(0).frame(width: w, height: h).clipped()
            case .photo where pictures.count > 1:
                HStack(spacing: 2) {
                    picture(0).frame(width: (w - 2) * 0.655, height: h).clipped()
                    VStack(spacing: 2) { ForEach(1..<min(3, pictures.count), id: \.self) { picture($0).frame(width: (w - 2) * 0.345, height: pictures.count > 2 ? (h - 2) / 2 : h).clipped() } }
                }
            case .archive where pictures.count > 1:
                let side = CGSize(width: (w - 2) / 2, height: pictures.count > 2 ? (h - 2) / 2 : h)
                VStack(spacing: 2) { ForEach(0..<(pictures.count > 2 ? 2 : 1), id: \.self) { r in HStack(spacing: 2) { ForEach(0..<2, id: \.self) { c in cell(r * 2 + c).frame(width: side.width, height: side.height).clipped() } } } }
            default: picture(0).frame(width: w, height: h).clipped()
            }
        }
        .background(Theme.control)
    }
    @ViewBuilder private func cell(_ i: Int) -> some View { if pictures.indices.contains(i) { picture(i) } else { Theme.control } }
    @ViewBuilder private func picture(_ i: Int) -> some View {
        // Over a ground that takes the size: a picture that fills reports its own, and would stand off its middle.
        Theme.control.overlay { if pictures.indices.contains(i), let image = pictures[i] { Image(nsImage: image).resizable().scaledToFill() } else { Image(systemName: part.icon).font(.title3).foregroundStyle(Theme.dim) } }.clipped()
    }

    private func tag(@ViewBuilder _ content: () -> some View) -> some View {
        content().font(.system(size: 11, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.7), in: .rect(cornerRadius: 4)).padding(6)
    }
    private func progress(_ share: Double) -> some View {
        GeometryReader { area in Rectangle().fill(.white.opacity(0.2)).overlay(alignment: .leading) { Rectangle().fill(Theme.color(0x00C1CD)).frame(width: area.size.width * share) } }.frame(height: 3)
    }
    private var more: some View {
        Menu { menu } label: { Image(systemName: "ellipsis").foregroundStyle(asList ? Theme.text : .white).frame(width: 26, height: 22).background(asList ? AnyShapeStyle(.clear) : AnyShapeStyle(.black.opacity(0.7)), in: .rect(cornerRadius: 4)) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(.link).accessibilityLabel("More for \(name)")
    }
}

private struct TagLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { HStack(spacing: 4) { configuration.icon.font(.system(size: 10)); configuration.title } }
}

extension Date {
    /// "2 hours ago", "Yesterday", "Monday" or "24 Dec", with the year when it was long ago.
    func ago(_ now: Date = .now) -> String {
        let calendar = Calendar.current, minutes = Int(now.timeIntervalSince(self) / 60)
        if minutes < 1 { return "Just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        if calendar.isDate(self, inSameDayAs: now) { return minutes < 120 ? "1 hour ago" : "\(minutes / 60) hours ago" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: self), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 { return "Yesterday" }
        if (2..<7).contains(days) { return formatted(.dateTime.weekday(.wide)) }
        return days < 300 ? formatted(.dateTime.day().month(.abbreviated)) : formatted(.dateTime.day().month(.abbreviated).year())
    }
}
