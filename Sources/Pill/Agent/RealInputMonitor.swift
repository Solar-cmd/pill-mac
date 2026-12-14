import AppKit
import CoreGraphics

/// Tells the user's own keys and clicks apart from Pill's. Every event Pill synthesizes carries
/// `PillEvent.tag` in `eventSourceUserData`; anything without it came from a real person.
/// It only listens (a tap can't change or drop events), and only runs while a task does, so
/// nothing is watching while Claude is idle.
///
/// It catches the panic hotkey, and a real click, scroll or key into the task's window pauses the
/// task: the user has taken over there. Input into other windows, of that app or others, doesn't
/// (see `pausesTask`).
final class RealInputMonitor: @unchecked Sendable {
    enum Kind: Equatable {
        case own      // Pill made it
        case panic    // the stop hotkey
        case real     // the user did something
        case other    // not input (tap housekeeping)
    }

    /// ⌃⌥⌘. stops any task at once.
    static let panicKeyCode: Int64 = 47
    static let panicFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
    static let panicDescription = "⌃⌥⌘."

    /// Pure, so it's tested without a tap.
    static func classify(type: CGEventType, userData: Int64, keyCode: Int64, flags: CGEventFlags) -> Kind {
        let input: Set<CGEventType> = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        guard input.contains(type) else { return .other }
        if userData == PillEvent.tag { return .own }
        if type == .keyDown, keyCode == panicKeyCode {
            let mods = flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
            if mods == panicFlags { return .panic }
        }
        return .real
    }

    /// One real key press, click or scroll.
    struct Input: Equatable {
        enum Kind: Equatable { case key, click, scroll }
        let kind: Kind
        /// Global top-left screen point (the pointer, for clicks and scrolls).
        let location: CGPoint
    }

    /// The topmost window at a point: whose it is, which (CGWindowID) and its layer (0: a normal window).
    struct Hit: Equatable {
        let pid: pid_t
        let number: Int
        var layer = 0
    }

    /// Whether the user's input goes to the window Claude is working in, so the task should pause.
    /// A key counts when the task's app is in front and the task's window is its key window
    /// (`keyWindowIsTask`); a click or scroll when the topmost window under it (`hit`, from
    /// `windowHit(at:)`) is the task's window (`taskWindow`, its CGWindowID; when that's unknown,
    /// any of the app's windows). Input into the app's other windows, or other apps, doesn't.
    /// A popup over the task's window that counts as Claude's (`TaskWindow.popupCounts`;
    /// `popupWindow`, its CGWindowID) is part of it: a click or scroll there pauses too, and for a key
    /// the caller counts it as the task's key window.
    static func pausesTask(_ kind: Input.Kind, frontmost: pid_t?, keyWindowIsTask: Bool, hit: Hit?,
                           target: pid_t, taskWindow: Int?, popupWindow: Int? = nil) -> Bool {
        switch kind {
        case .key: return frontmost == target && keyWindowIsTask
        case .click, .scroll:
            guard let hit, hit.pid == target else { return false }
            if let popupWindow, hit.number == popupWindow { return true }
            return taskWindow.map { $0 == hit.number } ?? true
        }
    }

