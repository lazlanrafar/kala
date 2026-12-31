import SwiftUI

/// The page of KALA Photo.
struct PhotoHome: View {
    var body: some View {
        ContentUnavailableView("KALA \(Module.photo.rawValue)", systemImage: Module.photo.icon, description: Text("Coming soon"))
    }
}
