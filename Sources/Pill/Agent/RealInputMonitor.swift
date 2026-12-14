import AppKit
import CoreGraphics

/// Tells the user's own keys and clicks apart from Pill's. Every event Pill synthesizes carries
/// `PillEvent.tag` in `eventSourceUserData`; anything without it came from a real person.
/// It only listens (a tap can't change or drop events), and only runs while a task does, so
/// nothing is watching while Claude is idle.
///
/// It catches the panic hotkey, and a real click, scroll or key into the task's app pauses the
/// task: the user has taken over there. Input into other apps doesn't (see `pausesTask`).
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

    /// Whether the user's input goes to the app Claude is working in, so the task should pause.
    /// A key counts when the task's app is in front; a click or scroll when the window under it
    /// (`windowOwner`, from `windowOwner(at:)`) is one of that app's. Input anywhere else doesn't.
    static func pausesTask(_ kind: Input.Kind, frontmost: pid_t?, windowOwner: pid_t?, target: pid_t) -> Bool {
        switch kind {
        case .key: frontmost == target
        case .click, .scroll: windowOwner == target
        }
    }

    /// Who gets a click at `p` (global top-left): the owner of the topmost on-screen window that
    /// contains it, from a `CGWindowListCopyWindowInfo` list (front to back). See-through windows
    /// and `skip` (Pill's click-through overlays: Claude's cursor) are passed over. Pill's own
    /// windows are its own (`ownPID`) only when they're `ownTarget` (the self-tests' window);
    /// any other Pill window, like the pill, belongs to no app's task: nil.
    static func windowOwner(at p: CGPoint, in list: [[String: Any]], skip: Set<Int>, ownPID: pid_t, ownTarget: Int?) -> pid_t? {
        for w in list {
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.contains(p) else { continue }
            let number = (w[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0
            let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            if alpha < 0.05 || skip.contains(number) { continue }
            if pid == ownPID { return number == ownTarget ? pid : nil }
            return pid
        }
        return nil
    }

    /// The live lookup for `windowOwner(at:in:…)`. Main thread (it reads Pill's own windows).
    @MainActor
    static func windowOwner(at p: CGPoint, target: AgentTarget) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = getpid()
        let skip = Set(NSApp.windows.filter(\.ignoresMouseEvents).map(\.windowNumber))
        let own = target.pid == me ? NSApp.windows.first { $0.title == (target.windowTitle ?? AgentTestWindow.title) }?.windowNumber : nil
        return windowOwner(at: p, in: list, skip: skip, ownPID: me, ownTarget: own)
    }

    /// `pausesTask` for a live event, with the frontmost app and the window under the point.
    @MainActor
    static func pausesTask(_ input: Input, target: AgentTarget) -> Bool {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let owner = input.kind == .key ? nil : windowOwner(at: input.location, target: target)
        return pausesTask(input.kind, frontmost: front, windowOwner: owner, target: target.pid)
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
