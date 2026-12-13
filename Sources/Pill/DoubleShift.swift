import AppKit
import CoreGraphics

/// Fires `onTrigger` when Shift is tapped twice quickly with no other key in between.
///
/// Needs no permissions: instead of an event monitor (which requires Accessibility),
/// it polls the global modifier state and the time since the last key press,
/// both of which macOS exposes to any app.
final class DoubleShiftDetector {
    var onTrigger: (() -> Void)?

    private var timer: Timer?
    private var shiftWasDown = false
    private var downAt: TimeInterval = 0
    private var dirty = false                 // another modifier joined this press
    private var lastTapDownAt: TimeInterval?  // press time of the previous clean tap
    private var lastTapUpAt: TimeInterval = 0

    private let maxHold: TimeInterval = 0.30  // a "tap" is a quick press+release
    private let maxGap: TimeInterval = 0.45   // release of tap 1 -> release of tap 2

    func start() {
        timer?.invalidate()
        // 40 checks/s catches any real tap (taps last 50+ ms); the tolerance lets macOS
        // batch these wakeups with others to save energy.
        let t = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in self?.poll() }
        t.tolerance = 0.005
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func secondsSinceKeyDown() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    private func poll() {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let shift = flags.contains(.maskShift)
        let others = !flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]).isEmpty
        let now = ProcessInfo.processInfo.systemUptime

        if shift && !shiftWasDown {               // pressed
            downAt = now
            dirty = others
        } else if shift && others {
            dirty = true
        } else if !shift && shiftWasDown {        // released
            let held = now - downAt
            let sinceKey = secondsSinceKeyDown()
            let clean = !dirty && held < maxHold && sinceKey > held + 0.01      // no key typed while held

            if clean,
               let firstDown = lastTapDownAt,
               (now - lastTapUpAt) < maxGap,
               sinceKey > ((now - firstDown) + 0.01) {                            // no key since tap 1
                lastTapDownAt = nil
                onTrigger?()
            } else if clean {
                lastTapDownAt = downAt
                lastTapUpAt = now
            } else {
                lastTapDownAt = nil
            }
        }
        shiftWasDown = shift
    }
}
