import AppKit

/// An approval or question from Claude, waiting on the user.
enum AgentPrompt: Equatable {
    case approval(title: String, reason: String, risk: Policy.Risk, alwaysable: Bool)
    case question(String)
}

/// Agent tasks in the pill: the step line, approvals, questions, stopping.
extension AppState {
    func startAgent(_ mode: AgentMode, goal: String) {
        guard !goal.isEmpty else {
            error = "Say what you need, e.g. /work where do I export this? or /work make the title bold"
            return
        }
        // Local mode keeps things on this Mac: /work needs Claude, so it doesn't start.
        // Enter on the offered /claude switches this conversation to Claude and starts the task.
        if backend == "local" {
            refusedLocalWork = (mode, goal)
            error = "/work needs Claude, and you're in local mode, so nothing was sent. Press Enter to use Claude for this conversation and start the task."
            chip = nil
            input = "/claude"
            return
        }
        refusedLocalWork = nil
        guard isOnline else { error = "/work needs Claude, and you're offline."; return }
        guard onAgentTask?(mode, goal, lastTurnWasWork) == true else { error = "Claude is already working on something."; return }
        isLoading = true
        workGoal = goal
        footnote = Settings.handsFree ? "Auto · Esc stops" : "Working · Esc stops"
    }

    /// A /work task's outcome goes into the conversation, so /last brings it back.
    func recordWork(_ outcome: String) {
        guard let goal = workGoal else { return }
        workGoal = nil
        history.append(Turn(user: "/work \(goal)", assistant: outcome))
        saveLastChat()
    }

    /// The task's current step, shown as the answer line while it runs.
    func agentStep(_ text: String) {
        guard isLoading else { return }
        answer = text
    }

    func agentDone(_ text: String, success: Bool) {
        prompt = nil
        guard isLoading else { return }        // closed or replaced meanwhile
        isLoading = false
        lastTurnWasWork = true                 // a follow-up /work continues this task
        recordWork(success ? text : "Didn't finish: \(text)")
        if success {
            answer = text
            footnote = "Done by Claude · /log shows each step"
        } else {
            answer = ""
            footnote = nil
            error = text
        }
        selectMessage()
    }

    func agentPaused(_ paused: Bool) {
        guard isLoading else { return }
        answer = paused ? "Paused: you're in control. Claude carries on 2.5 s after you stop." : "Carrying on…"
    }

    func agentProgress(_ step: Int, of limit: Int) {
        guard isLoading else { return }
        footnote = "Working · step \(step) of \(limit) max · Esc stops"
    }

    func showApproval(_ a: Approval) {
        prompt = .approval(title: a.title, reason: a.reason, risk: a.risk, alwaysable: a.alwaysable)
        NSSound(named: "Tink")?.play()
    }

    func showQuestion(_ q: String) {
        prompt = .question(q)
        input = ""
        NSSound(named: "Tink")?.play()
    }

    /// Enter / ⌥Enter / Esc while a prompt is showing. Returns true if it took the key.
    @discardableResult
    func answerPrompt(enter: Bool = false, always: Bool = false, escape: Bool = false) -> Bool {
        switch prompt {
        case .approval(_, _, _, let alwaysable)?:
            let answer: Approval.Answer = escape ? .deny : always ? (alwaysable ? .always : .allow) : .allow
            guard enter || always || escape else { return false }
            prompt = nil
            onApprovalAnswer?(answer)
            return true
        case .question?:
            guard enter || escape else { return false }
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            prompt = nil
            if !escape { input = lastSubmitted ?? "" }
            onQuestionAnswer?(escape ? nil : text)
            return true
        case nil:
            return false
        }
    }

    /// Esc: answers a prompt, else stops a running task (the pill stays open), else closes.
    func escapePressed() {
        if answerPrompt(escape: true) { return }
        if agentRunning() {
            onStopAgent?()
            onStopAll?()
            isLoading = false
            lastTurnWasWork = true
            recordWork("Stopped by you.")
            answer = ""
            error = "Stopped. Nothing more will happen."
            footnote = nil
            return
        }
        onEscape?()
    }
}
