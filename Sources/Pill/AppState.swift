import AppKit
import Combine
import Network

enum Settings {
    private static let d = UserDefaults.standard

    static var hideFromCapture: Bool {
        get { d.object(forKey: "hideFromCapture") as? Bool ?? true }
        set { d.set(newValue, forKey: "hideFromCapture") }
    }
    static var aboveEverything: Bool {
        get { d.object(forKey: "aboveEverything") as? Bool ?? true }
        set { d.set(newValue, forKey: "aboveEverything") }
    }
    /// Claude CLI model alias: haiku / sonnet / opus
    static var model: String {
        get { d.string(forKey: "model") ?? "sonnet" }
        set { d.set(newValue, forKey: "model") }
    }
    /// auto (Claude, local when offline) / local / claude
    static var backend: String {
        get { d.string(forKey: "backend") ?? "auto" }
        set { d.set(newValue, forKey: "backend") }
    }
}

struct SlashCommand {
    let name: String
    let args: String
    let help: String
    var usage: String { "/\(name)" }
}

final class AppState: ObservableObject {
    @Published var input = ""
    @Published var answer = ""
    @Published var error: String?
    @Published var isLoading = false
    @Published var isShown = false           // drives the open/close animation
    @Published var hintIndex = 0             // highlighted slash command
    @Published var hintStart = 0             // first row shown when the list scrolls
    @Published var chip: String?             // command turned into a tag in front of the message
    static let visibleHints = 6

    // Enter on /haiku /sonnet /opus /local /claude /auto changes these for the conversation
    // (until the pill closes); Tab makes a tag that applies to one message only.
    private var sessionModel: String?
    private var sessionBackend: String?
    var model: String { sessionModel ?? Settings.model }
    var backend: String { sessionBackend ?? Settings.backend }
    static let modelNames = ["haiku", "sonnet", "opus"]
    static let backendNames = ["local", "claude", "auto"]
    private var savingDefault = false
    /// Text highlighted in the app you were in when the pill opened, for /clip.
    @Published var selectionAtOpen: String?

    /// The model/backend command Shift+Enter would save, if one is picked.
    var defaultableCommand: String? {
        let name: String?
        if let chip, input.trimmingCharacters(in: .whitespaces).isEmpty { name = chip }
        else if chip == nil { name = selectedHint?.name }
        else { name = nil }
        guard let name, Self.modelNames.contains(name) || Self.backendNames.contains(name) else { return nil }
        return name
    }

    /// Shift+Enter on /opus, /local …: make it the saved default. Returns false if nothing to save.
    func saveAsDefault() -> Bool {
        guard let name = defaultableCommand else { return false }
        chip = nil
        input = "/\(name)"
        savingDefault = true
        submit()
        savingDefault = false
        return true
    }
    @Published var flipX = false             // pill sits left of the cursor (near right edge)
    @Published var flipY = false             // pill sits above the cursor (near bottom edge)
    @Published var footnote: String?          // e.g. "Qwen3 1.7B · offline"
    @Published private(set) var isOnline = true

    /// The conversation so far; it lasts while the pill is open.
    struct Turn { let user: String; let assistant: String }
    private(set) var history: [Turn] = []
    private var pendingQuestion: String?
    /// The text that produced the answer on screen (shown dimmed and pre-selected).
    @Published private(set) var lastSubmitted: String?
    /// The answer area is showing a command's result, not a reply from a model.
    @Published private(set) var isCommandOutput = false
    /// `/long` with no question: the next message gets a detailed answer.
    @Published private(set) var nextDetailed = false
    /// Keyboard scrolling of answers taller than the pill (clicks pass through the pill).
    @Published var answerScrollY: CGFloat = 0
    var answerMaxScroll: CGFloat = 0

    weak var textView: NSTextView?
    var onEscape: (() -> Void)?
    var onSettingsChanged: (() -> Void)?

    let claude = ClaudeRunner()
    let local = LocalRunner()
    private let pathMonitor = NWPathMonitor()

