import Testing
@testable import Pill

private let te = "com.apple.TextEdit"

private func req(_ kind: Policy.Kind, app: String = te, name: String = "TextEdit", window: String = "Untitled",
                 role: String = "AXButton", label: String = "OK", secure: Bool = false,
                 text: String? = nil, combo: String? = nil) -> Policy.Request {
    Policy.Request(kind: kind, bundleID: app, appName: name, windowTitle: window,
                   element: .init(role: role, subrole: "", label: label, isSecure: secure), text: text, combo: combo)
}

private func ctx(_ mode: Policy.Mode = .work, approved: Set<String> = [te], secure: Bool = false,
                 locked: Bool = false, rules: Set<String> = [], auto: Bool = false) -> Policy.Context {
    .init(mode: mode, approvedApps: approved, secureInput: secure, screenLocked: locked, rules: rules, auto: auto)
}

private func isAsk(_ d: Policy.Decision, risk: Policy.Risk? = nil, alwaysable: Bool? = nil) -> Bool {
    guard case .ask(_, let r, let a) = d else { return false }
    return (risk == nil || r == risk) && (alwaysable == nil || a == alwaysable)
}
private func isDeny(_ d: Policy.Decision) -> Bool { if case .deny = d { true } else { false } }

@Test func pointModeNeverActs() {
    for k: Policy.Kind in [.click, .type, .key, .scroll, .appQuit] {
        #expect(isDeny(Policy.evaluate(req(k), ctx(.point))))
    }
}

@Test func safeClickInApprovedAppIsSilent() {
    #expect(Policy.evaluate(req(.click, label: "Bold"), ctx()) == .allow)
    #expect(Policy.evaluate(req(.type, role: "AXTextArea", label: "", text: "hello"), ctx()) == .allow)
    #expect(Policy.evaluate(req(.key, combo: "cmd+b"), ctx()) == .allow)
}

@Test func firstActionInANewAppAsksAndCanBeAlwaysAllowed() {
    let r = req(.click, label: "Bold")
    #expect(isAsk(Policy.evaluate(r, ctx(approved: [])), risk: .medium, alwaysable: true))
    #expect(Policy.evaluate(r, ctx(approved: [], rules: [r.appRuleKey])) == .allow)
    #expect(Policy.evaluate(r, ctx(approved: [], rules: [r.ruleKey])) == .allow)
}

@Test func destructiveLabelsAlwaysAskAndCantBeAlwaysAllowed() {
    for label in ["Delete Everything", "Move to Trash", "Empty Trash", "Buy Now", "Place Order", "Sign Out", "Don't Save", "Send", "Pay $20", "Erase"] {
        let r = req(.click, label: label)
        #expect(isAsk(Policy.evaluate(r, ctx()), risk: .high, alwaysable: false), "\(label)")
        #expect(isAsk(Policy.evaluate(r, ctx(rules: [r.ruleKey, r.appRuleKey])), risk: .high), "\(label) rule ignored")
    }
    // Words inside other words, and menu bar titles, are fine.
    for label in ["Display", "Sender info", "Format", "Preset", "Paypal-free"] where label != "Format" {
        #expect(Policy.evaluate(req(.click, label: label), ctx()) == .allow, "\(label)")
    }
    #expect(Policy.evaluate(req(.click, role: "AXMenuBarItem", label: "Format"), ctx()) == .allow)
    #expect(isAsk(Policy.evaluate(req(.click, role: "AXMenuItem", label: "Format Disk…"), ctx()), risk: .high))
}

@Test func secretsAreNeverTyped() {
    #expect(isDeny(Policy.evaluate(req(.type, role: "AXTextField", label: "Password", secure: true, text: "x"), ctx())))
    #expect(isDeny(Policy.evaluate(req(.type, role: "AXTextField", label: "Card number", text: "x"), ctx())))
    #expect(isDeny(Policy.evaluate(req(.type, role: "AXTextField", label: "Name", text: "x"), ctx(secure: true))))
    #expect(isDeny(Policy.evaluate(req(.key, combo: "return"), ctx(secure: true))))
    #expect(isDeny(Policy.evaluate(req(.click, role: "AXTextField", label: "", secure: true), ctx())))
    #expect(isDeny(Policy.evaluate(req(.type, role: "AXTextArea", label: "", text: "4111 1111 1111 1111"), ctx())))
    #expect(Policy.evaluate(req(.type, role: "AXTextArea", label: "", text: "Order 1234 5678 9012 3456"), ctx()) == .allow)
}

@Test func sensitiveAppsAreDeniedEvenIfApproved() {
    for (bundle, _) in Policy.deniedApps {
        #expect(isDeny(Policy.evaluate(req(.click, app: bundle), ctx(approved: [bundle], rules: ["\(bundle)|any|*"]))))
    }
    let settings = "com.apple.systempreferences"
    #expect(isDeny(Policy.evaluate(req(.click, app: settings, window: "Privacy & Security"), ctx(approved: [settings]))))
    #expect(Policy.evaluate(req(.click, app: settings, window: "Appearance", label: "Dark"), ctx(approved: [settings])) == .allow)
}

