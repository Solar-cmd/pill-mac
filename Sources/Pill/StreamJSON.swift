import Foundation

/// Pieces both claude CLI runners share: they talk stream-json over the CLI's stdin and stdout.
enum StreamJSON {
    /// Writes one user message (a line of stream-json) and closes stdin: the CLI then runs it to the end.
    static func sendUser(_ content: [[String: Any]], to input: FileHandle) {
        let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        if var line = try? JSONSerialization.data(withJSONObject: msg) {
            line.append(0x0A)
            try? input.write(contentsOf: line)   // throws instead of crashing if the CLI exited
        }
        try? input.close()
    }
}

/// Splits a byte stream into newline-terminated lines.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()

    func feed(_ data: Data) -> [Data] {
        buffer.append(data)
        var out: [Data] = []
        var start = buffer.startIndex
        while let nl = buffer[start...].firstIndex(of: 0x0A) {
            out.append(buffer.subdata(in: start..<nl))
            start = buffer.index(after: nl)
        }
        if start > buffer.startIndex { buffer.removeSubrange(buffer.startIndex..<start) }   // once per read, not per line
        return out
    }
}

/// A process's stderr, collected from its reading thread.
final class ErrorBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }

    var text: String { lock.lock(); defer { lock.unlock() }; return String(data: data, encoding: .utf8) ?? "" }

    /// The last 300 characters, trimmed: enough to say why it failed.
    var tail: String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)) }
}
