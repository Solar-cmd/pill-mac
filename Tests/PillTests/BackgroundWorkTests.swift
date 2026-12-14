import CoreGraphics
import Foundation
import Testing
@testable import Pill

// MARK: Pausing only for input into the task's app

@Test func keysPauseOnlyWhenTheTaskAppIsInFront() {
    #expect(RealInputMonitor.pausesTask(.key, frontmost: 42, windowOwner: nil, target: 42))
    #expect(!RealInputMonitor.pausesTask(.key, frontmost: 7, windowOwner: 42, target: 42))   // typing in another app
    #expect(!RealInputMonitor.pausesTask(.key, frontmost: nil, windowOwner: nil, target: 42))
}

@Test func clicksAndScrollsPauseOnlyOverTheTaskAppsWindows() {
    for kind: RealInputMonitor.Input.Kind in [.click, .scroll] {
        #expect(RealInputMonitor.pausesTask(kind, frontmost: 7, windowOwner: 42, target: 42))   // even with another app in front
        #expect(!RealInputMonitor.pausesTask(kind, frontmost: 42, windowOwner: 7, target: 42))  // another app's window
        #expect(!RealInputMonitor.pausesTask(kind, frontmost: 42, windowOwner: nil, target: 42)) // desktop, or the pill
    }
}

private func window(_ pid: pid_t, _ number: Int, _ rect: CGRect, alpha: Double = 1) -> [String: Any] {
    [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowNumber as String: NSNumber(value: number),
     kCGWindowAlpha as String: NSNumber(value: alpha),
     kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary]
}

@Test func windowUnderThePointIsTheTopmostThatContainsIt() {
    let me: pid_t = 1
    let list = [
        window(me, 10, CGRect(x: 0, y: 0, width: 50, height: 50)),            // Claude's cursor (click-through)
        window(9, 11, CGRect(x: 0, y: 0, width: 100, height: 100), alpha: 0), // invisible
        window(me, 12, CGRect(x: 200, y: 0, width: 100, height: 40)),         // the pill
        window(42, 13, CGRect(x: 0, y: 0, width: 400, height: 400)),          // the task's app
        window(me, 15, CGRect(x: 500, y: 500, width: 100, height: 100)),      // the self-tests' window
        window(7, 14, CGRect(x: 0, y: 0, width: 1000, height: 1000)),         // behind it
    ]
    let owner = { (p: CGPoint, own: Int?) in
        RealInputMonitor.windowOwner(at: p, in: list, skip: [10], ownPID: me, ownTarget: own)
    }
    #expect(owner(CGPoint(x: 20, y: 20), nil) == 42)      // through the cursor and the invisible window
    #expect(owner(CGPoint(x: 250, y: 20), nil) == nil)    // the pill is no app's task window
    #expect(owner(CGPoint(x: 800, y: 800), nil) == 7)
    #expect(owner(CGPoint(x: 550, y: 550), nil) == nil)   // Pill's window, not the target
    #expect(owner(CGPoint(x: 550, y: 550), 15) == me)     // Pill's test window as the target
    #expect(owner(CGPoint(x: 250, y: 20), 15) == nil)     // …but the pill still isn't
    #expect(owner(CGPoint(x: 5000, y: 5000), nil) == nil)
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
