import AppKit
import SwiftUI
import Testing
@testable import Kala

/// Claude Code in the user's Terminal, over the real connection.
@Suite(.serialized) @MainActor
struct TerminalLinkTests {
    /// With a space and an apostrophe, as a home folder can have.
    let folder = FileManager.default.temporaryDirectory.appending(path: "it's a \(UUID().uuidString)")
    let editor: Editor
    let session: AgentSession

    init() {
        editor = Editor(file: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json"))
        session = AgentSession(editor: editor, folder: folder)
        let media = Media(url: URL(filePath: "/v.mov"), kind: .video, seconds: 10, fps: 30, width: 1920, height: 1080)
        editor.edit { $0.media = [media] }
        editor.add(media)
    }

    func run(_ command: String) throws -> String {
        let shell = Process(), out = Pipe()
        (shell.executableURL, shell.arguments, shell.standardOutput) = (URL(filePath: "/bin/zsh"), ["-fc", command], out)
        try shell.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        shell.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// The settings Claude Code would keep, read from the command as the shell passes it on.
    func entry(_ link: TerminalLink? = nil) throws -> [String: Any] {
        let words = try run("claude() { printf '%s\\n' \"$@\" }; \((link ?? session.link).command)").split(separator: "\n").map(String.init)
        #expect(words.dropLast() == ["mcp", "add-json", "-s", "user", "kala"])
        return try #require(try JSONSerialization.jsonObject(with: Data(words.last!.utf8)) as? [String: Any])
    }

    func post(_ method: String, _ params: [String: Any], key: String? = nil, on link: TerminalLink? = nil) async throws -> (status: Int, result: [String: Any]) {
        let entry = try entry(link), headers = try JSONDecoder().decode([String: String].self, from: Data(try run(entry["headersHelper"] as! String).utf8))
        var request = URLRequest(url: URL(string: entry["url"] as! String)!)
        request.httpMethod = "POST"
        request.setValue(key ?? headers["Authorization"], forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let (data, response) = try await URLSession.shared.data(for: request)
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return ((response as! HTTPURLResponse).statusCode, body?["result"] as? [String: Any] ?? [:])
    }

    func call(_ tool: String, _ input: [String: Any] = [:], on link: TerminalLink? = nil) async throws -> (text: String, failed: Bool) {
        let result = try await post("tools/call", ["name": tool, "arguments": input], on: link).result
        return ((result["content"] as? [[String: Any]])?.first?["text"] as? String ?? "", result["isError"] as? Bool ?? true)
    }

    @Test func editsLiveAndIsOneUndo() async throws {
        defer { session.link.close() }
        session.quiet = 0.4
        await session.link.turnOn()
        #expect(session.link.isOn && session.link.problem == nil)
        let hello = try await post("initialize", [:]).result
        #expect((hello["instructions"] as? String)?.contains("get_project") == true && TerminalLink.instructions.count < 2000)

        let project = try await call("get_project")
        #expect(!project.failed && project.text.contains("Editing rules") && session.fromTerminal && editor.agent.status != .idle)
        #expect(try await !call("get_project").text.contains("Editing rules"), "once is enough")
        let id = editor.project.tracks[0].clips[0].id.short
        #expect(try await !call("split_clips", ["clips": [["clip": id, "at": [2]]]]).failed)
        #expect(editor.agent.pointer != nil, "the cursor shows where")
        #expect(try await !call("split_clips", ["clips": [["clip": id, "at": [1]]]]).failed)
        #expect(editor.project.tracks[0].clips.map(\.duration) == [30, 30, 240])
        #expect(editor.agent.messages.map(\.text) == ["Working from Terminal", "Split 1 clip", "Split 1 clip"])
        for _ in 0..<200 where editor.agent.status != .idle { try await Task.sleep(for: .milliseconds(20)) }
        #expect(editor.agent.status == .idle && !session.fromTerminal && editor.agent.pointer == nil && session.canUndoTurn)
        editor.undo()
        #expect(editor.project.tracks[0].clips.map(\.duration) == [300], "all of it at once")
    }

    @Test func stopHoldsUntilTheUserAnswers() async throws {
        defer { session.link.close() }
        session.pause = 0.5
        await session.link.turnOn()
        _ = try await call("get_project")
        session.stop()
        #expect(editor.agent.status == .idle)
        let id = editor.project.tracks[0].clips[0].id.short, split: [String: Any] = ["clips": [["clip": id, "at": [2]]]]
        for _ in 0..<2 { #expect(try await call("split_clips", split).text.contains("stopped you")) }
        #expect(editor.project.tracks[0].clips.count == 1 && editor.agent.status == .idle)
        try await Task.sleep(for: .seconds(0.7))
        #expect(try await !call("split_clips", split).failed, "a new request goes on")
    }

    @Test func picturesWaitForTheUser() async throws {
        defer { session.link.close() }
        await session.link.turnOn()
        let still = try plainPicture(in: folder)
        editor.edit { $0.media.append(still) }
        func look() async throws -> (types: [String], text: String, failed: Bool) {
            let result = try await post("tools/call", ["name": "view_source", "arguments": ["media": still.id.short]]).result, content = result["content"] as? [[String: Any]] ?? []
            return (content.compactMap { $0["type"] as? String }, content.first?["text"] as? String ?? "", result["isError"] as? Bool ?? true)
        }
        func asked() async throws {
            for _ in 0..<500 where editor.agent.question == nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(editor.agent.question != nil)
        }
        let stopped = Task { try await look() }
        try await asked()
        session.stop()
        #expect(try await stopped.value.types == ["text"] && editor.agent.question == nil && editor.project.agentPictures == .unasked)
        session.pause = 0
        let refused = Task { try await look() }
        try await asked()
        editor.setAgentPictures(.denied)
        let answer = try await refused.value
        #expect(answer.types == ["text"] && !answer.failed && answer.text.contains("off for this project"))
        #expect(try await look().types == ["text"] && editor.agent.question == nil, "it is asked once")
        editor.setAgentPictures(.allowed)
        #expect(try await look().types == ["text", "image"])
    }

    @Test func onlyWithAProject() async throws {
        defer { session.link.close() }
        await session.link.turnOn()
        editor.close()
        #expect(try await call("get_project").text.contains("No project is open"))
        #expect(editor.agent.status == .idle && editor.agent.messages.isEmpty)
    }

    @Test func thePanelComesFirst() async throws {
        // Reads and never answers, like an agent that is thinking.
        let script = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: script) }
        FileManager.default.createFile(atPath: script.path, contents: Data("#!/bin/sh\nexec cat > /dev/null\n".utf8), attributes: [.posixPermissions: 0o755])
        let busy = AgentSession(editor: editor, command: script, folder: folder)
        busy.patience = 0.3
        defer { busy.link.close() }
        await busy.link.turnOn()
        busy.send("potong")
        let id = editor.project.tracks[0].clips[0].id.short, split: [String: Any] = ["clips": [["clip": id, "at": [2]]]]
        #expect(try await call("split_clips", split, on: busy.link).text.contains("agent inside the app is working"))
        #expect(editor.project.tracks[0].clips.count == 1 && !busy.fromTerminal)
        busy.stop()
        for _ in 0..<40 { if try await !call("split_clips", split, on: busy.link).failed { break }; try await Task.sleep(for: .milliseconds(100)) }
        #expect(editor.project.tracks[0].clips.count == 2 && busy.fromTerminal)
    }

    /// A picture of the popover, to look at. Runs when KALA_RENDER names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KALA_RENDER"] != nil)) func picture() async throws {
        defer { session.link.close() }
        for on in [false, true] {
            if on { await session.link.turnOn(); _ = try await call("get_project"); editor.agent.question = .now }
            let host = NSHostingView(rootView: HStack(alignment: .top, spacing: 0) {
                AgentPanel(agent: editor.agent, session: session).frame(width: 320, height: 420).background(Theme.panel)
                TerminalView(link: session.link, editor: editor).background(Color(white: 0.17))
            }.font(.system(size: 12)).foregroundStyle(Theme.text).environment(\.colorScheme, .dark))
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame = CGRect(x: 0, y: 0, width: 660, height: 420)
            host.layoutSubtreeIfNeeded()
            let image = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: ProcessInfo.processInfo.environment["KALA_RENDER"]!).appending(path: "terminal-\(on).png"))
        }
    }

    @Test func theAddressStaysAndANewKeyShutsOut() async throws {
        await session.link.turnOn()
        let command = session.link.command, old = try run(entry()["headersHelper"] as! String)
        #expect(!command.contains("Bearer"), "the key is not in the shell history")
        for (file, mode) in [(folder, 0o700), (session.link.keyFile, 0o600)] {
            #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == mode)
        }
        session.link.close()
        // The next launch.
        let next = AgentSession(editor: editor, folder: folder)
        await next.link.resume()
        #expect(next.link.isOn && next.link.command == command)
        #expect(try run(entry()["headersHelper"] as! String) == old)
        await next.link.newKey()
        #expect(next.link.isOn && next.link.command == command)
        let key = try JSONDecoder().decode([String: String].self, from: Data(old.utf8))["Authorization"]
        #expect(try await post("ping", [:], key: key).status == 401)
        #expect(try await post("ping", [:]).status == 200)
        next.link.turnOff()
        let off = AgentSession(editor: editor, folder: folder)
        await off.link.resume()
        #expect(!off.link.isOn && off.link.command == command, "it stays off")
    }

    @Test func anAddressThatIsTakenIsExplained() async throws {
        defer { session.link.close() }
        await session.link.turnOn()
        let port = session.link.port
        session.link.close()
        let other = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(other) }
        var address = sockaddr_in()
        (address.sin_family, address.sin_port, address.sin_addr.s_addr) = (sa_family_t(AF_INET), port.bigEndian, inet_addr("127.0.0.1"))
        var bound: Int32 = -1
        // The system gives a closed port back a moment later.
        for _ in 0..<200 where bound != 0 {
            bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(other, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            if bound != 0 { try await Task.sleep(for: .milliseconds(25)) }
        }
        #expect(bound == 0 && listen(other, 1) == 0)
        await session.link.turnOn()
        #expect(!session.link.isOn && session.link.problem?.contains("Another program") == true)
        await session.link.newAddress()
        #expect(session.link.isOn && session.link.port != port && session.link.problem == nil)
    }
}
