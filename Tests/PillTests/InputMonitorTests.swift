import CoreGraphics
import Testing
@testable import Pill

private func kind(_ type: CGEventType, tag: Int64 = 0, key: Int64 = 0, flags: CGEventFlags = []) -> RealInputMonitor.Kind {
    RealInputMonitor.classify(type: type, userData: tag, keyCode: key, flags: flags)
}

@Test func pillsOwnEventsAreNeverTheUsers() {
    for t: CGEventType in [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel] {
        #expect(kind(t, tag: PillEvent.tag) == .own)
        #expect(kind(t) == .real)
    }
    #expect(kind(.leftMouseDown, tag: 12345) == .real)        // someone else's tag is still real input
}

@Test func panicNeedsExactlyControlOptionCommand() {
    let all: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
    #expect(kind(.keyDown, key: 47, flags: all) == .panic)
    #expect(kind(.keyDown, key: 47, flags: all.union(.maskNumericPad)) == .panic)   // non-modifier bits don't matter
    #expect(kind(.keyDown, key: 47, flags: all.union(.maskShift)) == .real)
    #expect(kind(.keyDown, key: 47, flags: [.maskCommand]) == .real)
    #expect(kind(.keyDown, key: 46, flags: all) == .real)
    #expect(kind(.keyDown, tag: PillEvent.tag, key: 47, flags: all) == .own)        // Pill can't panic itself
}

@Test func nonInputIsIgnored() {
    #expect(kind(.mouseMoved) == .other)
    #expect(kind(.keyUp) == .other)
    #expect(kind(.flagsChanged) == .other)
}

@Test func taggingStampsTheEvent() {
    let e = PillEvent.tagged(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!)
    #expect(e.getIntegerValueField(.eventSourceUserData) == PillEvent.tag)
}
