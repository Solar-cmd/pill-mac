import CoreGraphics
import Testing
@testable import Pill

// Drag, right-click, modifier clicks, hover and press-and-hold: argument checks, the policy's
// tiers for each, and the drag path.

private func spec(_ name: String) -> ToolSpec { ToolRouter.allSpecs.first { $0.name == name }! }

private func valid(_ tool: String, _ args: [String: Any]) -> [String: Any]? {
    if case .success(let a) = spec(tool).validate(args) { return a }
    return nil
}

private func style(_ args: [String: Any]) -> Result<ToolRouter.ClickStyle, ToolError> {
    ToolRouter.clickStyle(valid("click", args) ?? [:])
}

// MARK: Arguments

@Test func modifiersAreAListOfKnownKeys() {
    #expect(valid("click", ["element_id": "e1", "modifiers": ["cmd"]])?["modifiers"] as? [String] == ["cmd"])
    #expect(valid("click", ["element_id": "e1", "modifiers": ["shift", "cmd", "option", "ctrl"]]) != nil)
    #expect(valid("click", ["element_id": "e1", "modifiers": []]) != nil)
    #expect(valid("click", ["element_id": "e1", "modifiers": ["command"]]) == nil)   // only the listed names
    #expect(valid("click", ["element_id": "e1", "modifiers": ["cmd", "cmd"]]) == nil)
    #expect(valid("click", ["element_id": "e1", "modifiers": "cmd"]) == nil)         // a list, not a string
    #expect(valid("click", ["element_id": "e1", "modifiers": [1]]) == nil)
    let schema = spec("click").schema["properties"] as? [String: Any]
    let mods = schema?["modifiers"] as? [String: Any]
    #expect(mods?["type"] as? String == "array")
    #expect((mods?["items"] as? [String: Any])?["enum"] as? [String] == ["cmd", "shift", "option", "ctrl"])
    #expect(mods?["uniqueItems"] as? Bool == true)
}

@Test func clickButtonAndHoldRanges() {
    #expect(valid("click", ["element_id": "e1", "button": "right"]) != nil)
    #expect(valid("click", ["element_id": "e1", "button": "middle"]) == nil)
    #expect(valid("click", ["element_id": "e1", "hold_ms": 5000]) != nil)
    #expect(valid("click", ["element_id": "e1", "hold_ms": 5001]) == nil)
    #expect(valid("click", ["element_id": "e1", "hold_ms": -1]) == nil)
}

@Test func plainClickStyleIsUnchanged() {
    guard case .success(let s) = style(["element_id": "e1"]) else { Issue.record("plain click refused"); return }
    #expect(s.isPlain && s.count == 1 && s.label == nil && s.flags.isEmpty && s.verb == "click")
    guard case .success(let d) = style(["x": 1, "y": 2, "count": 2]) else { Issue.record("double click refused"); return }
    #expect(d.isPlain && d.label == nil)          // a plain double click looks as it always did
}

@Test func clickStylesCombineOnlyInWaysThatMakeSense() {
    for bad: [String: Any] in [["element_id": "e1", "button": "right", "count": 2],
                               ["element_id": "e1", "button": "right", "hold_ms": 500],
                               ["element_id": "e1", "hold_ms": 500, "count": 2]] {
        guard case .failure = style(bad) else { Issue.record("\(bad) should be refused"); continue }
    }
    guard case .success(let r) = style(["element_id": "e1", "button": "right"]),
          case .success(let m) = style(["element_id": "e1", "modifiers": ["cmd", "shift"]]),
          case .success(let h) = style(["element_id": "e1", "hold_ms": 800]),
          case .success(let mr) = style(["element_id": "e1", "button": "right", "modifiers": ["ctrl"]]),
          case .success(let md) = style(["element_id": "e1", "count": 2, "modifiers": ["option"]]) else {
        Issue.record("a valid style was refused"); return
    }
    #expect(!r.isPlain && r.label == "Right-click" && r.verb == "right-click")
    #expect(m.label == "⇧⌘ Click" && m.verb == "⇧⌘-click" && m.flags == [.maskCommand, .maskShift])
    #expect(m.modifiers == ["shift", "cmd"])      // macOS menu order
    #expect(h.label == "Hold" && h.verb == "press and hold" && h.holdMs == 800)
    #expect(mr.label == "⌃ Right-click" && mr.flags == .maskControl)
    #expect(md.label == "⌥ Double-click" && md.verb == "⌥-double-click")
}

