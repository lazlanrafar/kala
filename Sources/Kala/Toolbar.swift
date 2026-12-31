import SwiftUI

struct Toolbar: View {
    let editor: Editor

    var body: some View {
        let project = editor.project, free = editor.free, none = free.isEmpty, unseen = !free.contains { project.trackKind(for: $0) != .audio && !$0.adjustment }
        // A cut falls on the selected clips or on the main track.
        let empty = project.duration == 0, whole = empty || none && project.tracks[project.mainIndex].locked
        HStack(spacing: 4) {
            tool("Select", "cursorarrow", "A", active: !editor.blade) { editor.blade = false }
            tool("Split tool: click a clip to cut it there", "square.and.line.vertical.and.square", "B", active: editor.blade) { editor.blade = true }
            Divider().frame(height: 14).padding(.horizontal, 4)
            tool("Undo", "arrow.uturn.backward", "⌘Z", off: !editor.canUndo) { editor.undo() }
            tool("Redo", "arrow.uturn.forward", "⇧⌘Z", off: !editor.canRedo) { editor.redo() }
            tool("Split at the playhead", "scissors", "⌘B", off: whole) { editor.split() }
            cut("Delete left of the playhead", "Q", .leading, off: whole)
            cut("Delete right of the playhead", "W", .trailing, off: whole)
            tool("Delete", "trash", "⌫", off: none) { editor.deleteSelection() }
            tool("Marker", "bookmark", "M", off: empty) { markPlayhead(editor) }
            tool("Freeze the frame at the playhead", "square.on.square", off: !editor.canFreeze) { editor.freeze() }
            tool("Reverse", "play.circle", off: !free.contains { project.reversal(of: $0) != nil }) { Reverser.shared.start(editor) }
            tool("Mirror", "arrow.left.and.right.righttriangle.left.righttriangle.right", off: unseen) { editor.updateSelection("mirror") { if !$0.adjustment { $0.mirrored.toggle() } } }
            tool("Rotate", "rotate.right", off: unseen) { editor.updateSelection("rotate") { if !$0.adjustment { $0.rotation = ($0.rotation + 90).truncatingRemainder(dividingBy: 360) } } }
            tool("Crop", "crop", off: editor.croppable == nil) { editor.cropping = editor.croppable?.id }
            Spacer()
            ChecksButton(editor: editor)
            RecordButton(editor: editor)
            Divider().frame(height: 14).padding(.horizontal, 4)
            tool("Main track magnet", "arrow.right.and.line.vertical.and.arrow.left", "P", active: editor.project.magnet) { editor.toggleMagnet() }
            tool("Auto snapping", "rectangle.split.3x1", "N", active: editor.snapping) { editor.snapping.toggle() }
            tool("Linkage: text and overlays follow the main track", "link", "`", active: editor.project.linked) { editor.toggleLinkage() }
            tool("Preview axis: show the frame under the pointer", "line.diagonal", "S", active: editor.skimming) { editor.skimming.toggle() }
            Divider().frame(height: 14).padding(.horizontal, 4)
            tool("Compact tracks", "rectangle.compress.vertical", "T", active: editor.trackSize == .compact) { editor.toggleCompact() }
            tool("Zoom to fit", "arrow.left.and.right.square", "⇧Z", off: empty) { editor.zoomToFit() }
            tool("Zoom out", "minus.magnifyingglass", "⌘−") { editor.zoom(by: 1 / 1.4) }
            Slider(value: Binding(get: { log2(editor.zoom) }, set: { editor.zoom = pow(2, $0) }), in: log2(TimelineView.zoomRange.lowerBound)...log2(TimelineView.zoomRange.upperBound))
                .controlSize(.mini).frame(width: 110).accessibilityLabel("Timeline zoom")
            tool("Zoom in", "plus.magnifyingglass", "⌘+") { editor.zoom(by: 1.4) }
        }
        .buttonStyle(.pointing)
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(Theme.header)
    }

    private func tool(_ name: String, _ icon: String, _ key: String? = nil, active: Bool = false, off: Bool = false, action: @escaping () -> Void) -> some View {
        button(name, key, off: off, action: action) { Image(systemName: icon).font(.system(size: 13)).foregroundStyle(active ? Theme.accent : Theme.text) }
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// The bracket is the part that stays, the cross the part that goes.
    private func cut(_ name: String, _ key: String, _ edge: Edge, off: Bool) -> some View {
        button(name, key, off: off) { editor.splitAndDelete(edge) } label: {
            HStack(spacing: 2) {
                if edge == .trailing { Text("]").font(.system(size: 15, weight: .medium)) }
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                if edge == .leading { Text("[").font(.system(size: 15, weight: .medium)) }
            }
        }
    }

    private func button(_ name: String, _ key: String?, off: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) { label().frame(width: 30, height: 28).contentShape(.rect) }
            .disabled(off).opacity(off ? 0.35 : 1).help(key.map { "\(name) (\($0))" } ?? name).accessibilityLabel(name)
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
            .foregroundStyle(recorder.since == nil ? Theme.text : Theme.bad).frame(minWidth: 30, minHeight: 28).contentShape(.rect)
        }
        .help(recorder.since == nil ? "Record voiceover from the playhead" : "Stop recording").accessibilityLabel(recorder.since == nil ? "Record voiceover" : "Stop recording")
    }
}
