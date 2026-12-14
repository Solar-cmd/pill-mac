import Foundation
import Testing
@testable import Pill

@Test func stepAndTimeLimits() {
    var w = Watchdog()
    for i in 0..<30 { _ = w.record(tool: "observe", argsKey: "\(i)", mutating: false, isError: false, changedAnything: nil, image: false) }
    #expect(w.check(tool: "click")?.contains("30 steps") == true)
    #expect(w.check(tool: "finish") == nil)
    let old = Watchdog(started: Date().addingTimeInterval(-241))
    #expect(old.check(tool: "observe")?.contains("time limit") == true)
    #expect(Watchdog().check(tool: "observe") == nil)
}

@Test func imageLimit() {
    var w = Watchdog()
    var why: String?
    for _ in 0..<16 { why = w.record(tool: "observe", argsKey: "", mutating: false, isError: false, changedAnything: nil, image: true) }
    #expect(why?.contains("image limit") == true)
}

@Test func consecutiveFailures() {
    var w = Watchdog()
    #expect(w.record(tool: "click", argsKey: "a", mutating: true, isError: true, changedAnything: nil, image: false) == nil)
    #expect(w.record(tool: "click", argsKey: "b", mutating: true, isError: true, changedAnything: nil, image: false) == nil)
    #expect(w.record(tool: "click", argsKey: "c", mutating: true, isError: true, changedAnything: nil, image: false)?.contains("3 actions in a row failed") == true)
    var ok = Watchdog()
    _ = ok.record(tool: "click", argsKey: "a", mutating: true, isError: true, changedAnything: nil, image: false)
    _ = ok.record(tool: "click", argsKey: "b", mutating: true, isError: true, changedAnything: nil, image: false)
    #expect(ok.record(tool: "observe", argsKey: "", mutating: false, isError: false, changedAnything: nil, image: false) == nil)   // success resets
    #expect(ok.record(tool: "click", argsKey: "c", mutating: true, isError: true, changedAnything: nil, image: false) == nil)
}

@Test func sameActionThreeTimes() {
    var w = Watchdog()
    #expect(w.record(tool: "click", argsKey: "e1", mutating: true, isError: false, changedAnything: false, image: false) == nil)
    #expect(w.record(tool: "click", argsKey: "e1", mutating: true, isError: false, changedAnything: false, image: false) == nil)
    #expect(w.record(tool: "click", argsKey: "e1", mutating: true, isError: false, changedAnything: false, image: false)?.contains("same action") == true)
}

/// Clicking "Next" again and again is fine while each click changes the screen.
@Test func repeatingAnActionThatChangesThingsIsNotALoop() {
    var w = Watchdog()
    for _ in 0..<20 {
        #expect(w.record(tool: "click", argsKey: "next", mutating: true, isError: false, changedAnything: true, image: false) == nil)
    }
    // Once it stops changing anything, the same click trips after three tries.
    #expect(w.record(tool: "click", argsKey: "next", mutating: true, isError: false, changedAnything: false, image: false) == nil)
    #expect(w.record(tool: "click", argsKey: "next", mutating: true, isError: false, changedAnything: false, image: false) == nil)
    #expect(w.record(tool: "click", argsKey: "next", mutating: true, isError: false, changedAnything: false, image: false)?.contains("same action") == true)
}