@Test func dragEndsAreAnElementOrAPoint() {
    func ends(_ a: [String: Any]) -> Result<(from: ToolRouter.Aim, to: ToolRouter.Aim), ToolError> {
        ToolRouter.dragEnds(a)
    }
    guard case .success(let ee) = ends(["from_element_id": "e1", "to_element_id": "e2"]) else { Issue.record("ids"); return }
    #expect(ee.from == .element("e1") && ee.to == .element("e2"))
    guard case .success(let ep) = ends(["from_element_id": "e1", "to_x": 10, "to_y": 20]) else { Issue.record("mixed"); return }
    #expect(ep.to == .point(CGPoint(x: 10, y: 20)))
    guard case .success(let pp) = ends(["from_x": 1, "from_y": 2, "to_x": 3, "to_y": 4]) else { Issue.record("points"); return }
    #expect(pp.from == .point(CGPoint(x: 1, y: 2)))
    let bad: [([String: Any], String)] = [
        (["to_element_id": "e2"], "give from_element_id, or both from_x and from_y"),
        (["from_element_id": "e1"], "give to_element_id, or both to_x and to_y"),
        (["from_element_id": "e1", "from_x": 1, "from_y": 2, "to_element_id": "e2"], "give from_element_id or from_x and from_y, not both"),
        (["from_x": 1, "to_element_id": "e2"], "give from_element_id, or both from_x and from_y"),
        (["from_element_id": "e1", "to_element_id": "e1"], "from and to are the same; give two different places"),
        (["from_x": 5, "from_y": 5, "to_x": 5, "to_y": 5], "from and to are the same; give two different places"),
    ]
    for (args, message) in bad {
        guard case .failure(let e) = ends(args) else { Issue.record("\(args) should be refused"); continue }
        #expect(e.message == message, "\(args)")
    }
}

@Test func dragAndHoverRanges() {
    let base: [String: Any] = ["from_element_id": "e1", "to_element_id": "e2"]
    #expect(valid("drag", base.merging(["hold_ms": 2000, "duration_ms": 5000, "modifiers": ["option"]]) { $1 }) != nil)
    #expect(valid("drag", base.merging(["hold_ms": 2001]) { $1 }) == nil)
    #expect(valid("drag", base.merging(["duration_ms": 99]) { $1 }) == nil)
    #expect(valid("drag", base.merging(["duration_ms": 5001]) { $1 }) == nil)
    #expect(valid("drag", base.merging(["element_id": "e1"]) { $1 }) == nil)      // unknown argument
    #expect(valid("hover", ["element_id": "e1", "ms": 3000]) != nil)
    #expect(valid("hover", ["element_id": "e1", "ms": 3001]) == nil)
    #expect(valid("hover", ["element_id": "e1", "ms": 99]) == nil)
    // Hover aims like move: an element or x and y, not both, not neither.
    #expect(ToolRouter.aim(["x": 1], wantsRect: false) == .failure(ToolError("give element_id, or both x and y")))
    #expect(ToolRouter.aim(["element_id": "e1", "x": 1, "y": 2], wantsRect: false) == .failure(ToolError("give element_id or coordinates, not both")))
}

@Test func workToolsIncludeTheMouseActions() {
    #expect(ToolRouter.workTools.isSuperset(of: ["drag", "hover"]))
    #expect(!ToolRouter.pointTools.contains("drag") && !ToolRouter.pointTools.contains("hover"))
    #expect(spec("drag").mutates && spec("hover").mutates)
}

// MARK: Drag path

@Test func dragPathEndsExactlyAtTheDropAndMovesSteadilyForward() {
    let a = CGPoint(x: 100, y: 100), b = CGPoint(x: 400, y: 260)
    let path = ToolRouter.dragPath(from: a, to: b)
    #expect(path.last == b)
    #expect(path.first != a)
    #expect(path.count == 34)                          // about one step per 10 points
    let total = hypot(b.x - a.x, b.y - a.y)
    var last: CGFloat = 0
    for p in path {
        let d = hypot(p.x - a.x, p.y - a.y)
        #expect(d > last, "steps only go forward")
        // Along the straight line between the two ends.
        #expect(abs((p.x - a.x) * (b.y - a.y) - (p.y - a.y) * (b.x - a.x)) / total < 0.01)
        last = d
    }
    // Eased: the first and last steps are shorter than the middle ones.
    let steps = zip([a] + path, path).map { hypot($1.x - $0.x, $1.y - $0.y) }
    #expect(steps.first! < steps[steps.count / 2] && steps.last! < steps[steps.count / 2])
}

