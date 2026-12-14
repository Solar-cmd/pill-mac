import Foundation

/// Decides, in code, whether an action Claude asks for may run. Claude proposes; Pill disposes:
/// nothing the model says changes these rules. Pure (no AppKit state), so it's unit-tested.
enum Policy {
    enum Mode: String { case point, work }

    enum Kind: String {
        case click, type, key, scroll
        /// A right-click through Accessibility (AXShowMenu): the same tier as `click`.
        case rightClick = "right_click"
        /// A click that has to move the user's pointer: by x,y, a double click, a right-click
        /// Accessibility can't do, a click with modifier keys held, or a press-and-hold.
        case pointerClick = "pointer_click"
        /// Press, move and release with the user's pointer (`drop` is where it lets go).
        case drag
        /// The user's pointer resting over a spot so hover menus and tooltips open.
        case hover
        case appActivate = "app_activate", appLaunch = "app_launch", appQuit = "app_quit", appHide = "app_hide"
    }

    enum Risk: String { case medium, high }

    enum Decision: Equatable {
        case allow
        /// Needs the user. `alwaysable`: the user may allow this kind of action here from now on.
        case ask(reason: String, risk: Risk, alwaysable: Bool)
        case deny(String)
        /// Auto mode skipped a prompt that would have been `.ask(reason:risk:)`. Logged, never shown.
        case autoAllow(reason: String, risk: Risk)
    }

    /// The element an action is aimed at, as Accessibility describes it.
    struct Element: Equatable {
        var role = ""
        var subrole = ""
        var label = ""
        var isSecure = false
    }

    /// Where a drag lets go: the app, window and element under that spot (which may be another
    /// app's, e.g. the Dock).
    struct Drop: Equatable {
        var bundleID = ""
        var appName = ""
        var windowTitle = ""
        var element: Element?
    }

    struct Request {
        var kind: Kind
        var bundleID: String
        var appName: String
        var windowTitle: String = ""
        var element: Element?
        var text: String?
        var combo: String?
        /// A drag's destination.
        var drop: Drop?

        /// What an always-allow rule for this request remembers: app, kind, and target.
        var ruleKey: String { "\(bundleID)|\(kind.rawValue)|\(combo.map(Policy.normalize) ?? element?.label.lowercased() ?? "*")" }
        var appRuleKey: String { "\(bundleID)|any|*" }
    }

    struct Context {
        var mode: Mode = .work
        /// Apps the user has okayed during this task.
        var approvedApps: Set<String> = []
        var secureInput = false
        var screenLocked = false
        /// Saved "always allow" rules (Request.ruleKey / appRuleKey values).
        var rules: Set<String> = []
        /// Auto mode: every `.ask` becomes `.autoAllow`. Deny rules still run first.
        var auto = false
    }

    // MARK: Lists

    /// Never touched, whatever the user approves.
    static let deniedApps: [String: String] = [
        "com.apple.keychainaccess": "Keychain Access",
        "com.apple.Passwords": "Passwords",
        "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password",
        "com.bitwarden.desktop": "Bitwarden", "com.lastpass.LastPass": "LastPass",
        "com.dashlane.dashlanephonefinal": "Dashlane", "in.sinew.Enpass-Desktop": "Enpass",
        "com.apple.DiskUtility": "Disk Utility",
        "com.apple.Terminal": "Terminal", "com.googlecode.iterm2": "iTerm",
        "dev.warp.Warp-Stable": "Warp", "com.mitchellh.ghostty": "Ghostty", "net.kovidgoyal.kitty": "kitty",
        "co.zeit.hyper": "Hyper", "com.github.wez.wezterm": "WezTerm",
        "com.apple.SecurityAgent": "a macOS password prompt",
        "com.apple.UserNotificationCenter": "a macOS system prompt",
        "com.apple.coreservices.uiagent": "a macOS system prompt",
        "com.apple.universalaccessAuthWarn": "a macOS permission prompt",
        "com.apple.accessibility.universalAccessAuthWarn": "a macOS permission prompt",
    ]
    static let settingsBundles: Set<String> = ["com.apple.systempreferences", "com.apple.Settings"]
    static let sensitiveSettings = #"privacy|security|password|touch id|login|users|lock screen|keychain|passkey|apple account|apple id|filevault|firewall"#

    /// Labels that do something hard to undo, or spend money. Ask every time; never always-allowed.
    static let destructiveLabels = #"\b(delete|erase|format|reset|uninstall|empty trash|empty bin|move to trash|move to bin|remove|discard|don.t save|overwrite|replace|buy|purchase|pay|checkout|check out|place order|subscribe|transfer|send money|send|revoke|sign out|log out|allow access|allow)\b"#
    /// Never, approved or not.
    static let forbiddenLabels = #"captcha|i.m not a robot|force quit"#
    /// Fields that take secrets.
    static let secretFields = #"password|passcode|passphrase|\bpin\b|credit card|card number|cvv|cvc|security code|social security|\bssn\b|one-time code|verification code|2fa|otp"#

