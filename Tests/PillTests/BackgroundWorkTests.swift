import CoreGraphics
import Foundation
import Testing
@testable import Pill

// MARK: Pausing only for input into the task's app

@Test func keysPauseOnlyWhenTheTaskAppIsInFront() {
    #expect(RealInputMonitor.pausesTask(.key, frontmost: 42, windowOwner: nil, target: 42))
    #expect(!RealInputMonitor.pausesTask(.key, frontmost: 7, windowOwner: 42, target: 42))   // typing in another app
    #expect(!RealInputMonitor.pausesTask(.key, frontmost: nil, windowOwner: nil, target: 42))
}

@Test func clicksAndScrollsPauseOnlyOverTheTaskAppsWindows() {
    for kind: RealInputMonitor.Input.Kind in [.click, .scroll] {
        #expect(RealInputMonitor.pausesTask(kind, frontmost: 7, windowOwner: 42, target: 42))   // even with another app in front
        #expect(!RealInputMonitor.pausesTask(kind, frontmost: 42, windowOwner: 7, target: 42))  // another app's window
        #expect(!RealInputMonitor.pausesTask(kind, frontmost: 42, windowOwner: nil, target: 42)) // desktop, or the pill
    }
}

private func window(_ pid: pid_t, _ number: Int, _ rect: CGRect, alpha: Double = 1) -> [String: Any] {
    [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowNumber as String: NSNumber(value: number),
     kCGWindowAlpha as String: NSNumber(value: alpha),
     kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary]
}

@Test func windowUnderThePointIsTheTopmostThatContainsIt() {
    let me: pid_t = 1
    let list = [
        window(me, 10, CGRect(x: 0, y: 0, width: 50, height: 50)),            // Claude's cursor (click-through)
        window(9, 11, CGRect(x: 0, y: 0, width: 100, height: 100), alpha: 0), // invisible
        window(me, 12, CGRect(x: 200, y: 0, width: 100, height: 40)),         // the pill
        window(42, 13, CGRect(x: 0, y: 0, width: 400, height: 400)),          // the task's app
        window(me, 15, CGRect(x: 500, y: 500, width: 100, height: 100)),      // the self-tests' window
        window(7, 14, CGRect(x: 0, y: 0, width: 1000, height: 1000)),         // behind it
    ]
    let owner = { (p: CGPoint, own: Int?) in
        RealInputMonitor.windowOwner(at: p, in: list, skip: [10], ownPID: me, ownTarget: own)
    }
    #expect(owner(CGPoint(x: 20, y: 20), nil) == 42)      // through the cursor and the invisible window
    #expect(owner(CGPoint(x: 250, y: 20), nil) == nil)    // the pill is no app's task window
    #expect(owner(CGPoint(x: 800, y: 800), nil) == 7)
    #expect(owner(CGPoint(x: 550, y: 550), nil) == nil)   // Pill's window, not the target
    #expect(owner(CGPoint(x: 550, y: 550), 15) == me)     // Pill's test window as the target
    #expect(owner(CGPoint(x: 250, y: 20), 15) == nil)     // …but the pill still isn't
    #expect(owner(CGPoint(x: 5000, y: 5000), nil) == nil)
}