    /// Every command is one word. /screen and /long take your message after them.
    var commands: [SlashCommand] {
        func mark(_ on: Bool) -> String { on ? " · on" : " · off" }
        func current(_ m: String) -> String { model == m && backend != "local" ? " · current" : "" }
        return [
            .init(name: "screen", args: "question", help: "ask about your screen"),
            .init(name: "long", args: "question", help: "a detailed answer"),
            .init(name: "highlight", args: "question",
                  help: "ask about highlighted text" + (selectionAtOpen != nil ? " · found" : "")),
            .init(name: "clip", args: "question", help: "ask about what you copied"),
            .init(name: "last", args: "", help: "bring back your last chat"),
            .init(name: "haiku", args: "", help: "fastest Claude" + current("haiku")),
            .init(name: "sonnet", args: "", help: "balanced Claude" + current("sonnet")),
            .init(name: "opus", args: "", help: "smartest Claude" + current("opus")),
            .init(name: "auto", args: "", help: "Claude, offline backup"),
            .init(name: "local", args: "", help: "always use the offline model"),
            .init(name: "claude", args: "", help: "always use Claude"),
            .init(name: "hide", args: "", help: "hide from screen sharing" + mark(Settings.hideFromCapture)),
            .init(name: "top", args: "", help: "stay above everything" + mark(Settings.aboveEverything)),
            .init(name: "new", args: "", help: "start a new conversation"),
            .init(name: "login", args: "", help: "start Pill at login" + mark(LoginItem.isOn)),
            .init(name: "status", args: "", help: "current settings"),
            .init(name: "help", args: "", help: "list commands"),
            .init(name: "quit", args: "", help: "quit Pill"),
        ]
    }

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