    /// Shortcuts that close or quit things.
    static let riskyCombos: [String: (String, Risk)] = [
        "cmd+q": ("quits the app", .high),
        "cmd+option+q": ("quits the app", .high),
        "cmd+w": ("closes a window", .medium),
        "cmd+option+w": ("closes every window", .high),
        "cmd+delete": ("moves items to the Trash", .high),
        "cmd+shift+delete": ("empties the Trash", .high),
        "cmd+option+shift+delete": ("empties the Trash", .high),
        "cmd+shift+q": ("logs you out", .high),
        "cmd+option+shift+q": ("logs you out immediately", .high),
        "cmd+ctrl+q": ("locks the screen", .high),
    ]
    /// Labels of places that delete what's dropped on them (a mailbox or folder by that name).
    static let trashLabels = #"^\s*(trash|bin|deleted items|recently deleted)\s*$"#

    /// Never, in any mode (Force Quit).
    static let forbiddenCombos: Set<String> = ["cmd+option+escape"]
    /// Log out / lock: high-risk asks normally, refused outright in auto mode.
    static let sessionCombos: Set<String> = ["cmd+shift+q", "cmd+option+shift+q", "cmd+ctrl+q"]

    // MARK: Evaluate

    static func evaluate(_ r: Request, _ c: Context) -> Decision {
        let d = baseDecision(r, c)
        if c.auto, case .ask(let reason, let risk, _) = d { return .autoAllow(reason: reason, risk: risk) }
        return d
    }

    private static func baseDecision(_ r: Request, _ c: Context) -> Decision {
        if c.mode == .point { return .deny("point mode can only look and point") }
        if c.screenLocked { return .deny("the screen is locked") }
        if let name = deniedApps[r.bundleID] { return .deny("Pill never acts in \(name)") }
        if settingsBundles.contains(r.bundleID), matches(r.windowTitle, sensitiveSettings) {
            return .deny("Pill never changes security or privacy settings")
        }

        let el = r.element
        let label = el?.label ?? ""
        if matches(label, forbiddenLabels) { return .deny("Pill never does that (“\(label)”)") }

        switch r.kind {
        case .type, .key:
            if c.secureInput { return .deny("secure input is on (a password field is active); typing refused") }
            if el?.isSecure == true || matches(label, secretFields) {
                return .deny("that's a password or secret field; Pill never types there")
            }
            if let t = r.text, looksLikeCardNumber(t) { return .deny("that looks like a card number; Pill never types those") }
        default:
            if el?.isSecure == true { return .deny("that's a password field; Pill never acts on it") }
        }

        // Where a drag lets go gets the same checks as where it starts.
        if let drop = r.drop {
            if let name = deniedApps[drop.bundleID] { return .deny("Pill never acts in \(name)") }
            if settingsBundles.contains(drop.bundleID), matches(drop.windowTitle, sensitiveSettings) {
                return .deny("Pill never changes security or privacy settings")
            }
            let dropLabel = drop.element?.label ?? ""
            if matches(dropLabel, forbiddenLabels) { return .deny("Pill never does that (“\(dropLabel)”)") }
            if drop.element?.isSecure == true { return .deny("that's a password field; Pill never drops anything there") }
        }

        // Always ask, every time.
        if r.kind == .drag, let drop = r.drop, isTrash(drop) {
            let what = label.isEmpty ? "this" : "“\(label)”"
            return .ask(reason: "moves \(what) to the Trash, which may be hard to undo", risk: .high, alwaysable: false)
        }
        if r.kind == .drag {
            return .ask(reason: "this will bring \(r.appName) forward and drag with your pointer, then put it back", risk: .high, alwaysable: false)
        }
        if r.kind == .hover {
            return .ask(reason: "this will bring \(r.appName) forward and rest your pointer there for a moment, then put it back", risk: .high, alwaysable: false)
        }
        if r.kind == .pointerClick {
            return .ask(reason: "this will bring \(r.appName) forward and move your pointer, then put it back", risk: .high, alwaysable: false)
        }
        if r.kind == .appQuit { return .ask(reason: "quits \(r.appName)", risk: .high, alwaysable: false) }
        if r.kind == .click || r.kind == .rightClick, isDestructive(el) {
            return .ask(reason: "“\(label)” may be hard to undo", risk: .high, alwaysable: false)
        }
        if r.kind == .key, let combo = r.combo.map(normalize), forbiddenCombos.contains(combo) {
            return .deny("Pill never opens Force Quit")
        }
        if r.kind == .key, c.auto, let combo = r.combo.map(normalize), sessionCombos.contains(combo) {
            return .deny("Pill never logs you out or locks the screen in auto mode")
        }
        if r.kind == .key, let combo = r.combo.map(normalize), let (what, risk) = riskyCombos[combo] {
            if risk == .medium, c.rules.contains(r.ruleKey) { return .allow }
            return .ask(reason: "\(combo) \(what)", risk: risk, alwaysable: risk == .medium)
        }

        // Ask unless the user has okayed it before.
        let mediumAsk: (String) -> Decision = { reason in
            if c.rules.contains(r.ruleKey) { return .allow }
            return .ask(reason: reason, risk: .medium, alwaysable: true)
        }
        switch r.kind {
        case .appActivate: return mediumAsk("brings \(r.appName) to the front")
        case .appLaunch: return mediumAsk("opens \(r.appName)")
        case .appHide: return mediumAsk("hides \(r.appName)")
        default: break
        }
        if r.kind == .scroll { return .allow }     // harmless anywhere that isn't denied
        if !c.approvedApps.contains(r.bundleID) && !c.rules.contains(r.appRuleKey) && !c.rules.contains(r.ruleKey) {
            return .ask(reason: "first action in \(r.appName) this task", risk: .medium, alwaysable: true)
        }
        return .allow
    }

