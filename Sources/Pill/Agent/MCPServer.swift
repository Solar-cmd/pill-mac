import Foundation
import Network
import Security

/// Pill's MCP server for the `claude` CLI: JSON-RPC over HTTP on 127.0.0.1 only, on a random
/// port, behind a random bearer token. The CLI learns the address and token from a `0600`
/// config file that exists only while the server runs.
/// Its state changes only on start and stop; connections are handled on its own queue.
final class MCPServer: @unchecked Sendable {
    let token: String
    private(set) var port: UInt16 = 0
    private let mcp: MCPProtocol
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "pill.mcp")
    private(set) var configURL: URL?

    init(tools: ToolProvider) {
        mcp = MCPProtocol(tools: tools)
        token = Self.randomToken()
    }

    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            fatalError("no system randomness")    // never ship a guessable token
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    var url: String { "http://127.0.0.1:\(port)/mcp" }

    /// Starts listening; returns once the port is known.
    func start() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        params.acceptLocalOnly = true
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] conn in self?.serve(conn) }
        self.listener = listener
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            // Only the first ready/failed state resumes; later ones (e.g. cancel) are ignored.
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: listener?.stateUpdateHandler = nil; cont.resume()
                case .failed(let e): listener?.stateUpdateHandler = nil; cont.resume(throwing: e)
                default: break
                }
            }
            listener.start(queue: queue)
        }
        port = listener.port?.rawValue ?? 0
    }

    func stop() {
        listener?.cancel()
        listener = nil
        if let configURL { try? FileManager.default.removeItem(at: configURL) }
        configURL = nil
    }

    /// Writes the `--mcp-config` file for the CLI, readable by this user only.
    func writeConfig(to url: URL) throws {
        let config: [String: Any] = ["mcpServers": [MCPProtocol.serverName: [
            "type": "http", "url": self.url, "headers": ["Authorization": "Bearer \(token)"],
        ]]]
        let data = try JSONSerialization.data(withJSONObject: config, options: [.withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try data.write(to: url)
        configURL = url
    }

    // MARK: Connections

    private func serve(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, parser: HTTPRequestParser())
    }

    private func receive(_ conn: NWConnection, parser: HTTPRequestParser) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self, error == nil else { conn.cancel(); return }
            var parser = parser
            if let data { parser.feed(data) }
            do {
                if let request = try parser.next() {
                    Task {
                        let response = await self.respond(to: request)
                        conn.send(content: response.data, completion: .contentProcessed { _ in
                            if done { conn.cancel() } else { self.receive(conn, parser: parser) }
                        })
                    }
                    return
                }
            } catch {
                conn.send(content: HTTPResponse.empty(400).data, completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            if done { conn.cancel() } else { self.receive(conn, parser: parser) }
        }
    }

    func respond(to request: HTTPRequest) async -> HTTPResponse {
        guard request.path == "/mcp" else { return .empty(404) }
        // Browsers send Origin; the CLI doesn't. Refusing it blocks web pages (DNS rebinding).
        guard request.headers["origin"] == nil else { return .empty(403) }
        guard Self.constantTimeEqual(request.headers["authorization"] ?? "", "Bearer \(token)") else {
            return .empty(401)
        }
        guard request.method == "POST" else { return .empty(405) }   // no server-sent event stream
        guard let reply = await mcp.handle(request.body) else { return .empty(202) }
        return .json(reply)
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
