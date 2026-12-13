import Foundation

/// One agent task's plumbing: the tool router and the MCP server the CLI connects to, plus
/// the CLI config file. Created per task and torn down when it ends, so no server or token
/// outlives the task.
final class AgentSession {
    let router = ToolRouter()
    private(set) var server: MCPServer!

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pill", isDirectory: true)
    }

    /// Per process, so a second Pill (e.g. a self-test) can't overwrite or delete this one's.
    static var configURL: URL {
        supportDirectory.appendingPathComponent("agent-mcp-\(ProcessInfo.processInfo.processIdentifier).json")
    }

    func start() async throws {
        server = MCPServer(tools: router)
        try await server.start()
        try server.writeConfig(to: Self.configURL)
    }

    func stop() {
        server?.stop()
    }
}
