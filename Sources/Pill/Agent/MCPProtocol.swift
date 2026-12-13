import Foundation

/// Runs tools for the MCP layer. `ToolRouter` is the real one; tests use a stub.
protocol ToolProvider: AnyObject {
    var specs: [ToolSpec] { get }
    func call(_ spec: ToolSpec, arguments: [String: Any]) async -> ToolResult
}

/// The JSON-RPC side of MCP, free of networking so it can be tested directly: one request
/// object in, one response object out (nil for notifications, which get no reply).
struct MCPProtocol {
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let serverName = "pill"

    let tools: ToolProvider

    func handle(_ body: Data) async -> [String: Any]? {
        guard let obj = try? JSONSerialization.jsonObject(with: body),
              let req = obj as? [String: Any] else {
            return Self.error(id: NSNull(), code: -32700, "parse error: send one JSON-RPC object")
        }
        guard req["jsonrpc"] as? String == "2.0", let method = req["method"] as? String else {
            return Self.error(id: req["id"] ?? NSNull(), code: -32600, "invalid request")
        }
        // No id: a notification (e.g. notifications/initialized). Nothing to send back.
        guard let id = req["id"], !(id is NSNull) else { return nil }
        let params = req["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            let version = Self.supportedVersions.contains(asked) ? asked : Self.supportedVersions[0]
            return Self.result(id: id, [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": Self.serverName, "version": "2.0"],
            ])
        case "ping":
            return Self.result(id: id, [:])
        case "tools/list":
            return Self.result(id: id, ["tools": tools.specs.map(\.listing)])
        case "tools/call":
            guard let name = params["name"] as? String,
                  let spec = tools.specs.first(where: { $0.name == name }) else {
                return Self.error(id: id, code: -32602, "unknown tool")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let result: ToolResult
            switch spec.validate(args) {
            case .failure(let e): result = .error(e)
            case .success(let valid): result = await tools.call(spec, arguments: valid)
            }
            return Self.result(id: id, ["content": result.content, "isError": result.isError])
        default:
            return Self.error(id: id, code: -32601, "method not found: \(method)")
        }
    }

    static func result(id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func error(id: Any, code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }
}
