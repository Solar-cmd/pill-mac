import Foundation

/// Offline answers from Qwen3 1.7B, served by a private llama.cpp `llama-server`
/// on 127.0.0.1. The server starts on first use and stays up until Pill quits.
final class LocalRunner {
    static let displayName = "Qwen3 1.7B"
    static let port = 8791

    static var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Pill", isDirectory: true)
    }
    static var modelPath: String { supportDir.appendingPathComponent("Qwen3-1.7B-Q4_K_M.gguf").path }

    static var serverPath: String? {
        ["/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var isInstalled: Bool {
        serverPath != nil && FileManager.default.fileExists(atPath: modelPath)
    }

    static let systemPrompt = ClaudeRunner.systemPrompt +
        " If you are not sure about a fact, say so briefly instead of guessing. /no_think"

    private var server: Process?
    private var task: Task<Void, Never>?
    private var generation = 0
    private let base = URL(string: "http://127.0.0.1:\(LocalRunner.port)")!

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
    }

    /// Load the model in the background so the first offline answer doesn't wait for it.
    func warmUp() {
        guard Self.isInstalled, task == nil else { return }
        Task { [weak self] in try? await self?.ensureServer() }
    }

    func shutdown() {
        cancel()
        if let s = server, s.isRunning { s.terminate() }
        server = nil
        Self.killStrayServers()
    }

    /// Stops any model server Pill left running (e.g. after Pill was force-quit).
    static func killStrayServers() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-f", "llama-server -m \(modelPath)"]
        try? p.run()
        p.waitUntilExit()
    }

    /// Callbacks arrive on the main queue; `onFinish` is called once (unless cancelled).
    func run(prompt: String,
             history: [(String, String)] = [],
             detailed: Bool = false,
             onDelta: @escaping (String) -> Void,
             onFinish: @escaping (String?) -> Void) {
        cancel()
        let gen = generation
        let deliver: (@escaping () -> Void) -> Void = { block in
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation else { return }
                block()
            }
        }

        guard Self.isInstalled else {
            onFinish("The offline model isn't installed (needs llama.cpp and the Qwen3 1.7B file).")
            return
        }

        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.ensureServer()

                var req = URLRequest(url: self.base.appendingPathComponent("v1/chat/completions"))
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.timeoutInterval = 120
                let body: [String: Any] = [
                    "messages": [["role": "system", "content": detailed
                                    ? ClaudeRunner.detailedPrompt + " If you are not sure about a fact, say so briefly instead of guessing. /no_think"
                                    : Self.systemPrompt]]
                        + history.flatMap { [["role": "user", "content": $0.0], ["role": "assistant", "content": $0.1]] }
                        + [["role": "user", "content": prompt]],
                    "stream": true,
                    "temperature": 0.7,
                    "top_p": 0.8,
                    "max_tokens": detailed ? 800 : 320,
                    "chat_template_kwargs": ["enable_thinking": false],
                ]
                req.httpBody = try JSONSerialization.data(withJSONObject: body)

                let (bytes, response) = try await URLSession.shared.bytes(for: req)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    throw LocalError.message("Local model returned HTTP \(http.statusCode).")
                }

                var filter = ThinkFilter()
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    guard line.hasPrefix("data: ") else { continue }
                    let payload = line.dropFirst(6)
                    if payload == "[DONE]" { break }
                    guard let data = payload.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let choices = obj["choices"] as? [[String: Any]],
                          let delta = choices.first?["delta"] as? [String: Any],
                          let piece = delta["content"] as? String else { continue }
                    let visible = filter.feed(piece)
                    if !visible.isEmpty { deliver { onDelta(visible) } }
                }
                deliver { onFinish(nil) }
            } catch is CancellationError {
            } catch {
                if Task.isCancelled { return }
                let msg = (error as? LocalError)?.text ?? "Local model error: \(error.localizedDescription)"
                deliver { onFinish(msg) }
            }
        }
    }

    // MARK: Server lifecycle

    private func healthy() async -> Bool {
        var req = URLRequest(url: base.appendingPathComponent("health"))
        req.timeoutInterval = 1
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    /// One model load at a time: a warm-up and a question arriving together share it.
    private let startLock = NSLock()
    private var starting: Task<Void, Error>?

    private func ensureServer() async throws {
        if await healthy() { return }
        startLock.lock()
        let job: Task<Void, Error>
        if let existing = starting {
            job = existing
        } else {
            job = Task { [weak self] in
                defer { self?.startLock.withLock { self?.starting = nil } }
                try await self?.startServer()
            }
            starting = job
        }
        startLock.unlock()
        try await job.value
    }

    private func startServer() async throws {
        if await healthy() { return }

        if server?.isRunning != true {
            guard let exe = Self.serverPath else { throw LocalError.message("llama-server not found.") }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = [
                "-m", Self.modelPath,
                "--host", "127.0.0.1",
                "--port", "\(Self.port)",
                "-c", "4096",
                "-ngl", "99",
                "--jinja",
            ]
            try? FileManager.default.createDirectory(at: Self.supportDir, withIntermediateDirectories: true)
            let logURL = Self.supportDir.appendingPathComponent("llama-server.log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            let log = try? FileHandle(forWritingTo: logURL)
            p.standardOutput = log ?? FileHandle.nullDevice
            p.standardError = log ?? FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            try p.run()
            server = p
        }

        // Wait for the model to load (usually a few seconds).
        for _ in 0..<240 {
            try Task.checkCancellation()
            if await healthy() { return }
            if server?.isRunning != true {
                throw LocalError.message("The local model server stopped. See llama-server.log in ~/Library/Application Support/Pill.")
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw LocalError.message("The local model took too long to load.")
    }
}

private enum LocalError: Error {
    case message(String)
    var text: String { if case .message(let m) = self { return m }; return "" }
}

/// Hides any <think>…</think> reasoning the model emits; returns only new visible text.
private struct ThinkFilter {
    private var raw = ""
    private var emitted = 0

    mutating func feed(_ piece: String) -> String {
        raw += piece
        var visible = raw.replacingOccurrences(
            of: "<think>[\\s\\S]*?</think>", with: "", options: .regularExpression)
        if let open = visible.range(of: "<think>") { visible = String(visible[..<open.lowerBound]) }
        // Hold back a partial "<think" tag at the very end.
        for n in stride(from: min(6, visible.count), through: 1, by: -1) where "<think>".hasPrefix(visible.suffix(n)) {
            visible = String(visible.dropLast(n))
            break
        }
        let trimmed = String(visible.drop(while: { $0.isWhitespace }))
        guard trimmed.count > emitted else { return "" }
        let new = String(trimmed.dropFirst(emitted))
        emitted = trimmed.count
        return new
    }
}
