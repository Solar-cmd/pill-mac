import AppKit
import ApplicationServices

/// Each task works in one window of its app, not the whole app: the user may have other windows
/// of the same app open (Gmail and Discord in the same browser), and those stay theirs. The task's
/// window is pinned when it starts (the app's focused window then); Claude follows a window only
/// when its own action opened it, or when it picks one with the app tool. These are the pure rules,
/// generic over the window type so they're tested without Accessibility.
enum TaskWindow {
    /// The window to work in now: the pinned one while it's open. Once it has closed (`lost`),
    /// the app's focused window, which the caller then pins and reports.
    static func resolve<W>(pinned: W?, pinnedAlive: Bool, focused: W?) -> (window: W?, lost: Bool) {
        guard let pinned else { return (focused, false) }
        return pinnedAlive ? (pinned, false) : (focused, true)
    }

    /// After one of Claude's actions: the window to follow, if any. Only a window that wasn't
    /// there before the action (`before`) and is now the app's focused one, and only if the user
    /// did nothing meanwhile: a window the user opened or focused is never followed.
    /// A popup (`isPopup`: a panel, sheet or dialog) isn't followed: it counts as part of the task's
    /// window instead (`popupCounts`).
    static func follow<W>(before: [W], focusedAfter: W?, current: W?, userActed: Bool, same: (W, W) -> Bool,
                          isPopup: (W) -> Bool = { _ in false }) -> W? {
        guard !userActed, let f = focusedAfter, !isPopup(f) else { return nil }
        if let current, same(f, current) { return nil }
        if before.contains(where: { same($0, f) }) { return nil }
        return f
    }

    /// Whether keys posted to the app's process land in the task's window: it's the app's
    /// focused (key) window, or, if the app names none, its main one. An app that names neither
    /// counts only when it has one window at most.
    static func keysReach<W>(task: W, focused: W?, main: W?, windowCount: Int, same: (W, W) -> Bool) -> Bool {
        if let k = focused ?? main { return same(k, task) }
        return windowCount <= 1
    }

    /// A window that isn't a standard one: a floating panel (a browser's command bar), a dialog, a
    /// sheet or a popover. Standard windows, and windows that don't say what they are, aren't.
    static func isPopup(role: String?, subrole: String?) -> Bool {
        if ["AXSheet", "AXPopover", "AXDrawer"].contains(role ?? "") { return true }
        guard role == "AXWindow", let subrole, !subrole.isEmpty else { return false }
        return subrole != "AXStandardWindow"
    }

    /// Whether the app's focused window is a popup over the task's window, so it counts as part of
    /// Claude's window (keys go to it, `type` uses its focused field, observe lists it first, and
    /// the user's input into it pauses the task). Only when it's a popup (`isPopup`) and not the
    /// task's window itself, it wasn't there when the task started in the app, it overlaps the
    /// task's window, and the task's window is still the app's main window (so it opened over
    /// Claude's window, not over one of the user's). A standard window never counts.
    static func popupCounts(role: String?, subrole: String?, isTask: Bool, existedAtStart: Bool,
                            mainIsTask: Bool?, overlapsTask: Bool) -> Bool {
        guard !isTask, isPopup(role: role, subrole: subrole), !existedAtStart, overlapsTask else { return false }
        return mainIsTask == true
    }

    /// After a borrowed step: the window of the target app to put back in front. Only when the
    /// user was in that same app (`previousApp`), in a window other than the task's.
    static func toRestore<W>(previousApp: pid_t?, target: pid_t, previousWindow: W?, task: W?, same: (W, W) -> Bool) -> W? {
        guard previousApp == target, let p = previousWindow else { return nil }
        if let task, same(p, task) { return nil }
        return p
    }

