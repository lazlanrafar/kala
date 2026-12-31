import SwiftUI

/// The first page: what one worked on last in all parts of Kala, what waits for a decision, and ways to begin.
struct HomePage: View {
    let home: Home
    @Environment(\.app) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 8) {
                    Button { app?.chooseClips() } label: { Label("Make a Video", systemImage: "plus") }.buttonStyle(KalaButtonStyle(kind: .main, height: 38))
                    Button { app?.go(.photo) } label: { Label("Edit Photos", systemImage: "camera") }.buttonStyle(KalaButtonStyle(kind: .quiet, height: 38))
                    Button { app?.go(.archive) } label: { Label("Find a Moment", systemImage: "magnifyingglass") }.buttonStyle(KalaButtonStyle(kind: .quiet, height: 38))
                }
            }
            .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