@Test func forbiddenAndLockedAreDenied() {
    #expect(isDeny(Policy.evaluate(req(.click, label: "I'm not a robot"), ctx())))
    #expect(isDeny(Policy.evaluate(req(.click, label: "Force Quit"), ctx())))
    #expect(isDeny(Policy.evaluate(req(.click), ctx(locked: true))))
}

@Test func pointerClicksAndQuittingAlwaysAsk() {
    let p = req(.pointerClick)
    #expect(isAsk(Policy.evaluate(p, ctx(rules: [p.ruleKey, p.appRuleKey])), risk: .high, alwaysable: false))
    #expect(isAsk(Policy.evaluate(req(.appQuit), ctx()), risk: .high, alwaysable: false))
    #expect(isAsk(Policy.evaluate(req(.appActivate), ctx()), risk: .medium, alwaysable: true))
    let a = req(.appLaunch)
    #expect(Policy.evaluate(a, ctx(rules: [a.ruleKey])) == .allow)
}

@Test func riskyShortcutsAsk() {
    #expect(isAsk(Policy.evaluate(req(.key, combo: "Command+Q"), ctx()), risk: .high, alwaysable: false))
    let w = req(.key, combo: "cmd+w")
    #expect(isAsk(Policy.evaluate(w, ctx()), risk: .medium, alwaysable: true))
    #expect(Policy.evaluate(w, ctx(rules: [w.ruleKey])) == .allow)
    #expect(isAsk(Policy.evaluate(req(.key, combo: "shift+cmd+delete"), ctx()), risk: .high))
}

@Test func scrollIsHarmlessButNotInDeniedApps() {
    #expect(Policy.evaluate(req(.scroll), ctx(approved: [])) == .allow)
    #expect(isDeny(Policy.evaluate(req(.scroll, app: "com.apple.Terminal"), ctx())))
}

@Test func combosNormalize() {
    #expect(Policy.normalize("Shift+Command+T") == "cmd+shift+t")
    #expect(Policy.normalize("alt+ctrl+backspace") == "ctrl+option+delete")
}

@Test func autoAllowsEveryAsk() {
    let requests = [req(.click, label: "Delete"), req(.pointerClick), req(.appQuit), req(.key, combo: "cmd+q"),
                    req(.appActivate), req(.click, label: "Bold")]
    for r in requests {
        guard case .ask(let reason, let risk, _) = Policy.evaluate(r, ctx(approved: [])) else {
            Issue.record("\(r.kind) should ask when auto is off"); continue
        }
        #expect(Policy.evaluate(r, ctx(approved: [], auto: true)) == .autoAllow(reason: reason, risk: risk), "\(r.kind)")
    }
}

@Test func autoNeverBypassesDeny() {
    #expect(isDeny(Policy.evaluate(req(.type, secure: true, text: "x"), ctx(auto: true))))
    #expect(isDeny(Policy.evaluate(req(.click, app: "com.apple.Terminal", name: "Terminal"), ctx(auto: true))))
    #expect(isDeny(Policy.evaluate(req(.type, role: "AXTextField", label: "Card", text: "4242 4242 4242 4242"), ctx(auto: true))))
    #expect(isDeny(Policy.evaluate(req(.click), ctx(locked: true, auto: true))))
    #expect(isDeny(Policy.evaluate(req(.click), ctx(.point, auto: true))))
}

@Test func autoKeepsPlainAllow() {
    #expect(Policy.evaluate(req(.scroll), ctx(auto: true)) == .allow)
}

@Test func autoAllowCarriesTheAsksRisk() {
    #expect(Policy.evaluate(req(.pointerClick), ctx(auto: true)) == .autoAllow(reason: "this will bring TextEdit forward and move your pointer, then put it back", risk: .high))
    #expect(Policy.evaluate(req(.click, label: "Bold"), ctx(approved: [], auto: true)) == .autoAllow(reason: "first action in TextEdit this task", risk: .medium))
}

@Test func forceQuitIsDeniedInEveryMode() {
    for auto in [false, true] {
        #expect(isDeny(Policy.evaluate(req(.key, combo: "cmd+option+escape"), ctx(auto: auto))), "auto=\(auto)")
        #expect(isDeny(Policy.evaluate(req(.key, combo: "Option+Command+Escape"), ctx(rules: [req(.key, combo: "cmd+option+escape").ruleKey], auto: auto))))
    }
}

@Test func logoutAndLockAskInAskModeAndAreDeniedInAuto() {
    for combo in ["cmd+shift+q", "cmd+option+shift+q", "cmd+ctrl+q"] {
        #expect(isAsk(Policy.evaluate(req(.key, combo: combo), ctx()), risk: .high, alwaysable: false), "\(combo)")
        guard case .deny(let why) = Policy.evaluate(req(.key, combo: combo), ctx(auto: true)) else {
            Issue.record("\(combo) should be denied in auto mode"); continue
        }
        #expect(why == "Pill never logs you out or locks the screen in auto mode")
    }
    #expect(Policy.riskyCombos["cmd+option+shift+q"]?.0 == "logs you out immediately")
}