@Test func nothingChanging() {
    var w = Watchdog()
    for i in 0..<3 { #expect(w.record(tool: "click", argsKey: "e\(i)", mutating: true, isError: false, changedAnything: false, image: false) == nil) }
    #expect(w.record(tool: "click", argsKey: "e9", mutating: true, isError: false, changedAnything: false, image: false)?.contains("changed nothing") == true)
    var v = Watchdog()
    for i in 0..<3 { _ = v.record(tool: "click", argsKey: "e\(i)", mutating: true, isError: false, changedAnything: false, image: false) }
    #expect(v.record(tool: "type", argsKey: "x", mutating: true, isError: false, changedAnything: nil, image: false) == nil)   // unknown counts as change
}

private func change(_ w: inout Watchdog, _ k: String = "x") {
    _ = w.record(tool: "click", argsKey: k, mutating: true, isError: false, changedAnything: true, image: false)
}

@Test func checkpointExtendsAfterChange() {
    var w = Watchdog.auto()
    change(&w)
    #expect(w.checkpoint() == true)
    #expect(w.maxSteps == 45)
}

@Test func checkpointWithoutChangeDoesNotExtend() {
    var w = Watchdog.auto()
    change(&w)
    #expect(w.checkpoint() == true)
    #expect(w.checkpoint() == false)
    #expect(w.maxSteps == 45)
    var v = Watchdog.auto()
    _ = v.record(tool: "observe", argsKey: "", mutating: false, isError: false, changedAnything: nil, image: false)
    #expect(v.checkpoint() == false)
}

@Test func extensionStopsAtCeiling() {
    var w = Watchdog.auto()
    for i in 0..<40 { change(&w, "\(i)"); _ = w.checkpoint() }
    #expect(w.maxSteps == 300)
}

@Test func autoTimeCeiling() {
    #expect(Watchdog.auto(started: Date().addingTimeInterval(-1801)).check(tool: "observe")?.contains("time limit") == true)
    #expect(Watchdog.auto(started: Date().addingTimeInterval(-1000)).check(tool: "observe") == nil)
}

@Test func checkpointIgnoredWhenNotAuto() {
    var w = Watchdog()
    change(&w)
    #expect(w.checkpoint() == false)
    #expect(w.maxSteps == 30)
}

@Test func typingReportsChangedLikeClick() {
    let r = ToolRouter.typedResult("hi", method: "keys", before: "", after: "hi")
    #expect((r["changed"] as? [String: Any])?["any"] as? Bool == true)
    let same = ToolRouter.typedResult("", method: "keys", before: "x", after: "x")
    #expect((same["changed"] as? [String: Any])?["any"] as? Bool == false)
    // Unreadable field: no claim either way.
    #expect(ToolRouter.typedResult("hi", method: "keys", before: nil, after: nil)["changed"] == nil)
    // The router reads it the way it reads click's.
    let text = ToolResult.json(r).text
    let any = ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any])
        .flatMap { $0["changed"] as? [String: Any] }?["any"] as? Bool
    #expect(any == true)
}

/// Auto mode grows the budget by itself while actions keep changing things, up to the ceiling.
@Test func autoBudgetGrowsWithProgressWithoutCheckpoints() {
    var w = Watchdog.auto()
    for i in 0..<120 {
        #expect(w.check(tool: "key") == nil, "stopped at step \(i)")
        #expect(w.record(tool: "key", argsKey: "q\(i)", mutating: true, isError: false, changedAnything: true, image: false) == nil)
    }
    // Without progress it still stops at the budget it has.
    var idle = Watchdog.auto()
    var stoppedAt = -1
    for i in 0..<60 {
        if idle.check(tool: "observe") != nil { stoppedAt = i; break }
        _ = idle.record(tool: "observe", argsKey: "", mutating: false, isError: false, changedAnything: nil, image: false)
    }
    #expect(stoppedAt == 30)
    // The fixed (ask) budget never grows.
    var fixed = Watchdog()
    for i in 0..<30 { _ = fixed.record(tool: "key", argsKey: "q\(i)", mutating: true, isError: false, changedAnything: true, image: false) }
    #expect(fixed.check(tool: "key") != nil)
}

@Test func keyLabelsForTheCursor() {
    #expect(ToolRouter.keyLabel("return") == "⏎ Return")
    #expect(ToolRouter.keyLabel("3") == "3")
    #expect(ToolRouter.keyLabel("cmd+shift+s") == "⌘⇧S")
    #expect(ToolRouter.keyLabel("cmd+return") == "⌘⏎")
    #expect(ToolRouter.keyLabel("down") == "↓")
    #expect(ToolRouter.keyLabel("f5") == "F5")
}
