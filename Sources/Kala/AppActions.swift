import SwiftUI
import UniformTypeIdentifiers

/// What a page may ask of the whole app. In the environment as `app`; nil in tests that show a page alone.
@MainActor
struct AppActions {
    /// Opens a project.
    let open: (URL) -> Void
    /// Makes an empty project and opens it.
    let create: () -> Void
    /// Makes a project with these files on its timeline, and opens the place of a feature in the editor when one is given.
    let makeVideo: ([URL], Feature?) -> Void
    /// Puts a found moment at the end of a project, or of a new one.
    let use: (FootageHit, URL?) -> Void
    let go: (Module) -> Void
    /// Opens the search over all of Kala.
    let search: () -> Void
    /// Shows what a feature does and how.
    let show: (Feature) -> Void

    /// Asks for clips first and makes the project after, so that a cancel leaves nothing behind.
    func chooseClips(_ feature: Feature? = nil) {
        let panel = NSOpenPanel()
        (panel.allowsMultipleSelection, panel.canChooseDirectories, panel.prompt) = (true, false, "Make Video")
        panel.allowedContentTypes = [.movie, .audio, .image]
        panel.message = "Choose your clips. They go on the timeline in this order."
        if panel.runModal() == .OK { makeVideo(panel.urls, feature) }
    }
}
extension EnvironmentValues { @Entry var app: AppActions? }