@Test func dragPathStepCountIsBounded() {
    #expect(ToolRouter.dragPath(from: .zero, to: CGPoint(x: 3, y: 0)).count == 8)
    #expect(ToolRouter.dragPath(from: .zero, to: CGPoint(x: 5000, y: 0)).count == 60)
    #expect(ToolRouter.dragPath(from: .zero, to: CGPoint(x: 3, y: 0)).last == CGPoint(x: 3, y: 0))
}

// MARK: Policy

private let te = "com.apple.TextEdit"

private func req(_ kind: Policy.Kind, app: String = te, label: String = "report.pdf", role: String = "AXButton",
                 drop: Policy.Drop? = nil) -> Policy.Request {
    Policy.Request(kind: kind, bundleID: app, appName: "TextEdit", windowTitle: "Untitled",
                   element: .init(role: role, subrole: "", label: label, isSecure: false), drop: drop)
}

private func ctx(approved: Set<String> = [te], rules: Set<String> = [], auto: Bool = false, mode: Policy.Mode = .work) -> Policy.Context {
    .init(mode: mode, approvedApps: approved, secureInput: false, screenLocked: false, rules: rules, auto: auto)
}

private func ask(_ d: Policy.Decision) -> (reason: String, risk: Policy.Risk, alwaysable: Bool)? {
    if case .ask(let r, let risk, let a) = d { return (r, risk, a) }
    return nil
}

private func denied(_ d: Policy.Decision) -> String? { if case .deny(let w) = d { w } else { nil } }

private let folder = Policy.Drop(bundleID: te, appName: "TextEdit", windowTitle: "Untitled",
                                 element: .init(role: "AXButton", subrole: "", label: "Archive"))

@Test func dragAndHoverAlwaysAskLikePointerClicks() {
    for kind: Policy.Kind in [.drag, .hover, .pointerClick] {
        let r = req(kind, drop: kind == .drag ? folder : nil)
        // Approved app, saved rules: still asks, high risk, every time, never "always".
        guard let a = ask(Policy.evaluate(r, ctx(rules: [r.ruleKey, r.appRuleKey]))) else { Issue.record("\(kind) should ask"); continue }
        #expect(a.risk == .high && !a.alwaysable, "\(kind)")
        #expect(denied(Policy.evaluate(r, ctx(mode: .point))) != nil, "\(kind) in point mode")
        // Auto mode lets them run, with the same reason and risk logged.
        #expect(Policy.evaluate(r, ctx(auto: true)) == .autoAllow(reason: a.reason, risk: .high), "\(kind)")
    }
    #expect(ask(Policy.evaluate(req(.drag, drop: folder), ctx()))?.reason == "this will bring TextEdit forward and drag with your pointer, then put it back")
    #expect(ask(Policy.evaluate(req(.hover), ctx()))?.reason == "this will bring TextEdit forward and rest your pointer there for a moment, then put it back")
}

@Test func rightClickThroughAccessibilityIsTieredLikeAClick() {
    let r = req(.rightClick, label: "Inbox")
    #expect(Policy.evaluate(r, ctx()) == .allow)
    let first = ask(Policy.evaluate(r, ctx(approved: [])))
    #expect(first?.risk == .medium && first?.alwaysable == true && first?.reason == "first action in TextEdit this task")
    #expect(Policy.evaluate(r, ctx(approved: [], rules: [r.appRuleKey])) == .allow)
    // Its own always-allow rule: one for clicking “Inbox” doesn't cover right-clicking it.
    #expect(r.ruleKey != req(.click, label: "Inbox").ruleKey)
    #expect(ask(Policy.evaluate(r, ctx(approved: [], rules: [req(.click, label: "Inbox").ruleKey]))) != nil)
    let d = ask(Policy.evaluate(req(.rightClick, label: "Delete"), ctx()))
    #expect(d?.risk == .high && d?.alwaysable == false)
    #expect(denied(Policy.evaluate(req(.rightClick, app: "com.apple.keychainaccess"), ctx())) != nil)
    #expect(denied(Policy.evaluate(req(.rightClick, label: "Force Quit"), ctx())) != nil)
}

