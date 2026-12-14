import CoreGraphics
import Foundation
import Testing
@testable import Pill

// MARK: Pausing only for input into the task's window

@Test func keysPauseOnlyWhenTheTaskWindowIsKeyInTheAppInFront() {
    let pauses = { (front: pid_t?, key: Bool) in
        RealInputMonitor.pausesTask(.key, frontmost: front, keyWindowIsTask: key, hit: nil, target: 42, taskWindow: 100)
    }
    #expect(pauses(42, true))
    #expect(!pauses(7, true))      // typing in another app
    #expect(!pauses(nil, true))
    #expect(!pauses(42, false))    // typing in another window of the same app (the user's Gmail tab)
}

@Test func clicksAndScrollsPauseOnlyOverTheTaskWindow() {
    for kind: RealInputMonitor.Input.Kind in [.click, .scroll] {
        func pauses(_ hit: RealInputMonitor.Hit?, _ task: Int?) -> Bool {
            RealInputMonitor.pausesTask(kind, frontmost: 7, keyWindowIsTask: false, hit: hit, target: 42, taskWindow: task)
        }
        #expect(pauses(RealInputMonitor.Hit(pid: 42, number: 100), 100))     // the task's window, even with another app in front
        #expect(!pauses(RealInputMonitor.Hit(pid: 42, number: 101), 100))    // same app, another window: the user's
        #expect(!pauses(RealInputMonitor.Hit(pid: 42, number: 102, layer: 3), 100))  // same app, a panel of another window
        #expect(!pauses(RealInputMonitor.Hit(pid: 7, number: 100), 100))     // another app's window
        #expect(!pauses(nil, 100))                            // desktop
        // The task's window unknown: any of the app's windows, as before.
        #expect(pauses(RealInputMonitor.Hit(pid: 42, number: 101), nil))
        #expect(!pauses(RealInputMonitor.Hit(pid: 7, number: 5), nil))
    }
}

private func window(_ pid: pid_t, _ number: Int, _ rect: CGRect, alpha: Double = 1, layer: Int = 0, name: String? = nil) -> [String: Any] {
    var w: [String: Any] = [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowNumber as String: NSNumber(value: number),
                            kCGWindowAlpha as String: NSNumber(value: alpha), kCGWindowLayer as String: NSNumber(value: layer),
                            kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary]
    if let name { w[kCGWindowName as String] = name }
    return w
}

@Test func windowUnderThePointIsTheTopmostThatContainsIt() {
    let me: pid_t = 1
    let list = [
        window(me, 10, CGRect(x: 0, y: 0, width: 50, height: 50), layer: 25),  // Claude's cursor (click-through)
        window(9, 11, CGRect(x: 0, y: 0, width: 100, height: 100), alpha: 0),  // invisible
        window(me, 12, CGRect(x: 200, y: 0, width: 100, height: 40), layer: 3), // the pill
        window(42, 13, CGRect(x: 0, y: 0, width: 400, height: 400)),           // the task's window
        window(42, 16, CGRect(x: 300, y: 300, width: 400, height: 400)),       // another of its app's windows, behind
        window(7, 14, CGRect(x: 0, y: 0, width: 1000, height: 1000)),          // behind it
    ]
    let hit = { (p: CGPoint) in RealInputMonitor.windowHit(at: p, in: list, skip: [10]) }
    #expect(hit(CGPoint(x: 20, y: 20)) == .init(pid: 42, number: 13))         // through the cursor and the invisible window
    #expect(hit(CGPoint(x: 250, y: 20)) == .init(pid: me, number: 12, layer: 3))
    #expect(hit(CGPoint(x: 500, y: 500)) == .init(pid: 42, number: 16))
    #expect(hit(CGPoint(x: 800, y: 900)) == .init(pid: 7, number: 14))
    #expect(hit(CGPoint(x: 5000, y: 5000)) == nil)
    // The pill is no task's window, the app's other window isn't the task's.
    #expect(!RealInputMonitor.pausesTask(.click, frontmost: nil, keyWindowIsTask: false, hit: hit(CGPoint(x: 250, y: 20)), target: 42, taskWindow: 13))
    #expect(!RealInputMonitor.pausesTask(.click, frontmost: nil, keyWindowIsTask: false, hit: hit(CGPoint(x: 500, y: 500)), target: 42, taskWindow: 13))
    #expect(RealInputMonitor.pausesTask(.click, frontmost: nil, keyWindowIsTask: false, hit: hit(CGPoint(x: 350, y: 350)), target: 42, taskWindow: 13))
    // The app's key window, when it's in front: its front-most normal window.
    #expect(RealInputMonitor.frontWindow(of: 42, in: list) == 13)
    #expect(RealInputMonitor.frontWindow(of: me, in: list) == nil)            // only panels and overlays
}

