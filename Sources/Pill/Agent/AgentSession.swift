import Foundation

/// One agent task's plumbing: the tool router and the MCP server the CLI connects to, plus
/// the CLI config file. Created per task and torn down when it ends, so no server or token
/// outlives the task.
final class AgentSession {
    let router = ToolRouter()
    private(set) var server: MCPServer!
    /// This session's CLI config: the process's usual file, or, while another session in this
    /// Pill holds that one (tasks running side by side), a file of its own.
    private(set) var configURL = AgentSession.configURL
    private static let lock = NSLock()
    nonisolated(unsafe) private static var baseInUse = false
    nonisolated(unsafe) private static var counter = 0
    private var holdsBase = false
    /// Stopped (maybe while start was still waiting): start then tears down what it made.
    private var stopped = false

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
            // agent-mcp-<pid>.json, or agent-mcp-<pid>-<n>.json for a task running beside another.
            guard name.hasPrefix("agent-mcp-"), name.hasSuffix(".json"),
                  let pid = pid_t(name.dropFirst("agent-mcp-".count).dropLast(".json".count).split(separator: "-").first ?? ""),
                  pid > 0 else { return false }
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
        if stopped { server.stop(); throw CancellationError() }
        configURL = Self.lock.withLock {
            if !Self.baseInUse { Self.baseInUse = true; holdsBase = true; return Self.configURL }
            Self.counter += 1
            return Self.supportDirectory.appendingPathComponent("agent-mcp-\(ProcessInfo.processInfo.processIdentifier)-\(Self.counter).json")
        }
        try server.writeConfig(to: configURL)
    }

    func stop() {
        stopped = true
        server?.stop()
        if holdsBase { Self.lock.withLock { Self.baseInUse = false }; holdsBase = false }
    }
}
