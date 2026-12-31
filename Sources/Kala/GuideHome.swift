import SwiftUI

/// Everything Kala can do, by what one wants to do.
struct GuideHome: View {
    @Environment(\.app) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHead(title: "Guide", about: "What Kala can do, by what you want to do.")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 12) { ForEach(Feature.all) { feature in TaskCard(feature: feature) { app?.show(feature) } } }
            }
            .padding(24)
        }
    }
}
