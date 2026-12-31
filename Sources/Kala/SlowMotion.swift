import AVFoundation

/// Puts new frames between those of the source.
final class BetweenStep: PictureStep {
    private let frames: Int
    private var last: PictureFrame?
    init(frames: Int) { self.frames = frames }

    func add(_ frame: PictureFrame) throws -> [PictureFrame] {
        defer { last = frame }
        guard let last else { return [] }
        return (0..<frames).map { PictureFrame(image: last.image, at: last.at + CMTimeMultiplyByRatio(frame.at - last.at, multiplier: Int32($0), divisor: Int32(frames))) }
    }

    func finish() throws -> [PictureFrame] {
        defer { last = nil }
        return last.map { [$0] } ?? []
    }
}