    /// The window the app tool asks for by title: an exact match (any case) first, then the first
    /// title that contains it.
    static func pick(_ titles: [String], matching wanted: String) -> Int? {
        let w = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return nil }
        if let i = titles.firstIndex(where: { $0.compare(w, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) { return i }
        return titles.firstIndex { $0.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// Which CGWindowID an Accessibility window is: the app's normal (layer 0) window with the same
    /// frame, preferring one whose title matches when the list has titles; front-most first.
    /// `anyLayer`: floating panels too (a popup's window).
    static func windowID(frame: CGRect, title: String?, pid: pid_t, in list: [[String: Any]], anyLayer: Bool = false) -> Int? {
        var first: Int?
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  anyLayer || (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0 == 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b),
                  abs(r.minX - frame.minX) <= 1, abs(r.minY - frame.minY) <= 1,
                  abs(r.width - frame.width) <= 1, abs(r.height - frame.height) <= 1,
                  let number = (w[kCGWindowNumber as String] as? NSNumber)?.intValue else { continue }
            let name = w[kCGWindowName as String] as? String
            if let title, let name, !name.isEmpty, name == title { return number }
            if first == nil { first = number }
        }
        return first
    }

    /// The opening context for a task: which window it works in, and the app's guide if it has
    /// one (`AppGuides`).
    static func context(app: String, title: String?, bundleID: String? = nil) -> String {
        let shown = title.flatMap { $0.isEmpty ? nil : "“\($0)”" } ?? "its front window (untitled)"
        let window = "Your window: \(app) — \(shown). The user may be using other windows of \(app) meanwhile; "
            + "work only in this window (or one your own action opens), never in theirs."
        return AppGuides.guide(for: bundleID).map { "\(window)\n\nNotes for \(app):\n\($0)" } ?? window
    }
}

// MARK: The task's window, live

extension Perception {
    /// The app's focused window, else its main one, else its first.
    static func frontWindow(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let v = attr(app, name), CFGetTypeID(v) == AXUIElementGetTypeID() { return (v as! AXUIElement) }
        }
        return (attr(app, kAXWindowsAttribute) as? [AXUIElement])?.first
    }

    /// One window attribute of the app (focused or main), if it names one.
    static func appWindow(_ pid: pid_t, _ name: String) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let v = attr(app, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func windows(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        return (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    /// False once the window has closed. An app too busy to answer counts as open: the task
    /// never moves to another window just because its app is slow.
    static func isAlive(_ w: AXUIElement) -> Bool {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(w, kAXRoleAttribute as CFString, &v) != .invalidUIElement
    }

    static func same(_ a: AXUIElement, _ b: AXUIElement) -> Bool { CFEqual(a, b) }

    static func title(of w: AXUIElement) -> String? { attr(w, kAXTitleAttribute) as? String }

    /// The window an element is in.
    static func window(containing el: AXUIElement) -> AXUIElement? {
        guard let v = attr(el, kAXWindowAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// The window's CGWindowID (`TaskWindow.windowID`), for telling which window input lands in.
    static func windowID(of w: AXUIElement, pid: pid_t, anyLayer: Bool = false) -> Int? {
        guard let i = info(w) else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return TaskWindow.windowID(frame: i.frame, title: i.title, pid: pid, in: list, anyLayer: anyLayer)
    }
}

/// A popup over the task's window that counts as Claude's (`TaskWindow.popupCounts`).
struct TaskPopup {
    let element: AXUIElement
    /// Its CGWindowID, for telling a click into it.
    let windowNumber: Int?
    let pid: pid_t
}

extension Perception.Snapshot {
    /// This window's snapshot with a popup's elements first (`popup`'s window and frame kept apart).
    func withPopup(_ popup: Perception.Snapshot) -> Perception.Snapshot {
        Perception.Snapshot(appName: appName, bundleID: bundleID, pid: pid, windowTitle: windowTitle, windowFrame: windowFrame,
                            elements: popup.elements + elements, truncated: truncated || popup.truncated,
                            popup: .init(title: popup.windowTitle, frame: popup.windowFrame, count: popup.elements.count))
    }
}

extension AgentTarget {
    /// This app with `w` as the task's window.
    func pinned(to w: AXUIElement?) -> AgentTarget {
        var t = self
        t.window = w
        t.windowID = w.flatMap { Perception.windowID(of: $0, pid: pid) }
        return t
    }
}

extension ToolRouter {
    /// Pins the task's window: the app's focused window, now. Called when the task starts, and
    /// before a tool if that hasn't happened yet. Targets picked by title (the self-tests' window)
    /// stay as they are. Off the main thread (Accessibility).
    @discardableResult
    func pinWindow() -> AgentTarget? {
        guard let t = currentTarget() else { return nil }
        noteStartWindows(t.pid)
        guard t.window == nil, t.windowTitle == nil, let w = Perception.frontWindow(of: t.pid) else { return t }
        let pinned = t.pinned(to: w)
        return lock.withLock {
            if let current = _retarget, current.window != nil { return current }   // pinned meanwhile
            _retarget = pinned
            return pinned
        }
    }

    /// Before each tool: if the task's window has closed, carry on in the app's focused window and
    /// return a note saying so (once). Nil when nothing changed.
    func keepWindow() -> String? {
        guard let t = currentTarget(), t.windowTitle == nil else { return nil }
        guard let w = t.window else { pinWindow(); return nil }
        let (now, lost) = TaskWindow.resolve(pinned: w, pinnedAlive: Perception.isAlive(w), focused: Perception.frontWindow(of: t.pid))
        guard lost else { return nil }
        setTarget(t.pinned(to: now))
        let app = t.app?.localizedName ?? "the app"
        guard let now else { return "the window you were working in has closed, and \(app) has no other window" }
        let title = Perception.title(of: now) ?? ""
        return "the window you were working in has closed, so you're now in \(app)'s front window" + (title.isEmpty ? "" : " “\(title)”")
    }

    /// The task's app windows before an action, for `followNewWindow` (nil: nothing pinned to follow from).
    func windowsBeforeAction() -> [AXUIElement]? {
        guard let t = currentTarget(), t.windowTitle == nil, t.window != nil else { return nil }
        return Perception.windows(of: t.pid)
    }

    /// After one of Claude's actions: if it opened a new window of the app, now the focused one,
    /// work there from now on and return a note saying so.
    func followNewWindow(before: [AXUIElement], since: Date) -> String? {
        guard let t = currentTarget(), t.windowTitle == nil else { return nil }
        let userActed = lastRealInput().map { $0 > since } ?? false
        guard let w = TaskWindow.follow(before: before, focusedAfter: Perception.appWindow(t.pid, kAXFocusedWindowAttribute),
                                        current: t.window, userActed: userActed, same: Perception.same,
                                        isPopup: { TaskWindow.isPopup(role: Perception.attr($0, kAXRoleAttribute) as? String,
                                                                      subrole: Perception.attr($0, kAXSubroleAttribute) as? String) }) else { return nil }
        setTarget(t.pinned(to: w))
        let title = Perception.title(of: w) ?? ""
        return "your action opened a new window" + (title.isEmpty ? "" : " “\(title)”") + "; you're working in it now (observe to see it)"
    }

    /// Whether keys posted to the task's app reach its window (`TaskWindow.keysReach`). For Pill's
    /// own test windows, AppKit's key window. Only a pinned window is checked: a target picked by
    /// title (the self-tests' window) or with no window found works as it always did.
    func keysReach(_ t: AgentTarget) -> Bool {
        guard t.window != nil, let task = try? Perception.window(of: t) else { return true }
        // A popup over the task's window (its command bar, a dialog) is the app's key window: keys land there.
        if popup(in: t) != nil { return true }
        if t.pid == getpid() {
            let title = t.windowTitle ?? Perception.title(of: task)
            return DispatchQueue.main.sync { (NSApp.keyWindow ?? NSApp.mainWindow)?.title == title }
        }
        return TaskWindow.keysReach(task: task, focused: Perception.appWindow(t.pid, kAXFocusedWindowAttribute),
                                    main: Perception.appWindow(t.pid, kAXMainWindowAttribute),
                                    windowCount: Perception.windows(of: t.pid).count, same: Perception.same)
    }

    /// The app's focused element, but only if it's in the task's window: never one in another of
    /// the app's windows (the user's).
    func focusedElement(in t: AgentTarget) -> AXUIElement? {
        let app = AXUIElementCreateApplication(t.pid)
        guard let v = Perception.attr(app, kAXFocusedUIElementAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        let el = v as! AXUIElement
        guard let task = try? Perception.window(of: t), let w = Perception.window(containing: el) else { return el }
        if Perception.same(w, task) { return el }
        // Or in a popup over it (`popup(in:)`).
        if let p = popup(in: t), Perception.same(w, p) { return el }
        return nil
    }

    /// The task's window as the model sees it, for telling what an action changed: with a popup
    /// over it (`popup(in:)`), the popup's elements first.
    func lookSnapshot(_ t: AgentTarget) -> Perception.Snapshot? {
        guard let window = try? Perception.snapshot(t, maxElements: 300) else { return nil }
        guard let p = popup(in: t), let pop = try? Perception.snapshot(AgentTarget(pid: t.pid, window: p), maxElements: 100) else { return window }
        return window.withPopup(pop)
    }

    /// After an action: the window, settled, with a popup over it if there is one now.
    func settledLook(_ t: AgentTarget, watching acted: AXUIElement? = nil) -> Perception.Snapshot? {
        let s = Self.settled(t, watching: acted)
        return popup(in: t) == nil ? s : lookSnapshot(t)
    }

    /// The app's windows when the task started working in it (recorded the first time it's asked).
    @discardableResult
    func noteStartWindows(_ pid: pid_t) -> [AXUIElement] {
        if let known = lock.withLock({ _startWindows[pid] }) { return known }
        let now = Perception.windows(of: pid)
        return lock.withLock {
            if let known = _startWindows[pid] { return known }
            _startWindows[pid] = now
            return now
        }
    }

    /// The app's focused window if it's a popup over the task's window that Claude may treat as
    /// part of it (`TaskWindow.popupCounts`); nil otherwise. Remembers it for `currentPopup`.
    func popup(in t: AgentTarget) -> AXUIElement? {
        let found = findPopup(t)
        lock.withLock {
            if let found {
                if _popup.map({ !CFEqual($0.element, found) }) ?? true {
                    _popup = TaskPopup(element: found, windowNumber: Perception.windowID(of: found, pid: t.pid, anyLayer: true), pid: t.pid)
                }
            } else {
                _popup = nil
            }
        }
        return found
    }

    /// The popup last found over the task's window, for the pause rules (main thread safe).
    var currentPopup: TaskPopup? { lock.withLock { _popup } }

    private func findPopup(_ t: AgentTarget) -> AXUIElement? {
        guard let focused = Perception.appWindow(t.pid, kAXFocusedWindowAttribute),
              let task = try? Perception.window(of: t) else { return nil }
        if Perception.same(focused, task) { return nil }
        let role = Perception.attr(focused, kAXRoleAttribute) as? String
        let subrole = Perception.attr(focused, kAXSubroleAttribute) as? String
        guard TaskWindow.isPopup(role: role, subrole: subrole) else { return nil }
        let existed = noteStartWindows(t.pid).contains { Perception.same($0, focused) }
        let main = Perception.appWindow(t.pid, kAXMainWindowAttribute).map { Perception.same($0, task) }
        let overlaps = { () -> Bool in
            guard let a = Perception.info(focused)?.frame, let b = Perception.info(task)?.frame else { return false }
            return a.intersects(b)
        }()
        guard TaskWindow.popupCounts(role: role, subrole: subrole, isTask: false, existedAtStart: existed,
                                     mainIsTask: main, overlapsTask: overlaps) else { return nil }
        return focused
    }

    func setTarget(_ t: AgentTarget) {
        lock.withLock { _retarget = t }
    }

    /// The test window's title for a target in Pill itself (by title, or its pinned window's).
    static func ownWindowTitle(_ t: AgentTarget) -> String {
        t.windowTitle ?? t.window.flatMap(Perception.title(of:)) ?? AgentTestWindow.title
    }

    /// Whether a pointer press at `p` lands in the task's window: the topmost window there is the
    /// app's, and the task's own window when that's known; never another of the app's normal
    /// windows (which may be the user's). Its pop-ups (menus, lists: not normal windows) count.
    /// A popup over the task's window (`popup`, its CGWindowID) counts as the task's window.
    static func lands(at p: CGPoint, in t: AgentTarget, popup: Int? = nil) -> Bool {
        guard let hit = windowHit(at: p), hit.pid == t.pid else { return false }
        guard let id = t.windowID else { return true }
        return hit.number == id || hit.layer != 0 || (popup != nil && hit.number == popup)
    }

    /// The CGWindowID of the popup over the task's window, if one counts now.
    func popupNumber(_ t: AgentTarget) -> Int? {
        popup(in: t) != nil ? currentPopup?.windowNumber : nil
    }
}