    /// The topmost on-screen window that contains `p` (global top-left), from a
    /// `CGWindowListCopyWindowInfo` list (front to back). See-through windows and `skip` (Pill's
    /// click-through overlays: Claude's cursor) are passed over.
    static func windowHit(at p: CGPoint, in list: [[String: Any]], skip: Set<Int>) -> Hit? {
        for w in list {
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.contains(p) else { continue }
            let number = (w[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0
            let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            if alpha < 0.05 || skip.contains(number) { continue }
            return Hit(pid: pid, number: number, layer: (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0)
        }
        return nil
    }

    /// The front-most normal (layer 0) window of `pid` in a front-to-back list: its key window,
    /// when it's the app in front.
    static func frontWindow(of pid: pid_t, in list: [[String: Any]]) -> Int? {
        for w in list where (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid {
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            if layer == 0, alpha >= 0.05 { return (w[kCGWindowNumber as String] as? NSNumber)?.intValue }
        }
        return nil
    }

    /// The task window's CGWindowID: pinned with it, or for Pill's own test window, its number.
    /// Main thread (it reads Pill's own windows).
    @MainActor
    static func taskWindowID(_ target: AgentTarget) -> Int? {
        if let id = target.windowID { return id }
        guard target.pid == getpid() else { return nil }
        let title = target.windowTitle ?? AgentTestWindow.title
        return NSApp.windows.first { $0.title == title }?.windowNumber
    }

    /// Whether the task's window is its app's key window, for a key typed while that app is in
    /// front. Asked through Accessibility (briefly), else from the window list; true when the
    /// task's window isn't known (any key into the app counts, as before). Main thread.
    /// `popup`: Claude's popup over the task's window, which counts as it.
    @MainActor
    static func keyWindowIsTask(_ target: AgentTarget, popup: TaskPopup? = nil, list: () -> [[String: Any]]) -> Bool {
        let popup = popup.flatMap { $0.pid == target.pid ? $0 : nil }
        if target.pid == getpid() {
            if let n = popup?.windowNumber, NSApp.keyWindow?.windowNumber == n { return true }
            guard let id = taskWindowID(target) else { return true }
            return NSApp.keyWindow?.windowNumber == id
        }
        if let w = target.window {
            let app = AXUIElementCreateApplication(target.pid)
            AXUIElementSetMessagingTimeout(app, 0.1)
            var v: AnyObject?
            if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &v) == .success,
               let v, CFGetTypeID(v) == AXUIElementGetTypeID() {
                return CFEqual(v, w) || popup.map { CFEqual(v, $0.element) } == true
            }
        }
        guard let id = target.windowID, let front = frontWindow(of: target.pid, in: list()) else { return true }
        return front == id
    }

    /// `pausesTask` for a live event, with the frontmost app, its key window and the window under
    /// the point. Main thread.
    /// `popup`: Claude's popup over the task's window (`ToolRouter.currentPopup`).
    @MainActor
    static func pausesTask(_ input: Input, target: AgentTarget, popup: TaskPopup? = nil) -> Bool {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let list = { CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] }
        if input.kind == .key {
            guard front == target.pid else { return false }
            return pausesTask(.key, frontmost: front, keyWindowIsTask: keyWindowIsTask(target, popup: popup, list: list), hit: nil,
                              target: target.pid, taskWindow: nil)
        }
        let skip = Set(NSApp.windows.filter(\.ignoresMouseEvents).map(\.windowNumber))
        let hit = windowHit(at: input.location, in: list(), skip: skip)
        // Pill's own windows other than the test window (the pill) are no task's.
        let id = taskWindowID(target) ?? (hit?.pid == getpid() ? -1 : nil)
        return pausesTask(input.kind, frontmost: front, keyWindowIsTask: false, hit: hit, target: target.pid, taskWindow: id,
                          popupWindow: popup.flatMap { $0.pid == target.pid ? $0.windowNumber : nil })
    }

    var onPanic: (() -> Void)?
    /// The user pressed a key, clicked or scrolled (anywhere; the listener decides if it matters).
    var onRealInput: ((Input) -> Void)?
    /// When the user last pressed a key, clicked or scrolled (not counting Pill's own events).
    private(set) var lastRealInput: Date?
    private(set) var ownEventsSeen = 0

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var isRunning: Bool { tap != nil }

    /// Returns false if macOS refused the tap (no Accessibility or Input Monitoring permission).
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                if let info {
                    Unmanaged<RealInputMonitor>.fromOpaque(info).takeUnretainedValue().handle(type, event)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    /// One real input, as the tap reports it. The self-tests call it directly with made-up input,
    /// so they check what pauses without posting real events (which would move the user's pointer).
    func inject(_ input: Input) {
        lastRealInput = Date()
        onRealInput?(input)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        switch Self.classify(type: type, userData: event.getIntegerValueField(.eventSourceUserData),
                             keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags) {
        case .own: ownEventsSeen += 1
        case .panic: onPanic?()
        case .real:
            let kind: Input.Kind = type == .keyDown ? .key : type == .scrollWheel ? .scroll : .click
            inject(Input(kind: kind, location: event.location))
        case .other: break
        }
    }
}

/// Pill's synthetic events.
enum PillEvent {
    /// "PILL" in ASCII, stamped into `eventSourceUserData` on every event Pill posts.
    static let tag: Int64 = 0x50494C4C

    /// A copy of `event` stamped as Pill's own.
    static func tagged(_ event: CGEvent) -> CGEvent {
        event.setIntegerValueField(.eventSourceUserData, value: tag)
        return event
    }
}
