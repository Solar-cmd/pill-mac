import AppKit

/// What a task may do. Phase 1 has `point` only: look and show, never act.
enum AgentMode: String {
    case point

    var tools: Set<String> {
        switch self {
        case .point: ToolRouter.pointTools
        }
    }

    /// Appended to the agent's system prompt.
    var prompt: String {
        switch self {
        case .point:
            """
            Mode: point. You can look and point, but you can't click, type or change anything. \
            Answer the user's question about what's on their screen: observe, then highlight the \
            element that answers it (that also moves your cursor there; use a short label), then call \
            finish with the answer the user will read: one short sentence, under 20 words, no \
            need to say you highlighted it. If nothing on screen answers it, \
            say so in finish instead of guessing.
            """
        }
    }
}

/// Runs one agent task at a time: starts Pill's tool server and the CLI, keeps the pill's
/// status line current, drives the cursor, and tears everything down when the task ends.
@MainActor
final class AgentController {
    let cursor = AgentCursor()
    /// Watches for the panic hotkey (and, from Phase 2, the user taking over) during a task.
    let input = RealInputMonitor()
    private var session: AgentSession?
    private var runner: AgentRunner?
    private var summary: (text: String, success: Bool)?
    private(set) var isRunning = false

    /// The app the task is about. Read once when the task starts, so switching apps
    /// mid-task doesn't change what Claude is looking at.
    var target: () -> AgentTarget? = AgentTarget.frontmost
    var onStep: ((String) -> Void)?
    var onDone: ((_ summary: String, _ success: Bool) -> Void)?

    /// Returns false if a task is already running (one at a time).
    @discardableResult
    func start(_ mode: AgentMode, goal: String) -> Bool {
        guard !isRunning else { return false }
        guard let target = target() else {
            finish("No app is in front to look at.", success: false)
            return true
        }
        isRunning = true
        summary = nil
        input.onPanic = { [weak self] in
            MainActor.assumeIsolated { self?.panic() }
        }
        input.start()
        let session = AgentSession()
        session.router.allowed = mode.tools
        session.router.target = { target }
        session.router.cursor = cursor
        session.router.onCall = { [weak self] tool, args, result in
            DispatchQueue.main.async { self?.describe(tool, args, result, app: target.app?.localizedName) }
        }
        session.router.onCheckpoint = { [weak self] note in self?.onStep?(note) }
        session.router.onFinish = { [weak self] text, success in self?.summary = (text, success) }
        self.session = session
        onStep?("Looking…")

        Task { @MainActor in
            do { try await session.start() } catch {
                self.finish("Couldn't start Pill's tool server: \(error.localizedDescription)", success: false)
                return
            }
            guard self.session === session else { return }      // stopped meanwhile
            let runner = AgentRunner()
            self.runner = runner
            runner.start(goal: goal, tools: Array(mode.tools), modePrompt: mode.prompt) { [weak self] event in
                guard let self, self.session === session else { return }
                switch event {
                case .finished(let result, let isError, _, _):
                    if let s = self.summary { self.finish(s.text, success: s.success) }
                    else { self.finish(result.isEmpty ? "Claude stopped without an answer." : result, success: !isError) }
                case .failed(let why):
                    self.finish(why, success: false)
                default:
                    break
                }
            }
        }
        return true
    }

    /// Ends the task now: the CLI is terminated and the cursor disappears.
    func stop() {
        guard isRunning else { return }
        tearDown()
        cursor.teardown()
    }

    /// The hotkey: stop now and say so.
    private func panic() {
        guard isRunning else { return }
        stop()
        onDone?("Stopped (\(RealInputMonitor.panicDescription)).", false)
    }

    private func finish(_ text: String, success: Bool) {
        tearDown()
        cursor.state = success ? .done : .error
        // Leave the ring up long enough to read, then fade.
        cursor.hide(after: success ? 4.5 : 2)
        onDone?(text, success)
    }

    private func tearDown() {
        input.stop()
        runner?.stop()
        runner = nil
        session?.stop()
        session = nil
        isRunning = false
    }

    /// One line for the pill, from a tool call.
    private func describe(_ tool: String, _ args: [String: Any], _ result: ToolResult, app: String?) {
        guard isRunning, !result.isError else { return }
        switch tool {
        case "observe": onStep?("Looking at \(app ?? "the window")…")
        case "highlight", "move":
            if let label = args["label"] as? String, !label.isEmpty { onStep?("Pointing at “\(label)”") }
            else { onStep?("Pointing…") }
        default: break
        }
    }
}
