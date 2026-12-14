import AppKit
import Testing
@testable import Pill

/// Drives the pure rules with press/release times; returns how many times it fired.
private struct Keys {
    var logic = DoubleShiftLogic()
    var lastKey: TimeInterval? = nil
    var fired = 0

    mutating func at(_ t: TimeInterval, shift: Bool, others: Bool = false) {
        if logic.observe(at: t, shiftDown: shift, otherModifiers: others, lastKeyDownAt: lastKey) { fired += 1 }
    }
    mutating func tap(_ down: TimeInterval, _ up: TimeInterval, others: Bool = false) {
        at(down, shift: true, others: others)
        at(up, shift: false)
    }
}

@Test func cleanDoubleTapTriggers() {
    var k = Keys()
    k.tap(10.00, 10.08)
    k.tap(10.20, 10.28)
    #expect(k.fired == 1)
}

@Test func slowHoldDoesNotTrigger() {
    var k = Keys()
    k.tap(10.00, 10.35)                  // held > 0.30 s
    k.tap(10.45, 10.52)
    #expect(k.fired == 0)
    var k2 = Keys()
    k2.tap(10.00, 10.08)
    k2.tap(10.20, 10.55)                 // second one held too long
    #expect(k2.fired == 0)
}

@Test func longGapDoesNotTrigger() {
    var k = Keys()
    k.tap(10.00, 10.08)
    k.tap(10.45, 10.54)                  // release-to-release 0.46 s
    #expect(k.fired == 0)
    k.tap(10.70, 10.78)                  // ...but that second tap can start a new pair
    #expect(k.fired == 1)
}

@Test func shiftPlusKeyDoesNotTrigger() {
    var k = Keys()
    k.at(10.00, shift: true)
    k.lastKey = 10.05                    // typed a capital letter while holding Shift
    k.at(10.10, shift: false)
    k.tap(10.20, 10.28)
    #expect(k.fired == 0)

    var k2 = Keys()                      // a key between two clean taps
    k2.tap(10.00, 10.08)
    k2.lastKey = 10.12
    k2.tap(10.20, 10.28)
    #expect(k2.fired == 0)
}

@Test func shiftWithCommandDoesNotTrigger() {
    var k = Keys()
    k.tap(10.00, 10.08, others: true)    // ⌘ already down when Shift went down
    k.tap(10.20, 10.28)
    #expect(k.fired == 0)

    var k2 = Keys()                      // ⌘ joins while Shift is held
    k2.tap(10.00, 10.08)
    k2.at(10.20, shift: true)
    k2.at(10.22, shift: true, others: true)
    k2.at(10.28, shift: false)
    #expect(k2.fired == 0)
}

@Test func tripleTapTriggersOnce() {
    var k = Keys()
    k.tap(10.00, 10.08)
    k.tap(10.20, 10.28)
    k.tap(10.40, 10.48)
    #expect(k.fired == 1)
}

@Test func repeatedSamplesWhileHeldChangeNothing() {
    // Polling reports the same state 40×/s; only transitions matter.
    var k = Keys()
    for t in stride(from: 10.0, through: 10.08, by: 0.025) { k.at(t, shift: true) }
    k.at(10.10, shift: false)
    k.at(10.125, shift: false)
    for t in stride(from: 10.20, through: 10.26, by: 0.025) { k.at(t, shift: true) }
    k.at(10.28, shift: false)
    #expect(k.fired == 1)
}

@Test func keyTypedLongBeforeDoesNotBlock() {
    var k = Keys()
    k.lastKey = 9.0
    k.tap(10.00, 10.08)
    k.tap(10.20, 10.28)
    #expect(k.fired == 1)
}

@Test func blindMonitorDetection() {
    // The system saw a modifier change 3 s ago, our monitors last delivered one 10 s ago.
    #expect(DoubleShiftDetector.monitorsLookBlind(lastSeen: 90, now: 100, sinceSystemSaw: 3))
    // Our monitors saw it.
    #expect(!DoubleShiftDetector.monitorsLookBlind(lastSeen: 97.01, now: 100, sinceSystemSaw: 3))
    // Too recent to judge (may still be on its way).
    #expect(!DoubleShiftDetector.monitorsLookBlind(lastSeen: 90, now: 100, sinceSystemSaw: 0.5))
    // Nothing since monitors were installed.
    #expect(!DoubleShiftDetector.monitorsLookBlind(lastSeen: 95, now: 100, sinceSystemSaw: 50))
}

private func flagsEvent(_ flags: CGEventFlags) -> NSEvent {
    let c = CGEvent(keyboardEventSource: nil, virtualKey: 56, keyDown: true)!
    c.type = .flagsChanged
    c.flags = flags
    return NSEvent(cgEvent: c)!
}

@Test func eventObservationReadsModifiers() {
    let shift = DoubleShiftDetector.observation(flagsEvent(.maskShift), now: 50)
    #expect(shift.shift && !shift.others)
    let none = DoubleShiftDetector.observation(flagsEvent([]), now: 50)
    #expect(!none.shift && !none.others)
    for other: CGEventFlags in [.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn] {
        let o = DoubleShiftDetector.observation(flagsEvent([.maskShift, other]), now: 50)
        #expect(o.shift && o.others)
    }
    let caps = DoubleShiftDetector.observation(flagsEvent([.maskShift, .maskAlphaShift]), now: 50)
    #expect(caps.shift && !caps.others)                   // Caps Lock doesn't count, as before
    #expect(shift.time == 50)                             // no usable timestamp: handling time
}
