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

    /// The config files left by Pills that are no longer running (one that crashed or was
    /// killed never removed its own): names like `agent-mcp-<pid>.json` whose pid isn't alive.
    static func staleConfigs(_ names: [String], isRunning: (pid_t) -> Bool) -> [String] {
        names.filter { name in
            guard name.hasPrefix("agent-mcp-"), name.hasSuffix(".json"),
                  let pid = pid_t(name.dropFirst("agent-mcp-".count).dropLast(".json".count)), pid > 0 else { return false }
            return !isRunning(pid)
        }
    }

    /// Deletes `staleConfigs` from Pill's support folder; returns how many.
    @discardableResult
    static func removeStaleConfigs() -> Int {
        let dir = supportDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        // kill(pid, 0) fails with ESRCH only when no such process exists.
        let stale = staleConfigs(names) { kill($0, 0) == 0 || errno != ESRCH }
        for name in stale { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        return stale.count
    }

    func start() async throws {
        Self.removeStaleConfigs()
        server = MCPServer(tools: router)
        try await server.start()
        try server.writeConfig(to: Self.configURL)
    }

    func stop() {
        server?.stop()
    }
}
