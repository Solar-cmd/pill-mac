import Foundation
import Testing
@testable import Pill

/// With no app in front, /work ends at once with an error the pill shows, and a task record,
/// instead of leaving the pill on "Working · Esc stops".
@MainActor @Test func noAppInFrontEndsTheTask() async {
    let controller = AgentController()
    controller.target = { nil }
    var records: [TaskStore.Record] = []
    controller.recordTask = { records.append($0) }
    let state = AppState()
    controller.onDone = { text, success in state.agentDone(text, success: success) }
    state.onAgentTask = { mode, goal, followUp in controller.start(mode, goal: goal, followUp: followUp) }

    state.chip = "work"
    state.input = "open safari"
    state.submit()
    #expect(state.isLoading)                       // as for any task, until the controller reports back
    for _ in 0..<50 where state.isLoading { try? await Task.sleep(for: .milliseconds(10)) }

    #expect(!state.isLoading)
    #expect(state.error == AgentController.noTargetMessage)
    #expect(state.footnote == nil)
    #expect(!controller.isRunning)
    #expect(records.map(\.outcome) == ["failed"])
    #expect(records.map(\.goal) == ["open safari"])
    #expect(records.first?.summary == AgentController.noTargetMessage)
}
