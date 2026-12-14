import Foundation

/// A live, plain log of what happens in the background during /demo runs.
@MainActor
final class DemoLog {
    static let shared = DemoLog()
    static let maxLines = 2000

    private(set) var lines: [String] = []
    /// Called after any change (a line added or the log cleared).
    var onChange: (() -> Void)?

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.S"
        return f
    }()

    func add(_ text: String, task: String? = nil) {
        let prefix = Self.stamp.string(from: Date())
        let tag = task.map { " [\($0)]" } ?? ""
        lines.append("\(prefix)\(tag) \(text)")
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
        onChange?()
    }

    func clear() {
        lines.removeAll()
        onChange?()
    }

    /// For background code: logs on the main queue.
    nonisolated static func post(_ text: String, task: String? = nil) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { DemoLog.shared.add(text, task: task) }
        }
    }
}
