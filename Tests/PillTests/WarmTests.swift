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

@MainActor @Test func noDelayFinishesWithTheLastActionInsteadOfCheckingFirst() {
    let fast = AgentController.modePrompt(.work, auto: true, noDelay: true)
    #expect(!fast.contains(AgentController.checkBeforeFinishing))
    #expect(fast.contains(AgentController.finishWithLastAction))
    let normal = AgentController.modePrompt(.work, auto: true, noDelay: false)
    #expect(normal.contains(AgentController.checkBeforeFinishing))
}

@Test func noDelaysBaseInstructionsFinishWithTheLastAction() {
    #expect(AgentRunner.systemPrompt.contains(AgentRunner.verifiedFinish))
    #expect(AgentRunner.prompt(noDelay: true).contains(AgentRunner.noDelayFinish))
    #expect(!AgentRunner.prompt(noDelay: true).contains(AgentRunner.verifiedFinish))
    #expect(AgentRunner.prompt(noDelay: false) == AgentRunner.systemPrompt)
}

@Test func aSealedResultKeepsItsFieldsForSteps() {
    var r = ToolResult.json(["changed": ["any": true], "chose": "Window"])
    r.seal()
    #expect(r.object?["chose"] as? String == "Window")
    #expect(r.text.contains("\"chose\":\"Window\""))
    r.object?["note"] = "x"
    #expect(r.text.contains("\"note\":\"x\""))
    #expect(ToolRouter.stopAfter(r.object) == nil)
}

@Test func onlyNoDelayActionsCanFinishTheTask() {
    let click = ToolRouter.allSpecs.first { $0.name == "click" }!
    #expect(!click.params.contains { $0.name == "finish" })
    #expect(ToolRouter.noDelaySpec(click).params.contains { $0.name == "finish" })
    let observe = ToolRouter.allSpecs.first { $0.name == "observe" }!
    #expect(!ToolRouter.noDelaySpec(observe).params.contains { $0.name == "finish" })
}