// MARK: Each task in its own window

@Test func theTaskKeepsItsWindowUntilItCloses() {
    #expect(TaskWindow.resolve(pinned: "claude", pinnedAlive: true, focused: "gmail") == ("claude", false))  // never drifts to the user's
    #expect(TaskWindow.resolve(pinned: "claude", pinnedAlive: false, focused: "gmail") == ("gmail", true))  // closed: front window, said so
    #expect(TaskWindow.resolve(pinned: "claude", pinnedAlive: false, focused: nil) == (nil, true))
    #expect(TaskWindow.resolve(pinned: nil as String?, pinnedAlive: false, focused: "front") == ("front", false))  // nothing pinned yet
}

@Test func followsOnlyAWindowClaudesActionOpened() {
    let same = { (a: String, b: String) in a == b }
    let before = ["claude", "gmail", "discord"]
    // A new window, now in front, and the user did nothing: follow it.
    #expect(TaskWindow.follow(before: before, focusedAfter: "new", current: "claude", userActed: false, same: same) == "new")
    // The user did something meanwhile: it may be theirs.
    #expect(TaskWindow.follow(before: before, focusedAfter: "new", current: "claude", userActed: true, same: same) == nil)
    // An old window came forward (the user's): never.
    #expect(TaskWindow.follow(before: before, focusedAfter: "gmail", current: "claude", userActed: false, same: same) == nil)
    // Still in its own window, or nothing in front.
    #expect(TaskWindow.follow(before: before, focusedAfter: "claude", current: "claude", userActed: false, same: same) == nil)
    #expect(TaskWindow.follow(before: before, focusedAfter: nil, current: "claude", userActed: false, same: same) == nil)
}

@Test func keysReachTheTaskWindowOnlyWhenItIsKey() {
    let same = { (a: String, b: String) in a == b }
    #expect(TaskWindow.keysReach(task: "claude", focused: "claude", main: "gmail", windowCount: 3, same: same))
    #expect(!TaskWindow.keysReach(task: "claude", focused: "gmail", main: "claude", windowCount: 3, same: same))
    #expect(TaskWindow.keysReach(task: "claude", focused: nil, main: "claude", windowCount: 3, same: same))
    #expect(!TaskWindow.keysReach(task: "claude", focused: nil, main: nil, windowCount: 3, same: same))
    #expect(TaskWindow.keysReach(task: "claude", focused: nil, main: nil, windowCount: 1, same: same))
}

@Test func borrowingGivesBackTheUsersWindowInTheSameApp() {
    let same = { (a: String, b: String) in a == b }
    #expect(TaskWindow.toRestore(previousApp: 42, target: 42, previousWindow: "gmail", task: "claude", same: same) == "gmail")
    #expect(TaskWindow.toRestore(previousApp: 42, target: 42, previousWindow: "claude", task: "claude", same: same) == nil)
    #expect(TaskWindow.toRestore(previousApp: 7, target: 42, previousWindow: "gmail", task: "claude", same: same) == nil)  // another app: it gets the front back
    #expect(TaskWindow.toRestore(previousApp: 42, target: 42, previousWindow: nil, task: "claude", same: same) == nil)
}

