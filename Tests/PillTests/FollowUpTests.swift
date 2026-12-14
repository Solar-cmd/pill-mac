import AppKit
import Testing
@testable import Pill

/// The pill after a /work task answered: the sent message is in the input, tagged `work`.
@MainActor
private func answeredWorkPill() -> (AppState, NSTextView, PillTextField.Coordinator) {
    let state = AppState()
    state.chip = "work"
    state.input = "open safari"
    state.lastSubmitted = "open safari"
    state.answer = "Safari is open."
    let tv = NSTextView()
    let coordinator = PillTextField.Coordinator(state: state)
    tv.delegate = coordinator
    tv.string = state.input
    return (state, tv, coordinator)
}

// Delete over the selected answered message removes its text but keeps the tag;
// a second Delete (caret at the start) removes the tag.
@MainActor @Test func deleteOverAnsweredMessageKeepsTagThenRemovesIt() {
    let (state, tv, _) = answeredWorkPill()
    tv.setSelectedRange(NSRange(location: 0, length: (tv.string as NSString).length))   // selectMessage()
    tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    #expect(state.input == "")
    #expect(state.chip == "work")
    #expect(tv.selectedRange() == NSRange(location: 0, length: 0))
    tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    #expect(state.chip == nil)
}

// Typing over the selection keeps the tag too, so the reply goes out as /work.
@MainActor @Test func typingOverAnsweredMessageKeepsTag() {
    let (state, tv, _) = answeredWorkPill()
    tv.setSelectedRange(NSRange(location: 0, length: (tv.string as NSString).length))
    tv.insertText("now close it", replacementRange: tv.selectedRange())
    #expect(state.input == "now close it")
    #expect(state.chip == "work")
}

/// Records what the pill asks the agent controller to start.
@MainActor
private func recordingPill() -> (AppState, () -> [(String, Bool)]) {
    let state = AppState()
    var calls: [(String, Bool)] = []
    state.onAgentTask = { _, goal, followUp in calls.append((goal, followUp)); return true }
    return (state, { calls })
}

@MainActor
private func sendWork(_ state: AppState, _ text: String) {
    state.chip = "work"
    state.input = text
    state.submit()
}

@MainActor @Test func secondWorkInConversationIsAFollowUp() {
    let (state, calls) = recordingPill()
    sendWork(state, "open safari")
    state.agentDone("Safari is open.", success: true)
    sendWork(state, "now open a new tab")
    #expect(calls().map(\.0) == ["open safari", "now open a new tab"])
    #expect(calls().map(\.1) == [false, true])
}

@MainActor @Test func failedOrStoppedWorkStillContinues() {
    let (state, calls) = recordingPill()
    sendWork(state, "open safari")
    state.agentDone("Couldn't find Safari.", success: false)
    sendWork(state, "try again")
    state.agentRunning = { true }
    state.escapePressed()                 // stop it
    state.agentRunning = { false }
    sendWork(state, "and again")
    #expect(calls().map(\.1) == [false, true, true])
}

@MainActor @Test func newConversationOrPlainAskStartsFresh() {
    let (state, calls) = recordingPill()
    sendWork(state, "open safari")
    state.agentDone("Safari is open.", success: true)
    state.reset()                         // the pill closed
    sendWork(state, "open mail")
    state.agentDone("Mail is open.", success: true)
    // A plain ask in between (offline /screen: it stops before anything runs).
    state.isOnline = false
    state.chip = "screen"
    state.input = "what's this"
    state.submit()
    #expect(state.error?.contains("offline") == true)
    state.isOnline = true
    sendWork(state, "open maps")
    #expect(calls().map(\.1) == [false, false, false])
}

@Test func launchPlans() {
    // Fresh task: the goal as is, a new session.
    #expect(AgentController.launch(goal: "open safari", resumeSession: nil, followUpSession: nil)
            == .init(prompt: "open safari", session: nil))
    // Follow-up: the new goal in the previous task's session.
    let f = AgentController.launch(goal: "now a new tab", resumeSession: nil, followUpSession: "s1")
    #expect(f.session == "s1")
    #expect(f.prompt.hasSuffix("now a new tab"))
    // /resume is unchanged: the old goal, continued in its session (wins over a follow-up).
    let r = AgentController.launch(goal: "open safari", resumeSession: "s0", followUpSession: "s1")
    #expect(r == .init(prompt: "Continue the goal from the last completed step. Observe first: the screen may have changed. The goal: open safari",
                       session: "s0"))
}

@Test func commandNamesAreCaseBlind() {
    #expect(AppState.lowercasingCommand("/Work Open Safari") == "/work Open Safari")
    #expect(AppState.lowercasingCommand("/SCREEN") == "/screen")
    #expect(AppState.lowercasingCommand("/Clip\nWhat Is This") == "/clip\nWhat Is This")
    #expect(AppState.lowercasingCommand("Why Is The Sky Blue") == "Why Is The Sky Blue")
}

@MainActor @Test func uppercaseWorkStartsATask() {
    let (state, calls) = recordingPill()
    state.input = "/Work Open Safari"
    state.submit()
    #expect(calls().map(\.0) == ["Open Safari"])
    #expect(state.error == nil)
    state.reset()
    state.input = "/LONG /Work Open Mail"
    state.submit()
    #expect(calls().map(\.0) == ["Open Safari", "Open Mail"])
}

// A slash command typed over the answered tagged message drops the tag and opens the command
// list, so `/new` runs instead of going out as `/work /new`. Delete still keeps the tag.
@MainActor @Test func slashCommandOverAnsweredMessageDropsTag() {
    let (state, _, _) = answeredWorkPill()
    state.inputEdited("/new")
    #expect(state.chip == nil)
    #expect(state.input == "/new")
    #expect(state.hintsOpen)
    #expect(state.commandHints.map(\.name).contains("new"))

    let (state2, _, _) = answeredWorkPill()
    state2.inputEdited("")
    #expect(state2.chip == "work")
    #expect(state2.input == "")

    // "/long " (whole command + space) over it becomes that command's tag.
    let (state3, _, _) = answeredWorkPill()
    state3.inputEdited("/long ")
    #expect(state3.chip == "long")
    #expect(state3.input == "")
}

@Test func slashReplacesAnsweredDecision() {
    #expect(AppState.slashReplacesAnswered(chip: "work", showingAnswered: true, newText: "/stop"))
    #expect(!AppState.slashReplacesAnswered(chip: "work", showingAnswered: true, newText: ""))
    #expect(!AppState.slashReplacesAnswered(chip: "work", showingAnswered: true, newText: "now close it"))
    #expect(!AppState.slashReplacesAnswered(chip: "work", showingAnswered: false, newText: "/stop"))
    #expect(!AppState.slashReplacesAnswered(chip: nil, showingAnswered: true, newText: "/stop"))
}
