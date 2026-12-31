import AVFoundation
import SwiftUI

/// Cuts the edges off the selected picture. What stays is fitted to the canvas again.
struct CropView: View {
    let editor: Editor
    let clip: Clip
    @State private var crop: Crop
    @State private var image: CGImage?
    @State private var problem: String?
    @State private var origin: Crop?
    /// Width by height of what stays. nil is free.
    @State private var shape: Double?
    private static let least = 0.05

    init(editor: Editor, clip: Clip) {
        (self.editor, self.clip) = (editor, clip)
        _crop = State(initialValue: clip.crop ?? Crop())
    }

    var body: some View {
        let media = editor.project.media(clip.mediaID), aspect = media.map { $0.height > 0 ? $0.width / $0.height : 1 } ?? 1
        VStack(spacing: 14) {
            Text("Crop").font(.headline)
            GeometryReader { area in
                let size = area.size, kept = crop.kept(of: CGRect(origin: .zero, size: size))
                // `kept` counts up from the bottom.
                let box = CGRect(x: kept.minX, y: crop.top * size.height, width: kept.width, height: kept.height)
                ZStack {
                    if let image { Image(decorative: image, scale: 1).resizable() } else if let problem { Text(problem) } else { ProgressView() }
                    Path { $0.addRect(CGRect(origin: .zero, size: size)); $0.addRect(box) }.fill(.black.opacity(0.6), style: FillStyle(eoFill: true))
                    Rectangle().strokeBorder(.white, lineWidth: 1.5).contentShape(.rect).frame(width: box.width, height: box.height)
                        .pointerStyle(origin == nil ? .grabIdle : .grabActive).position(x: box.midX, y: box.midY)
                        .gesture(DragGesture(coordinateSpace: .named("crop")).onChanged { move($0.translation, size) }.onEnded { _ in origin = nil })
                    ForEach(0..<4, id: \.self) { corner in
                        let left = corner % 2 == 0, top = corner < 2
                        Circle().fill(.white).frame(width: 12, height: 12).padding(8).contentShape(.circle)
                            .pointerStyle(.frameResize(position: top ? left ? .topLeading : .topTrailing : left ? .bottomLeading : .bottomTrailing))
                            .position(x: left ? box.minX : box.maxX, y: top ? box.minY : box.maxY)
                            .gesture(DragGesture(coordinateSpace: .named("crop")).onChanged { pull($0.translation, size, left: left, top: top, aspect) }.onEnded { _ in origin = nil })
                    }
                }
                .coordinateSpace(.named("crop"))
            }
            .aspectRatio(aspect, contentMode: .fit).frame(maxWidth: 640, maxHeight: 440).padding(10)
            .accessibilityHidden(true) // the fields offer the same
            HStack {
                Picker("Shape", selection: Binding(get: { shape }, set: { shape = $0; if let new = $0 { fit(new, aspect) } })) {
                    Text("Free").tag(Double?.none)
                    ForEach([("16:9", 16.0 / 9), ("9:16", 9.0 / 16), ("1:1", 1.0), ("4:3", 4.0 / 3), ("4:5", 0.8)], id: \.0) { Text($0.0).tag(Double?.some($0.1)) }
                }
                .fixedSize()
                Spacer()
                edge("Left", \.left, \.right)
                edge("Right", \.right, \.left)
                edge("Top", \.top, \.bottom)
                edge("Bottom", \.bottom, \.top)
            }
            HStack {
                Button("Reset") { (crop, shape) = (Crop(), nil) }.disabled(crop == Crop())
                Spacer()
                Button("Cancel", role: .cancel) { editor.cropping = nil }.keyboardShortcut(.cancelAction)
                Button("Done") {
                    editor.edit { $0.update(clip.id) { $0.crop = crop == Crop() ? nil : crop } }
                    editor.cropping = nil
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 720)
        .task { await load() }
    }

    private func edge(_ name: String, _ path: WritableKeyPath<Crop, Double>, _ other: WritableKeyPath<Crop, Double>) -> some View {
        HStack(spacing: 4) {
            Text(name)
            NumberBox(label: "%", value: Binding(get: { crop[keyPath: path] * 100 }, set: { crop[keyPath: path] = min(max($0 / 100, 0), 1 - Self.least - crop[keyPath: other]); shape = nil }))
                .frame(width: 60).accessibilityLabel(name)
        }
    }

    private func begin() -> Crop {
        if origin == nil { origin = crop }
        return origin!
    }

    private func move(_ by: CGSize, _ size: CGSize) {
        let old = begin(), x = min(max(by.width / size.width, -old.left), old.right), y = min(max(by.height / size.height, -old.top), old.bottom)
        crop = Crop(left: old.left + x, top: old.top + y, right: old.right - x, bottom: old.bottom - y)
    }

    private func pull(_ by: CGSize, _ size: CGSize, left: Bool, top: Bool, _ aspect: Double) {
        let old = begin()
        crop = old.pulled(by.width / size.width, by.height / size.height, left: left, top: top, shape: shape.map { $0 / aspect }, least: Self.least)
    }

    /// The largest part of the picture with this shape, in its middle.
    private func fit(_ shape: Double, _ aspect: Double) {
        let ratio = shape / aspect, w = min(1, ratio), h = min(1, 1 / ratio)
        crop = Crop(left: (1 - w) / 2, top: (1 - h) / 2, right: (1 - w) / 2, bottom: (1 - h) / 2)
    }

    private func load() async {
        guard let media = editor.project.media(clip.mediaID) else { return }
        do {
            if media.kind == .image {
                guard let file = CGImageSourceCreateWithURL(media.url as CFURL, nil),
                      let made = CGImageSourceCreateThumbnailAtIndex(file, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1280] as [CFString: Any] as CFDictionary)
                else { throw EngineError("\(media.name) cannot be read.") }
                image = made
            } else {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: media.url)), frame = editor.preview.frame
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 1280, height: 1280)
                image = try await generator.image(at: CMTime(seconds: clip.seconds(at: clip.start <= frame && frame < clip.end ? frame - clip.start : 0, editor.project.rate), preferredTimescale: 60000)).image
            }
        } catch { problem = error.localizedDescription }
    }
}

extension Crop {
    /// One corner moved by shares of the picture. `shape` is the wanted width by height, also in shares.
    func pulled(_ x: Double, _ y: Double, left: Bool, top: Bool, shape: Double?, least: Double) -> Crop {
        var new = self
        let roomX = 1 - (left ? right : self.left), roomY = 1 - (top ? bottom : self.top)
        var w = min(max(1 - self.left - right + (left ? -x : x), least), roomX), h = min(max(1 - self.top - bottom + (top ? -y : y), least), roomY)
        if let shape {
            w = min(max(w, least), roomX, roomY * shape)
            h = w / shape
        }
        if left { new.left = 1 - right - w } else { new.right = 1 - self.left - w }
        if top { new.top = 1 - bottom - h } else { new.bottom = 1 - self.top - h }
        return new
    }
}