@Test func windowsArePickedByTitle() {
    let titles = ["Inbox - Gmail", "Penguin - Wikipedia", "penguin"]
    #expect(TaskWindow.pick(titles, matching: "PENGUIN") == 2)          // exact (any case) first
    #expect(TaskWindow.pick(titles, matching: "wikipedia") == 1)
    #expect(TaskWindow.pick(titles, matching: "Discord") == nil)
    #expect(TaskWindow.pick(titles, matching: "  ") == nil)
}

@Test func aWindowsIDIsFoundByFrameAndTitle() {
    let frame = CGRect(x: 100, y: 50, width: 800, height: 600)
    let list = [
        window(9, 1, frame),                                   // another app
        window(42, 2, frame, layer: 8),                        // a panel of the app
        window(42, 3, frame, name: "Inbox - Gmail"),           // same frame, another title
        window(42, 4, frame.offsetBy(dx: 0.5, dy: 0), name: "Penguin - Wikipedia"),
        window(42, 5, frame.offsetBy(dx: 40, dy: 40)),
    ]
    #expect(TaskWindow.windowID(frame: frame, title: "Penguin - Wikipedia", pid: 42, in: list) == 4)
    #expect(TaskWindow.windowID(frame: frame, title: nil, pid: 42, in: list) == 3)       // front-most match
    #expect(TaskWindow.windowID(frame: frame.offsetBy(dx: 40, dy: 40), title: "x", pid: 42, in: list) == 5)  // no titles listed
    #expect(TaskWindow.windowID(frame: .zero, title: nil, pid: 42, in: list) == nil)
}

@Test func theOpeningSaysWhichWindow() {
    #expect(TaskWindow.context(app: "Cra", title: "Penguin - Wikipedia").hasPrefix("Your window: Cra — “Penguin - Wikipedia”."))
    #expect(TaskWindow.context(app: "Cra", title: "").hasPrefix("Your window: Cra — its front window (untitled)."))
    #expect(TaskWindow.context(app: "Cra", title: nil).contains("never in theirs"))
    #expect(AgentController.opening("Find penguins", window: "Your window: Cra — “x”.") == "Find penguins\n\nYour window: Cra — “x”.")
    #expect(AgentController.opening("Find penguins", window: nil) == "Find penguins")
}

// MARK: Borrowing the screen

@Test func screenWaitStepsInOrder() {
    let t0 = Date(timeIntervalSince1970: 1000)
    let step = { (now: Double, last: Double?, cancelled: Bool) in
        ScreenWait.step(now: t0 + now, started: t0, lastInput: last.map { t0 + $0 }, cancelled: cancelled)
    }
    #expect(step(0, nil, false) == .go)              // the user hasn't touched anything
    #expect(step(0, -3, false) == .go)               // idle for 3 s already
    #expect(step(0, -2.9, false) == .wait)
    #expect(step(119, 118, false) == .wait)
    #expect(step(120, 119, false) == .giveUp)        // busy for two minutes
    #expect(step(120, 117, false) == .go)            // idle wins over the limit
    #expect(step(5, -10, true) == .stopped)          // Stop wins over everything
}

/// A fake clock that each sleep moves forward.
private final class Clock {
    var now = Date(timeIntervalSince1970: 0)
    var slept = 0
    func sleep(_ s: TimeInterval) { now += s; slept += 1 }
}

@Test func screenWaitGoesOnceTheUserHasBeenIdle() {
    let clock = Clock()
    var shown: [Bool] = []
    let lastInput = clock.now + 1                 // still typing for another second
    let r = ScreenWait.wait(now: { clock.now }, lastInput: { clock.now < lastInput ? clock.now : lastInput },
                            cancelled: { false }, sleep: clock.sleep, waiting: { shown.append($0) })
    #expect(r == .go)
    #expect(abs(clock.now.timeIntervalSince1970 - 4) < 0.06)   // 1 s busy + 3 s idle
    #expect(shown == [true, false])
}

