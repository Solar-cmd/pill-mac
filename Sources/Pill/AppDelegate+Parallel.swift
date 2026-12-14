import AppKit

/// Tasks side by side (`/parallel`, and the demo's Run all in parallel). The main task keeps the
/// pill; side tasks run on their own AgentControllers (each with its own cursor, tool server and
/// CLI), take turns with the screen, and ask approvals through the pill one at a time.
extension AppDelegate {
    /// At most this many tasks at once (each is a claude CLI).
    static let maxSideTasks = 5
    /// What a side task stopped by the user (Esc, /stop) reports; a limit or failure says otherwise.
    static let stoppedByYou = "Stopped by you."

    @MainActor var runningSideTasks: Int { sideAgents.filter { $0.isRunning }.count }

    /// Starts a task beside the others. `target` nil: the app in front, as /work does.
    /// `onDone` gets the summary and whether it succeeded. Nil when the limit is reached.
    @MainActor @discardableResult
    func startSideTask(goal: String, target: AgentTarget? = nil, nonstop: Bool = false, label: String? = nil,
                       onDone: @escaping (String, Bool) -> Void) -> AgentController? {
        sideAgents.removeAll { !$0.isRunning }
        guard sideAgents.count < Self.maxSideTasks else { return nil }
        let a = AgentController()
        let name = label ?? "Side task"
        if let target { a.target = { target } }
        a.nonstopNext = nonstop
        a.onStep = { text in DemoLog.post(text, task: name) }
        a.onDone = { [weak self, weak a] text, success in
            DemoLog.post((success ? "done: " : "not done: ") + text, task: name)
            onDone(text, success)
            MainActor.assumeIsolated {
                guard let self, let a else { return }
                self.promptQueue.removeAll { $0.owner === a }
                if self.promptOwner === a { self.promptAnswered() }
                self.sideAgents.removeAll { $0 === a }
                self.updateSideFootnote()
            }
        }
        a.onApproval = { [weak self, weak a] approval, _ in
            guard let self, let a else { return }
            self.showPrompt(from: a) { self.state.showApproval(approval) }
        }
        a.onQuestion = { [weak self, weak a] question, _ in
            guard let self, let a else { return }
            self.showPrompt(from: a) { self.state.showQuestion(question) }
        }
        a.onPromptCleared = { [weak self, weak a] in
            guard let self, let a else { return }
            self.promptQueue.removeAll { $0.owner === a }
            if self.promptOwner === a { self.promptAnswered() }
        }
        a.pillHasKeys = { [weak self] in self?.pillHasKeys ?? false }
        guard a.start(.work, goal: goal) else { return nil }
        sideAgents.append(a)
        DemoLog.post("started: \(goal.prefix(120))", task: name)
        updateSideFootnote()
        return a
    }

    /// Shows an approval or question in the pill now, or after the one showing is answered.
    @MainActor
    func showPrompt(from owner: AgentController, _ show: @escaping () -> Void) {
        if promptOwner == nil || promptOwner === owner {
            promptOwner = owner
            reclaimKeys()
            show()
        } else {
            promptQueue.append((owner, show))
        }
    }

    /// The prompt showing was answered or went away: show the next one waiting.
    @MainActor
    func promptAnswered() {
        promptOwner = nil
        state.prompt = nil
        while !promptQueue.isEmpty {
            let next = promptQueue.removeFirst()
            if next.owner.isRunning { showPrompt(from: next.owner, next.show); return }
        }
    }

    @MainActor
    func stopSideTasks() {
        // stop() doesn't report back, so say so for each: the demo grades and closes its window.
        for a in sideAgents where a.isRunning {
            let done = a.onDone
            a.stop()
            done?(Self.stoppedByYou, false)
        }
        sideAgents.removeAll()
        promptQueue.removeAll()
        updateSideFootnote()
    }

    @MainActor
    func updateSideFootnote() {
        let n = runningSideTasks
        guard n > 0 else {
            if state.footnote?.hasSuffix("/stop stops all") == true { state.footnote = nil }
            return
        }
        if state.isLoading || !state.isShown { return }
        state.footnote = "\(n) task\(n == 1 ? "" : "s") running side by side · /stop stops all"
    }
}
