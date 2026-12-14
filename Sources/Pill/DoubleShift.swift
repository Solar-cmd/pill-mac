import AppKit
import Carbon
import CoreGraphics

/// The double-tap rules, kept apart from how Shift is watched so both ways share them exactly.
/// Pure: fed what the keyboard looked like at a moment, it says when two clean taps happened.
struct DoubleShiftLogic {
    static let maxHold: TimeInterval = 0.30   // a "tap" is a quick press+release
    static let maxGap: TimeInterval = 0.45    // release of tap 1 -> release of tap 2

    private var shiftWasDown = false
    private var downAt: TimeInterval = 0
    private var dirty = false                 // another modifier joined this press
    private var lastTapDownAt: TimeInterval?  // press time of the previous clean tap
    private var lastTapUpAt: TimeInterval = 0

    /// One look at the modifiers. `lastKeyDownAt` is when any key was last typed (same clock as
    /// `now`, nil if never); it's only read when Shift is released. Returns true on a double tap.
    mutating func observe(at now: TimeInterval, shiftDown shift: Bool, otherModifiers others: Bool,
                          lastKeyDownAt: @autoclosure () -> TimeInterval?) -> Bool {
        defer { shiftWasDown = shift }
        if shift && !shiftWasDown {               // pressed
            downAt = now
            dirty = others
        } else if shift && others {
            dirty = true
        } else if !shift && shiftWasDown {        // released
            let held = now - downAt
            let lastKey = lastKeyDownAt() ?? -.infinity
            let clean = !dirty && held < Self.maxHold && lastKey < downAt - 0.01     // no key typed while held

            if clean,
               let firstDown = lastTapDownAt,
               (now - lastTapUpAt) < Self.maxGap,
               lastKey < firstDown - 0.01 {                                         // no key since tap 1
                lastTapDownAt = nil
                return true
            } else if clean {
                lastTapDownAt = downAt
                lastTapUpAt = now
            } else {
                lastTapDownAt = nil
            }
        }
        return false
    }
}

/// Fires `onTrigger` when Shift is tapped twice quickly with no other key in between.
///
/// With Accessibility, Shift is watched through modifier-change events, so nothing runs while
/// you're not pressing modifiers. Without it (or while secure input is on, or if those events
/// stop arriving), it polls the global modifier state 40×/s, which any app may read.
/// Either way, "was a key typed?" comes from the system's time-since-last-key-down.
final class DoubleShiftDetector {
    enum Mode { case stopped, polling, events }

    var onTrigger: (() -> Void)?
    private(set) var mode = Mode.stopped

    private var logic = DoubleShiftLogic()
    private var pollTimer: Timer?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var watchdog: Timer?
    private var activeObserver: NSObjectProtocol?
    private var lastSeenFlagsAt: TimeInterval = 0   // when a monitor last delivered a modifier change
    private var monitorsBlind = false               // events stopped arriving; poll until the next recheck(retry:)
    private var running = false

    func start() {
        running = true
        recheck(retry: true)
        guard watchdog == nil else { return }
        // Catches Accessibility being revoked or granted, secure input, and monitors gone quiet.
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.recheck() }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.recheck(retry: true) }
    }

    func stop() {
        running = false
        watchdog?.invalidate()
        watchdog = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
        switchTo(.stopped)
    }

    /// Picks events or polling for the current conditions. `retry` gives event monitors that went
    /// quiet another chance (called when the pill opens and when Pill becomes active).
    func recheck(retry: Bool = false) {
        guard running else { return }
        if retry { monitorsBlind = false }
        if mode == .events, Self.monitorsLookBlind(lastSeen: lastSeenFlagsAt, now: Self.now,
                                                   sinceSystemSaw: Self.secondsSince(.flagsChanged)) {
            monitorsBlind = true
        }
        let useEvents = AXIsProcessTrusted() && !IsSecureEventInputEnabled() && !monitorsBlind
        switchTo(useEvents ? .events : .polling)
    }

    /// True when the system saw a modifier change well after the last one our monitors delivered.
    static func monitorsLookBlind(lastSeen: TimeInterval, now: TimeInterval, sinceSystemSaw: TimeInterval) -> Bool {
        let slack: TimeInterval = 1
        return sinceSystemSaw > slack && (now - sinceSystemSaw) > lastSeen + slack
    }

    private func switchTo(_ new: Mode) {
        guard new != mode else { return }
        pollTimer?.invalidate()
        pollTimer = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        logic = DoubleShiftLogic()
        mode = new

        switch new {
        case .stopped: break
        case .polling:
            // 40 checks/s catches any real tap (taps last 50+ ms); the tolerance lets macOS
            // batch these wakeups with others to save energy.
            let t = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in self?.poll() }
            t.tolerance = 0.005
            RunLoop.main.add(t, forMode: .common)
            pollTimer = t
        case .events:
            lastSeenFlagsAt = Self.now
            // Global: modifier changes headed to other apps. Local: ones headed to Pill itself.
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
                self?.handle(e)
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
                self?.handle(e)
                return e
            }
        }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func secondsSince(_ type: CGEventType) -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
    }

    private static func lastKeyDown(now: TimeInterval) -> TimeInterval {
        now - secondsSince(.keyDown)
    }

    private func poll() {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let shift = flags.contains(.maskShift)
        let others = !flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]).isEmpty
        let now = Self.now
        if logic.observe(at: now, shiftDown: shift, otherModifiers: others, lastKeyDownAt: Self.lastKeyDown(now: now)) {
            onTrigger?()
        }
    }

    private func handle(_ event: NSEvent) {
        let now = Self.now
        lastSeenFlagsAt = now
        let o = Self.observation(event, now: now)
        if logic.observe(at: o.time, shiftDown: o.shift, otherModifiers: o.others, lastKeyDownAt: Self.lastKeyDown(now: now)) {
            onTrigger?()
        }
    }

    /// What a modifier-change event says. Its own timestamp is used when it's sane, so a busy
    /// main thread doesn't stretch or squash a tap; otherwise the time it was handled.
    static func observation(_ event: NSEvent, now: TimeInterval) -> (time: TimeInterval, shift: Bool, others: Bool) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ts = event.timestamp
        let time = (ts > now - 1 && ts <= now) ? ts : now
        return (time, flags.contains(.shift), !flags.isDisjoint(with: [.control, .option, .command, .function]))
    }
}
