import SwiftUI

/// Older copies of a project file, in a hidden folder next to it.
struct Version: Identifiable, Hashable {
    let url: URL
    let date: Date
    /// Made right before the agent started to edit.
    let agent: Bool
    var id: URL { url }

    static func folder(_ file: URL) -> URL {
        file.deletingLastPathComponent().appending(path: ".versions/" + file.deletingPathExtension().lastPathComponent)
    }

    /// Newest first.
    static func all(of file: URL) -> [Version] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder(file), includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url in
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-")
            return parts.first.flatMap { Double($0) }.map { Version(url: url, date: Date(timeIntervalSince1970: $0 / 1000), agent: parts.count > 1) }
        }.sorted { $0.date > $1.date }
    }

    static func keep(_ data: Data, of file: URL, agent: Bool = false, now: Date = .now) throws {
        let folder = folder(file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: "\(Int(now.timeIntervalSince1970 * 1000))\(agent ? "-agent" : "").json"), options: .atomic)
        let all = all(of: file)
        for old in all where !kept(all).contains(old) { try? FileManager.default.removeItem(at: old.url) }
    }

    /// As in DaVinci Resolve: one per ten minutes, then per hour, then per day. Plus the last ten, so that looking through
    /// old versions never drops the newest work, and the last ten agent turns.
    static func kept(_ all: [Version]) -> Set<Version> {
        var result = Set(all.filter(\.agent).prefix(10) + all.filter { !$0.agent }.prefix(10))
        for (seconds, count) in [(600.0, 6), (3600, 8), (86400, 5)] {
            var spans: Set<Int> = []
            for version in all where !version.agent && spans.count < count {
                if spans.insert(Int(version.date.timeIntervalSince1970 / seconds)).inserted { result.insert(version) }
            }
        }
        return result
    }
}

/// Opened from the "Auto saved" text in the top bar, and from the menu of a project.
struct VersionList: View {
    let file: URL?
    var about = "Restoring can be undone."
    let restore: (Version) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let versions = file.map(Version.all) ?? []
        VStack(alignment: .leading, spacing: 8) {
            Text("Earlier versions").font(.headline)
            if versions.isEmpty { Text("None yet. The app keeps one every 10 minutes and before each agent request.").foregroundStyle(Theme.dim) }
            ScrollView {
                ForEach(versions) { version in
                    HStack {
                        Text(version.date.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                        if version.agent { Text("before an agent request").foregroundStyle(Theme.dim) }
                        Spacer()
                        Button("Restore") { restore(version); dismiss() }.buttonStyle(.small)
                    }
                    .padding(.vertical, 2)
                }
            }
            .frame(maxHeight: 260)
            Text(about).font(.caption).foregroundStyle(Theme.dim)
        }
        .padding(16).frame(width: 380)
    }
}

extension VersionList {
    init(editor: Editor) { self.init(file: editor.file, restore: editor.restore) }
}
