import Testing
@testable import Pill

private let paths: [[String]] = [
    ["File", "New Tab…"], ["File", "New Window"], ["File", "Close Tab"],
    ["Tabs", "New Tab…"], ["Tabs", "Next Tab"], ["Tabs", "Previous Tab"],
    ["Spaces", "Temp"], ["Spaces", "Temp"], ["Edit", "Find", "Find…"], ["Edit", "Find", "Find Next"],
]

@Test func menuPathMatchesExactTitlesInAnyCase() {
    #expect(MenuBar.match("Tabs > Next Tab", in: paths) == .found(4))
    #expect(MenuBar.match("tabs>next tab", in: paths) == .found(4))
    #expect(MenuBar.match("Tabs ▸ Next Tab", in: paths) == .found(4))
    // "..." and "…" are the same; submenus take their full path.
    #expect(MenuBar.match("File > New Tab...", in: paths) == .found(0))
    #expect(MenuBar.match("Edit > Find > Find…", in: paths) == .found(8))
}

@Test func menuPathTakesAUniquePartOfTheLastTitle() {
    #expect(MenuBar.match("Tabs > Prev", in: paths) == .found(5))
    // "Find" is exact for "Find…"? No: partial, and two items contain it.
    #expect(MenuBar.match("Edit > Find > Find", in: paths) == .ambiguous([8, 9]))
    // Only the last part may be partial.
    if case .found = MenuBar.match("Tab > Next Tab", in: paths) { Issue.record("a partial menu name must not match") }
    // Same title twice: ambiguous, never a guess.
    #expect(MenuBar.match("Spaces > Temp", in: paths) == .ambiguous([6, 7]))
    #expect(MenuBar.match("Tabs > New", in: paths) == .found(3))
}

@Test func menuPathWithNoMatchSuggestsItems() {
    #expect(MenuBar.match("Window > Next Tab", in: paths) == .notFound(suggestions: [4]))
    #expect(MenuBar.match("Tabs > Reload", in: paths) == .notFound(suggestions: []))
    #expect(MenuBar.match("  >  ", in: paths) == .notFound(suggestions: []))
    // Fewer parts than the item's path don't match it.
    if case .found = MenuBar.match("Next Tab", in: paths) { Issue.record("a path needs its menu") }
}

@Test func menuShortcutsUseTheKeyToolsWords() {
    #expect(MenuBar.shortcut(char: "T", glyph: nil, modifiers: 0) == "cmd+t")
    #expect(MenuBar.shortcut(char: "T", glyph: nil, modifiers: 1) == "cmd+shift+t")
    #expect(MenuBar.shortcut(char: "1", glyph: nil, modifiers: 4 | 8) == "ctrl+1")
    #expect(MenuBar.shortcut(char: "\u{F703}", glyph: nil, modifiers: 2) == "cmd+option+right")
    #expect(MenuBar.shortcut(char: " ", glyph: nil, modifiers: 4 | 8) == "ctrl+space")
    #expect(MenuBar.shortcut(char: nil, glyph: 0x64, modifiers: 0) == "cmd+left")
    #expect(MenuBar.shortcut(char: nil, glyph: nil, modifiers: 0) == nil)
    #expect(MenuBar.shortcut(char: "", glyph: 0, modifiers: 0) == nil)
}

@Test func menuListIsCompactAndFilters() {
    let items = [
        MenuBar.Item(path: ["Tabs", "Next Tab"], shortcut: "cmd+option+right", enabled: true, checked: false),
        MenuBar.Item(path: ["View", "Show Sidebar"], shortcut: "cmd+s", enabled: true, checked: true),
        MenuBar.Item(path: ["Edit", "Paste"], shortcut: "cmd+v", enabled: false, checked: false),
    ]
    #expect(items.map(\.line) == ["Tabs > Next Tab (cmd+option+right)", "View > Show Sidebar (cmd+s) ✓", "Edit > Paste (cmd+v) [disabled]"])
    #expect(MenuBar.filtered(items, "TAB").map(\.title) == ["Next Tab"])
    #expect(MenuBar.filtered(items, "view >").map(\.title) == ["Show Sidebar"])
    #expect(MenuBar.filtered(items, nil).count == 3)
    #expect(MenuBar.filtered(items, "  ").count == 3)
}

// MARK: Policy

private let cra = "dk.kildahl.cra"

private func menuDecision(_ title: String, shortcut: String? = nil, app: String = cra, approved: Bool = true,
                          auto: Bool = false, rules: Set<String> = []) -> Policy.Decision {
    let rs = Policy.menuRequests(title: title, shortcut: shortcut, bundleID: app, appName: "Cra", windowTitle: "Docs")
    let c = Policy.Context(mode: .work, approvedApps: approved ? [app] : [], rules: rules, auto: auto)
    return Policy.evaluate(Policy.strictest(rs, c)!, c)
}

private func asks(_ d: Policy.Decision, _ risk: Policy.Risk, alwaysable: Bool? = nil) -> Bool {
    guard case .ask(_, let r, let a) = d else { return false }
    return r == risk && (alwaysable == nil || a == alwaysable)
}

