import Testing
@testable import Pill

@Test func askModePromptSaysPointerClicksNeedApproval() {
    let p = AgentMode.work.prompt(auto: false)
    #expect(p.contains("click by x,y only when there's no element (it moves the user's pointer and always needs their approval)"))
    #expect(p.contains("You have at most 30 steps and 4 minutes"))
    #expect(!p.contains("Unless told otherwise"))
    #expect(!p.contains("Auto mode"))
    #expect(AgentMode.work.prompt == p)
}

@Test func autoModePromptDropsApprovalAndAddsBudget() {
    let p = AgentMode.work.prompt(auto: true)
    #expect(p.contains("(it moves the user's pointer)"))
    #expect(!p.contains("always needs their approval"))
    #expect(p.contains("Unless told otherwise below, you have at most 30 steps"))
    #expect(p.hasSuffix(AgentMode.autoPrompt))
}

@Test func workPromptExplainsBackgroundWork() {
    for auto in [false, true] {
        let p = AgentMode.work.prompt(auto: auto)
        #expect(p.contains("You work in the background while the user keeps using their computer"))
        #expect(p.contains("observe with query"))
        #expect(p.contains("last resort: they wait until the user stops using the computer"))
    }
}

@Test func workPromptExplainsTheMouseActions() {
    for auto in [false, true] {
        let p = AgentMode.work.prompt(auto: auto)
        #expect(p.contains("click with button \"right\""))
        #expect(p.contains("drag to drag and drop"))
        #expect(p.contains("hover for things that only show on hover"))
        #expect(p.contains("Those use the pointer, so they also wait until the user stops using the computer"))
        #expect(p.contains("try element, menu and key ways first"))
    }
}

@Test func workPromptKeepsClaudeInItsOwnWindow() {
    for auto in [false, true] {
        let p = AgentMode.work.prompt(auto: auto)
        #expect(p.contains("You work in one window of that app, named at the start"))
        #expect(p.contains("never act in a window you didn't start in or open yourself"))
    }
}
