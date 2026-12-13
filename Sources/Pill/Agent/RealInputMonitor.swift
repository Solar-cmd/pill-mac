import AppKit
import CoreGraphics

/// Tells the user's own keys and clicks apart from Pill's. Every event Pill synthesizes carries
/// `PillEvent.tag` in `eventSourceUserData`; anything without it came from a real person.
/// It only listens (a tap can't change or drop events), and only runs while a task does, so
/// nothing is watching while Claude is idle.
///
/// It catches the panic hotkey, and a real click or key pauses the task: the user has taken over.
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

    var onPanic: (() -> Void)?
    /// The user pressed a key (true) or clicked/scrolled (false).
    var onRealInput: ((_ isKey: Bool) -> Void)?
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
            lastRealInput = Date()
            onRealInput?(type == .keyDown)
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