@Test func aMenuPressIsAClickOnAMenuItem() {
    let r = Policy.menuRequests(title: "Next Tab", shortcut: "cmd+option+right", bundleID: cra, appName: "Cra", windowTitle: "Docs")
    #expect(r.count == 1)
    #expect(r[0].kind == .click)
    #expect(r[0].element == Policy.Element(role: "AXMenuItem", subrole: "", label: "Next Tab", isSecure: false))
    #expect(menuDecision("Next Tab", shortcut: "cmd+option+right") == .allow)
    // Like any click: the first action in an app asks.
    #expect(asks(menuDecision("Next Tab", approved: false), .medium, alwaysable: true))
    // Items that open a dialog ("…") are no special case.
    #expect(menuDecision("New Tab…", shortcut: "cmd+t") == .allow)
    #expect(menuDecision("Settings…", shortcut: "cmd+,") == .allow)
}

@Test func destructiveMenuItemsAskEveryTime() {
    for title in ["Delete Space…", "Clear Browsing Data…", "Reset all tabs in this Space", "Empty Trash…", "Sign Out"] {
        let d = menuDecision(title)
        if title.hasPrefix("Clear") { #expect(d == .allow) } else { #expect(asks(d, .high, alwaysable: false), "\(title)") }
    }
    // Auto mode skips the ask but keeps its reason.
    if case .autoAllow(_, let risk) = menuDecision("Delete Space…", auto: true) { #expect(risk == .high) }
    else { Issue.record("auto mode should allow with a logged reason") }
}

@Test func neverAllowedMenuItemsAndAppsAreRefused() {
    if case .deny = menuDecision("Force Quit…") {} else { Issue.record("Force Quit must be refused") }
    if case .deny = menuDecision("Force Quit…", auto: true) {} else { Issue.record("Force Quit must be refused in auto mode") }
    if case .deny = menuDecision("New Item", app: "com.apple.keychainaccess") {} else { Issue.record("Keychain Access is never touched") }
    if case .deny = menuDecision("New Window", app: "com.apple.Terminal") {} else { Issue.record("Terminal is never touched") }
}

@Test func quitMenuItemsAreAppQuit() {
    let r = Policy.menuRequests(title: "Quit Cra", shortcut: "cmd+q", bundleID: cra, appName: "Cra", windowTitle: "Docs")
    #expect(r[0].kind == .appQuit)
    #expect(asks(menuDecision("Quit Cra", shortcut: "cmd+q"), .high, alwaysable: false))
    #expect(asks(menuDecision("Quit and Keep Windows", shortcut: "cmd+option+q"), .high, alwaysable: false))
    #expect(Policy.menuRequests(title: "Quick Look", shortcut: "cmd+y", bundleID: cra, appName: "Cra", windowTitle: "")[0].kind == .click)
}

@Test func aMenuItemsRiskyShortcutIsCheckedToo() {
    // "Close Tab" isn't a destructive label, but its ⌘W closes things: asked like the key, and an
    // always-allow rule for cmd+w covers it as it does the key.
    let d = menuDecision("Close Tab", shortcut: "cmd+w")
    #expect(asks(d, .medium, alwaysable: true))
    if case .ask(let reason, _, _) = d { #expect(reason.contains("cmd+w")) }
    let key = Policy.Request(kind: .key, bundleID: cra, appName: "Cra", windowTitle: "Docs", combo: "cmd+w")
    #expect(menuDecision("Close Tab", shortcut: "cmd+w", rules: [key.ruleKey]) == .allow)
    #expect(asks(menuDecision("Close Window", shortcut: "cmd+shift+w"), .medium) == false)
    // The stricter of the two decides: a destructive label beats a medium shortcut.
    #expect(asks(menuDecision("Delete", shortcut: "cmd+w"), .high, alwaysable: false))
    // Never-allowed shortcuts stay never allowed.
    if case .deny = menuDecision("Something", shortcut: "cmd+option+escape") {} else { Issue.record("Force Quit's shortcut must be refused") }
    // Log out in auto mode is refused, as the key is.
    if case .deny = menuDecision("Log Me", shortcut: "cmd+shift+q", auto: true) {} else { Issue.record("log out refused in auto mode") }
}

@Test func theMenuToolIsForWorkOnly() {
    #expect(ToolRouter.workTools.contains("menu"))
    #expect(!ToolRouter.pointTools.contains("menu"))
    #expect(!ToolRouter.clickTestTools.contains("menu"))
    let spec = ToolRouter.allSpecs.first { $0.name == "menu" }
    #expect(spec?.mutates == true)
    if case .failure = spec!.validate(["action": "open"]) {} else { Issue.record("action is list or press") }
    if case .failure = spec!.validate(["path": "Edit > Copy"]) {} else { Issue.record("action is required") }
}

@Test func workPromptPointsToTheMenuTool() {
    for auto in [false, true] {
        #expect(AgentMode.work.prompt(auto: auto).contains("menu press chooses one by path, usually in the background; prefer that to cmd/ctrl/option shortcuts"))
    }
}
