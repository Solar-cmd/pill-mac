import Testing
@testable import Pill

@Test func theGuideIsChosenByBundleID() {
    #expect(AppGuides.guide(for: "dk.kildahl.cra") == AppGuides.cra)
    for id in ["com.google.Chrome", "com.brave.Browser", "company.thebrowser.Browser", "com.microsoft.edgemac"] {
        #expect(AppGuides.guide(for: id) == AppGuides.chromium, "\(id)")
    }
    #expect(AppGuides.guide(for: "com.apple.TextEdit") == nil)
    #expect(AppGuides.guide(for: nil) == nil)
    #expect(AppGuides.guide(for: "dk.kildahl.cra.helper") == nil)
}

@Test func guidesStayShort() {
    for (id, g) in AppGuides.guides { #expect(g.count <= AppGuides.maxLength, "\(id): \(g.count)") }
}

@Test func theCraGuideCoversWhatFailed() {
    let g = AppGuides.cra
    // What a probe of the real Cra showed: the window title is the showing tab; Tabs > Next Tab
    // switches in the background; sidebar rows and the hidden tab strip don't switch.
    for needed in ["cmd+t", "key return", "cmd+l", "window's title is the showing tab's title", "showing_tab",
                   "tab action \"switch\"", "Tabs > Next Tab", "Never click the sidebar's tab rows", "hidden tab buttons",
                   "Spaces > <name>", "ctrl+1", "Only the showing tab is readable", "observe (with query", "cmd+[", "cmd+]",
                   "Search or Enter URL", "Google Docs: click into the document body"] {
        #expect(g.contains(needed), "\(needed)")
    }
    #expect(g.count <= AppGuides.maxLength)
    let c = AppGuides.chromium
    for needed in ["cmd+l", "cmd+t", "Only the showing tab", "showing_tab", "tab tool"] { #expect(c.contains(needed), "\(needed)") }
}

@Test func theOpeningIncludesTheTargetAppsGuide() {
    let context = TaskWindow.context(app: "Cra", title: "Untitled document - Google Docs", bundleID: "dk.kildahl.cra")
    let opening = AgentController.opening("Write a haiku in the Doc tab", window: context)
    #expect(opening.hasPrefix("Write a haiku in the Doc tab\n\nYour window: Cra — “Untitled document - Google Docs”."))
    #expect(opening.contains("Notes for Cra:\n" + AppGuides.cra))
    // No guide: the window line alone, as before.
    let plain = TaskWindow.context(app: "TextEdit", title: "Untitled", bundleID: "com.apple.TextEdit")
    #expect(plain == TaskWindow.context(app: "TextEdit", title: "Untitled"))
    #expect(!plain.contains("Notes for"))
}

@Test func nextTabMenuIsFoundInEachBrowser() {
    #expect(BrowserTabs.nextTabIndex([["File", "New Tab…"], ["Tabs", "Next Tab"], ["Tabs", "Previous Tab"]]) == 1)       // Cra, Arc
    #expect(BrowserTabs.nextTabIndex([["Tab", "Select Next Tab"], ["Tab", "Select Previous Tab"]]) == 0)                 // Chrome
    #expect(BrowserTabs.nextTabIndex([["Window", "Show Previous Tab"], ["Window", "Show Next Tab"]]) == 1)               // Safari
    #expect(BrowserTabs.nextTabIndex([["Edit", "Copy"]]) == nil)
    #expect(BrowserTabs.found("google docs", in: ["Algebra 2 Semester 1 Final: Study Guide - Google Docs"]) == 0)
    #expect(BrowserTabs.found("penguin", in: ["Inbox (2,664) - Gmail"]) == nil)
}

@MainActor @Test func workTasksAreSavedInTheConversation() {
    let s = AppState()
    s.history = []
    s.workGoal = "make the title bold"
    s.recordWork("Made the title bold.")
    #expect(s.history.last?.user == "/work make the title bold")
    #expect(s.history.last?.assistant == "Made the title bold.")
    #expect(s.workGoal == nil)
    s.recordWork("again")                      // nothing running: nothing added
    #expect(s.history.count == 1)
}

@MainActor @Test func workIsRefusedInLocalModeAndClaudeStartsIt() {
    let s = AppState()
    s.sessionBackend = "local"
    var started: [String] = []
    s.onAgentTask = { _, goal, _ in started.append(goal); return true }
    s.startAgent(.work, goal: "make the title bold")
    #expect(started.isEmpty)                                   // nothing sent in local mode
    #expect(s.error?.contains("local mode") == true)
    #expect(s.input == "/claude")
    s.runCommand("/claude")
    #expect(s.backend == "claude")
    #expect(started == ["make the title bold"])               // the refused task starts on Claude
    s.isLoading = false
    s.runCommand("/claude")
    #expect(started.count == 1)                                // only once
}
