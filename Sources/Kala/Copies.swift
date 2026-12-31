import AVFoundation
import CryptoKit
import os

/// Processed copies of media files, such as reversed or cleaned ones. Each is made once, one after the other, and found again by what it was made from.
@MainActor
final class Copies {
    var folder: URL
    private var last: Task<Void, Never>?

    init(_ folder: URL) { self.folder = folder }

    /// Changes with the file, the part of it in seconds, and `settings`: everything else that shapes the result, with the version of the work.
    nonisolated static func key(_ source: URL, _ from: Double = 0, _ to: Double = .infinity, settings: String) throws -> String {
        SHA256.hash(data: Data("\(try MediaAnalysis.key(source)) \(from) \(to) \(settings)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The copy with this name, or a new one from `write`. `report` gets 0 to 1, and nothing when the copy is there already.
    func make(_ name: String, report: @escaping @MainActor (Double) -> Void, _ write: @escaping @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> Void) async throws -> URL {
        let folder = folder, place = folder.appending(path: name), before = last, files = FileManager.default
        let work = Task {
            // Waiting for a stream ends with a cancel, waiting for the work before would not.
            let (turn, come) = AsyncStream<Never>.makeStream()
            Task { await before?.value; come.finish() }
            for await _ in turn {}
            try Task.checkCancellation()
            if let tracks = try? await AVURLAsset(url: place).load(.tracks), !tracks.isEmpty {
                var used = URLResourceValues(), file = place
                used.contentAccessDate = .now
                try? file.setResourceValues(used)
                return
            }
            report(0)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let half = folder.appending(path: ".\(UUID().uuidString).\(place.pathExtension)")
            defer { try? files.removeItem(at: half) }
            // In whole percent: that is all anyone sees.
            let shown = OSAllocatedUnfairLock(initialState: 0)
            try await write(half) { share in
                let percent = Int(share * 100)
                if shown.withLock({ let new = percent != $0; $0 = percent; return new }) { DispatchQueue.main.async { MainActor.assumeIsolated { report(share) } } }
            }
            try Task.checkCancellation()
            _ = try files.replaceItemAt(place, withItemAt: half)
        }
        last = Task { await before?.value; _ = await work.result }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        return place
    }

    /// Removes files that nothing uses: those a month old, and the oldest ones while all together take more than `limit` bytes.
    nonisolated static func clean(_ folder: URL, used: Set<String>, by date: KeyPath<URLResourceValues, Date?> = \.contentModificationDate, limit: Int = 10_000_000_000, remove: (URL) throws -> Void) throws {
        let all = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).compactMap { file -> (file: URL, date: Date, bytes: Int)? in
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .contentAccessDateKey, .fileSizeKey]), let date = values[keyPath: date] else { return nil }
            return (file, date, values.fileSize ?? 0)
        }
        var total = all.map(\.bytes).reduce(0, +)
        for (file, date, bytes) in all.sorted(by: { $0.date < $1.date }) where !used.contains(file.lastPathComponent) {
            // A hidden file is being written, or was when the app was killed.
            guard Date.now.timeIntervalSince(date) > 30 * 86400 || total > limit && !file.lastPathComponent.hasPrefix(".") else { continue }
            try remove(file)
            total -= bytes
        }
    }
}
