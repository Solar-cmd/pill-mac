import Foundation

/// One JSON line per agent tool call, in a file only you can read
/// (~/Library/Application Support/Pill/audit.jsonl, mode 0600). Typed text is recorded by
/// length only, never its content. Rolls over to audit.1.jsonl past 2 MB.
final class AuditLog: @unchecked Sendable {
    struct Entry {
        var task: String
        var step: Int
        var tool: String
        var target = ""
        var risk = ""
        var decision = "allow"     // allow / ask / deny / n/a
        var approver = "policy"    // policy / user / rule / timeout / stopped
        var result = "ok"
        var ms = 0
        var extra: [String: Any] = [:]
    }

    static let shared = AuditLog(url: AgentSession.supportDirectory.appendingPathComponent("audit.jsonl"))

    let url: URL
    private let lock = NSLock()
    private let maxBytes = 2_000_000

    init(url: URL) { self.url = url }

    func write(_ e: Entry) {
        var obj: [String: Any] = [
            "time": ISO8601DateFormatter().string(from: Date()),
            "task": e.task, "step": e.step, "tool": e.tool, "target": e.target,
            "risk": e.risk, "decision": e.decision, "approver": e.approver,
            "result": String(e.result.prefix(300)), "ms": e.ms,
        ]
        obj.merge(e.extra) { a, _ in a }
        guard var line = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int), size > maxBytes {
            let old = url.deletingPathExtension().appendingPathExtension("1.jsonl")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: line)
    }

    /// The lines for one task, oldest first.
    func lines(task: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }.filter { $0["task"] as? String == task }
    }

    /// The task ID of the most recent line.
    func lastTask() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let text = try? String(contentsOf: url, encoding: .utf8), let last = text.split(separator: "\n").last,
              let obj = (try? JSONSerialization.jsonObject(with: Data(last.utf8))) as? [String: Any] else { return nil }
        return obj["task"] as? String
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("1.jsonl"))
    }
}
