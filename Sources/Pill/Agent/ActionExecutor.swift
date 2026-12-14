import AppKit
import ApplicationServices
import Carbon.HIToolbox

// The action tools. They run one at a time on the router's mutation queue, so they can wait
// (for an approval, for the screen to settle) without holding up anything else.
extension ToolRouter {
    static let defaultApprovalTimeout: TimeInterval = 25
    static let askTimeout: TimeInterval = 55

    // MARK: Task state

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }

    /// Stop: no further events, approvals or questions.
    func cancel() {
        lock.lock()
        _cancelled = true
        let wake = _wake
        _wake = nil
        lock.unlock()
        wake?()                       // an approval or question that's waiting ends now
    }

    /// Registers how to wake the current wait on Stop; returns false if already stopped.
    private func onStop(_ wake: (() -> Void)?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        _wake = wake
        return !_cancelled
    }

    func nextStep() -> Int { lock.lock(); defer { lock.unlock() }; _step += 1; return _step }

    var approvedApps: Set<String> {
        get { lock.lock(); defer { lock.unlock() }; return _approvedApps }
        set { lock.lock(); _approvedApps = newValue; lock.unlock() }
    }

    /// The app tools act in: the one in front when the task started, or the one `app` switched to.
    func currentTarget() -> AgentTarget? {
        lock.lock(); let r = _retarget; lock.unlock()
        return r ?? target()
    }

    /// Fields a click only focuses.
    static let focusableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    func retarget(_ t: AgentTarget) {
        lock.lock(); _retarget = t; lock.unlock()
        if let cursor { DispatchQueue.main.async { MainActor.assumeIsolated { cursor.ownerPID = t.pid } } }
        Perception.exposeWebContent(t.pid)
        noteStartWindows(t.pid)       // popups already open in the app are never Claude's
    }

    // MARK: Policy gate

    /// Runs the policy, asking the user when it says so. Returns an error to send Claude, or nil to go ahead.
    func gate(_ r: Policy.Request, action: String, note: CallNote) -> ToolError? {
        if isCancelled { return ToolError("the task was stopped") }
        // You took over: hold here until you let go (or give up after 20 s).
        guard waitWhilePaused() else {
            note.decision = "held"
            note.approver = "user-took-over"
            return ToolError("paused: the user took over and is still using the computer; call finish now with what's done so far (they can say /resume)")
        }
        if isCancelled { return ToolError("the task was stopped") }
        note.target = [r.appName, r.element.map { "\($0.role.replacingOccurrences(of: "AX", with: "")) “\($0.label)”" }, r.combo]
            .compactMap { $0 }.joined(separator: " · ")
        let rules = self.rules()
        switch Policy.evaluate(r, policyContext(rules: rules)) {
        case .allow:
            note.decision = "allow"
            note.approver = rules.contains(r.ruleKey) || rules.contains(r.appRuleKey) ? "rule" : "policy"
            return nil
        case .autoAllow(let reason, let risk):
            note.decision = "auto"
            note.approver = "auto"
            note.risk = risk.rawValue
            note.extra["auto_reason"] = reason
            approvedApps.insert(r.bundleID)
            return nil
        case .deny(let why):
            note.decision = "deny"
            return ToolError("denied by policy: \(why)")
        case .ask(let reason, let risk, let alwaysable):
            note.decision = "ask"
            note.risk = risk.rawValue
            setCursor(.waiting)
            let answer = waitForApproval(Approval(action: action, appName: r.appName, reason: reason, risk: risk, alwaysable: alwaysable))
            setCursor(.idle)
            switch answer {
            case .allow, .always:
                note.approver = answer == .always ? "user-always" : "user"
                approvedApps.insert(r.bundleID)
                if answer == .always, alwaysable {
                    AllowRules.add(reason.hasPrefix("first action") ? r.appRuleKey : r.ruleKey)
                }
                return nil
            case .deny:
                note.approver = "user"
                return ToolError("denied by user (\(reason)); don't retry this, choose another way or finish")
            case .timeout:
                note.approver = "timeout"
                return ToolError("the user didn't answer within \(Int(approvalTimeout)) s, so it was denied")
            case .stopped:
                note.approver = "stopped"
                return ToolError("the task was stopped")
            }
        }
    }

    /// What the policy knows about this task right now.
    func policyContext(rules: Set<String>? = nil) -> Policy.Context {
        Policy.Context(mode: mode, approvedApps: approvedApps, secureInput: IsSecureEventInputEnabled(),
                       screenLocked: Self.screenLocked(), rules: rules ?? self.rules(), auto: autoMode)
    }

    /// Whether two reads describe the same element, as far as the policy can tell.
    static func sameFacts(_ a: ElementInfo, _ b: ElementInfo?) -> Bool {
        guard let b else { return false }
        return facts(a) == facts(b)
    }

    private func waitForApproval(_ a: Approval) -> Approval.Answer {
        guard let approve else { return .deny }
        let sem = DispatchSemaphore(value: 0)
        let box = Box<Approval.Answer>(.timeout)
        guard onStop({ if box.setOnce(.stopped) { sem.signal() } }) else { return .stopped }
        defer { _ = onStop(nil) }
        DispatchQueue.main.async {
            approve(a) { answer in
                if box.setOnce(answer) { sem.signal() }
            }
        }
        if sem.wait(timeout: .now() + approvalTimeout) == .timedOut {
            _ = box.setOnce(.timeout)
            DispatchQueue.main.async { self.onPromptExpired?() }
        }
        return isCancelled ? .stopped : box.value
    }

    static func screenLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) == true || (d["CGSSessionScreenIsLocked"] as? Int) == 1
    }

    // MARK: click

    func click(_ args: [String: Any], _ note: CallNote) -> ToolResult {
        let style: ClickStyle
        switch Self.clickStyle(args) {
        case .failure(let e): return .error(e)
        case .success(let s): style = s
        }
        let count = style.count
        // A plain click's approval reads as it always did ("click at …", even for a double click).
        let verb = style.isPlain ? "click" : style.verb
        switch Self.aim(args, wantsRect: false) {
        case .failure(let e): return .error(e)
        case .success(.point(let p)):
            guard let t = currentTarget(), let app = t.app else { return .error(ToolError("no app to click in")) }
            let req = Policy.Request(kind: .pointerClick, bundleID: app.bundleIdentifier ?? "", appName: app.localizedName ?? "the app")
            if let e = gate(req, action: "\(verb) at \(Int(p.x)), \(Int(p.y)) with your pointer", note: note) { return .error(e) }
            return pointerClick(at: p, style: style, target: t, note: note)
        case .success(.element(let id)):
            guard let t = registry.target, let app = t.app else { return .error(ToolError("observe first")) }
            let el: (info: ElementInfo, ref: AXUIElement)
            switch registry.resolve(id) {
            case .failure(let e): return .error(e)
            case .success(let r): el = r
            }
            guard el.info.enabled else { return .error(ToolError("element \(id) is disabled")) }
            let facts = Self.facts(el.info)
            let name = app.localizedName ?? "the app"
            let shown = facts.label.isEmpty ? id : facts.label
            if style.button == .right, style.modifiers.isEmpty {
                return rightClick(id, el, facts: facts, target: t, app: app, note: note)
            }
            if !style.isPlain {
                // Keys held or a long press: only a real pointer can do that. One high-risk ask.
                let pr = Policy.Request(kind: .pointerClick, bundleID: app.bundleIdentifier ?? "", appName: name,
                                        windowTitle: registry.windowTitle, element: facts)
                if let e = gate(pr, action: "\(verb) “\(shown)” with your pointer", note: note) { return .error(e) }
                return pointerClick(at: CGPoint(x: el.info.frame.midX, y: el.info.frame.midY), style: style, target: t, note: note)
            }
            if let c = args["choose"] as? String, !c.isEmpty, !Dropdown.roles.contains(el.info.role) {
                return .error(ToolError("choose is for dropdowns (pop-up and menu buttons); \(id) is \(el.info.role.replacingOccurrences(of: "AX", with: ""))"))
            }
            let req = Policy.Request(kind: .click, bundleID: app.bundleIdentifier ?? "", appName: name,
                                     windowTitle: registry.windowTitle, element: facts)
            if let e = gate(req, action: "click “\(facts.label.isEmpty ? id : facts.label)”", note: note) { return .error(e) }
            let center = CGPoint(x: el.info.frame.midX, y: el.info.frame.midY)
            showAction(at: center)
            if let wanted = (args["choose"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !wanted.isEmpty {
                return choose(id, el, wanted: wanted, target: t, app: app, note: note)
            }

            let canPress = el.info.actions.contains("AXPress") && count == 1
            // The window as it was after a press that did nothing: the pointer click's "before".
            var afterPress: Perception.Snapshot?
            if canPress {
                let before = lookSnapshot(t)
                if isCancelled { return .error(ToolError("the task was stopped")) }
                let err = Perception.perform(el.ref, kAXPressAction)
                afterPress = settledLook(t, watching: el.ref)
                let changed = Self.changes(before, afterPress)
                // Apps often report a failure for a press that worked (Pill's own windows always
                // do), so what the window did decides, not the error code.
                if err == .success || changed["any"] as? Bool == true {
                    note.extra["method"] = "AXPress"
                    var out: [String: Any] = ["clicked": id, "method": "AXPress", "changed": changed]
                    // A dropdown's menu opened: its items with IDs, so no observe is needed to pick one.
                    if Dropdown.roles.contains(el.info.role), let menu = openedMenu(by: el.ref, target: t, look: afterPress) {
                        out["menu_items"] = menu
                        out["note"] = "the menu is open: click one of these IDs (other IDs were renewed). Next time, click the dropdown with choose to pick in one step"
                    }
                    return .json(out)
                }
            }
            // A text field can't be pressed, but a single click on one only puts the caret in it:
            // focus it through Accessibility instead of borrowing the pointer.
            if !canPress, count == 1, Self.focusableRoles.contains(el.info.role),
               AXUIElementSetAttributeValue(el.ref, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
                note.extra["method"] = "AXFocused"
                return .json(["clicked": id, "method": "AXFocused (the caret is in it; type to fill it)"])
            }
            // Accessibility can't do it: a real click, which moves the pointer, so ask first.
            let pr = Policy.Request(kind: .pointerClick, bundleID: req.bundleID, appName: name, windowTitle: req.windowTitle, element: facts)
            let asked = Date()
            if let e = gate(pr, action: "click “\(facts.label.isEmpty ? id : facts.label)” with your pointer", note: note) {
                return .error(ToolError(canPress ? "pressing \(id) changed nothing, and \(e.message)" : e.message))
            }
            // Reuse it only if the policy answered at once: while an approval waits, the window can change.
            let fresh = Date().timeIntervalSince(asked) < 0.25 ? afterPress : nil
            return pointerClick(at: center, style: style, target: t, note: note, before: fresh)
        case .success(.rect): return .error(ToolError("give element_id, or x and y"))
        }
    }

    /// A real click, which needs the screen: borrows it (`borrowScreen`: waits for the user to be
    /// idle, brings the app forward, gives the front back after), clicks with tagged events, and
    /// puts the pointer back where it was. Only after the policy gate. `before` is a snapshot
    /// just taken (by a press that did nothing); without one it takes its own. `style` adds the
    /// right button, held keys (as the events' flags) or a long press; a plain style clicks
    /// exactly as before.
    func pointerClick(at p: CGPoint, style: ClickStyle, target t: AgentTarget, note: CallNote,
                      before known: Perception.Snapshot? = nil) -> ToolResult {
        guard t.app != nil else { return .error(ToolError("the app is no longer running")) }
        note.extra["method"] = "pointer"
        let count = style.count
        let before = known ?? lookSnapshot(t)
        var menuOpen = false
        return borrowScreen(t, note: note, keepFront: { menuOpen }) { interrupted in
            if isCancelled { return .error(ToolError("the task was stopped")) }
            // Only ever click the task's window: if another window covers that spot (another app's,
            // or another of this app's, which may be the user's), don't.
            guard Self.lands(at: p, in: t, popup: popupNumber(t)) else {
                return .error(ToolError("another window covers that spot, so Pill didn't click; observe again"))
            }
            if let label = style.label { showLabeled(label, at: p) } else { showAction(at: p) }
            if interrupted() { return .error(isCancelled ? ToolError("the task was stopped") : Self.interrupted("the click")) }
            let home = CGEvent(source: nil)?.location ?? p
            let src = CGEventSource(stateID: .privateState)
            let right = style.button == .right
            let flags = style.flags
            func post(_ type: CGEventType, _ at: CGPoint, clicks: Int = 1) {
                guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: at, mouseButton: right ? .right : .left) else { return }
                e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
                if !flags.isEmpty { e.flags = flags }
                PillEvent.tagged(e).post(tap: .cghidEventTap)
            }
            post(.mouseMoved, p)
            Thread.sleep(forTimeInterval: 0.03)
            var clicked = 0
            var held = 0
            for n in 1...count {
                if interrupted() { break }      // the user or Stop: no further clicks
                post(right ? .rightMouseDown : .leftMouseDown, p, clicks: n)
                if style.holdMs > 0 {
                    // Hold, but let go at once if the user moves or Stop: the release always comes.
                    // A few ms over, so the app measures at least hold_ms despite event jitter.
                    let start = Date()
                    let until = Double(style.holdMs + 15) / 1000
                    while Date().timeIntervalSince(start) < until, !interrupted() {
                        Thread.sleep(forTimeInterval: min(0.02, max(0.001, until - Date().timeIntervalSince(start))))
                    }
                    held = Int(Date().timeIntervalSince(start) * 1000)
                }
                post(right ? .rightMouseUp : .leftMouseUp, p, clicks: n)
                clicked += 1
                Thread.sleep(forTimeInterval: 0.04)
            }
            post(.mouseMoved, home)        // the user's pointer goes back where it was
            Thread.sleep(forTimeInterval: 0.03)
            let now = CGEvent(source: nil)?.location ?? .zero
            let restored = hypot(now.x - home.x, now.y - home.y) < 1.5
            note.extra["pointer_restored"] = restored
            if clicked < count {
                if isCancelled { return .error(ToolError("the task was stopped")) }
                return .error(Self.interrupted(clicked == 0 ? "the click" : "the double click (after \(clicked) of \(count) clicks)"))
            }
            if style.holdMs > 0, held < style.holdMs {
                if isCancelled { return .error(ToolError("the task was stopped")) }
                return .error(Self.interrupted("the press and hold (released after \(held) of \(style.holdMs) ms)"))
            }
            var out: [String: Any] = ["clicked": [Int(p.x), Int(p.y)], "method": "pointer", "pointer_restored": restored]
            if right {
                // A context menu: list its items (with IDs to click) and leave it open.
                let items = waitForMenu(pid: t.pid, near: nil, at: p)
                if !items.isEmpty { menuOpen = true; out["menu"] = items; out["note"] = Self.menuNote }
            }
            if !style.isPlain {
                out["button"] = style.button.rawValue
                if !style.modifiers.isEmpty { out["modifiers"] = style.modifiers }
                if style.holdMs > 0 { out["held_ms"] = held }
            }
            out["changed"] = Self.changes(before, settledLook(t))
            return .json(out)
        }
    }

    /// Brings the approved app forward. macOS may decline a plain activate while you're busy
    /// in another app, so it also raises the window through Accessibility. The window raised is
    /// the task's own (not whichever of the app's windows the user was in); `focus` also makes it
    /// the app's main and key window, so keys go there.
    func bringForward(_ t: AgentTarget, focus: Bool = false) {
        guard let app = t.app else { return }
        if t.pid == getpid() {
            // Pill's own test window: AppKit, not Accessibility calls into our own process.
            let title = Self.ownWindowTitle(t)
            DispatchQueue.main.sync { NSApp.activate() }
            if focus {
                // Keys need Pill really in front, and macOS may decline a plain activate while you're
                // busy elsewhere: then through Accessibility, as for other apps (on the main thread:
                // in-process calls are answered on the calling thread).
                let deadline = Date().addingTimeInterval(0.3)
                while NSWorkspace.shared.frontmostApplication?.processIdentifier != t.pid && Date() < deadline { Thread.sleep(forTimeInterval: 0.03) }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != t.pid {
                    DispatchQueue.main.sync {
                        _ = AXUIElementSetAttributeValue(AXUIElementCreateApplication(t.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                    }
                }
            }
            DispatchQueue.main.sync {
                guard let w = NSApp.windows.first(where: { $0.title == title }) else { return }
                if focus { w.makeKeyAndOrderFront(nil) } else { w.orderFrontRegardless() }
            }
            Thread.sleep(forTimeInterval: 0.15)
            return
        }
        DispatchQueue.main.sync { _ = app.activate() }
        let isFront = { NSWorkspace.shared.frontmostApplication?.processIdentifier == t.pid }
        var deadline = Date().addingTimeInterval(0.4)
        while !isFront() && Date() < deadline { Thread.sleep(forTimeInterval: 0.03) }
        if let win = try? Perception.window(of: t) {
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            if focus {
                AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementSetAttributeValue(win, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            }
        }
        if !isFront() {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(t.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            deadline = Date().addingTimeInterval(0.4)
            while !isFront() && Date() < deadline { Thread.sleep(forTimeInterval: 0.03) }
        }
        Thread.sleep(forTimeInterval: 0.08)
    }

    /// The app whose window is frontmost at a global top-left point, skipping Pill's own
    /// click-through overlays (Claude's cursor, the pill).
    static func windowOwner(at p: CGPoint) -> pid_t? { windowHit(at: p)?.pid }

    /// The window frontmost at a global top-left point, as `windowOwner` finds it.
    static func windowHit(at p: CGPoint) -> RealInputMonitor.Hit? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let b = w[kCGWindowBounds as String], let r = CGRect(dictionaryRepresentation: b as! CFDictionary),
                  r.contains(p) else { continue }
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            if alpha < 0.05 || (pid == getpid() && layer > 0) { continue }
            return RealInputMonitor.Hit(pid: pid, number: (w[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0, layer: layer)
        }
        return nil
    }

    // MARK: type

    func type(_ args: [String: Any], _ note: CallNote) -> ToolResult {
        let text = (args["text"] as? String ?? "").replacingOccurrences(of: "\\n", with: "\n")
        guard !text.isEmpty else { return .error(ToolError("nothing to type")) }
        guard let t = currentTarget(), let app = t.app else { return .error(ToolError("no app to type in")) }
        var field: AXUIElement
        var info: ElementInfo?
        if let id = args["element_id"] as? String {
            switch registry.resolve(id) {
            case .failure(let e): return .error(e)
            case .success(let r): field = r.ref; info = r.info
            }
        } else {
            // What has focus counts only in the task's window, never in another of the app's.
            guard let f = focusedElement(in: t) else {
                return .error(ToolError("nothing has focus in your window of \(app.localizedName ?? "the app"); give element_id or click a field first"))
            }
            field = f
            info = Perception.info(field)
        }
        let facts = info.map(Self.facts) ?? Policy.Element()
        note.extra["text_chars"] = text.count
        let req = Policy.Request(kind: .type, bundleID: app.bundleIdentifier ?? "", appName: app.localizedName ?? "the app",
                                 windowTitle: registry.windowTitle, element: facts, text: text)
        let shown = text.count > 24 ? String(text.prefix(24)) + "…" : text
        if let e = gate(req, action: "type “\(shown)”", note: note) { return .error(e) }
        if let f = info?.frame { showAction(at: CGPoint(x: f.midX, y: f.midY), pulse: false) }
        setCursor(.typing)
        defer { setCursor(.idle) }
        // Pill's own test window answers these on the main thread (see onMain).
        let own = t.pid == getpid()
        // A slider or stepper: typing a number sets its value in one step (no arrow keys).
        if let role = info?.role, role == "AXSlider" || role == "AXIncrementor" {
            guard let wanted = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")) else {
                return .error(ToolError("this is a \(role == "AXSlider" ? "slider" : "stepper"); type a number to set it"))
            }
            let ok = Self.onMain(own) { AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, wanted as CFNumber) == .success }
            guard ok else { return .error(ToolError("this control won't take a typed value; use key with right/left after clicking it")) }
            Thread.sleep(forTimeInterval: 0.05)
            let now = Self.onMain(own) { Perception.attr(field, kAXValueAttribute) }
            return .json(["set": wanted, "value": (now as? NSNumber)?.doubleValue ?? wanted])
        }
        if info?.focused == false {
            Self.onMain(own) { _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
        }

        let before = Self.onMain(own) { Perception.attr(field, kAXValueAttribute) as? String }
        let (canInsert, canSelect) = Self.onMain(own) { () -> (Bool, Bool) in
            var a: DarwinBoolean = false, b: DarwinBoolean = false
            AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &a)
            AXUIElementIsAttributeSettable(field, kAXSelectedTextRangeAttribute as CFString, &b)
            return (a.boolValue, b.boolValue)
        }
        // A word at a time with pauses, and now and then a typo fixed with backspace. Typos only
        // where they can be fixed: by selecting back through Accessibility, or with real keys.
        let speed: CursorSpeed = cursor.map { c in DispatchQueue.main.sync { MainActor.assumeIsolated { c.speed } } } ?? .normal
        // Code goes in at once, like a paste (without touching the clipboard); prose is typed.
        let paste = canInsert && ((args["paste"] as? Bool) ?? TypingPlan.looksLikeCode(text))
        if paste { note.extra["pasted"] = true }
        let plan = paste ? [.insert(text)] : TypingPlan.steps(for: text, speed: speed, allowTypos: canSelect || !canInsert,
                                                             random: { Double.random(in: 0..<1) })
        let typos = plan.filter { if case .backspace = $0 { true } else { false } }.count
        if typos > 0 { note.extra["typos_fixed"] = typos }
        let stopped = ToolResult.error(ToolError("the task was stopped partway through typing"))

        // replace: select everything first, so the text takes the field's whole content.
        if (args["replace"] as? Bool) == true, canInsert {
            let length = (Perception.attr(field, kAXValueAttribute) as? String)?.utf16.count ?? 0
            var range = CFRange(location: 0, length: length)
            if let all = AXValueCreate(.cfRange, &range) {
                _ = Self.onMain(own) { AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, all) == .success }
            }
            note.extra["replaced"] = true
        }
        // Accessibility first: the first word tells whether the field takes inserted text.
        var useAX = false
        var done = 0
        if canInsert, !isCancelled, case .insert(let first)? = plan.first {
            let ok = Self.onMain(own) { AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, first as CFString) == .success }
            if ok {
                Thread.sleep(forTimeInterval: 0.05)
                let after = Self.onMain(own) { Perception.attr(field, kAXValueAttribute) as? String }
                useAX = before == nil || after != before
            }
            if useAX { done = 1 }
        }
        if useAX {
            for step in plan.dropFirst(done) {
                if isCancelled { return stopped }
                switch step {
                case .pause(let s): Thread.sleep(forTimeInterval: s)
                case .insert(let chunk):
                    _ = Self.onMain(own) { AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, chunk as CFString) }
                case .backspace(let n):
                    // Real Delete keys only where they reach the task's window.
                    if !Self.onMain(own, { Self.deleteBack(n, in: field) }), keysReach(t) {
                        for _ in 0..<n { postKey(CGKeyCode(kVK_Delete), flags: [], pid: t.pid) }
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
            let after = Self.onMain(own) { Perception.attr(field, kAXValueAttribute) as? String }
            note.extra["method"] = "AXSelectedText"
            return .json(Self.typedResult(text, method: "AXSelectedText", before: before, after: after))
        }

        // Key events straight to the app's process: no focus change, no pointer. They land in the
        // app's key window, so if that isn't the task's, the window is brought forward first.
        if keysReach(t) { return typeKeys(plan, text: text, field: field, before: before, target: t, note: note, interrupted: { false }) }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != t.pid {
            let fr = Policy.Request(kind: .appActivate, bundleID: req.bundleID, appName: req.appName, windowTitle: req.windowTitle)
            if let e = gate(fr, action: "bring \(req.appName) forward to type", note: note) { return .error(e) }
        }
        return borrowScreen(t, note: note, focusWindow: true) { interrupted in
            guard keysReach(t) else {
                return .error(ToolError("your window in \(req.appName) couldn't be brought to the front, so nothing was typed"))
            }
            return typeKeys(plan, text: text, field: field, before: before, target: t, note: note, interrupted: interrupted)
        }
    }

    /// Types `plan` with key events posted to the app (which lands in its key window: the task's).
    /// `interrupted`: stop before the next key (the user, while the screen is borrowed).
    private func typeKeys(_ plan: [TypingStep], text: String, field: AXUIElement, before: String?,
                          target t: AgentTarget, note: CallNote, interrupted: () -> Bool) -> ToolResult {
        let own = t.pid == getpid()
        let stopped = ToolResult.error(ToolError("the task was stopped partway through typing"))
        let src = CGEventSource(stateID: .privateState)
        func send(_ s: String) {
            var chunk: [UInt16] = []
            func flush() {
                guard !chunk.isEmpty else { return }
                for down in [true, false] {
                    guard let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down) else { continue }
                    e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                    PillEvent.tagged(e).postToPid(t.pid)
                }
                chunk = []
                Thread.sleep(forTimeInterval: 0.008)
            }
            for ch in s {
                if ch == "\n" { flush(); postKey(CGKeyCode(kVK_Return), flags: [], pid: t.pid); continue }
                chunk += Array(String(ch).utf16)
                if chunk.count >= 16 { flush() }
            }
            flush()
        }
        for step in plan {
            if isCancelled { return stopped }
            if interrupted() { return .error(Self.interrupted("typing (partway through)")) }
            switch step {
            case .pause(let s): Thread.sleep(forTimeInterval: s)
            case .insert(let chunk): send(chunk)
            case .backspace(let n): for _ in 0..<n { postKey(CGKeyCode(kVK_Delete), flags: [], pid: t.pid) }
            }
        }
        Thread.sleep(forTimeInterval: 0.1)
        note.extra["method"] = "keys"
        let after = Self.onMain(own) { Perception.attr(field, kAXValueAttribute) as? String }
        return .json(Self.typedResult(text, method: "keys", before: before, after: after))
    }

    /// Deletes the `n` characters before the caret through Accessibility: select them, replace
    /// with nothing. False if the field doesn't allow it (then real Delete keys are used).
    static func deleteBack(_ n: Int, in field: AXUIElement) -> Bool {
        guard let v = Perception.attr(field, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return false }
        var range = CFRange()
        guard AXValueGetValue(v as! AXValue, .cfRange, &range), range.location >= n else { return false }
        var back = CFRange(location: range.location - n, length: n)
        guard let nv = AXValueCreate(.cfRange, &back),
              AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, nv) == .success else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, "" as CFString) == .success
    }

    /// Accessibility calls into Pill's own process (`own`) run on the main thread: they're served
    /// in-process, so from the action queue they'd set AppKit state off the main thread, which can
    /// hang or end the process. Like `bringForward`, which uses AppKit for Pill's own windows.
    static func onMain<T>(_ own: Bool, _ body: () -> T) -> T {
        guard own, !Thread.isMainThread else { return body() }
        return DispatchQueue.main.sync(execute: body)
    }

    /// The type tool's result. `changed.any` (same shape as click's) says whether the field's value
    /// differs from before, so typing counts as progress. Left out when the value can't be read at
    /// all, so an unreadable field neither counts as progress nor as "changed nothing".
    /// When a field that was empty doesn't end up holding exactly the text (a stray key, a typo
    /// fix that didn't land), say so, so the model checks and fixes it instead of moving on.
    static func mismatch(_ text: String, before: String?, after: String?) -> String? {
        guard let before, let after, before.isEmpty, !text.contains("\n") else { return nil }
        let want = text.trimmingCharacters(in: .whitespaces)
        guard after.trimmingCharacters(in: .whitespaces) != want else { return nil }
        return "the field now reads “\(after.prefix(80))”, not exactly what you typed; select its text (cmd+a) and type it again if that's wrong"
    }

    static func typedResult(_ text: String, method: String, before: String?, after: String?) -> [String: Any] {
        var out: [String: Any] = ["typed_chars": text.count, "method": method, "value_now": clip(after)]
        if before != nil || after != nil { out["changed"] = ["any": before != after] }
        if let note = mismatch(text, before: before, after: after) { out["note"] = note }
        return out
    }

    // MARK: key

    func key(_ args: [String: Any], _ note: CallNote) -> ToolResult {
        let combo = Policy.normalize(args["combo"] as? String ?? "")
        guard let (code, flags) = Self.parseCombo(combo) else {
            return .error(ToolError("unknown key combo “\(combo)”; use names like return, tab, escape, delete, left, f5, a, 1 with cmd/shift/option/ctrl"))
        }
        guard let t = currentTarget(), let app = t.app else { return .error(ToolError("no app to send keys to")) }
        // The focused element counts only in the task's window, never in another of the app's.
        let focusedEl = focusedElement(in: t)
        let focused = focusedEl.flatMap(Perception.info)
        let req = Policy.Request(kind: .key, bundleID: app.bundleIdentifier ?? "", appName: app.localizedName ?? "the app",
                                 windowTitle: registry.windowTitle, element: focused.map(Self.facts), combo: combo)
        if let e = gate(req, action: "press \(combo)", note: note) { return .error(e) }
        if isCancelled { return .error(ToolError("the task was stopped")) }
        showLabeled(Self.keyLabel(combo), on: focused?.frame ?? (try? Perception.window(of: t)).flatMap { Perception.info($0)?.frame })
        // ⌘A in a text field: select everything through Accessibility, no focus change needed.
        if combo == "cmd+a", let field = focusedEl {
            var settable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(field, kAXSelectedTextRangeAttribute as CFString, &settable)
            if settable.boolValue, let n = (Perception.attr(field, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue {
                var range = CFRange(location: 0, length: n)
                if let v = AXValueCreate(.cfRange, &range),
                   AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, v) == .success {
                    note.extra["method"] = "AXSelectedTextRange"
                    return .json(["pressed": combo, "method": "select all (Accessibility)", "selected_chars": n])
                }
            }
        }
        let before = lookSnapshot(t)

        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
        let plain = flags.intersection(modifiers).isEmpty
        if plain {
            // Plain keys (return, tab, arrows, letters) reach the app's focused field in the
            // background, but only while the task's window is the app's key window: otherwise
            // they'd land in another of its windows, maybe the user's.
            if keysReach(t) {
                postKey(code, flags: flags, pid: t.pid)
                note.extra["method"] = "keys"
                return .json(["pressed": combo, "method": "keys", "changed": Self.changes(before, settledLook(t))])
            }
            // Return or space on a focused button: press it through Accessibility instead.
            if ["return", "enter", "space"].contains(combo), let button = focusedEl, focused?.role == "AXButton",
               focused?.actions.contains("AXPress") == true,
               AXUIElementPerformAction(button, kAXPressAction as CFString) == .success {
                note.extra["method"] = "AXPress"
                return .json(["pressed": combo, "method": "AXPress (focused button)", "changed": Self.changes(before, settledLook(t, watching: button))])
            }
        }
        // Shortcuts with ⌘/⌃/⌥ only reach the app in front, and plain keys only its key window:
        // bringing it forward asks first, then the screen is borrowed (once the user is idle), the
        // task's window raised and focused, and everything given back after.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != t.pid {
            let fr = Policy.Request(kind: .appActivate, bundleID: req.bundleID, appName: req.appName, windowTitle: req.windowTitle)
            if let e = gate(fr, action: "bring \(req.appName) forward to press \(combo)", note: note) { return .error(e) }
        }
        // A popup over the task's window keeps the keys: focusing the window under it would close it.
        let keepPopup = popup(in: t) != nil
        return borrowScreen(t, note: note, focusWindow: !keepPopup) { interrupted in
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == t.pid else {
                return .error(ToolError("\(req.appName) couldn't be brought to the front, so \(combo) wasn't pressed"))
            }
            guard keysReach(t) else {
                return .error(ToolError("your window in \(req.appName) couldn't be brought to the front, so \(combo) wasn't pressed"))
            }
            // Focus may have moved with the window: the policy's checks on what has it still hold.
            if let now = focusedElement(in: t).flatMap(Perception.info), !Self.sameFacts(now, focused) {
                var again = req
                again.element = Self.facts(now)
                if case .deny(let why) = Policy.evaluate(again, policyContext()) {
                    return .error(ToolError("denied by policy: \(why)"))
                }
            }
            if interrupted() {
                return .error(isCancelled ? ToolError("the task was stopped") : Self.interrupted("\(combo) (not pressed)"))
            }
            if plain {
                postKey(code, flags: flags, pid: t.pid)
                note.extra["method"] = "keys-window"
                return .json(["pressed": combo, "method": "keys (your window brought forward)", "changed": Self.changes(before, settledLook(t))])
            }
            let src = CGEventSource(stateID: .privateState)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
                e.flags = flags
                PillEvent.tagged(e).post(tap: .cghidEventTap)
            }
            note.extra["method"] = "keys-front"
            return .json(["pressed": combo, "method": "keys (app in front)", "changed": Self.changes(before, settledLook(t))])
        }
    }

    private func postKey(_ code: CGKeyCode, flags: CGEventFlags, pid: pid_t) {
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            PillEvent.tagged(e).postToPid(pid)
        }
    }

    static let keyCodes: [String: Int] = {
        var m: [String: Int] = [
            "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete,
            "escape": kVK_Escape, "esc": kVK_Escape, "forwarddelete": kVK_ForwardDelete, "home": kVK_Home, "end": kVK_End,
            "pageup": kVK_PageUp, "pagedown": kVK_PageDown, "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "up": kVK_UpArrow, "down": kVK_DownArrow,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
            ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period,
            "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
        ]
        let letters: [Int] = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H,
                              kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P,
                              kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
                              kVK_ANSI_Y, kVK_ANSI_Z]
        for (i, c) in "abcdefghijklmnopqrstuvwxyz".enumerated() { m[String(c)] = letters[i] }
        let digits: [Int] = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for d in 0...9 { m[String(d)] = digits[d] }
        let fkeys: [Int] = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for i in 1...12 { m["f\(i)"] = fkeys[i - 1] }
        return m
    }()

    /// "cmd+shift+t" → key code and flags; nil for anything unknown (never guessed).
    static func parseCombo(_ combo: String) -> (CGKeyCode, CGEventFlags)? {
        let parts = Policy.normalize(combo).split(separator: "+").map(String.init)
        var flags: CGEventFlags = []
        var key: String?
        for p in parts {
            switch p {
            case "cmd": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "option": flags.insert(.maskAlternate)
            case "ctrl": flags.insert(.maskControl)
            default:
                guard key == nil else { return nil }   // one key only
                key = p
            }
        }
        guard let key, let code = keyCodes[key] else { return nil }
        if ["left", "right", "up", "down", "home", "end", "pageup", "pagedown", "forwarddelete"].contains(key) || key.hasPrefix("f") && key.count > 1 {
            flags.insert(.maskSecondaryFn)
        }
        return (CGKeyCode(code), flags)
    }

    // MARK: scroll

    func scroll(_ args: [String: Any], _ note: CallNote) -> ToolResult {
        guard let t = currentTarget(), let app = t.app else { return .error(ToolError("no app to scroll in")) }
        let dir = args["direction"] as? String ?? "down"
        let amount = CGFloat(args["amount"] as? Int ?? 8) * 40
        var start: AXUIElement?
        if let id = args["element_id"] as? String {
            switch registry.resolve(id) {
            case .failure(let e): return .error(e)
            case .success(let r): start = r.ref
            }
        } else if let x = args["x"] as? Int, let y = args["y"] as? Int {
            var hit: AXUIElement?
            if AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(t.pid), Float(x), Float(y), &hit) == .success { start = hit }
            // Only a view in the task's window: that spot may be in another of the app's windows (the user's).
            if t.window != nil, let el = start, let task = try? Perception.window(of: t),
               let w = Perception.window(containing: el), !Perception.same(w, task) {
                return .error(ToolError("that spot is in another of \(app.localizedName ?? "the app")'s windows, not yours; scroll by element_id"))
            }
        }
        guard let area = start.flatMap(Self.scrollArea(around:)) ?? (try? Perception.window(of: t)).flatMap(Self.largestScrollArea) else {
            return .error(ToolError("found nothing to scroll here"))
        }
        let req = Policy.Request(kind: .scroll, bundleID: app.bundleIdentifier ?? "", appName: app.localizedName ?? "the app",
                                 windowTitle: registry.windowTitle)
        if let e = gate(req, action: "scroll", note: note) { return .error(e) }
        let arrows = ["up": "↑", "down": "↓", "left": "←", "right": "→"]
        showLabeled("Scroll \(arrows[dir] ?? dir)", on: Perception.info(area)?.frame)
        let vertical = dir == "up" || dir == "down"
        guard let bar = Perception.attr(area, vertical ? kAXVerticalScrollBarAttribute : kAXHorizontalScrollBarAttribute) else {
            return .json(["scrolled": false, "note": "the view fits; nothing to scroll that way"])
        }
        let barEl = bar as! AXUIElement
        let value = (Perception.attr(barEl, kAXValueAttribute) as? NSNumber)?.doubleValue ?? 0
        let visible: CGSize = Perception.info(area)?.frame.size ?? .zero
        var contents = CGSize.zero
        let inner: [AXUIElement] = (Perception.attr(area, kAXContentsAttribute) as? [AXUIElement])
            ?? (Perception.attr(area, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        for child in inner {
            guard let size = Perception.info(child)?.frame.size else { continue }
            if size.width * size.height > contents.width * contents.height { contents = size }
        }
        let range = vertical ? contents.height - visible.height : contents.width - visible.width
        guard range > 1 else { return .json(["scrolled": false, "note": "the view fits; nothing to scroll that way"]) }
        let sign: Double = (dir == "down" || dir == "right") ? 1 : -1
        let new = min(1, max(0, value + sign * Double(amount / range)))
        AXUIElementSetAttributeValue(barEl, kAXValueAttribute as CFString, NSNumber(value: new))
        Thread.sleep(forTimeInterval: 0.05)
        let now = (Perception.attr(barEl, kAXValueAttribute) as? NSNumber)?.doubleValue ?? value
        return .json(["scrolled": abs(now - value) > 0.0001, "position": (now * 100).rounded() / 100,
                      "at_end": now >= 0.999, "at_start": now <= 0.001])
    }

    private static func scrollArea(around el: AXUIElement) -> AXUIElement? {
        var cur: AXUIElement? = el
        for _ in 0..<12 {
            guard let c = cur else { return nil }
            if Perception.attr(c, kAXRoleAttribute) as? String == "AXScrollArea" { return c }
            cur = Perception.attr(c, kAXParentAttribute).map { $0 as! AXUIElement }
        }
        return nil
    }

    private static func largestScrollArea(in window: AXUIElement) -> AXUIElement? {
        var queue = [window], best: (AXUIElement, CGFloat)?, visited = 0
        while !queue.isEmpty, visited < 600 {
            let e = queue.removeFirst()
            visited += 1
            if Perception.attr(e, kAXRoleAttribute) as? String == "AXScrollArea", let f = Perception.info(e)?.frame {
                let a = f.width * f.height
                if a > (best?.1 ?? 0) { best = (e, a) }
                continue
            }
            queue += (Perception.attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        }
        return best?.0
    }

    // MARK: app

    func app(_ args: [String: Any], _ note: CallNote) -> ToolResult {
        let action = args["action"] as? String ?? ""
        let name = args["name"] as? String
        let bundle = args["bundle_id"] as? String
        let wanted = (args["window"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        if action == "switch" { return switchWindow(wanted, name: name, bundle: bundle, note: note) }
        guard name != nil || bundle != nil else { return .error(ToolError("give name or bundle_id")) }
        let running = NSWorkspace.shared.runningApplications.first {
            (bundle != nil && $0.bundleIdentifier == bundle) || (name != nil && $0.localizedName?.lowercased() == name!.lowercased())
        }
        var url = running?.bundleURL
        if url == nil, let bundle { url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) }
        if url == nil, let name {
            url = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities"]
                .map { URL(fileURLWithPath: $0).appendingPathComponent("\(name).app") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }
        let id = running?.bundleIdentifier ?? url.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? bundle ?? ""
        let display = running?.localizedName ?? url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? name ?? id
        guard running != nil || (action == "launch" && url != nil) else {
            return .error(ToolError(action == "launch" ? "couldn't find an app called \(name ?? bundle ?? "")" : "\(display) isn't running"))
        }
        // A window asked for by title, in a running app: found before asking, so a wrong title costs nothing.
        var chosen: AXUIElement?
        if let wanted, let running, action == "activate" {
            switch Self.findWindow(wanted, pid: running.processIdentifier, appName: display) {
            case .failure(let e): return .error(e)
            case .success(let w): chosen = w
            }
        }
        let kind: Policy.Kind = ["launch": .appLaunch, "activate": .appActivate, "hide": .appHide, "quit": .appQuit][action] ?? .appActivate
        let req = Policy.Request(kind: kind, bundleID: id, appName: display)
        if let e = gate(req, action: "\(action == "activate" ? "bring forward" : action) \(display)", note: note) { return .error(e) }
        if isCancelled { return .error(ToolError("the task was stopped")) }

        switch action {
        case "hide":
            DispatchQueue.main.sync { _ = running?.hide() }
            return .json(["hidden": display])
        case "quit":
            DispatchQueue.main.sync { _ = running?.terminate() }
            return .json(["asked_to_quit": display, "note": "the app may ask to save first; observe to check"])
        default:
            // Bringing an app forward needs the screen: borrowed once the user is idle, and the
            // app they were in goes back in front afterwards; later tools act in this app.
            let previous = DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication?.processIdentifier }
            let before = currentTarget()
            var pid = running?.processIdentifier
            // The window to work in: the one asked for; in the app already being worked in, the
            // task's own window (never whichever one the user is in); else the app's front window.
            let current = currentTarget().flatMap { $0.pid == running?.processIdentifier && $0.window != nil ? $0 : nil }
            let forward = running.map { r in
                chosen.map { AgentTarget(pid: r.processIdentifier).pinned(to: $0) } ?? current ?? AgentTarget(pid: r.processIdentifier)
            }
            let opened = borrowScreen(forward, note: note, actingIn: { pid }) { interrupted in
                if interrupted() {
                    return .error(isCancelled ? ToolError("the task was stopped") : Self.interrupted("\(action) \(display)"))
                }
                if running == nil, let url {
                    let sem = DispatchSemaphore(value: 0)
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: config) { app, _ in
                        pid = app?.processIdentifier
                        sem.signal()
                    }
                    _ = sem.wait(timeout: .now() + 10)
                }
                guard let pid else { return .error(ToolError("\(display) didn't start")) }
                // Wait for a window, then act there from now on.
                let target = AgentTarget(pid: pid)
                let deadline = Date().addingTimeInterval(4)
                while (try? Perception.window(of: target)) == nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
                return .json([:])
            }
            if opened.isError { return opened }
            guard let pid else { return .error(ToolError("\(display) didn't start")) }
            var target = forward ?? AgentTarget(pid: pid)
            if target.window == nil {
                // Just opened, or another app: a window asked for by title, else its front window.
                if let wanted, case .success(let w) = Self.findWindow(wanted, pid: pid, appName: display) {
                    target = AgentTarget(pid: pid).pinned(to: w)
                } else {
                    target = AgentTarget(pid: pid).pinned(to: Perception.frontWindow(of: pid))
                }
            }
            retarget(target)
            approvedApps.insert(id)
            var out: [String: Any] = [action == "launch" ? "launched" : "activated": display, "now_acting_in": display,
                                      "has_window": (try? Perception.window(of: target)) != nil]
            if let w = target.window { out["window"] = Perception.title(of: w) ?? "" }
            if previous != pid {
                out["note"] = "\(display) came forward briefly and the user's app is back in front; later tools act in \(display) in the background"
            }
            // Moving into another app: its guide, if it has one.
            if before?.pid != pid, let guide = AppGuides.guide(for: id) { out["app_guide"] = guide }
            return .json(out)
        }
    }

    /// The app tool's switch: work in another window of the app you're in, by title. Nothing on
    /// screen changes (no screen, no approval): later tools act there in the background.
    private func switchWindow(_ wanted: String?, name: String?, bundle: String?, note: CallNote) -> ToolResult {
        guard let wanted else { return .error(ToolError("give window: the title (or part of it) of the window to switch to")) }
        guard let t = currentTarget(), let app = t.app else { return .error(ToolError("no app to switch windows in")) }
        let display = app.localizedName ?? "the app"
        let otherApp = (name.map { $0.lowercased() != display.lowercased() } ?? false)
            || (bundle.map { $0 != app.bundleIdentifier } ?? false)
        if otherApp {
            return .error(ToolError("switch picks among the windows of \(display), the app you're in; to work in another app, use activate"))
        }
        let w: AXUIElement
        switch Self.findWindow(wanted, pid: t.pid, appName: display) {
        case .failure(let e): return .error(e)
        case .success(let found): w = found
        }
        // Moving into another window may mean one of the user's own: ask, like bringing an app forward.
        let title = Perception.title(of: w) ?? wanted
        let req = Policy.Request(kind: .appActivate, bundleID: app.bundleIdentifier ?? "", appName: display, windowTitle: title)
        if let e = gate(req, action: "work in the \(display) window “\(title.prefix(60))”", note: note) { return .error(e) }
        note.target = display
        setTarget(t.pinned(to: w))
        return .json(["switched_to": Perception.title(of: w) ?? "", "app": display,
                      "note": "later tools act in this window, in the background; observe to see it"])
    }

    /// The app's window whose title is (or contains) `wanted` (`TaskWindow.pick`).
    static func findWindow(_ wanted: String, pid: pid_t, appName: String) -> Result<AXUIElement, ToolError> {
        let windows = Perception.windows(of: pid)
        let titles = windows.map { Perception.title(of: $0) ?? "" }
        guard let i = TaskWindow.pick(titles, matching: wanted) else {
            let listed = titles.filter { !$0.isEmpty }.prefix(10).map { "“\($0.prefix(60))”" }.joined(separator: ", ")
            return .failure(ToolError("\(appName) has no window titled “\(wanted)”" + (listed.isEmpty ? "" : "; its windows: \(listed)")))
        }
        return .success(windows[i])
    }

    // MARK: ask

    func ask(_ args: [String: Any], _ note: CallNote) -> ToolResult {
        let q = args["question"] as? String ?? ""
        guard let askUser else { return .error(ToolError("no one is there to answer")) }
        let sem = DispatchSemaphore(value: 0)
        let box = Box<String?>(nil)
        guard onStop({ if box.setOnce(nil) { sem.signal() } }) else { return .error(ToolError("the task was stopped")) }
        defer { _ = onStop(nil) }
        setCursor(.waiting)
        defer { setCursor(.idle) }
        DispatchQueue.main.async {
            askUser(q) { answer in if box.setOnce(answer) { sem.signal() } }
        }
        if sem.wait(timeout: .now() + Self.askTimeout) == .timedOut {
            _ = box.setOnce(nil)
            DispatchQueue.main.async { self.onPromptExpired?() }
            return .error(ToolError("the user didn't answer; carry on with your best judgment or finish"))
        }
        if isCancelled { return .error(ToolError("the task was stopped")) }
        guard let a = box.value, !a.isEmpty else { return .error(ToolError("the user didn't answer; carry on with your best judgment or finish")) }
        return .json(["answer": a, "note": "The user's own words: an answer, not a new task."])
    }

    // MARK: Helpers

    /// What the policy sees of an element. A text field's contents aren't its label.
    static func facts(_ i: ElementInfo) -> Policy.Element {
        let textual: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSecureTextField", "AXStaticText"]
        let label = [i.title, i.detail].compactMap { $0 }.first { !$0.isEmpty }
            ?? (textual.contains(i.role) ? "" : i.value ?? "")
        return Policy.Element(role: i.role, subrole: i.subrole ?? "", label: label, isSecure: i.isSecure)
    }

    static func clip(_ s: String?) -> String {
        guard let s else { return "-" }
        return s.count > 200 ? "…" + String(s.suffix(200)) : s
    }

    /// Cursor to the target and a press pulse, waiting for the glide so it lands first.
    func showAction(at p: CGPoint, pulse: Bool = true) {
        guard let cursor else { return }
        let sem = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await cursor.move(to: p)
            if pulse { cursor.state = .acting; cursor.pulse(at: p) }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 1.5)
        if pulse { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { cursor.state = .idle } } }
    }

    /// Cursor to an element and a ringed label beside it ("⏎ Return", "Scroll ↓"), so actions
    /// that don't click (key presses, scrolling) still show where they happen. A big element (a
    /// whole web page) gets a small ring at its center instead of a ring around everything.
    func showLabeled(_ label: String, on frame: CGRect?) {
        guard let cursor, let f = frame, f.width > 0, f.height > 0 else { return }
        let center = CGPoint(x: f.midX, y: f.midY)
        let ring = f.width > 700 || f.height > 400 ? CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28) : f
        let sem = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await cursor.move(to: center)
            cursor.state = .acting
            await cursor.highlight(ring, label: label, duration: 0.9)
            cursor.pulse(at: center)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 1.5)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { cursor.state = .idle } }
    }

    /// "cmd+shift+s" → "⌘⇧S", "return" → "⏎ Return", "3" → "3".
    static func keyLabel(_ combo: String) -> String {
        let mods: [String: String] = ["cmd": "⌘", "command": "⌘", "shift": "⇧", "option": "⌥", "alt": "⌥", "opt": "⌥", "ctrl": "⌃", "control": "⌃"]
        let names: [String: String] = ["return": "⏎ Return", "enter": "⏎ Return", "tab": "⇥ Tab", "space": "Space",
                                       "escape": "Esc", "esc": "Esc", "delete": "⌫ Delete", "forwarddelete": "⌦",
                                       "up": "↑", "down": "↓", "left": "←", "right": "→",
                                       "pageup": "Page Up", "pagedown": "Page Down", "home": "Home", "end": "End"]
        let parts = combo.split(separator: "+").map { $0.lowercased() }
        guard let last = parts.last else { return combo }
        let prefix = parts.dropLast().compactMap { mods[$0] }.joined()
        let key = names[last] ?? (last.count == 1 || last.hasPrefix("f") ? last.uppercased() : last.capitalized)
        return prefix.isEmpty ? key : prefix + (key.hasPrefix("⏎ ") || key.hasPrefix("⇥ ") || key.hasPrefix("⌫ ") ? String(key.prefix(1)) : key)
    }

    func setCursor(_ state: CursorState) {
        guard let cursor else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { if cursor.isShown { cursor.state = state } } }
    }
}
