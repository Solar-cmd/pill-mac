import Testing
@testable import Pill

@Test func aReadyClaudeOnlyServesTheSameSetup() {
    let key = AgentController.warmKey(auto: true, model: "sonnet")
    #expect(key == AgentController.warmKey(auto: true, model: "sonnet"))
    #expect(key != AgentController.warmKey(auto: false, model: "sonnet"))   // auto mode changes the prompt and tools
    #expect(key != AgentController.warmKey(auto: true, model: "opus"))
    #expect(AgentController.warmLifetime <= 120)
}