@Test func draggingToTheTrashAsksWithAClearReason() {
    let dockTrash = Policy.Drop(bundleID: "com.apple.dock", appName: "Dock", windowTitle: "",
                                element: .init(role: "AXDockItem", subrole: "AXTrashDockItem", label: "Trash"))
    let finderTrash = Policy.Drop(bundleID: "com.apple.finder", appName: "Finder", windowTitle: "Trash",
                                  element: .init(role: "AXGroup", subrole: "", label: ""))
    let mailbox = Policy.Drop(bundleID: "com.apple.mail", appName: "Mail", windowTitle: "Inbox",
                              element: .init(role: "AXRow", subrole: "", label: "Deleted Items"))
    let binSidebar = Policy.Drop(bundleID: "com.apple.finder", appName: "Finder", windowTitle: "Documents",
                                 element: .init(role: "AXRow", subrole: "", label: "Bin"))
    for drop in [dockTrash, finderTrash, mailbox, binSidebar] {
        #expect(Policy.isTrash(drop), "\(drop)")
        let r = req(.drag, drop: drop)
        guard let a = ask(Policy.evaluate(r, ctx(rules: [r.ruleKey, r.appRuleKey]))) else { Issue.record("\(drop) should ask"); continue }
        #expect(a.reason == "moves “report.pdf” to the Trash, which may be hard to undo" && a.risk == .high && !a.alwaysable)
        #expect(Policy.evaluate(r, ctx(auto: true)) == .autoAllow(reason: a.reason, risk: .high))
    }
    // Not the Trash: a folder, a Dock app, a Finder window or label that only mentions it.
    let notTrash = [
        folder,
        Policy.Drop(bundleID: "com.apple.dock", appName: "Dock", element: .init(role: "AXDockItem", subrole: "AXApplicationDockItem", label: "Notes")),
        Policy.Drop(bundleID: "com.apple.finder", appName: "Finder", windowTitle: "Trash notes", element: .init(label: "Trash notes")),
    ]
    for drop in notTrash { #expect(!Policy.isTrash(drop), "\(drop)") }
    #expect(ask(Policy.evaluate(req(.drag, label: "", drop: dockTrash), ctx()))?.reason == "moves this to the Trash, which may be hard to undo")
}

@Test func dropTargetsGetTheNeverAllowedChecks() {
    let keychain = Policy.Drop(bundleID: "com.apple.keychainaccess", appName: "Keychain Access", element: .init(label: "login"))
    let terminal = Policy.Drop(bundleID: "com.apple.Terminal", appName: "Terminal")
    let password = Policy.Drop(bundleID: te, appName: "TextEdit", element: .init(role: "AXTextField", subrole: "AXSecureTextField", label: "", isSecure: true))
    let forceQuit = Policy.Drop(bundleID: te, appName: "TextEdit", element: .init(role: "AXButton", label: "Force Quit"))
    let privacy = Policy.Drop(bundleID: "com.apple.systempreferences", appName: "System Settings", windowTitle: "Privacy & Security")
    for auto in [false, true] {
        #expect(denied(Policy.evaluate(req(.drag, drop: keychain), ctx(auto: auto))) == "Pill never acts in Keychain Access")
        #expect(denied(Policy.evaluate(req(.drag, drop: terminal), ctx(auto: auto))) == "Pill never acts in Terminal")
        #expect(denied(Policy.evaluate(req(.drag, drop: password), ctx(auto: auto))) == "that's a password field; Pill never drops anything there")
        #expect(denied(Policy.evaluate(req(.drag, drop: forceQuit), ctx(auto: auto))) != nil)
        #expect(denied(Policy.evaluate(req(.drag, drop: privacy), ctx(auto: auto))) == "Pill never changes security or privacy settings")
        // The start of a drag is checked as before: a denied app is denied.
        #expect(denied(Policy.evaluate(req(.drag, app: "com.1password.1password", drop: folder), ctx(auto: auto))) != nil)
    }
    // The lists themselves are as they were.
    #expect(Policy.deniedApps.count == 21)
    #expect(Policy.forbiddenLabels == #"captcha|i.m not a robot|force quit"#)
}
