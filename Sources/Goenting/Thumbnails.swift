import AppKit
import AVFoundation
import ImageIO

/// Thumbnails and waveforms for the timeline. Reading is off the main thread; results arrive through `onUpdate`.
@MainActor
final class MediaVisuals {
    /// Waveform values per second of source.
    nonisolated static let peakRate = 50
    var onUpdate: () -> Void = {}

    private final class Peaks { let values: [UInt8]; init(_ v: [UInt8]) { values = v } }
    private struct Request: Hashable { let media: UUID; let second: Int }

    private let thumbs = NSCache<NSString, NSImage>()
    private let waves = NSCache<NSString, Peaks>()
    private var queues: [UUID: [Request]] = [:]
    private var running: Set<UUID> = []
    private var readingWaves: Set<UUID> = []
    private var failed: Set<Request> = []
    private var failedWaves: Set<UUID> = []
    // AVAssetReader blocks while it reads and closes, so it stays off Swift's shared threads.
    private let waveQueue = DispatchQueue(label: "waveforms", qos: .utility)

    init() {
        thumbs.countLimit = 1500
        waves.countLimit = 200
    }

    /// The thumbnail nearest to `second`, or nil while it is being made.
    func thumbnail(_ media: Media, second: Int) -> NSImage? {
        let request = Request(media: media.id, second: media.kind == .image ? 0 : second)
        if let image = thumbs.object(forKey: "\(request.media)-\(request.second)" as NSString) { return image }
        if failed.contains(request) || queues[media.id]?.contains(request) == true { return nil }
        // Newest first, and old requests drop off: after a fast scroll only the visible ones matter.
        queues[media.id, default: []].append(request)
        if queues[media.id]!.count > 80 { queues[media.id]!.removeFirst() }
        if running.insert(media.id).inserted { Task { await work(media) } }
        return nil
    }

    private func work(_ media: Media) async {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: media.url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 120)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        while let request = queues[media.id]?.last {
            let image = media.kind == .image
                ? await Self.still(media.url)
                : try? await generator.image(at: CMTime(value: CMTimeValue(request.second), timescale: 1)).image
            queues[media.id]?.removeAll { $0 == request }
            if let image {
                thumbs.setObject(NSImage(cgImage: image, size: .zero), forKey: "\(request.media)-\(request.second)" as NSString)
                onUpdate()
            } else {
                failed.insert(request)
            }
        }
        running.remove(media.id)
    }

    private nonisolated static func still(_ url: URL) async -> CGImage? {
        await Task.detached {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 240,
            ] as CFDictionary)
        }.value
    }

    /// Loudness from 0 to 255, `peakRate` values per second, or nil while it is being read.
    func waveform(_ media: Media) -> [UInt8]? {
        if let peaks = waves.object(forKey: media.id.uuidString as NSString) { return peaks.values }
        guard media.hasAudio, !failedWaves.contains(media.id), readingWaves.insert(media.id).inserted else { return nil }
        let url = media.url, id = media.id
        waveQueue.async {
            let values = Self.readPeaks(url)
            Task { @MainActor in
                self.readingWaves.remove(id)
                if let values { self.waves.setObject(Peaks(values), forKey: id.uuidString as NSString) } else { self.failedWaves.insert(id) }
                self.onUpdate()
            }
        }
        return nil
    }

    /// Forgets failures, for when a missing file or drive is back.
    func retry() {
        failed = []
        failedWaves = []
    }

    nonisolated static func readPeaks(_ url: URL) -> [UInt8]? {
        let asset = AVURLAsset(url: url)
        let ready = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var track: AVAssetTrack?
        asset.loadTracks(withMediaType: .audio) { tracks, _ in track = tracks?.first; ready.signal() }
        ready.wait()
        guard let track, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let rate = 8000, bin = rate / peakRate
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        var peaks: [UInt8] = [], top = 0, count = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var data = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: data.count * 2, destination: &data)
            for value in data {
                top = max(top, Int(value.magnitude))
                count += 1
                if count == bin {
                    // Square root lifts quiet speech so it stays visible at this height.
                    peaks.append(UInt8((Double(min(top, 32767)) / 32767).squareRoot() * 255))
                    (top, count) = (0, 0)
                }
            }
        }
        return reader.status == .completed ? peaks : nil
    }
}
