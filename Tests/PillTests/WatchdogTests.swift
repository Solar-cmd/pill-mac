import CoreGraphics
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

// MARK: - Typing like a person

private struct SeededRandom {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}

private func backspaces(_ steps: [TypingStep]) -> Int {
    var n = 0
    for case .backspace in steps { n += 1 }
    return n
}

@Test func typingPlanAlwaysEndsWithExactlyTheText() {
    let texts = ["Ada Lovelace", "Milk\nEggs\nBread", "The quick brown fox jumps over the lazy dog. Then it rests!",
                 "email me at someone@example.com or visit https://example.com/path 12345", "   spaced   out  "]
    for seed in 1...200 {
        var rng = SeededRandom(state: UInt64(seed))
        for t in texts {
            let steps = TypingPlan.steps(for: t, speed: .slow, allowTypos: true, random: { rng.next() })
            let typed = TypingPlan.result(of: steps)
            #expect(typed == t, "seed \(seed): \(t)")
        }
    }
}

@Test func typingPlanTypesLetterByLetterWithTyposOnlyInPlainWords() {
    var rng = SeededRandom(state: 7)
    let text = String(repeating: "beautiful wonderful 2024 https://x.io/abc user@mail.com ", count: 40)
    let steps = TypingPlan.steps(for: text, speed: .normal, allowTypos: true, random: { rng.next() })
    var inserts: [String] = []
    for case .insert(let s) in steps { inserts.append(s) }
    #expect(inserts.allSatisfy { $0.count == 1 })                  // letter by letter, not one paste
    #expect(inserts.count >= text.count)
    #expect(backspaces(steps) > 0)                                 // some typos, fixed
    #expect(steps.count > inserts.count)                           // with pauses between
    // Typos only inside plain words: every corrected insert starts a plain word.
    for (i, s) in steps.enumerated() {
        if case .backspace = s, i >= 2, case .insert(let wrong) = steps[i - 2] {
            let plain = wrong.allSatisfy { $0.isLetter }
            #expect(plain, "typo in \(wrong)")
        }
    }
    var pauses = 0.0
    for case .pause(let p) in steps { pauses += p }
    #expect(pauses < 45)                                           // long text speeds up
    let instant = TypingPlan.steps(for: text, speed: .instant, allowTypos: true, random: { 0.5 })
    #expect(instant == [.insert(text)])
    let fast = TypingPlan.steps(for: text, speed: .fast, allowTypos: true, random: { 0 })
    let noTypos = TypingPlan.steps(for: text, speed: .normal, allowTypos: false, random: { 0 })
    #expect(backspaces(fast) == 0)
    #expect(backspaces(noTypos) == 0)
}

@Test func typingMismatchIsReported() {
    #expect(ToolRouter.mismatch("Jordan Lee", before: "", after: "rJordan Lee") != nil)
    #expect(ToolRouter.mismatch("Jordan Lee", before: "", after: "Jordan Lee") == nil)
    #expect(ToolRouter.mismatch("Lee", before: "Jordan ", after: "Jordan Lee") == nil)        // field wasn't empty: unknown
    #expect(ToolRouter.mismatch("a\nb", before: "", after: "a b") == nil)                    // editors may change new lines
}

@Test func stepsStopWhereTheScreenNeedsALook() {
    #expect(ToolRouter.stopAfter(["menu_items": []]) == "opened a menu")
    #expect(ToolRouter.stopAfter(["changed": ["appeared": ["Sheet:Save"]]]) != nil)
    #expect(ToolRouter.stopAfter(["changed": ["appeared": ["PopUpButton:Country=Canada"]]]) == nil)
    #expect(ToolRouter.stopAfter(["note": "the field now reads “x”, not exactly what you typed; …"]) != nil)
    let spec = ToolRouter.allSpecs.first { $0.name == "steps" }!
    guard case .failure = spec.validate(["steps": [["tool": "app", "action": "quit"]]]) else { Issue.record("app must not be a step"); return }
    guard case .success = spec.validate(["steps": [["tool": "click", "element_id": "e3"]]]) else { Issue.record("click is a step"); return }
}

@Test func agentTasksRunOnTheChosenModelAtLeastSonnet() {
    #expect(ModelRouting.model("sonnet") == "sonnet")
    #expect(ModelRouting.model("opus") == "opus")
    #expect(ModelRouting.model("haiku") == "sonnet")
}

@Test func sideTaskConfigsAreCleanedUpByPid() {
    let names = ["agent-mcp-100.json", "agent-mcp-100-3.json", "agent-mcp-200-1.json", "other.json"]
    let stale = AgentSession.staleConfigs(names) { $0 == 200 }
    #expect(stale == ["agent-mcp-100.json", "agent-mcp-100-3.json"])
}

@Test func codeIsPastedAndProseIsTyped() {
    #expect(TypingPlan.looksLikeCode("function average(xs) {\n  if (xs.length === 0) return 0;\n  return xs.reduce((a, b) => a + b, 0) / xs.length;\n}"))
    #expect(TypingPlan.looksLikeCode("const total = items.map(i => i.price);"))
    #expect(!TypingPlan.looksLikeCode("Milk\nEggs\nBread"))
    #expect(!TypingPlan.looksLikeCode("Team lunch is Friday at 12:30 at Rosa's."))
    #expect(!TypingPlan.looksLikeCode("Hi Dana,\n\nThe invoice number is INV-2291 (paid in full).\n\nThanks"))
    #expect(!TypingPlan.looksLikeCode("Jordan Lee"))
}

@Test func cursorFadesOnlyUnderAnotherAppsWindow() {
    func w(_ pid: Int, _ r: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
        [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
         kCGWindowBounds as String: r.dictionaryRepresentation as! [String: Any]]
    }
    let app: pid_t = 100
    let appWin = w(100, CGRect(x: 0, y: 0, width: 800, height: 600))
    let other = w(200, CGRect(x: 300, y: 200, width: 400, height: 300))
    let p = CGPoint(x: 400, y: 300)
    #expect(!CursorCover.isCovered(p, owner: app, windows: [appWin]))
    #expect(CursorCover.isCovered(p, owner: app, windows: [other, appWin]))               // other app in front
    #expect(!CursorCover.isCovered(p, owner: app, windows: [appWin, other]))              // Claude's app in front
    #expect(!CursorCover.isCovered(CGPoint(x: 50, y: 50), owner: app, windows: [other, appWin]))   // not over it
    #expect(!CursorCover.isCovered(p, owner: app, windows: [w(300, .infinite, layer: 25), appWin]))  // menu bar, overlays
    #expect(!CursorCover.isCovered(p, owner: app, windows: [w(200, CGRect(x: 0, y: 0, width: 900, height: 900), alpha: 0), appWin]))
}
