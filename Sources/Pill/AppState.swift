import AppKit
import Combine
import Network

final class AppState: ObservableObject {
    @Published var input = "" { didSet { refreshHints(); warmIfWork() } }
    @Published var answer = "" { didSet { if answer != oldValue { answerChanged() } } }
    @Published var error: String? { didSet { if error != oldValue { answerChanged() } } }
    @Published var isLoading = false { didSet { refreshHints() } }
    @Published var isShown = false           // drives the open/close animation
    @Published var hintIndex = 0             // highlighted slash command
    @Published var hintStart = 0             // first row shown when the list scrolls
    @Published var chip: String? { didSet { refreshHints(); warmIfWork() } }   // command turned into a tag in front of the message
    static let visibleHints = 6

    // Enter on /haiku /sonnet /opus /local /claude /auto changes these for the conversation
    // (until the pill closes); Tab makes a tag that applies to one message only.
    var sessionModel: String? { didSet { refreshHints() } }
    var sessionBackend: String? { didSet { refreshHints() } }
    var model: String { sessionModel ?? Settings.model }
    var backend: String { sessionBackend ?? Settings.backend }
    static let modelNames = ["haiku", "sonnet", "opus"]
    static let backendNames = ["local", "claude", "auto"]
    var savingDefault = false
    /// Text highlighted in the app you were in when the pill opened, for /clip.
    @Published var selectionAtOpen: String? { didSet { refreshHints() } }

    @Published var flipX = false             // pill sits left of the cursor (near right edge)
    @Published var flipY = false             // pill sits above the cursor (near bottom edge)
    @Published var footnote: String?          // e.g. "Qwen3 1.7B · offline"
    @Published var isOnline = true

    /// The conversation so far; it lasts while the pill is open.
    struct Turn { let user: String; let assistant: String }
    var history: [Turn] = []
    var pendingQuestion: String?
    /// The text that produced the answer on screen (shown dimmed and pre-selected).
    @Published var lastSubmitted: String? { didSet { refreshHints() } }
    /// The answer area is showing a command's result, not a reply from a model.
    @Published var isCommandOutput = false
    /// `/long` with no question: the next message gets a detailed answer.
    @Published var nextDetailed = false
    /// Keyboard scrolling of answers taller than the pill (clicks pass through the pill).
    @Published var answerScrollY: CGFloat = 0
    var answerMaxScroll: CGFloat = 0

    weak var textView: NSTextView?
    /// Typing reaches the pill while the app you're in keeps its focus (kept across conversations).
    var keysWithoutFocus = false
    var onEscape: (() -> Void)?
    /// Starts an agent task (/work); returns false if one is already running.
    /// The flag: continue the previous task's Claude session (a follow-up in this conversation).
    var onAgentTask: ((AgentMode, String, Bool) -> Bool)?
    /// The previous turn in this conversation was a /work task (finished, failed or stopped),
    /// so the next /work continues its Claude session. Cleared by a plain ask and a new conversation.
    var lastTurnWasWork = false
    /// The running /work task's goal, until its outcome is added to the conversation.
    var workGoal: String?
    /// A /work task refused in local mode, started if the user switches to Claude next.
    var refusedLocalWork: (mode: AgentMode, goal: String)?
    /// Stops a running agent task (a new message, closing the pill).
    var onStopAgent: (() -> Void)?
    /// The user stopped everything (Esc on a running task, /stop): side tasks too.
    var onStopAll: (() -> Void)?
    var onOpenDemo: (() -> Void)?
    /// Whether an agent task is running (Esc stops it instead of closing the pill).
    var agentRunning: () -> Bool = { false }
    /// `/resume`: continues the last unfinished task; returns an error to show, or nil.
    var onResumeAgent: (() -> String?)?
    /// What Claude is waiting on the user for, shown as a row in the pill.
    @Published var prompt: AgentPrompt?
    var onApprovalAnswer: ((Approval.Answer) -> Void)?
    var onQuestionAnswer: ((String?) -> Void)?
    var onSettingsChanged: (() -> Void)?

    let claude = ClaudeRunner()
    let local = LocalRunner()
    let pathMonitor = NWPathMonitor()

