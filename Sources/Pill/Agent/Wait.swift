import AppKit

/// Polling waits for the agent's tools (off the main thread). They check first and never sleep
/// once the limit has passed, so a limit of 0 is a single check.
enum Wait {
    /// The first non-nil value of `probe`, checking every `every` seconds for up to `limit` seconds.
    static func value<T>(_ limit: TimeInterval, every: TimeInterval = 0.03, _ probe: () -> T?) -> T? {
        let deadline = Date().addingTimeInterval(limit)
        while true {
            if let v = probe() { return v }
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { return nil }
            Thread.sleep(forTimeInterval: min(every, left))
        }
    }

    /// Whether `condition` came true within `limit` seconds.
    @discardableResult
    static func until(_ limit: TimeInterval, every: TimeInterval = 0.03, _ condition: () -> Bool) -> Bool {
        value(limit, every: every) { condition() ? true : nil } ?? false
    }
}

extension AgentTarget {
    /// Whether the target's app is the one in front.
    var isFrontmost: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
}
