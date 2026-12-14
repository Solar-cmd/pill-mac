import Foundation

/// Runs the installed Claude Code CLI headlessly (uses the user's Claude login/subscription)
/// and streams text back.
final class ClaudeRunner {
    static let systemPrompt = """
    You answer questions inside a tiny popup on a Mac. Reply in one short plain-text paragraph: \
    usually 1-3 sentences and under 60 words. Lead with the answer itself, with no preamble \
    or sign-off. Never use bullet points, numbered lists, headings, bold, tables or other markdown. \
    When the answer is code (or needs it), give one short sentence, then the code in a single \
    fenced ``` block, as short as possible; the length limits don't apply to the code itself.
    """

    static let detailedPrompt = """
    You answer questions inside a small popup on a Mac. The user asked for a detailed answer: \
    explain thoroughly in 2-4 short plain-text paragraphs (up to about 250 words), leading with the \
    direct answer. Never use bullet points, numbered lists, headings, bold, tables or other markdown. \
    When code helps, put it in fenced ``` blocks between the paragraphs.
    """

    private var process: Process?
    private var generation = 0

    /// Guards the path cache; also signalled when a login-shell lookup ends.
    private static let pathLock = NSCondition()
    private static var cachedPath: String?
    private static var lastMiss: Date?
    private static var lookupInFlight = false

    private static var knownCandidates: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.claude/local/claude",
        ]
    }

    /// The first known install location that holds an executable `claude`.
    static func knownPath(in candidates: [String]) -> String? {
        candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    /// What a finished login-shell lookup leaves cached: a path already found (a known
    /// install location) always wins over the shell's answer.
    static func pathAfterLookup(cached: String?, found: String?) -> String? {
        cached ?? found
    }

    /// The `claude` binary: the cached hit, else a known install location, else the login
    /// shell's `PATH` (slow, so it runs in the background). On the main thread this waits for
    /// that lookup at most 1 s, then returns nil; a miss is retried at most every 60 s.
    static func findClaude() -> String? {
        pathLock.lock()
        if let p = cachedPath { pathLock.unlock(); return p }
        pathLock.unlock()
        if let hit = knownPath(in: knownCandidates) {
            pathLock.lock(); cachedPath = hit; pathLock.unlock()
            return hit
        }
        pathLock.lock(); defer { pathLock.unlock() }
        if cachedPath == nil, !lookupInFlight {
            let missedRecently = lastMiss.map { Date().timeIntervalSince($0) < 60 } ?? false
            if missedRecently { return nil }
            startLookupLocked()
        }
        let deadline = Thread.isMainThread ? Date().addingTimeInterval(1) : Date.distantFuture
        while cachedPath == nil, lookupInFlight {
            if !pathLock.wait(until: deadline) { break }
        }
        return cachedPath
    }

    /// Find the path off the main thread (no-op if cached or a lookup is already running):
    /// the known install locations first, the login-shell lookup only if none has `claude`.
    static func resolveInBackground() {
        pathLock.lock()
        if cachedPath != nil || lookupInFlight { pathLock.unlock(); return }
        pathLock.unlock()
        if let hit = knownPath(in: knownCandidates) {
            pathLock.lock(); if cachedPath == nil { cachedPath = hit }; pathLock.unlock()
            return
        }
        pathLock.lock(); defer { pathLock.unlock() }
        if cachedPath == nil, !lookupInFlight { startLookupLocked() }
    }

    /// Starts the login-shell lookup on a background queue. Call with `pathLock` held.
    private static func startLookupLocked() {
        lookupInFlight = true
        DispatchQueue.global(qos: .utility).async { shellLookup() }
    }

    private static func shellLookup() {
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
        let found = !s.isEmpty && FileManager.default.isExecutableFile(atPath: s) ? s : nil
        pathLock.lock(); defer { pathLock.unlock() }
        cachedPath = pathAfterLookup(cached: cachedPath, found: found)
        if cachedPath == nil { lastMiss = Date() }
        lookupInFlight = false
        pathLock.broadcast()
    }

    /// A `claude` process started ahead of time and waiting on stdin, so a question skips
    /// the CLI's ~0.5-0.9 s startup. Keyed by the settings it was launched with.
    private struct Warm { let process: Process; let stdin: Pipe; let stdout: Pipe; let stderr: Pipe; let key: String }
    private var warm: Warm?

    func cancel() {
        generation += 1
        if let p = process, p.isRunning { p.terminate() }
        process = nil
    }

    /// Start a process for the next question (no-op if a matching one is ready).
    func prewarm(model: String, detailed: Bool = false) {
        let key = "\(model)|\(detailed)"
        if let w = warm, w.key == key, w.process.isRunning { return }
        discardWarm()
        warm = try? launch(model: model, detailed: detailed)
    }

    func discardWarm() {
        if let w = warm, w.process.isRunning { w.process.terminate() }
        warm = nil
    }

    private func launch(model: String, detailed: Bool) throws -> Warm {
        guard let path = Self.findClaude() else { throw NSError(domain: "Pill", code: 1) }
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
        try p.run()
        return Warm(process: p, stdin: stdin, stdout: stdout, stderr: stderr, key: "\(model)|\(detailed)")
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

        guard Self.findClaude() != nil else {
            onFinish("Couldn't find the claude CLI. Install Claude Code and sign in, then try again.")
            return
        }

        // Use the pre-started process when it matches; otherwise start one now.
        let job: Warm
        let key = "\(model)|\(detailed)"
        if let w = warm, w.key == key, w.process.isRunning {
            job = w
            warm = nil
        } else {
            discardWarm()
            do { job = try launch(model: model, detailed: detailed) } catch {
                onFinish("Couldn't start claude: \(error.localizedDescription)")
                return
            }
        }
        let p = job.process
        process = p

        var finished = false
        let finish: (String?) -> Void = { [weak self] err in
            guard let self, gen == self.generation, !finished else { return }
            finished = true
            onFinish(err)
        }

        let lines = LineSplitter()
        job.stdout.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            for line in lines.feed(data) {
                // Cheap pre-check: skip the many non-text events without parsing JSON.
                guard line.count > 20 else { continue }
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
        job.stderr.fileHandleForReading.readabilityHandler = { h in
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
        // A pre-started process may have exited while waiting (e.g. signed out).
        if !p.isRunning { p.terminationHandler?(p) }

        // One stream-json user message: optional screenshot + the question.
        var content: [[String: Any]] = []
        if let image {
            content.append(["type": "image",
                            "source": ["type": "base64", "media_type": "image/jpeg",
                                       "data": image.base64EncodedString()]])
        }
        content.append(["type": "text", "text": prompt])
        let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        if var line = try? JSONSerialization.data(withJSONObject: msg) {
            line.append(0x0A)
            try? job.stdin.fileHandleForWriting.write(contentsOf: line)   // throws instead of crashing if it exited
        }
        try? job.stdin.fileHandleForWriting.close()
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
