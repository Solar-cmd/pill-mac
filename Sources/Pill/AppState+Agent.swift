import AppKit

/// An approval or question from Claude, waiting on the user.
enum AgentPrompt: Equatable {
    case approval(title: String, reason: String, risk: Policy.Risk, alwaysable: Bool)
    case question(String)
}

/// Agent tasks in the pill: the step line, approvals, questions, stopping.
extension AppState {
    func startAgent(_ mode: AgentMode, goal: String) {
        let word = mode == .point ? "/point" : "/do"
        guard !goal.isEmpty else {
            error = mode == .point ? "Ask what to point at, e.g. /point where do I export this?"
                                   : "Say what to do, e.g. /do make the title bold"
            return
        }
        guard isOnline else { error = "\(word) needs Claude, and you're offline."; return }
        guard onAgentTask?(mode, goal) == true else { error = "Claude is already working on something."; return }
        isLoading = true
        footnote = mode == .point ? "Pointing" : "Doing · Esc stops"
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
        if success {
            answer = text
            footnote = footnote == "Pointing" ? "Pointed by Claude" : "Done by Claude · /log shows each step"
        } else {
            answer = ""
            footnote = nil
            error = text
        }
        selectMessage()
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
            isLoading = false
            answer = ""
            error = "Stopped. Nothing more will happen."
            footnote = nil
            return
        }
        onEscape?()
    }
}
