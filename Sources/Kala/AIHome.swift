import SwiftUI

/// The page of KALA AI.
struct AIHome: View {
    var body: some View {
        ContentUnavailableView("KALA \(Module.ai.rawValue)", systemImage: Module.ai.icon, description: Text("Coming soon"))
    }
}
