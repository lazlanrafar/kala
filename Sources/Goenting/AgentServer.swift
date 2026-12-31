import Foundation
import Network

/// A minimal MCP server over HTTP. Only this Mac can reach it, and only with the token.
@MainActor
final class AgentServer {
    typealias Handler = @MainActor (_ tool: String, _ input: [String: Any]) async -> ToolResult

    private(set) var port: UInt16 = 0
    let token: String
    /// What a client is told about the tools when it connects.
    private let instructions: String?
    nonisolated static func newToken() -> String { (0..<2).map { _ in UUID().uuidString }.joined() }
    private let handler: Handler
    private var listener: NWListener?
    /// Seconds a client has to send its request.
    var patience = 10.0
    private static let maxHead = 16_384, maxBody = 1_048_576

    /// `port` 0 takes any free one.
    init(port: UInt16 = 0, token: String = AgentServer.newToken(), instructions: String? = nil, handler: @escaping Handler) {
        (self.port, self.token, self.instructions, self.handler) = (port, token, instructions, handler)
    }

    func start() async throws {
        guard listener == nil else { return }
        let settings = NWParameters.tcp
        settings.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        // Else a fixed port stays taken for a while after the last launch.
        settings.allowLocalEndpointReuse = port != 0
        let listener = try NWListener(using: settings)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            // Every program on this Mac can connect. One that does not finish its request must not stay.
            let late = DispatchWorkItem { connection.cancel() }
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                DispatchQueue.main.asyncAfter(deadline: .now() + self.patience, execute: late)
                self.receive(connection, Data(), late)
            }
        }
        let states = AsyncStream<NWListener.State> { out in listener.stateUpdateHandler = { out.yield($0) } }
        listener.start(queue: .main)
        for await state in states {
            if case .ready = state { break }
            if case .failed(let error) = state { throw error }
        }
        listener.stateUpdateHandler = nil
        port = listener.port?.rawValue ?? 0
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func receive(_ connection: NWConnection, _ data: Data, _ late: DispatchWorkItem) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, done, error in
            MainActor.assumeIsolated {
                guard let self, error == nil else { return connection.cancel() }
                let data = data + (chunk ?? Data())
                switch self.parse(data) {
                case .more where done: connection.cancel()
                case .more: self.receive(connection, data, late)
                case .refuse(let status): Self.reply(connection, status, nil)
                case .body(let body):
                    late.cancel()
                    Task {
                        let answer = await self.answer(body)
                        Self.reply(connection, answer == nil ? "202 Accepted" : "200 OK", answer)
                    }
                }
            }
        }
    }

    enum Request: Equatable { case more, refuse(String), body(Data) }

    /// One request per connection. Everything is checked before the body is read.
    func parse(_ data: Data) -> Request {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > Self.maxHead ? .refuse("431 Request Header Fields Too Large") : .more
        }
        guard split.lowerBound - data.startIndex <= Self.maxHead else { return .refuse("431 Request Header Fields Too Large") }
        let lines = String(decoding: data[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .refuse("400 Bad Request") }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        // A web page that reaches this port sends an Origin, or its own host name after DNS rebinding.
        guard headers["origin"] == nil, headers["host"] == "127.0.0.1:\(port)" else { return .refuse("403 Forbidden") }
        guard headers["authorization"] == "Bearer \(token)" else { return .refuse("401 Unauthorized") }
        let request = lines[0].split(separator: " ")
        guard request.count == 3, request[1] == "/mcp" else { return .refuse("404 Not Found") }
        guard request[0] == "POST" else { return .refuse("405 Method Not Allowed") }
        guard let length = headers["content-length"].flatMap(Int.init), length >= 0 else { return .refuse("411 Length Required") }
        guard length <= Self.maxBody else { return .refuse("413 Content Too Large") }
        let body = data[split.upperBound...]
        return body.count < length ? .more : .body(Data(body.prefix(length)))
    }

    private static func reply(_ connection: NWConnection, _ status: String, _ body: Data?) {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body?.count ?? 0)\r\nConnection: close\r\n\r\n"
        // Closing with unread input would reset the connection and lose the answer, so the rest is read first.
        connection.send(content: Data(head.utf8) + (body ?? Data()), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in drain(connection) })
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { connection.cancel() }
    }

    private nonisolated static func drain(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, done, error in
            if done || error != nil { connection.cancel() } else { drain(connection) }
        }
    }

    /// Answers one JSON-RPC message. nil for notifications, which get no answer.
    func answer(_ body: Data) async -> Data? {
        func error(_ code: Int, _ message: String, _ id: Any = NSNull()) -> Data { Self.data(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]) }
        guard let message = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return error(-32700, "Invalid JSON") }
        guard let method = message["method"] as? String else { return error(-32600, "Invalid request") }
        guard let id = message["id"], id is String || id is NSNumber else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        let result: Any
        switch method {
        case "initialize":
            var hello: [String: Any] = ["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18", "capabilities": ["tools": [:] as [String: Any]],
                                        "serverInfo": ["name": "goenting", "version": "0.1"]]
            hello["instructions"] = instructions
            result = hello
        case "ping": result = [:] as [String: Any]
        case "tools/list":
            // Joined by hand: a dictionary would lose the order of the fields.
            return Data(#"{"jsonrpc":"2.0","id":"#.utf8) + Self.data(id) + Data(#","result":"#.utf8) + Data(AgentTools.listJSON.utf8) + Data("}".utf8)
        case "tools/call":
            guard let name = params["name"] as? String else { return error(-32602, "Missing tool name", id) }
            let answer = await handler(name, params["arguments"] as? [String: Any] ?? [:])
            var content: [[String: Any]] = [["type": "text", "text": answer.text]]
            if let jpeg = answer.jpeg { content.append(["type": "image", "data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"]) }
            result = ["content": content, "isError": answer.failed] as [String: Any]
        default: return error(-32601, "Unknown method \(method)", id)
        }
        return Self.data(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func data(_ value: Any) -> Data { (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data() }
}