    // MARK: Menu commands

    /// Menu items that quit the app ("Quit TextEdit", "Quit and Keep Windows").
    static let quitItems = #"^\s*quit\b"#

    /// What pressing a menu bar item is, for the policy: a click on an AXMenuItem with that title,
    /// or quitting the app for a "Quit …" item. If the item's own shortcut is one the key tool
    /// treats as risky or never allowed (⌘W, ⌘Q, ⌥⌘⎋), pressing that shortcut is checked as well,
    /// so the menu is never a way round the key rules. `strictest` picks which one decides.
    static func menuRequests(title: String, shortcut: String?, bundleID: String, appName: String,
                             windowTitle: String) -> [Request] {
        let item = Element(role: "AXMenuItem", subrole: "", label: title, isSecure: false)
        let kind: Kind = matches(title, quitItems) ? .appQuit : .click
        var out = [Request(kind: kind, bundleID: bundleID, appName: appName, windowTitle: windowTitle, element: item)]
        if let shortcut {
            let combo = normalize(shortcut)
            if riskyCombos[combo] != nil || forbiddenCombos.contains(combo) {
                out.append(Request(kind: .key, bundleID: bundleID, appName: appName, windowTitle: windowTitle, combo: combo))
            }
        }
        return out
    }

    /// The request whose decision is strictest (deny, then a high-risk ask, then a medium one, then
    /// allow; the first on a tie), so a menu press is held to every rule it falls under.
    static func strictest(_ requests: [Request], _ c: Context) -> Request? {
        func rank(_ d: Decision) -> Int {
            switch d {
            case .deny: 4
            case .ask(_, let risk, _), .autoAllow(_, let risk): risk == .high ? 3 : 2
            case .allow: 0
            }
        }
        var best: (Request, Int)?
        for r in requests {
            let k = rank(evaluate(r, c))
            if best == nil || k > best!.1 { best = (r, k) }
        }
        return best?.0
    }

    /// The Trash: the Dock's Trash, a Finder window showing it, or anything labelled like it.
    static func isTrash(_ d: Drop) -> Bool {
        if d.bundleID == "com.apple.dock", d.element?.subrole == "AXTrashDockItem" { return true }
        if d.bundleID == "com.apple.finder", matches(d.windowTitle, trashLabels) { return true }
        return matches(d.element?.label ?? "", trashLabels)
    }

    /// Destructive by label. Opening a menu ("Format", "Edit") is harmless; its items aren't.
    static func isDestructive(_ el: Element?) -> Bool {
        guard let el, el.role != "AXMenuBarItem" else { return false }
        return matches(el.label, destructiveLabels)
    }

    static func normalize(_ combo: String) -> String {
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        let aliases = ["command": "cmd", "⌘": "cmd", "opt": "option", "alt": "option", "⌥": "option",
                       "control": "ctrl", "⌃": "ctrl", "⇧": "shift", "backspace": "delete"]
        let mapped = parts.map { aliases[$0] ?? $0 }
        let order = ["cmd", "ctrl", "option", "shift"]
        let mods = order.filter { mapped.contains($0) }
        let keys = mapped.filter { !order.contains($0) }
        return (mods + keys).joined(separator: "+")
    }

    static func looksLikeCardNumber(_ text: String) -> Bool {
        let digits = text.filter(\.isNumber)
        let other = text.filter { !$0.isNumber && $0 != " " && $0 != "-" }
        guard other.isEmpty, (13...19).contains(digits.count) else { return false }
        // Luhn check, so a long order number doesn't count.
        var sum = 0
        for (i, ch) in digits.reversed().enumerated() {
            var d = ch.wholeNumberValue ?? 0
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }

    static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
