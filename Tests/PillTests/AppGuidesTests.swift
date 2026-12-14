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
    for needed in ["cmd+t", "key return", "cmd+l", "Switch to Tab", "Tabs > Next Tab", "Tabs > Previous Tab",
                   "Never click the sidebar's tab rows", "Spaces > <name>", "ctrl+1", "Only the showing tab is readable",
                   "observe (with query", "cmd+[", "cmd+]", "floating panel", "popup over your window",
                   "Google Docs: click into the document body"] {
        #expect(g.contains(needed), "\(needed)")
    }
    let c = AppGuides.chromium
    for needed in ["cmd+l", "cmd+t", "Only the showing tab", "Tab > Select Next Tab"] { #expect(c.contains(needed), "\(needed)") }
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
