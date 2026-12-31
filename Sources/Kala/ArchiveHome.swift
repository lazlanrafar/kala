import SwiftUI

/// The page of KALA Archive.
struct ArchiveHome: View {
    var body: some View {
        ContentUnavailableView("KALA \(Module.archive.rawValue)", systemImage: Module.archive.icon, description: Text("Coming soon"))
    }
}