    /// Matching commands while the user is typing a slash command.
    var commandHints: [SlashCommand] {
        guard chip == nil, !showingAnsweredMessage, !isLoading, input.hasPrefix("/"), !input.contains("\n") else { return [] }
        let typed = input.dropFirst().split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        return commands.filter { typed.isEmpty || $0.name.hasPrefix(typed.lowercased()) }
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

    private func setChip(_ name: String, message: String) {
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
        guard chip == nil, let c = selectedHint else { submit(); return }
        let typed = input.trimmingCharacters(in: .whitespaces)
        if commands.contains(where: { typed == "/\($0.name)" }) && c.args.isEmpty {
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
        input = ""
        answer = ""
        error = nil
        footnote = nil
        isLoading = false
        history = []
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

    func cancel() {
        deltaBuffer = ""
        flushScheduled = false
        claude.cancel()
        local.cancel()
        isLoading = false
    }

    /// Typing a reply leaves the previous answer on screen (dimmed) until it's sent.
    func inputEdited(_ s: String) {
        // Typing a reply over the answered message drops the old message's tag.
        if chip != nil, hasAnswer, !isCommandOutput, lastSubmitted != nil, input == lastSubmitted, s != lastSubmitted {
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

    // MARK: Streaming: batch words into ~30 UI updates per second instead of one per token.

    private var deltaBuffer = ""
    private var flushScheduled = false

    private func appendDelta(_ t: String) {
        deltaBuffer += t
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { [weak self] in self?.flushDeltas() }
    }

    private func flushDeltas() {
        flushScheduled = false
        guard !deltaBuffer.isEmpty else { return }
        answer += deltaBuffer
        deltaBuffer = ""
    }

    // MARK: Warm-up

    /// Called when the pill opens and after each answer: start what the next message will need.
    func prepare() {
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
    }

    private func clearCommandOutput() {
        answer = ""
        error = nil
        isCommandOutput = false
    }

    /// Wraps the new message with the earlier turns so Claude keeps the context.
    private func withHistory(_ q: String) -> String {
        guard !history.isEmpty else { return q }
        let convo = history.suffix(10)
            .map { "User: \($0.user)\nAssistant: \($0.assistant)" }
            .joined(separator: "\n\n")
        return "Our conversation so far:\n\n\(convo)\n\nNew message from the user (reply to this):\n\(q)"
    }

    func submit(forceLocal: Bool = false) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var q = text
        var oneModel: String?, oneBackend: String?
        if let chip, !text.isEmpty, Self.modelNames.contains(chip) {
            oneModel = chip                                   // [/opus] question → this message only
        } else if let chip, !text.isEmpty, Self.backendNames.contains(chip) {
            oneBackend = chip
        } else if let chip {
            if chip == "long" && text.isEmpty { return }   // waiting for the question
            q = text.isEmpty ? "/\(chip)" : "/\(chip) \(text)"
        }
        guard !q.isEmpty, !showingAnsweredMessage else { return }   // Enter on the old message does nothing
        cancel()
        isCommandOutput = false
        lastSubmitted = input
        answer = ""
        error = nil
        footnote = nil
        answerScrollY = 0
        answerMaxScroll = 0

        var detailed = false
        if q.hasPrefix("/long ") {
            q = q.dropFirst("/long ".count).trimmingCharacters(in: .whitespaces)
            detailed = true
        }

        if q == "/last" {
            chip = nil
            restoreLastChat()
            return
        }
        var historyQuestion: String?
        var extraNote: String?
        if q == "/highlight" || q.hasPrefix("/highlight ") {
            let rest = q.dropFirst("/highlight".count).trimmingCharacters(in: .whitespaces)
            guard let sel = selectionAtOpen else {
                error = Selection.isAllowed
                    ? "Nothing was highlighted when the pill opened. Highlight text, then double-tap Shift. (Some apps don't share it; use /clip there.)"
                    : "/highlight needs the Accessibility permission. Allow Pill in System Settings → Privacy & Security → Accessibility."
                return
            }
            let question = rest.isEmpty ? "Explain this briefly." : rest
            q = "Here's the text I highlighted:\n\n\"\"\"\n\(sel)\n\"\"\"\n\n\(question)"
            historyQuestion = "[highlighted: \(sel.prefix(1500))] \(question)"
            extraNote = "with highlighted text"
        }
        if q == "/clip" || q.hasPrefix("/clip ") {
            let rest = q.dropFirst("/clip".count).trimmingCharacters(in: .whitespaces)
            let question = rest.isEmpty ? "Explain this briefly." : rest
            switch Clipboard.read() {
            case .text(let t):
                q = "Here's what I copied:\n\n\"\"\"\n\(t)\n\"\"\"\n\n\(question)"
                historyQuestion = "[copied: \(t.prefix(1500))] \(question)"
                extraNote = "with clipboard"
            case .image(let jpeg):
                askWithImage(question, image: jpeg, note: "with copied image", label: "[shared a copied image] ")
                return
            case .empty:
                error = "The clipboard is empty. Copy some text or an image first."
                return
            }
        }

        if q == "/screen" || q.hasPrefix("/screen ") {
            let rest = q.dropFirst("/screen".count).trimmingCharacters(in: .whitespaces)
            askAboutScreen(rest.isEmpty ? "What's on my screen? Point out anything that matters." : rest)
            return
        }
        if q.hasPrefix("/") {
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
            return
        }
        pendingQuestion = historyQuestion ?? q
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

    private func askAboutScreen(_ question: String) {
        guard ScreenGrab.hasPermission else {
            CGRequestScreenCaptureAccess()   // shows macOS's prompt and lists Pill in System Settings
            error = "/screen needs Screen Recording permission. Allow Pill in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Pill."
            return
        }
        isLoading = true
        Task { @MainActor in
            do {
                let jpeg = try await ScreenGrab.capture()
                guard self.isLoading else { return }   // cancelled meanwhile
                self.askWithImage(question, image: jpeg, note: "with screenshot", label: "[shared a screenshot] ")
            } catch {
                self.finish("Couldn't capture the screen: \(error.localizedDescription)")
            }
        }
    }

    /// Sends an image (screenshot or copied picture) with the question. Images need Claude.
    private func askWithImage(_ question: String, image: Data, note: String, label: String) {
        isLoading = true
        footnote = note
        pendingQuestion = label + question
        claude.run(
            prompt: withHistory(question),
            image: image,
            model: model,
            onDelta: { [weak self] t in self?.appendDelta(t) },
            onResult: { [weak self] r in
                guard let self else { return }
                self.flushDeltas()
                if self.answer.isEmpty { self.answer = r }
            },
            onFinish: { [weak self] err in self?.finish(err) })
    }

    // MARK: Last chat

    func saveLastChat() { LastChat.save(history) }

    private func restoreLastChat() {
        let turns = LastChat.load()
        guard let last = turns.last else {
            isCommandOutput = true
            input = ""
            answer = "No earlier conversation yet."
            return
        }
        history = turns
        input = last.user
        lastSubmitted = last.user
        answer = last.assistant
        isCommandOutput = false
        footnote = "Last chat · \(turns.count) message\(turns.count == 1 ? "" : "s")"
        selectMessage()   // type to reply and keep going
        prepare()
    }

    private func finish(_ err: String?) {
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
    private func selectMessage() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let tv = self.textView, self.showingAnsweredMessage else { return }
            tv.setSelectedRange(NSRange(location: 0, length: (tv.string as NSString).length))
        }
    }

    // MARK: Slash commands

    private func runCommand(_ text: String) {
        let parts = text.dropFirst().split(separator: " ").map { $0.lowercased() }
        let name = parts.first ?? ""
        let arg = parts.count > 1 ? parts[1] : nil

        func onOff(_ current: Bool) -> Bool? {
            switch arg {
            case "on", "yes", "true": return true
            case "off", "no", "false": return false
            case nil: return !current           // bare command toggles
            default: return nil
            }
        }

        switch name {
        case "long":
            nextDetailed = true
            answer = "Your next answer will be detailed."
        case "new", "clear":
            saveLastChat()
            history = []
            answer = "Started a new conversation."
        case "help", "":
            answer = commands.map { "\($0.usage) — \($0.help)" }.joined(separator: "\n")
                + "\n\nTab or Enter picks a command; /screen and /long take your message after them."
        case "haiku", "sonnet", "opus", "model":
            let m = name == "model" ? (arg ?? "") : name
            guard Self.modelNames.contains(m) else {
                answer = "Use /haiku, /sonnet or /opus. Now: \(model.capitalized)."
                return
            }
            if savingDefault {
                Settings.model = m
                sessionModel = nil
                if Settings.backend == "local" { Settings.backend = "auto" }
                if sessionBackend == "local" { sessionBackend = nil }
                answer = "Claude \(m.capitalized) is now your default."
                return
            }
            sessionModel = m
            if backend == "local" { sessionBackend = "auto" }
            answer = "Using Claude \(m.capitalized) for this conversation."
        case let n where savingDefault && Self.backendNames.contains(n):
            Settings.backend = name
            sessionBackend = nil
            answer = switch name {
            case "local": "The offline model is now your default."
            case "claude": "Claude (even offline) is now your default."
            default: "Claude, with the offline model as backup, is now your default."
            }
        case "auto":
            sessionBackend = "auto"
            answer = "For this conversation: Claude, and \(LocalRunner.displayName) when you're offline."
        case "local":
            sessionBackend = "local"
            answer = LocalRunner.isInstalled
                ? "Using \(LocalRunner.displayName) offline for this conversation. /auto to switch back."
                : "Switched to local, but the offline model isn't installed yet."
        case "claude":
            sessionBackend = "claude"
            answer = "Using Claude for this conversation, even offline."
        case "hide":
            let v = onOff(Settings.hideFromCapture) ?? !Settings.hideFromCapture
            Settings.hideFromCapture = v
            onSettingsChanged?()
            answer = v ? "Hidden from screenshots and screen sharing." : "Visible in screenshots and screen sharing."
        case "top":
            let v = onOff(Settings.aboveEverything) ?? !Settings.aboveEverything
            Settings.aboveEverything = v
            onSettingsChanged?()
            answer = v ? "Staying above everything (screen-saver level)." : "Floating above normal windows only."
        case "login":
            answer = LoginItem.set(onOff(LoginItem.isOn) ?? !LoginItem.isOn)
        case "status":
            let backend: String = switch self.backend {
            case "local": "\(LocalRunner.displayName) (offline) always"
            case "claude": "Claude always"
            default: "Claude, \(LocalRunner.displayName) when offline"
            }
            answer = [
                "Answers: \(backend)",
                "Claude model: \(model.capitalized)" + (sessionModel != nil ? " (this conversation)" : ""),
                "Offline model: \(LocalRunner.isInstalled ? "installed" : "not installed")",
                "Internet: \(isOnline ? "connected" : "offline")",
                "Hidden from screen sharing: \(Settings.hideFromCapture ? "on" : "off")",
                "Above everything: \(Settings.aboveEverything ? "on" : "off")",
                "Start at login: \(LoginItem.isOn ? "on" : "off")",
                "Read highlighted text: \(Selection.isAllowed ? "allowed" : "needs Accessibility permission")",
            ].joined(separator: "\n")
        case "quit", "exit":
            NSApp.terminate(nil)
        default:
            answer = "Unknown command /\(name). Type /help."
        }
    }
}
