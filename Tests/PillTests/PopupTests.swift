import CoreGraphics
import Foundation
import Testing
@testable import Pill

// Popups and panels Claude opens over its window (a browser's command bar, a dialog, a sheet)
// count as part of its window.

@Test func popupsAreTheNonStandardWindows() {
    for sub in ["AXFloatingWindow", "AXSystemFloatingWindow", "AXDialog", "AXSystemDialog"] {
        #expect(TaskWindow.isPopup(role: "AXWindow", subrole: sub), "\(sub)")
    }
    #expect(TaskWindow.isPopup(role: "AXSheet", subrole: nil))
    #expect(TaskWindow.isPopup(role: "AXPopover", subrole: nil))
    #expect(!TaskWindow.isPopup(role: "AXWindow", subrole: "AXStandardWindow"))
    // A window that doesn't say what it is isn't assumed to be a popup.
    #expect(!TaskWindow.isPopup(role: "AXWindow", subrole: nil))
    #expect(!TaskWindow.isPopup(role: "AXWindow", subrole: ""))
    #expect(!TaskWindow.isPopup(role: nil, subrole: "AXFloatingWindow"))
}

private func counts(role: String = "AXWindow", subrole: String = "AXFloatingWindow", isTask: Bool = false,
                    existed: Bool = false, mainIsTask: Bool? = true, overlaps: Bool = true) -> Bool {
    TaskWindow.popupCounts(role: role, subrole: subrole, isTask: isTask, existedAtStart: existed,
                           mainIsTask: mainIsTask, overlapsTask: overlaps)
}

@Test func aNewPopupOverClaudesWindowCountsAsIt() {
    // Cra's command bar, opened by Claude over its window.
    #expect(counts())
    #expect(counts(subrole: "AXDialog"))
    #expect(counts(role: "AXSheet", subrole: ""))
}

@Test func otherWindowsNeverCountAsAPopup() {
    // A user's own standard window, even a new one over Claude's.
    #expect(!counts(subrole: "AXStandardWindow"))
    // The task's window itself isn't a popup over it.
    #expect(!counts(isTask: true))
    // Already open when the task started: not Claude's.
    #expect(!counts(existed: true))
    // Over one of the user's windows (theirs is the app's main window now), or nowhere near Claude's.
    #expect(!counts(mainIsTask: false))
    #expect(!counts(mainIsTask: nil))
    #expect(!counts(overlaps: false))
}

@Test func aPopupIsNotFollowedAsANewWindow() {
    let same: (String, String) -> Bool = (==)
    let popup: (String) -> Bool = { $0.hasPrefix("panel") }
    #expect(TaskWindow.follow(before: ["claude"], focusedAfter: "panel-commandbar", current: "claude", userActed: false,
                              same: same, isPopup: popup) == nil)
    // A new standard window Claude opened is still followed.
    #expect(TaskWindow.follow(before: ["claude"], focusedAfter: "new", current: "claude", userActed: false,
                              same: same, isPopup: popup) == "new")
}

@Test func inputIntoClaudesPopupPausesTheTask() {
    for kind: RealInputMonitor.Input.Kind in [.click, .scroll] {
        func pauses(_ hit: RealInputMonitor.Hit?, popup: Int?) -> Bool {
            RealInputMonitor.pausesTask(kind, frontmost: 7, keyWindowIsTask: false, hit: hit, target: 42, taskWindow: 100, popupWindow: popup)
        }
        #expect(pauses(RealInputMonitor.Hit(pid: 42, number: 300, layer: 3), popup: 300))
        #expect(!pauses(RealInputMonitor.Hit(pid: 42, number: 300, layer: 3), popup: nil))
        // Another of the app's windows still doesn't, popup or not.
        #expect(!pauses(RealInputMonitor.Hit(pid: 42, number: 101), popup: 300))
        // Another app's window with the same number doesn't.
        #expect(!pauses(RealInputMonitor.Hit(pid: 7, number: 300), popup: 300))
        #expect(pauses(RealInputMonitor.Hit(pid: 42, number: 100), popup: 300))
    }
    // Keys: the caller counts the popup as the task's key window.
    #expect(RealInputMonitor.pausesTask(.key, frontmost: 42, keyWindowIsTask: true, hit: nil, target: 42, taskWindow: nil, popupWindow: 300))
    #expect(!RealInputMonitor.pausesTask(.key, frontmost: 7, keyWindowIsTask: true, hit: nil, target: 42, taskWindow: nil, popupWindow: 300))
}

@Test func aPopupsWindowIDCanBeOnAFloatingLayer() {
    let frame = CGRect(x: 100, y: 100, width: 600, height: 80)
    let list: [[String: Any]] = [[
        kCGWindowOwnerPID as String: NSNumber(value: 42), kCGWindowLayer as String: NSNumber(value: 3),
        kCGWindowNumber as String: NSNumber(value: 300),
        kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary,
    ]]
    #expect(TaskWindow.windowID(frame: frame, title: nil, pid: 42, in: list) == nil)
    #expect(TaskWindow.windowID(frame: frame, title: nil, pid: 42, in: list, anyLayer: true) == 300)
}

@Test func workPromptExplainsPopups() {
    for auto in [false, true] {
        #expect(AgentMode.work.prompt(auto: auto).contains("A popup your action opens over your window (a command bar, a dialog) is part of it"))
    }
}