    init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                let online = path.status == .satisfied
                let changed = online != self.isOnline
                self.isOnline = online
                if changed && self.isShown { self.prepare() }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "pill.network"))
    }

    var hasAnswer: Bool { !answer.isEmpty || error != nil }

    /// The input still holds the message that was just answered.
    var showingAnsweredMessage: Bool { hasAnswer && input == lastSubmitted }
    /// An answer is on screen and a new message is being typed under it.
    var isComposingReply: Bool { hasAnswer && !isLoading && !isCommandOutput && input != lastSubmitted }

    /// The command list is showing (cheap; checked every animation frame).
    var hintsOpen: Bool {
        chip == nil && !isLoading && input.hasPrefix("/") && !input.contains("\n") && !showingAnsweredMessage
    }

    /// Matching commands while the user is typing a slash command. Stored: recomputed by
    /// `refreshHints()` when the input, chip, loading state, answer, selection, model/backend or
    /// settings change, so the view and the per-frame tick just read it.
    private(set) var commandHints: [SlashCommand] = []

    /// Typing a /work task: get Claude ready meanwhile, so the task starts sooner.
    var onWarmUp: (() -> Void)?
    func warmIfWork() {
        guard backend != "local", chip == "work" || input.lowercased().hasPrefix("/work") else { return }
        onWarmUp?()
    }

    func refreshHints() {
        guard hintsOpen else {
            if !commandHints.isEmpty { commandHints = [] }
            return
        }
        let typed = input.dropFirst().split(separator: " ", maxSplits: 1).first.map { $0.lowercased() } ?? ""
        commandHints = commands.filter { typed.isEmpty || $0.name.hasPrefix(typed) }
    }

    /// Natural width of the answer on screen (trimmed, like the view), measured when it changes.
    private(set) var answerWidth: CGFloat = 0

    private func answerChanged() {
        let text = (error ?? answer).trimmingCharacters(in: .whitespacesAndNewlines)
        answerWidth = text.isEmpty ? 0 : Metrics.answerWidth(text)
        refreshHints()
    }

    var selectedHint: SlashCommand? {
        let hints = commandHints
        guard !hints.isEmpty else { return nil }
        return hints[min(max(hintIndex, 0), hints.count - 1)]
    }

    /// The rows on screen: at most `visibleHints`, scrolled so the highlighted one shows.
    var shownHints: ArraySlice<SlashCommand> {
        let hints = commandHints
        let start = min(hintStart, max(0, hints.count - Self.visibleHints))
        return hints[start..<min(hints.count, start + Self.visibleHints)]
    }

    /// ↑ / ↓ through the hints (wraps). Returns false when no hints are showing.
    func moveHint(_ delta: Int) -> Bool {
        let n = commandHints.count
        guard n > 0 else { return false }
        hintIndex = ((min(hintIndex, n - 1) + delta) % n + n) % n
        if hintIndex < hintStart { hintStart = hintIndex }
        if hintIndex >= hintStart + Self.visibleHints { hintStart = hintIndex - Self.visibleHints + 1 }
        return true
    }

    /// Tab: turn the highlighted command into a tag; anything typed after it stays as the message.
    func completeHint() -> Bool {
        guard let c = selectedHint else { return false }
        let rest = input.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        setChip(c.name, message: rest)
        return true
    }

    func setChip(_ name: String, message: String) {
        chip = name
        if Self.modelNames.contains(name) { claude.prewarm(model: name) }   // ready for the one-off
        input = message
        hintIndex = 0
        hintStart = 0
    }

    /// Backspace at the start of the line removes the tag.
    func removeChip() -> Bool {
        guard chip != nil else { return false }
        chip = nil
        return true
    }

    /// Enter while the list is showing: commands with no message run straight away,
    /// /screen and /long become a tag so you can type your message.
    func submitOrComplete() {
        if answerPrompt(enter: true) { return }
        guard chip == nil, let c = selectedHint else { submit(); return }
        let typed = input.trimmingCharacters(in: .whitespaces)
        if commands.contains(where: { typed == "/\($0.name)" }) && c.args.isEmpty {
            submit(); return
        }
        // "/hands-free off", "/top on": a whole command name, a space, then its argument. Keep it as typed.
        if commands.contains(where: { typed.lowercased().hasPrefix("/\($0.name) ") }) {
            submit(); return
        }
        if c.args.isEmpty {
            input = "/\(c.name)"
            submit()
        } else {
            _ = completeHint()
        }
    }

    func reset() {
        cancel()
        refusedLocalWork = nil
        input = ""
        answer = ""
        error = nil
        footnote = nil
        isLoading = false
        history = []
        lastTurnWasWork = false
        pendingQuestion = nil
        lastSubmitted = nil
        isCommandOutput = false
        nextDetailed = false
        answerScrollY = 0
        answerMaxScroll = 0
        chip = nil
        hintIndex = 0
        hintStart = 0
        sessionModel = nil
        sessionBackend = nil
        selectionAtOpen = nil
    }

    /// Scrolls a tall answer. Returns false when there's nothing to scroll.
    func scrollAnswer(by delta: CGFloat) -> Bool {
        guard answerMaxScroll > 1, !isComposingReply else { return false }
        answerScrollY = min(max(answerScrollY + delta, 0), answerMaxScroll)
        return true
    }

    /// Bumped by every cancel/new message, so slow async work (a screenshot) can tell it's stale.
    var requestID = 0

    func cancel(keepAgent: Bool = false) {
        requestID += 1
        deltaBuffer = ""
        flushScheduled = false
        claude.cancel()
        local.cancel()
        if !keepAgent { onStopAgent?() }
        isLoading = false
    }

    /// Typing a reply leaves the previous answer on screen (dimmed) until it's sent.
    /// Replacing or deleting the answered message keeps its tag; Delete at the start removes it.
    /// Typing a slash command over it drops the tag, so `/new` runs instead of becoming `/work /new`.
    func inputEdited(_ s: String) {
        if Self.slashReplacesAnswered(chip: chip, showingAnswered: showingAnsweredMessage, newText: s) {
            chip = nil
        }
        // "/screen " (a whole command then a space) turns into a tag as you type.
        if chip == nil, s.hasPrefix("/"), let sp = s.firstIndex(of: " ") {
            let name = s[s.index(after: s.startIndex)..<sp].lowercased()
            if commands.contains(where: { $0.name == name }) {
                setChip(name, message: String(s[s.index(after: sp)...]))
                return
            }
        }
        input = s
        hintIndex = 0
        hintStart = 0
        if isCommandOutput, !s.isEmpty { clearCommandOutput() }
    }

    /// A tagged answered message is being replaced by text starting with "/": a command, not a reply.
    static func slashReplacesAnswered(chip: String?, showingAnswered: Bool, newText: String) -> Bool {
        chip != nil && showingAnswered && newText.hasPrefix("/")
    }

    // MARK: Streaming: batch words into ~30 UI updates per second instead of one per token.

    var deltaBuffer = ""
    var flushScheduled = false

    func appendDelta(_ t: String) {
        deltaBuffer += t
        guard !flushScheduled else { return }
        flushScheduled = true
        // Very long answers cost more to lay out, so they refresh a little less often.
        let interval = answer.utf8.count > 4_000 ? 1.0 / 12 : 1.0 / 30
        DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [weak self] in self?.flushDeltas() }
    }

    func flushDeltas() {
        flushScheduled = false
        guard !deltaBuffer.isEmpty else { return }
        answer += deltaBuffer
        deltaBuffer = ""
    }

    // MARK: Warm-up

    /// Called when the pill opens and after each answer: start what the next message will need.
    func prepare() {
        local.cancelIdleShutdown()
        let willUseLocal = backend == "local" || (backend == "auto" && !isOnline)
        if willUseLocal {
            if LocalRunner.isInstalled { local.warmUp() }
        } else if ProcessInfo.processInfo.environment["PILL_NO_PREWARM"] == nil {
            claude.prewarm(model: model, detailed: nextDetailed)
        }
    }

    /// Called when the pill closes: don't leave a waiting process around.
    func idle() {
        claude.discardWarm()
        local.scheduleIdleShutdown()   // free the model's memory if the pill stays hidden
    }

    func clearCommandOutput() {
        answer = ""
        error = nil
        isCommandOutput = false
    }

    /// Wraps the new message with the earlier turns so Claude keeps the context.
    func withHistory(_ q: String) -> String {
        guard !history.isEmpty else { return q }
        let convo = history.suffix(10)
            .map { "User: \($0.user)\nAssistant: \($0.assistant)" }
            .joined(separator: "\n\n")
        return "Our conversation so far:\n\n\(convo)\n\nNew message from the user (reply to this):\n\(q)"
    }

    /// A slash command's name is case-blind; what follows it keeps its case.
    static func lowercasingCommand(_ q: String) -> String {
        guard q.hasPrefix("/") else { return q }
        let end = q.firstIndex(where: \.isWhitespace) ?? q.endIndex
        return q[..<end].lowercased() + q[end...]
    }

    func submit(forceLocal: Bool = false) {
        guard let message = outgoingMessage() else { return }
        if !message.text.hasPrefix("/") { refusedLocalWork = nil }
        // Enter on the message that was just answered does nothing, unless it failed: then it retries.
        guard !message.text.isEmpty, !showingAnsweredMessage || error != nil else { return }
        // /parallel: a new /work while a task runs goes beside it, so that task keeps running.
        let besideRunning = Settings.parallel && agentRunning() && message.text.lowercased().hasPrefix("/work ")
        startNewMessage(keepAgent: besideRunning)

        var q = message.text
        var detailed = false
        if q.hasPrefix("/long ") {
            q = Self.lowercasingCommand(q.dropFirst("/long ".count).trimmingCharacters(in: .whitespaces))
            detailed = true
        }
        if q == "/last" {
            chip = nil
            restoreLastChat()
            return
        }
        guard let quoted = withQuotedText(q) else { return }
        if runAgentOrScreenCommand(quoted.prompt) { return }
        if quoted.prompt.hasPrefix("/") {
            runSlashCommand(quoted.prompt)
            return
        }
        askModel(quoted.prompt, historyQuestion: quoted.historyQuestion, extraNote: quoted.note,
                 detailed: detailed, oneModel: message.model, oneBackend: message.backend, forceLocal: forceLocal)
    }

    /// What Enter sends: the typed text with its tag applied. A model or backend tag applies to
    /// this message only; any other tag becomes the leading /command. Nil: nothing to send yet.
    private func outgoingMessage() -> (text: String, model: String?, backend: String?)? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var q = text
        var oneModel: String?, oneBackend: String?
        if let chip, !text.isEmpty, Self.modelNames.contains(chip) {
            oneModel = chip                                   // [/opus] question → this message only
        } else if let chip, !text.isEmpty, Self.backendNames.contains(chip) {
            oneBackend = chip
        } else if let chip {
            if chip == "long" && text.isEmpty { return nil }   // waiting for the question
            q = text.isEmpty ? "/\(chip)" : "/\(chip) \(text)"
        }
        return (Self.lowercasingCommand(q), oneModel, oneBackend)   // "/Work Open Safari" → "/work Open Safari"
    }

    /// Clears the previous answer before a new message.
    private func startNewMessage(keepAgent: Bool = false) {
        cancel(keepAgent: keepAgent)
        isCommandOutput = false
        lastSubmitted = input
        answer = ""
        error = nil
        footnote = nil
        answerScrollY = 0
        answerMaxScroll = 0
    }

    /// `/highlight` and `/clip`: wraps the question with the highlighted or copied text.
    /// Nil when it was handled here (an error shown, or a copied image sent).
    private func withQuotedText(_ q: String) -> (prompt: String, historyQuestion: String?, note: String?)? {
        if q == "/highlight" || q.hasPrefix("/highlight ") {
            let rest = q.dropFirst("/highlight".count).trimmingCharacters(in: .whitespaces)
            guard let sel = selectionAtOpen else {
                error = Selection.isAllowed
                    ? "Nothing was highlighted when the pill opened. Highlight text, then double-tap Shift. (Some apps don't share it; use /clip there.)"
                    : "/highlight needs the Accessibility permission. Allow Pill in System Settings → Privacy & Security → Accessibility."
                return nil
            }
            let question = rest.isEmpty ? "Explain this briefly." : rest
            return ("Here's the text I highlighted:\n\n\"\"\"\n\(sel)\n\"\"\"\n\n\(question)",
                    "[highlighted: \(sel.prefix(1500))] \(question)", "with highlighted text")
        }
        if q == "/clip" || q.hasPrefix("/clip ") {
            let rest = q.dropFirst("/clip".count).trimmingCharacters(in: .whitespaces)
            let question = rest.isEmpty ? "Explain this briefly." : rest
            switch Clipboard.read() {
            case .text(let t):
                return ("Here's what I copied:\n\n\"\"\"\n\(t)\n\"\"\"\n\n\(question)",
                        "[copied: \(t.prefix(1500))] \(question)", "with clipboard")
            case .image(let jpeg):
                askWithImage(question, image: jpeg, note: "with copied image", label: "[shared a copied image] ")
                return nil
            case .empty:
                error = "The clipboard is empty. Copy some text or an image first."
                return nil
            }
        }
        return (q, nil, nil)
    }

    /// `/resume`, `/work` and `/screen`. Returns false for anything else.
    private func runAgentOrScreenCommand(_ q: String) -> Bool {
        if q == "/resume" {
            if let why = onResumeAgent?() { error = why; return true }
            isLoading = true
            footnote = "Resuming · Esc stops"
            return true
        }
        if q == "/work" || q.hasPrefix("/work ") {
            startAgent(.work, goal: q.dropFirst("/work".count).trimmingCharacters(in: .whitespaces))
            return true
        }
        if q == "/screen" || q.hasPrefix("/screen ") {
            let rest = q.dropFirst("/screen".count).trimmingCharacters(in: .whitespaces)
            askAboutScreen(rest.isEmpty ? "What's on my screen? Point out anything that matters." : rest)
            return true
        }
        return false
    }

    /// Any other slash command (/help, /haiku, /hide …).
    private func runSlashCommand(_ q: String) {
        runCommand(q)
        // Back to an empty pill, ready for the next message.
        chip = nil
        input = ""
        lastSubmitted = nil
        isCommandOutput = true
        prepare()                    // settings may have changed (model, /long, /local)
        let name = q.dropFirst().split(separator: " ").first.map { $0.lowercased() } ?? ""
        if !["help", "status", ""].contains(name) {
            let shown = answer
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                guard let self, self.isCommandOutput, self.answer == shown else { return }
                self.clearCommandOutput()
            }
        }
    }

    /// A message for the model: Claude, or the local one when asked for or offline.
    private func askModel(_ q: String, historyQuestion: String?, extraNote: String?, detailed: Bool,
                          oneModel: String?, oneBackend: String?, forceLocal: Bool) {
        var detailed = detailed
        pendingQuestion = historyQuestion ?? q
        lastTurnWasWork = false
        if nextDetailed { detailed = true; nextDetailed = false }

        let backend = oneBackend ?? (oneModel != nil ? "claude" : self.backend)
        let model = oneModel ?? self.model
        let useLocal = forceLocal || backend == "local" || (backend == "auto" && !isOnline)
        // Say which model answered when it isn't your usual one.
        let modelNote: String? = model != Settings.model ? model.capitalized : nil

        isLoading = true
        if useLocal {
            footnote = "\(LocalRunner.displayName) · offline" + (detailed ? " · detailed" : "")
                + (extraNote.map { " · \($0)" } ?? "")
            local.run(
                prompt: q,
                history: history.suffix(10).map { ($0.user, $0.assistant) },
                detailed: detailed,
                onDelta: { [weak self] t in self?.appendDelta(t) },
                onFinish: { [weak self] err in self?.finish(err) })
        } else {
            footnote = [modelNote, detailed ? "Detailed" : nil, extraNote].compactMap { $0 }.joined(separator: " · ")
            if footnote?.isEmpty == true { footnote = nil }
            claude.run(
                prompt: withHistory(q),
                detailed: detailed,
                model: model,
                onDelta: { [weak self] t in self?.appendDelta(t) },
                onResult: { [weak self] r in
                    guard let self else { return }
                    self.flushDeltas()
                    if self.answer.isEmpty { self.answer = r }
                },
                onFinish: { [weak self] err in self?.finish(err) })
        }
    }

    /// A short message about Pill itself. In an empty pill it shows as the answer and goes away
    /// once you type; over an answer it shows briefly as the footnote.
    func notice(_ text: String) {
        if answer.isEmpty, !isLoading, error == nil {
            answer = text
            isCommandOutput = true
            return
        }
        let previous = footnote
        footnote = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.footnote == text { self?.footnote = previous }
        }
    }

    func copyAnswer() {
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let code = AnswerParts.code(in: text)          // answers with code: copy just the code
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code.isEmpty ? text : code.joined(separator: "\n\n"), forType: .string)
        let previous = footnote
        footnote = code.isEmpty ? "Copied" : "Copied code"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.footnote?.hasPrefix("Copied") == true { self?.footnote = previous }
        }
    }

    func finish(_ err: String?) {
        flushDeltas()
        isLoading = false
        if let err {
            error = err
            footnote = nil
        } else if let q = pendingQuestion {
            history.append(Turn(user: q, assistant: answer.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        pendingQuestion = nil
        selectMessage()
        if isShown { prepare() }   // ready for the follow-up
    }

    /// Select the sent message so typing replaces it with a reply.
    func selectMessage() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let tv = self.textView, self.showingAnsweredMessage else { return }
            tv.setSelectedRange(NSRange(location: 0, length: (tv.string as NSString).length))
        }
    }


}
