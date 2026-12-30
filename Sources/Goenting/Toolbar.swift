import SwiftUI

struct Toolbar: View {
    let editor: Editor
    @State private var width = 0.0

    var body: some View {
        let project = editor.project, free = editor.free, none = free.isEmpty, unseen = !free.contains { project.trackKind(for: $0) != .audio && !$0.adjustment }
        // A cut falls on the selected clips or on the main track.
        let empty = project.duration == 0, whole = empty || none && project.tracks[project.mainIndex].locked
        HStack(spacing: 4) {
            tool("Select", "cursorarrow", active: true) {}
            Divider().frame(height: 14).padding(.horizontal, 4)
            tool("Undo (⌘Z)", "arrow.uturn.backward", off: !editor.canUndo) { editor.undo() }
            tool("Redo (⇧⌘Z)", "arrow.uturn.forward", off: !editor.canRedo) { editor.redo() }
            cut("Split (⌘B)", left: true, right: true, off: whole) { editor.split() }
            cut("Delete left (Q)", left: false, right: true, off: whole) { editor.splitAndDelete(.leading) }
            cut("Delete right (W)", left: true, right: false, off: whole) { editor.splitAndDelete(.trailing) }
            tool("Delete (⌫)", "trash", off: none) { editor.deleteSelection() }
            tool("Marker (M)", "bookmark", off: empty) { markPlayhead(editor) }
            tool("Freeze the frame at the playhead", "square.on.square", off: !editor.canFreeze) { editor.freeze() }
            tool("Reverse", "play.circle", off: !free.contains { project.reversal(of: $0) != nil }) { Reverser.shared.start(editor) }
            tool("Mirror", "arrow.left.and.right.righttriangle.left.righttriangle.right", off: unseen) { editor.updateSelection("mirror") { if !$0.adjustment { $0.mirrored.toggle() } } }
            tool("Rotate", "rotate.right", off: unseen) { editor.updateSelection("rotate") { if !$0.adjustment { $0.rotation = ($0.rotation + 90).truncatingRemainder(dividingBy: 360) } } }
            tool("Crop", "crop", off: editor.croppable == nil) { editor.cropping = editor.croppable?.id }
            Spacer()
            ChecksButton(editor: editor)
            RecordButton(editor: editor)
            Divider().frame(height: 14).padding(.horizontal, 4)
            tool("Main track magnet", "arrow.right.and.line.vertical.and.arrow.left", active: editor.project.magnet) { editor.edit { $0.magnet.toggle(); $0.normalize() } }
            tool("Auto snapping", "rectangle.split.3x1", active: editor.snapping) { editor.snapping.toggle() }
            tool("Linkage: text and overlays follow the main track", "link", active: editor.project.linked) { editor.edit { $0.linked.toggle() } }
            tool("Preview axis: show the frame under the pointer", "line.diagonal", active: editor.skimming) { editor.skimming.toggle() }
            Divider().frame(height: 14).padding(.horizontal, 4)
            tool("Zoom to fit", "arrow.left.and.right.square", off: empty) { editor.zoom = TimelineView.zoomToFit(frames: editor.project.duration, width: width) }
            tool("Zoom out", "minus.magnifyingglass") { zoom(by: 0.7) }
            Slider(value: Binding(get: { log2(editor.zoom) }, set: { editor.zoom = pow(2, $0) }), in: log2(TimelineView.zoomRange.lowerBound)...log2(TimelineView.zoomRange.upperBound))
                .controlSize(.mini).frame(width: 110).accessibilityLabel("Timeline zoom")
            tool("Zoom in", "plus.magnifyingglass") { zoom(by: 1.4) }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(Theme.header)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }

    private func zoom(by factor: Double) { editor.zoom = min(max(editor.zoom * factor, TimelineView.zoomRange.lowerBound), TimelineView.zoomRange.upperBound) }

    private func tool(_ name: String, _ icon: String, active: Bool = false, off: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(active ? Theme.accent : Theme.text).frame(width: 30, height: 28).contentShape(.rect)
        }
        .disabled(off).opacity(off ? 0.35 : 1).help(name).accessibilityLabel(name)
    }

    private func cut(_ name: String, left: Bool, right: Bool, off: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Text("]").opacity(left ? 1 : 0.4)
                Text("[").opacity(right ? 1 : 0.4)
            }
            .font(.system(size: 15, weight: .medium)).frame(width: 30, height: 28).contentShape(.rect)
        }
        .disabled(off).opacity(off ? 0.35 : 1).help(name).accessibilityLabel(name)
    }
}

/// Its own view, so the running time does not redraw the toolbar.
private struct RecordButton: View {
    let editor: Editor
    private let recorder = VoiceRecorder.shared

    var body: some View {
        Button { recorder.toggle(editor) } label: {
            HStack(spacing: 4) {
                Image(systemName: recorder.since == nil ? "mic" : "stop.circle.fill").font(.system(size: 13))
                if let since = recorder.since { Text(since, style: .timer).monospacedDigit() }
            }
            .foregroundStyle(recorder.since == nil ? Theme.text : .red).frame(minWidth: 30, minHeight: 28).contentShape(.rect)
        }
        .help(recorder.since == nil ? "Record voiceover from the playhead" : "Stop recording").accessibilityLabel(recorder.since == nil ? "Record voiceover" : "Stop recording")
    }
}
