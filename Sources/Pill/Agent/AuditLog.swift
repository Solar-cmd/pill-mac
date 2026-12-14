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
    private static let timeFormat = ISO8601DateFormatter()
    /// Kept open between writes; reopened after a rollover, `clear()`, or the file being deleted.
    private var handle: FileHandle?

    init(url: URL) { self.url = url }

    deinit { try? handle?.close() }

    func write(_ e: Entry) {
        lock.lock(); defer { lock.unlock() }
        var obj: [String: Any] = [
            "time": Self.timeFormat.string(from: Date()),
            "task": e.task, "step": e.step, "tool": e.tool, "target": e.target,
            "risk": e.risk, "decision": e.decision, "approver": e.approver,
            "result": String(e.result.prefix(300)), "ms": e.ms,
        ]
        obj.merge(e.extra) { a, _ in a }
        guard var line = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        guard var h = openHandle(), var size = try? h.seekToEnd() else { return }
        if size > maxBytes {
            closeHandle()
            let fm = FileManager.default
            let old = url.deletingPathExtension().appendingPathExtension("1.jsonl")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
            guard let fresh = openHandle(), let end = try? fresh.seekToEnd() else { return }
            h = fresh; size = end
        }
        try? h.write(contentsOf: line)
    }

    /// The open log file, creating it (mode 0600, in its folder) when it isn't there. Call with the lock held.
    private func openHandle() -> FileHandle? {
        if let h = handle {
            // Still the file at `url`? Deleting it (or `clear()` from another AuditLog) leaves no links.
            var st = stat()
            if fstat(h.fileDescriptor, &st) == 0, st.st_nlink > 0 { return h }
            closeHandle()
        }
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try? FileHandle(forWritingTo: url)
        return handle
    }

    private func closeHandle() {
        try? handle?.close()
        handle = nil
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
        closeHandle()
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("1.jsonl"))
    }
}
