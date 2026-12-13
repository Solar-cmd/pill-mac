import Foundation

/// Runs the installed Claude Code CLI headlessly (uses the user's Claude login/subscription)
/// and streams text back.
final class ClaudeRunner {
    static let systemPrompt = """
    You answer questions inside a tiny popup on a Mac. Reply in one short plain-text paragraph: \
    usually 1-3 sentences and under 60 words. Lead with the answer itself, with no preamble \
    or sign-off. Never use bullet points, numbered lists, headings, bold, tables or other markdown. \
    If code is essential, include at most one short snippet inline in backticks.
    """

    static let detailedPrompt = """
    You answer questions inside a small popup on a Mac. The user asked for a detailed answer: \
    explain thoroughly in 2-4 short plain-text paragraphs (up to about 250 words), leading with the \
    direct answer. Never use bullet points, numbered lists, headings, bold, tables or other markdown. \
    If code is essential, include at most one short snippet inline in backticks.
    """

    private var process: Process?
    private var generation = 0

    private static var cachedPath: String?

    static func findClaude() -> String? {
        if let p = cachedPath { return p }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.claude/local/claude",
        ]
        if let hit = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            cachedPath = hit
            return hit
        }
        // Fall back to the user's login shell PATH.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v claude"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        let s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !s.isEmpty, FileManager.default.isExecutableFile(atPath: s) {
            cachedPath = s
            return s
        }
        return nil
    }

    func cancel() {
        generation += 1
        if let p = process, p.isRunning { p.terminate() }
        process = nil
    }

    /// Callbacks are delivered on the main queue. `onFinish(error)` is called exactly once.
    func run(prompt: String,
             image: Data? = nil,
             detailed: Bool = false,
             model: String,
             onDelta: @escaping (String) -> Void,
             onResult: @escaping (String) -> Void,
             onFinish: @escaping (String?) -> Void) {
        cancel()
        let gen = generation

        guard let path = Self.findClaude() else {
            onFinish("Couldn't find the claude CLI. Install Claude Code and sign in, then try again.")
            return
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = [
            "-p",
            "--model", model,
            "--system-prompt", detailed ? Self.detailedPrompt : Self.systemPrompt,
            "--tools", "",
            "--strict-mcp-config",
            "--no-session-persistence",
            "--setting-sources", "",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
        ]
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"]
            .joined(separator: ":")
        p.environment = env
        p.currentDirectoryURL = FileManager.default.temporaryDirectory

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr

        var finished = false
        let finish: (String?) -> Void = { [weak self] err in
            guard let self, gen == self.generation, !finished else { return }
            finished = true
            onFinish(err)
        }

        let lines = LineSplitter()
        stdout.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            for line in lines.feed(data) {
                guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let type = obj["type"] as? String else { continue }
                if type == "stream_event",
                   let ev = obj["event"] as? [String: Any],
                   ev["type"] as? String == "content_block_delta",
                   let delta = ev["delta"] as? [String: Any],
                   delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, gen == self.generation else { return }
                        onDelta(text)
                    }
                } else if type == "result" {
                    let isError = obj["is_error"] as? Bool ?? false
                    let result = obj["result"] as? String ?? ""
                    DispatchQueue.main.async { [weak self] in
                        guard let self, gen == self.generation else { return }
                        if isError {
                            finish(result.isEmpty ? "Claude returned an error." : result)
                        } else {
                            onResult(result)
                            finish(nil)
                        }
                    }
                }
            }
        }

        let errBuf = ErrorBuffer()
        stderr.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            errBuf.append(data)
        }

        p.terminationHandler = { _ in
            // Let the last stdout chunks get delivered first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let tail = errBuf.text.trimmingCharacters(in: .whitespacesAndNewlines)
                finish(tail.isEmpty ? "Claude didn't answer. Is Claude Code signed in?" : String(tail.suffix(240)))
            }
        }

        do {
            try p.run()
            process = p
            // One stream-json user message: optional screenshot + the question.
            var content: [[String: Any]] = []
            if let image {
                content.append(["type": "image",
                                "source": ["type": "base64", "media_type": "image/jpeg",
                                           "data": image.base64EncodedString()]])
            }
            content.append(["type": "text", "text": prompt])
            let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
            var line = try JSONSerialization.data(withJSONObject: msg)
            line.append(0x0A)
            stdin.fileHandleForWriting.write(line)
            try? stdin.fileHandleForWriting.close()
        } catch {
            finish("Couldn't start claude: \(error.localizedDescription)")
        }
    }
}

/// Splits a byte stream into newline-terminated lines.
private final class LineSplitter {
    private var buffer = Data()
    func feed(_ data: Data) -> [Data] {
        buffer.append(data)
        var out: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            out.append(buffer.subdata(in: buffer.startIndex..<nl))
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        return out
    }
}

private final class ErrorBuffer {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(data: data, encoding: .utf8) ?? "" }
}
