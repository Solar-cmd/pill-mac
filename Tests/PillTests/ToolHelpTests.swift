import Testing
@testable import Pill

private func help(_ name: String, auto: Bool) -> String {
    ToolRouter.specs(auto: auto).first { $0.name == name }?.help ?? ""
}

@Test func autoModeHelpDoesNotPromiseApproval() {
    for spec in ToolRouter.specs(auto: true) {
        let h = spec.help.lowercased()
        #expect(!h.contains("approval"), "\(spec.name)")
        #expect(!h.contains("asks the user"), "\(spec.name)")
    }
    for name in ["click", "drag", "hover", "key", "app"] { #expect(!help(name, auto: true).isEmpty) }
}

@Test func askModeHelpIsUnchanged() {
    #expect(help("click", auto: false) == "Click an element from the latest observe (pressed through Accessibility in the background, so the user's pointer doesn't move and they can keep working). Give x and y only as a last resort, when there's no element even with observe's query; that waits until the user stops using the computer for a moment, moves their pointer and always needs their approval. " + ToolRouter.clickExtrasHelp)
    #expect(ToolRouter.clickExtrasHelp.hasSuffix("Returns what changed."))
    #expect(help("drag", auto: false).hasSuffix("Always needs the user's approval; dropping on the Trash is flagged as hard to undo."))
    #expect(help("hover", auto: false).hasSuffix("Always needs the user's approval."))
    #expect(help("key", auto: false) == "Press a key or shortcut in the app, e.g. return, escape, tab, down, cmd+a, cmd+shift+s, f5. Plain keys reach the app in the background; other cmd, ctrl or option shortcuts need the app in front, so they wait until the user stops using the computer for a moment: use them only when there's no other way. Shortcuts that close or quit things need the user's approval.")
    #expect(help("app", auto: false) == "Open, bring forward, hide or quit an app. Later tools act in that app. Each of these asks the user first.")
    // Same tools, same order and arguments in both modes; only the help of the tools that ask differs.
    let ask = ToolRouter.specs(auto: false), auto = ToolRouter.specs(auto: true)
    #expect(ask.map(\.name) == auto.map(\.name))
    #expect(ask.map { $0.params.map(\.name) } == auto.map { $0.params.map(\.name) })
    let differs = zip(ask, auto).filter { $0.help != $1.help }.map(\.0.name)
    #expect(differs == ["click", "drag", "hover", "key", "app"])
}

@Test func routerListsHelpForItsMode() {
    let router = ToolRouter()
    router.allowed = ToolRouter.workTools
    #expect(router.specs.first { $0.name == "app" }?.help.contains("asks the user") == true)
    router.autoMode = true
    #expect(router.specs.first { $0.name == "app" }?.help.contains("asks the user") == false)
    #expect(router.specs.map(\.name).sorted() == ToolRouter.workTools.sorted())
}
