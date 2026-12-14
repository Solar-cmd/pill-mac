import Testing
@testable import Pill

@Test func aReadyClaudeOnlyServesTheSameSetup() {
    let key = AgentController.warmKey(auto: true, model: "sonnet")
    #expect(key == AgentController.warmKey(auto: true, model: "sonnet"))
    #expect(key != AgentController.warmKey(auto: false, model: "sonnet"))   // auto mode changes the prompt and tools
    #expect(key != AgentController.warmKey(auto: true, model: "opus"))
    #expect(AgentController.warmLifetime <= 120)
}

@Test func onlyAStopByTheUserEndsTheDemoParallelRun() {
    #expect(AppDelegate.stoppedByYou == "Stopped by you.")
    #expect("Stopped: the same action was tried 3 times. /log shows what was done; /resume continues." != AppDelegate.stoppedByYou)
}

@Test func aClickThatChangesTheViewCountsAsANewView() {
    #expect(ToolRouter.changedView(["changed": ["appeared": ["a", "b", "c"], "disappeared": ["d"]]]))
    #expect(ToolRouter.changedView(["changed": ["window": "gone"]]))
    #expect(!ToolRouter.changedView(["changed": ["appeared": ["a"], "disappeared": ["b"]]]))
    #expect(!ToolRouter.changedView(nil))
}

@Test func textMeantToBeReadIsKeptLongerThanAControlsValue() {
    let long = String(repeating: "a", count: 300)
    #expect(Perception.shown(long, role: "AXStaticText") == long)
    #expect(Perception.shown(long, role: "AXTextField") == String(repeating: "a", count: 80) + "…")
    #expect(Perception.shown("short", role: "AXButton") == "short")
    #expect(Perception.shown(String(repeating: "b", count: 1200), role: "AXTextArea").count == 1001)
}
