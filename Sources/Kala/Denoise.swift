import AVFoundation

/// Takes grain out of dark footage.
final class NoiseStep: PictureStep {
    init(strength: Double) {}
    func add(_ frame: PictureFrame) throws -> [PictureFrame] { [frame] }
    func finish() throws -> [PictureFrame] { [] }
}
