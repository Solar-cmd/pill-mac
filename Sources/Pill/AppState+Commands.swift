import AppKit

/// Slash commands: the list, running them, and saving defaults.
extension AppState {
    /// Every command is one word. Commands that take a message or task take it after them.
    var commands: [SlashCommand] {
        func mark(_ on: Bool) -> String { on ? " · on" : " · off" }
        func current(_ m: String) -> String { model == m && backend != "local" ? " · current" : "" }
        return [
            .init(name: "screen", args: "question", help: "ask about your screen"),
            .init(name: "work", args: "task or question", help: "Claude shows you, or does it on screen"),
            .init(name: "stop", args: "", help: "stop what Claude is doing"),
            .init(name: "resume", args: "", help: "continue the last unfinished task"),
            .init(name: "long", args: "question", help: "a detailed answer"),
            .init(name: "highlight", args: "question",
                  help: "ask about highlighted text" + (selectionAtOpen != nil ? " · found" : "")),
            .init(name: "clip", args: "question", help: "ask about what you copied"),
            .init(name: "last", args: "", help: "bring back your last chat"),
            .init(name: "demo", args: "", help: "10 practice tasks to test /work on"),
            .init(name: "haiku", args: "", help: "fastest Claude" + current("haiku")),
            .init(name: "sonnet", args: "", help: "balanced Claude" + current("sonnet")),
            .init(name: "opus", args: "", help: "smartest Claude" + current("opus")),
            .init(name: "auto", args: "", help: "Claude, offline backup"),
            .init(name: "local", args: "", help: "always use the offline model"),
            .init(name: "claude", args: "", help: "always use Claude"),
            .init(name: "hide", args: "", help: "hide from screen sharing" + mark(Settings.hideFromCapture)),
            .init(name: "top", args: "", help: "stay above everything" + mark(Settings.aboveEverything)),
            .init(name: "cursor", args: "", help: "Claude's cursor in screen sharing" + mark(Settings.cursorInCapture)),
            .init(name: "hands-free", args: "", help: "auto mode: /work without asking" + mark(Settings.handsFree)),
            .init(name: "parallel", args: "", help: "/work tasks side by side" + mark(Settings.parallel)),
            .init(name: "allow", args: "", help: "actions you always allow · \(AllowRules.all.count)"),
            .init(name: "grant", args: "", help: "permissions Claude needs"),
            .init(name: "log", args: "", help: "what Claude did last task"),
            .init(name: "new", args: "", help: "start a new conversation"),
            .init(name: "login", args: "", help: "start Pill at login" + mark(LoginItem.isOn)),
            .init(name: "status", args: "", help: "current settings"),
            .init(name: "help", args: "", help: "list commands"),
            .init(name: "quit", args: "", help: "quit Pill"),
        ]
    }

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
    func runCommand(_ text: String) {
        let parts = text.dropFirst().split(separator: " ").map { $0.lowercased() }
        let name = parts.first ?? ""
        let arg = parts.count > 1 ? parts[1] : nil
        // A /work refused in local mode starts only if /claude comes right after it.
        let refused = refusedLocalWork
        refusedLocalWork = nil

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
            lastTurnWasWork = false
            answer = "Started a new conversation."
        case "help", "":
            answer = commands.map { "\($0.usage) — \($0.help)" }.joined(separator: "\n")
                + "\n\nTab or Enter picks a command; commands that take a message or task take it after them."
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
            if let w = refused {
                answer = ""
                startAgent(w.mode, goal: w.goal)
            }
        case "demo":
            onOpenDemo?()
            answer = "Opened the demo: 10 fake tasks, easy to hard, each timed. Run with Claude does one; Run all nonstop does all 10 without asking you anything."
        case "hide":
            let v = onOff(Settings.hideFromCapture) ?? !Settings.hideFromCapture
            Settings.hideFromCapture = v
            onSettingsChanged?()
            answer = v ? "Hidden from screenshots and screen sharing." : "Visible in screenshots and screen sharing."
        case "stop":
            if agentRunning() {
                onStopAgent?()
                onStopAll?()
                answer = "Stopped. Nothing more will happen."
            } else {
                answer = "Claude isn't doing anything right now."
            }
        case "allow":
            let rules = AllowRules.all.sorted()
            if arg == "clear" || arg == "none" {
                AllowRules.clear()
                answer = "Cleared. Claude asks again before those actions."
            } else if let n = arg.flatMap(Int.init), n >= 1, n <= rules.count {
                AllowRules.remove(rules[n - 1])
                answer = "Removed: \(AllowRules.describe(rules[n - 1]))."
            } else if rules.isEmpty {
                answer = "Nothing is always allowed. When Claude asks, ⌥↩ allows that kind of action from then on (never for risky ones)."
            } else {
                answer = "Always allowed:\n" + rules.enumerated().map { "\($0 + 1). \(AllowRules.describe($1))" }.joined(separator: "\n")
                    + "\n\n/allow 2 removes one · /allow clear removes all"
            }
        case "grant":
            let ax = AXIsProcessTrusted()
            let screen = CGPreflightScreenCaptureAccess()
            answer = [
                "Accessibility (see and act in apps): \(ax ? "allowed" : "missing")",
                "Screen Recording (/screen, images for Claude): \(screen ? "allowed" : "missing")",
                ax && screen ? "All set." : "Opening System Settings, so you can allow Pill.",
            ].joined(separator: "\n")
            if !ax {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            } else if !screen {
                CGRequestScreenCaptureAccess()
            }
        case "log":
            if arg == "clear" {
                AuditLog.shared.clear()
                TaskStore.clear()
                answer = "Cleared the log of what Claude did."
            } else if let task = AuditLog.shared.lastTask() {
                let lines = AuditLog.shared.lines(task: task)
                let rec = TaskStore.all().last { $0.id == task }
                let head = rec.map { "“\($0.goal)” · \($0.outcome)\n\($0.summary)\n\n" } ?? ""
                answer = head + "Step by step:\n" + lines.map { l in
                    let tool = l["tool"] as? String ?? "?"
                    let target = (l["target"] as? String).flatMap { $0.isEmpty ? nil : " · " + $0 } ?? ""
                    let who = l["approver"] as? String ?? ""
                    let decided = ["user", "user-always"].contains(who) ? " · you allowed"
                        : who == "auto" ? " · auto-allowed"
                        : (l["decision"] as? String == "deny" ? " · blocked" : "")
                    let result = l["result"] as? String ?? ""
                    return "\(l["step"] ?? "?"). \(tool)\(target)\(decided)" + (result == "ok" ? "" : " — " + result.prefix(80))
                }.joined(separator: "\n") + "\n\nFull log: ~/Library/Application Support/Pill/audit.jsonl · /log clear"
            } else {
                answer = "Claude hasn't done anything yet."
            }
        case "cursor":
            let v = arg == "show" ? true : arg == "hide" ? false : onOff(Settings.cursorInCapture) ?? !Settings.cursorInCapture
            Settings.cursorInCapture = v
            onSettingsChanged?()
            answer = v ? "Claude's cursor shows in your screen sharing and recordings." : "Claude's cursor is hidden from your screen sharing and recordings."
        case "top":
            let v = onOff(Settings.aboveEverything) ?? !Settings.aboveEverything
            Settings.aboveEverything = v
            onSettingsChanged?()
            answer = v ? "Staying above everything (screen-saver level)." : "Floating above normal windows only."
        case "parallel":
            guard let v = onOff(Settings.parallel) else {
                answer = "Side by side is \(Settings.parallel ? "on" : "off"). /parallel on or /parallel off changes it."
                return
            }
            Settings.parallel = v
            answer = v ? "Side by side is on: a /work while another task runs starts beside it (up to 5). Each works in its own window; they take turns when one needs the screen. /stop stops all."
                       : "Side by side is off: one /work task at a time."
        case "hands-free":
            guard let v = onOff(Settings.handsFree) else {   // unknown argument: say where it stands, change nothing
                answer = "Auto mode is \(Settings.handsFree ? "on" : "off"). /hands-free on or /hands-free off changes it."
                return
            }
            Settings.handsFree = v
            answer = v ? "Auto mode is on. /work won't ask before actions (it still never touches passwords, Terminal or security settings). Esc stops a task." : "Auto mode is off. /work asks before actions again."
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
                "Claude's cursor in screen sharing: \(Settings.cursorInCapture ? "on" : "off")",
                "Auto mode (/hands-free): \(Settings.handsFree ? "on" : "off")",
                "Agent: \(agentRunning() ? "working" : "idle") · always-allowed actions: \(AllowRules.all.count)",
                "Accessibility: \(AXIsProcessTrusted() ? "allowed" : "missing") · Screen Recording: \(CGPreflightScreenCaptureAccess() ? "allowed" : "missing")",
                "Start at login: \(LoginItem.isOn ? "on" : "off")",
                "Read highlighted text: \(Selection.isAllowed ? "allowed" : "needs Accessibility permission")",
                "Typing: \(keysWithoutFocus ? "without taking focus" : "takes the keyboard (allow Accessibility to change)")",
            ].joined(separator: "\n")
        case "quit", "exit":
            NSApp.terminate(nil)
        default:
            answer = "Unknown command /\(name). Type /help."
        }
    }}
