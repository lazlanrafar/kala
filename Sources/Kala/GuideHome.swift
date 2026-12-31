import SwiftUI

/// Everything Kala can do, by what one wants to do.
struct GuideHome: View {
    let home: Home
    @State var text = ""
    @State var chosen = "voice"
    @FocusState private var typing: Bool

    var body: some View {
        let found = Feature.matching(text), shown = found.first { $0.id == chosen } ?? found.first
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ViewThatFits(in: .horizontal) { head(260); head(150) }
                    if found.isEmpty {
                        VStack(spacing: 8) {
                            Text("No feature fits “\(text)”").font(.system(size: 17, weight: .semibold)).lineLimit(2)
                            Text("Try another word, in English or Indonesian.").foregroundStyle(Theme.dim)
                        }
                        .frame(maxWidth: .infinity, minHeight: 300)
                    }
                    ForEach(found.map(\.group).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }, id: \.self) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: 12)], spacing: 12) {
                                ForEach(found.filter { $0.group == group }) { feature in TaskCard(feature: feature, chosen: feature.id == shown?.id) { chosen = feature.id } }
                            }
                        }
                    }
                }
                .padding(24)
            }
            Rectangle().fill(Theme.line).frame(width: 1)
            ScrollView { if let shown { detail(shown) } }.frame(width: 400)
        }
    }

    private func head(_ width: Double) -> some View {
        PageHead(title: "Guide", about: "What Kala can do, by what you want to do.") {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                TextField("Search the guide", text: $text, prompt: Text("Try “suara bersih”").foregroundStyle(Theme.dim)).focused($typing)
            }
            .modifier(FieldStyle(focused: typing)).frame(width: width)
            Button { home.showsKeys = true } label: { Label("Shortcuts", systemImage: "keyboard") }.buttonStyle(.quiet).fixedSize()
        }
    }

    private func detail(_ feature: Feature) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            FeatureDemo(id: feature.id).frame(height: 196).clipShape(.rect(cornerRadius: Theme.rPanel))
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.name).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(feature.does).foregroundStyle(Theme.dim)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(feature.steps.enumerated()), id: \.offset) { i, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(i + 1)").font(.system(size: 12, weight: .semibold)).frame(width: 22, height: 22).background(Theme.control, in: .circle)
                        Text(step)
                    }
                }
            }
            Grid(alignment: .topLeading, horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow { Text("Where").foregroundStyle(Theme.dim).frame(width: 90, alignment: .leading); Text(feature.place) }
                if let need = feature.needs { GridRow { Text("Needs once").foregroundStyle(Theme.dim); NeedLine(need: need) } }
            }
            .font(.system(size: 12))
            HStack(spacing: 8) { FeatureButtons(feature: feature) }
        }
        .fixedSize(horizontal: false, vertical: true).padding(24).frame(maxWidth: .infinity, alignment: .leading)
    }
}
