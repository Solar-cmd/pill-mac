import AppKit

/// What a task may do: `point` looks and shows; `do` acts, with every action through `Policy`.
enum AgentMode: String {
    case point
    case `do`

    var tools: Set<String> {
        switch self {
        case .point: ToolRouter.pointTools
        case .do: ToolRouter.doTools
        }
    }

    var policy: Policy.Mode {
        switch self {
        case .point: .point
        case .do: .do
        }
    }

    /// Appended to the agent's system prompt.
    var prompt: String {
        switch self {
        case .point:
            """
            Mode: point. You can look and point, but you can't click, type or change anything. \
            Answer the user's question about what's on their screen in three calls: observe once, \
            highlight the element that answers it once (that also moves your cursor there; label of \
            one to three words), then finish with the answer the user will read: one short sentence, \
            under 20 words, no need to say you highlighted it. Don't call move before highlight. If \
            nothing on screen answers it, skip highlight and say so in finish instead of guessing.
            """
        case .do:
            """
            Mode: do. Carry out the user's goal in the app that's in front (or one you open with \
            the app tool). Pill checks every action against its safety rules and may ask the user; \
            a denial is final: don't retry it or work around it, choose another way or finish. \
            Prefer element IDs from observe; click by x,y only when there's no element (it moves the \
            user's pointer and always needs their approval). To type, give the field's element_id \
            (or click the field first). After each action read the changed summary; observe again \
            only if you need new IDs. Use ask only when the goal is truly ambiguous. Never enter \
            passwords, payment details or personal data the user didn't give you in the goal. \
            Finish with one short sentence on what's now true on screen.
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
    private(set) var isRunning = false

    /// The app the task is about. Read once when the task starts, so switching apps
    /// mid-task doesn't change what Claude is looking at.
    var target: () -> AgentTarget? = AgentTarget.frontmost
    var onStep: ((String) -> Void)?
    var onDone: ((_ summary: String, _ success: Bool) -> Void)?
    /// Show an approval or a question in the pill; the reply closure is called once.
    var onApproval: ((Approval, @escaping (Approval.Answer) -> Void) -> Void)?
    var onQuestion: ((String, @escaping (String?) -> Void) -> Void)?
    /// Clear whatever prompt the pill shows (answered elsewhere, timed out, or stopped).
    var onPromptCleared: (() -> Void)?
    private var pendingApproval: ((Approval.Answer) -> Void)?
    private var pendingQuestion: ((String?) -> Void)?
    private(set) var mode: AgentMode = .point
    private(set) var router: ToolRouter?
    /// How long the last stop took, from the call to the CLI having exited (self-test).
    private(set) var lastStopMs: Double?

    /// Returns false if a task is already running (one at a time).
    @discardableResult
    func start(_ mode: AgentMode, goal: String) -> Bool {
        guard !isRunning else { return false }
        guard let target = target() else {
            finish("No app is in front to look at.", success: false)
            return true
        }
        isRunning = true
        self.mode = mode
        input.onPanic = { [weak self] in
            MainActor.assumeIsolated { self?.panic() }
        }
        input.start()
        let session = AgentSession()
        session.router.allowed = mode.tools
        session.router.mode = mode.policy
        session.router.target = { target }
        session.router.lastRealInput = { [input] in input.lastRealInput }
        session.router.approve = { [weak self] approval, reply in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { reply(.stopped); return }
                self.pendingApproval = reply
                self.onApproval?(approval) { [weak self] answer in
                    self?.pendingApproval = nil
                    reply(answer)
                }
            }
        }
        session.router.askUser = { [weak self] question, reply in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { reply(nil); return }
                self.pendingQuestion = reply
                self.onQuestion?(question) { [weak self] answer in
                    self?.pendingQuestion = nil
                    reply(answer)
                }
            }
        }
        session.router.onPromptExpired = { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingApproval = nil
                self?.pendingQuestion = nil
                self?.onPromptCleared?()
            }
        }
        router = session.router
        session.router.cursor = cursor
        session.router.onCall = { [weak self] tool, args, result in
            DispatchQueue.main.async { self?.describe(tool, args, result, app: target.app?.localizedName) }
        }
        session.router.onCheckpoint = { [weak self] note in self?.onStep?(note) }
        // Done the moment Claude calls finish; no waiting for the CLI's closing message.
        session.router.onFinish = { [weak self] text, success in
            MainActor.assumeIsolated {
                guard let self, self.session === session else { return }
                self.finish(text, success: success)
            }
        }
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
                    self.finish(result.isEmpty ? "Claude stopped without an answer." : result, success: !isError)
                case .failed(let why):
                    self.finish(why, success: false)
                default:
                    break
                }
            }
        }
        return true
    }

    /// Answers the approval the pill shows.
    func answerApproval(_ a: Approval.Answer) { pendingApproval?(a) }
    /// Answers Claude's question (nil skips it).
    func answerQuestion(_ text: String?) { pendingQuestion?(text) }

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
        let started = Date()
        router?.cancel()                    // no more events, approvals or questions
        pendingApproval?(.stopped)
        pendingQuestion?(nil)
        pendingApproval = nil
        pendingQuestion = nil
        onPromptCleared?()
        input.stop()
        runner?.stop { [weak self] in
            let ms = Date().timeIntervalSince(started) * 1000
            DispatchQueue.main.async { self?.lastStopMs = ms }
        }
        runner = nil
        session?.stop()
        session = nil
        router = nil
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
        case "click": onStep?("Clicked")
        case "type":
            let t = args["text"] as? String ?? ""
            onStep?("Typed “\(t.count > 30 ? t.prefix(30) + "…" : t)”")
        case "key": onStep?("Pressed \(args["combo"] as? String ?? "a key")")
        case "scroll": onStep?("Scrolled \(args["direction"] as? String ?? "")")
        case "app": onStep?("\((args["action"] as? String ?? "").capitalized) \(args["name"] as? String ?? args["bundle_id"] as? String ?? "")")
        default: break
        }
    }
}
