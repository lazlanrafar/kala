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
    /// Leads to the place of a feature: its page, or the editor with the given project. Changes nothing in the project.
    var lead: (Feature, URL?) -> Void = { _, _ in }
    /// Looks for footage with these words.
    var find: (String) -> Void = { _ in }
    /// The project that is open, or else the one that was edited last.
    var project: () -> Recent? = { nil }
    /// Asks for clips. Empty after a cancel.
    var pick = { askForClips("Make Video") }

    typealias Recent = (name: String, file: URL, open: Bool)

    /// Asks for clips first and makes the project after, so that a cancel leaves nothing behind.
    func chooseClips(_ feature: Feature? = nil) {
        let files = pick()
        if !files.isEmpty { makeVideo(files, feature) }
    }
}

@MainActor
func askForClips(_ button: String, _ message: String? = "Choose your clips. They go on the timeline in this order.") -> [URL] {
    let panel = NSOpenPanel()
    (panel.allowsMultipleSelection, panel.canChooseDirectories, panel.prompt) = (true, false, button)
    panel.allowedContentTypes = [.movie, .audio, .image]
    if let message { panel.message = message }
    return panel.runModal() == .OK ? panel.urls : []
}

extension EnvironmentValues { @Entry var app: AppActions? }
