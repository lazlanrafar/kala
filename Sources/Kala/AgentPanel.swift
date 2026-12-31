import SwiftUI
import UniformTypeIdentifiers

struct AgentPanel: View {
    let agent: AgentState
    let session: AgentSession
    private var editor: Editor { session.editor }
    private var references: ReferenceReader { session.references }
    @State private var draft = ""
    @State private var dropping = false
    @State private var showTerminal = false
    @FocusState private var focused: Bool

    private let examples = ["Split the clip at the playhead", "Add a handwritten title at the start", "Give every clip the teal and orange look"]
    private let styled = ["Edit my footage in the style of the reference", "Match the colours of my clips to the reference", "How does my timeline differ from the reference?"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Agent").font(.system(size: 13))
                Spacer()
                Menu {
                    Picker("Pictures for the Agent", selection: Binding(get: { editor.project.agentPictures }, set: { editor.setAgentPictures($0) })) {
                        ForEach(PictureAccess.allCases, id: \.self) { Text($0.label) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: editor.project.agentPictures == .allowed ? "eye" : "eye.slash").foregroundStyle(editor.project.agentPictures == .allowed ? Theme.accent : Theme.text)
                        .frame(width: 28, height: 24).contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(.link)
                .help("Pictures of this project for the agent. They are sent to Anthropic.").accessibilityLabel("Pictures for the agent").accessibilityValue(editor.project.agentPictures.label)
                Button { showTerminal = true } label: {
                    Label("Terminal", systemImage: "terminal").foregroundStyle(session.link.isOn ? Theme.accent : Theme.text).padding(.horizontal, 8).frame(height: 24).contentShape(.rect)
                }
                .buttonStyle(.pointing).help("Edit this project with Claude Code in Terminal").accessibilityLabel("Edit from Terminal").accessibilityValue(session.link.isOn ? "On" : "Off")
                .popover(isPresented: $showTerminal, arrowEdge: .bottom) { TerminalView(link: session.link, editor: editor) }
            }
            .padding(.leading, 14).padding(.trailing, 6).frame(height: 46).background(Theme.header)
            if agent.messages.isEmpty { welcome } else { conversation }
            footer
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.accent, lineWidth: 2) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let source = urls.first(where: { Self.isVideo($0) || ReferenceLink.video($0) != nil }) else { return false }
            source.isFileURL ? references.add(file: source) : references.ask(link: ReferenceLink.video(source))
            return true
        } isTargeted: { dropping = $0 }
        .onAppear { focused = true }
        // Also when the panel has just opened for it.
        .onChange(of: agent.question != nil, initial: true) { _, asks in if asks { announce(Self.question) } }
        .onChange(of: agent.status) { _, status in
            // Text streams in, so it is read out once, when it is complete.
            if status == .idle, let last = agent.messages.last(where: { $0.role == .agent }) { announce(last.text) }
        }
        .onChange(of: agent.messages.last) { _, last in
            if let last, last.role == .error { announce(last.text) }
        }
    }

    private static let question = "Let the agent see pictures of this project? The frames are sent to Anthropic."

    private func announce(_ text: String) { AccessibilityNotification.Announcement(text).post() }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Tell the agent what to edit. You can keep working while it does.").foregroundStyle(Theme.dim).padding(.bottom, 6)
            ForEach(editor.project.reference == nil ? examples : styled, id: \.self) { example in
                Button { session.send(example) } label: {
                    Text(example).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        .background(Theme.control, in: .rect(cornerRadius: 6)).contentShape(.rect)
                }
                .buttonStyle(.pointing)
            }
            if editor.project.reference == nil {
                Text("To edit in the style of another video, paste a YouTube or TikTok link below, or drop a video file here.").foregroundStyle(Theme.dim).padding(.top, 6)
            }
        }
        .padding(14)
        .frame(maxHeight: .infinity)
    }

    private var conversation: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(agent.messages) { MessageRow(message: $0) }
                if agent.status != .idle {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.mini)
                        Text(agent.question != nil ? "Waiting for your answer" : agent.status == .thinking ? "Thinking" : "Editing").foregroundStyle(Theme.dim)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(14)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.top, for: .alignment)
        .frame(maxHeight: .infinity)
    }

    private var footer: some View {
        let busy = agent.status != .idle, empty = draft.allSatisfy(\.isWhitespace) || references.step != nil
        return VStack(alignment: .leading, spacing: 8) {
            if session.canUndoTurn, !busy {
                Button { session.undoTurn() } label: {
                    Label("Undo agent changes", systemImage: "arrow.uturn.backward").padding(.horizontal, 10).frame(height: 26)
                        .background(Theme.control, in: .rect(cornerRadius: 4)).contentShape(.rect)
                }
            }
            if agent.question != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text(Self.question).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        chip("Allow") { editor.setAgentPictures(.allowed) }
                        chip("Don’t Allow") { editor.setAgentPictures(.denied) }
                    }
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Theme.control, in: .rect(cornerRadius: 6))
            }
            if references.step != nil || editor.project.reference != nil { ReferenceChip(editor: editor, references: references, busy: busy) }
            HStack(alignment: .bottom, spacing: 6) {
                Menu {
                    Button("Video File…", action: chooseFile)
                    // Read only when the menu is opened, and offered only when it holds a video link.
                    if let link = NSPasteboard.general.string(forType: .string).flatMap(ReferenceLink.link) {
                        Button("Copied Link: \(link.host() ?? "")\(link.path())") { references.ask(link: link) }
                    }
                    Button("Browser Window…") { references.ask(link: nil) }
                } label: { Image(systemName: "film.stack").font(.system(size: 14)).frame(width: 24, height: 26).contentShape(.rect) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().pointerStyle(references.step == nil ? .link : nil)
                    .disabled(references.step != nil).help("Add a reference: a video whose style the agent follows").accessibilityLabel("Add a reference")
                TextField("Ask the agent to edit", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...8).font(.system(size: 13)).padding(.vertical, 5).focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) {
                            (NSApp.windows.first(where: \.isKeyWindow)?.firstResponder as? NSTextView)?.insertNewlineIgnoringFieldEditor(nil)
                        } else if !busy {
                            send()
                        }
                        return .handled
                    }
                    .accessibilityLabel("Message to the agent")
                Button { busy ? session.stop() : send() } label: {
                    Image(systemName: busy ? "stop.circle.fill" : "arrow.up.circle.fill").font(.system(size: 21))
                        .foregroundStyle(busy ? Color(AgentCursorView.color) : Theme.accent).frame(width: 26, height: 26).contentShape(.rect)
                }
                .disabled(!busy && empty).opacity(!busy && empty ? 0.35 : 1)
                .help(busy ? "Stop. Finished edits stay." : "Send").accessibilityLabel(busy ? "Stop the agent" : "Send")
            }
            .padding(.leading, 6).padding(.trailing, 5).padding(.vertical, 3)
            .background(Theme.control, in: .rect(cornerRadius: 6))
        }
        .buttonStyle(.pointing)
        .padding(10)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, references.step == nil else { return }
        if let link = ReferenceLink.link(in: text), link.absoluteString != editor.project.reference?.source {
            // The words stay in the field until the reference is ready, so nothing is lost when it cannot be read.
            return references.ask(link: link) {
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
                if text.split(whereSeparator: \.isWhitespace).count > 1 { session.send(text) }
            }
        }
        draft = ""
        session.send(text)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.message = "Choose a video whose style the agent should follow. It is measured on this Mac and not added to your media."
        if panel.runModal() == .OK, let url = panel.url { references.add(file: url) }
    }

    private static func isVideo(_ url: URL) -> Bool {
        url.isFileURL && (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .movie) == true
    }
}