@Test func screenWaitDoesNotShowWaitingWhenIdleAlready() {
    let clock = Clock()
    var shown: [Bool] = []
    let r = ScreenWait.wait(now: { clock.now }, lastInput: { nil }, cancelled: { false },
                            sleep: clock.sleep, waiting: { shown.append($0) })
    #expect(r == .go && shown.isEmpty && clock.slept == 0)
}

@Test func screenWaitGivesUpAfterTheLimit() {
    let clock = Clock()
    let r = ScreenWait.wait(now: { clock.now }, lastInput: { clock.now }, cancelled: { false }, sleep: clock.sleep)
    #expect(r == .giveUp)
    #expect(abs(clock.now.timeIntervalSince1970 - ScreenWait.limit) < 0.06)
}

@Test func screenWaitEndsWithinASliceOfStop() {
    let clock = Clock()
    var stopAt: Date?
    let r = ScreenWait.wait(now: { clock.now }, lastInput: { clock.now },
                            cancelled: {
                                if clock.now.timeIntervalSince1970 >= 10 && stopAt == nil { stopAt = clock.now }
                                return stopAt != nil
                            },
                            sleep: clock.sleep)
    #expect(r == .stopped)
    #expect(ScreenWait.slice <= 0.1)
    #expect(clock.now.timeIntervalSince(stopAt!) <= 0.1)
}

// MARK: observe's query

private func el(_ role: String, title: String? = nil, detail: String? = nil, value: String? = nil, press: Bool = false) -> ElementInfo {
    ElementInfo(role: role, subrole: nil, title: title, detail: detail, value: value, frame: CGRect(x: 0, y: 0, width: 10, height: 10),
                enabled: true, focused: false, actions: press ? ["AXPress"] : [])
}

@Test func queryMatchesRoleLabelValueAndDescriptionInAnyCase() {
    #expect(Perception.matches(el("AXButton", title: "Next Item 3"), query: "next item"))
    #expect(Perception.matches(el("AXRadioButton", detail: "Answer B"), query: "answer b"))
    #expect(Perception.matches(el("AXStaticText", value: "Café au lait"), query: "CAFE"))
    #expect(Perception.matches(el("AXRadioButton"), query: "radiobutton"))
    #expect(Perception.matches(el("AXRadioButton"), query: "AXRadio"))
    #expect(!Perception.matches(el("AXButton", title: "Submit"), query: "cancel"))
    #expect(Perception.matches(el("AXButton", title: "Submit"), query: "  "))      // a blank query matches all
}

@Test func queryFindsWhatTheCapWouldHide() {
    // 400 buttons first, then the answer choice: plain text, so it sorts after every button.
    var found: [(info: ElementInfo, ref: Int, order: Int)] = (0..<400).map { (el("AXButton", title: "Button \($0)", press: true), $0, $0) }
    found.append((el("AXStaticText", value: "Answer: photosynthesis"), 400, 400))
    let capped = Perception.pick(found, max: 300, query: nil)
    #expect(capped.count == 300)
    #expect(!capped.contains { $0.ref == 400 })
    let searched = Perception.pick(found, max: 300, query: "photosynthesis")
    #expect(searched.map(\.ref) == [400])
    let some = Perception.pick(found, max: 5, query: "button 39")       // 39, 390…399: capped, in reading order
    #expect(some.map(\.ref) == [39, 390, 391, 392, 393])
}

// MARK: Leftover config files

@Test func onlyConfigsOfPillsNoLongerRunningAreStale() {
    let names = ["agent-mcp-100.json", "agent-mcp-200.json", "agent-mcp-abc.json", "agent-mcp-.json",
                 "agent-mcp-0.json", "tasks.json", "agent-mcp-300.json.bak", "agent-mcp-300.json"]
    let stale = AgentSession.staleConfigs(names) { [200, 300].contains($0) }
    #expect(stale == ["agent-mcp-100.json"])
}
