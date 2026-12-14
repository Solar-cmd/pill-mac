import AppKit

/// Waiting for a turn at the screen. Most steps run in the background (Accessibility, keys
/// posted to the app's process), so the user can keep working elsewhere. A few need the screen:
/// pointer clicks, ⌘/⌃/⌥ shortcuts, bringing an app forward. Those wait until the user has
/// left the mouse and keyboard alone for a moment. Pure, with the clock and input injected.
enum ScreenWait {
    /// How long the user must have been idle (no real input anywhere) before Pill borrows the screen.
    static let idleNeeded: TimeInterval = 3
    /// Give up after this long: the user is busy.
    static let limit: TimeInterval = 120
    /// How often it looks again: short, so Stop ends a wait at once.
    static let slice: TimeInterval = 0.05

    enum Step: Equatable { case wait, go, giveUp, stopped }

    /// What to do now. Stop wins, then an idle user, then the time limit.
    static func step(now: Date, started: Date, lastInput: Date?, cancelled: Bool,
                     idleNeeded: TimeInterval = idleNeeded, limit: TimeInterval = limit) -> Step {
        if cancelled { return .stopped }
        if lastInput.map({ now.timeIntervalSince($0) >= idleNeeded }) ?? true { return .go }
        if now.timeIntervalSince(started) >= limit { return .giveUp }
        return .wait
    }

    /// Waits in `slice`s until `step` says go, give up or stop. `waiting(true)` is called once if
    /// it has to wait at all, and `waiting(false)` when that wait ends.
    static func wait(idleNeeded: TimeInterval = idleNeeded, limit: TimeInterval = limit,
                     now: () -> Date = Date.init, lastInput: () -> Date?, cancelled: () -> Bool,
                     sleep: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:),
                     waiting: (Bool) -> Void = { _ in }) -> Step {
        let started = now()
        var shown = false
        defer { if shown { waiting(false) } }
        while true {
            let s = step(now: now(), started: started, lastInput: lastInput(), cancelled: cancelled(),
                         idleNeeded: idleNeeded, limit: limit)
            guard s == .wait else { return s }
            if !shown { shown = true; waiting(true) }
            sleep(slice)
        }
    }
}

extension ToolRouter {
    /// Runs a step that needs the screen: waits for the user to be idle (`ScreenWait`), notes the
    /// app in front, brings the target forward (raising the task's window; `focusWindow` also makes
    /// it the app's key window, for keys), runs `body`, and gives the front back to that app if it
    /// wasn't the target. If it was, but the user was in another of its windows, that window goes
    /// back in front. `body` gets `interrupted`: true once the user does anything (or
    /// Stop), so it stops before its next event. Called after the policy gate.
    /// `t` nil: nothing to bring forward (the step opens an app itself); `actingIn` then names
    /// the app the step ended up in, so the front is given back only if it was another one.
    /// `keepFront` (asked after `body`): leave the target in front, e.g. while a context menu it
    /// opened is showing (giving the front back would close it).
    func borrowScreen(_ t: AgentTarget?, note: CallNote, focusWindow: Bool = false, actingIn: () -> pid_t? = { nil },
                      keepFront: () -> Bool = { false }, _ body: (_ interrupted: () -> Bool) -> ToolResult) -> ToolResult {
        guard screenAllowed else {
            return .error(ToolError("this run can't use the real pointer or bring windows forward; use an element_id way instead (click, type, choose), or finish"))
        }
        let waitStarted = Date()
        let outcome = ScreenWait.wait(idleNeeded: screenIdleNeeded, limit: screenWaitLimit,
                                      lastInput: lastRealInput, cancelled: { self.isCancelled },
                                      waiting: { on in DispatchQueue.main.async { self.onScreenWait?(on) } })
        let waited = Date().timeIntervalSince(waitStarted)
        if waited >= 0.1 { note.extra["waited_for_screen_ms"] = Int(waited * 1000) }
        switch outcome {
        case .stopped: return .error(ToolError("the task was stopped"))
        case .giveUp:
            return .error(ToolError("the user has been busy at the computer for \(Int(screenWaitLimit.rounded(.up))) s, so this step (which needs the screen) wasn't done; use an element_id way instead, or finish"))
        case .go, .wait: break
        }
        // One task at a time has the screen: tasks running side by side take turns here.
        ScreenTurn.lock.lock()
        defer { ScreenTurn.lock.unlock() }
        let previous = DispatchQueue.main.sync { NSWorkspace.shared.frontmostApplication }
        // The user's window in the target app, if they're in that app (put back in front after).
        let userWindow = t.flatMap { t in
            previous?.processIdentifier == t.pid ? userFrontWindow(t) : nil
        }
        let borrowed = Date()
        note.extra["borrowed_screen"] = true
        if let t { bringForward(t, focus: focusWindow) }
        let interrupted = { [self] in
            isCancelled || (lastRealInput().map { $0 > borrowed } ?? false)
        }
        let result = body(interrupted)
        if keepFront() {
            note.extra["front_kept"] = true
        } else if let previous, previous.processIdentifier != (t?.pid ?? actingIn()), !previous.isTerminated {
            giveFrontBack(to: previous)
        } else if let t, let userWindow {
            giveWindowBack(userWindow, in: t)
            note.extra["window_given_back"] = true
        }
        return result
    }

    /// One of the app's windows, by Accessibility element or, in Pill itself, by title.
    enum AppWindow {
        case ax(AXUIElement)
        case own(String)
    }

    /// The app's focused window when it isn't the task's own (`TaskWindow.toRestore`): the window
    /// the user is in.
    private func userFrontWindow(_ t: AgentTarget) -> AppWindow? {
        if t.pid == getpid() {
            let task = Self.ownWindowTitle(t)
            let key = DispatchQueue.main.sync { (NSApp.keyWindow ?? NSApp.mainWindow)?.title }
            return TaskWindow.toRestore(previousApp: t.pid, target: t.pid, previousWindow: key, task: task, same: ==).map { .own($0) }
        }
        let task = try? Perception.window(of: t)
        return TaskWindow.toRestore(previousApp: t.pid, target: t.pid, previousWindow: Perception.appWindow(t.pid, kAXFocusedWindowAttribute),
                                    task: task, same: Perception.same).map { .ax($0) }
    }

    /// Puts the user's window back in front of its app after a borrowed step, and makes it the
    /// app's key window again.
    private func giveWindowBack(_ w: AppWindow, in t: AgentTarget) {
        switch w {
        case .own(let title):
            DispatchQueue.main.sync { NSApp.windows.first { $0.title == title }?.makeKeyAndOrderFront(nil) }
        case .ax(let win):
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(win, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// The error for a step the user interrupted by using the computer.
    static func interrupted(_ what: String) -> ToolError {
        ToolError("the user started using the mouse or keyboard, so \(what) was stopped; try again later with an element_id way, or finish")
    }

    /// Puts the app the user was in back in front after a borrowed step.
    private func giveFrontBack(to app: NSRunningApplication) {
        DispatchQueue.main.sync { _ = app.activate() }
        let isFront = { NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier }
        var deadline = Date().addingTimeInterval(0.3)
        while !isFront() && Date() < deadline { Thread.sleep(forTimeInterval: 0.03) }
        if !isFront(), app.processIdentifier != getpid() {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            deadline = Date().addingTimeInterval(0.3)
            while !isFront() && Date() < deadline { Thread.sleep(forTimeInterval: 0.03) }
        }
    }
}

/// Tasks running side by side borrow the screen (front window, pointer) one at a time.
enum ScreenTurn {
    static let lock = NSRecursiveLock()
}