/// The reference of the project, or the one being read.
private struct ReferenceChip: View {
    let editor: Editor
    let references: ReferenceReader
    let busy: Bool

    var body: some View {
        HStack(spacing: 8) {
            if case .file(_, let part) = references.step {
                ProgressView().controlSize(.small).frame(width: 40, height: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Reading the reference, \(Int(part * 100))%")
                    ProgressView(value: part).controlSize(.small)
                }
                .accessibilityElement(children: .combine)
                cancel
            } else if case .asking(let link) = references.step {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) {
                        Text("Play the video in your browser, then choose that window. The app sees only that window, hears only that browser, and keeps only numbers and small pictures.")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        cancel
                    }
                    HStack(spacing: 6) {
                        if let link { chip("Open in browser") { NSWorkspace.shared.open(link) } }
                        chip("Choose window") { references.chooseWindow() }
                    }
                    Text("Exact and faster: drop the video file here.").foregroundStyle(Theme.dim)
                }
            } else if references.step == .window, let capture = references.capture {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) {
                        if capture.phase == .measuring { CaptureStatus(capture: capture) } else {
                            Text(capture.phase == .choosing ? "Choose the browser window in the macOS picker." : "Check the frame around the video, then press Start.").fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        cancel
                    }
                    if capture.phase == .measuring { chip("Done") { capture.end() } }
                }
            } else if let reference = editor.project.reference {
                Color.black.frame(width: 40, height: 26)
                    .overlay { if let image = references.cover.flatMap({ NSImage(data: $0) }) { Image(nsImage: image).resizable().scaledToFit() } }
                    .clipShape(.rect(cornerRadius: 3)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(reference.name).lineLimit(1).truncationMode(.middle)
                    Text("Reference: \(Int(reference.style.cutsPerMinute.rounded())) cuts per minute").font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                }
                .accessibilityElement(children: .combine)
                .help(([reference.source] + reference.missing).joined(separator: "\n"))
                Spacer(minLength: 0)
                Button("Remove the reference", systemImage: "xmark.circle.fill") { references.remove() }.labelStyle(.iconOnly).disabled(busy).help("Remove the reference")
            }
        }
        .foregroundStyle(Theme.text)
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.control)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: editor.file) { references.settle() }
    }

    private var cancel: some View {
        Button("Cancel the reference", systemImage: "xmark.circle.fill") { references.cancel() }.labelStyle(.iconOnly).help("Cancel")
    }
}

@MainActor private func chip(_ name: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Text(name).padding(.horizontal, 10).frame(height: 24).background(Theme.header, in: RoundedRectangle(cornerRadius: 4)).contentShape(.rect) }
}

private struct MessageRow: View {
    let message: AgentMessage

    var body: some View {
        switch message.role {
        case .user:
            Text(message.text).textSelection(.enabled).padding(.horizontal, 10).padding(.vertical, 7)
                .background(Theme.control, in: .rect(cornerRadius: 8))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 30)
                .accessibilityLabel("You: \(message.text)")
        case .agent:
            Text((try? AttributedString(markdown: message.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(message.text))
                .textSelection(.enabled).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Agent: \(message.text)")
        case .action:
            Label(message.text, systemImage: "checkmark").foregroundStyle(Theme.dim).labelIconToTitleSpacing(6)
                .accessibilityLabel("Edit: \(message.text)")
        case .error:
            Label(message.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.color(0xFF8A80)).textSelection(.enabled)
                .accessibilityLabel("Error: \(message.text)")
        }
    }
}
