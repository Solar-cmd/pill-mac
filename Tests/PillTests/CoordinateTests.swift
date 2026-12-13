import CoreGraphics
import Testing
@testable import Pill

private let single = CoordinateSpace(screens: [CGRect(x: 0, y: 0, width: 1440, height: 900)], scales: [2])
// Main display plus a 4K-sized display to its left, top edges level (AppKit y grows upward).
private let sideBySide = CoordinateSpace(
    screens: [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: -1920, y: -98, width: 1920, height: 1080)],
    scales: [2, 1])
// A display stacked above the main one.
private let stacked = CoordinateSpace(
    screens: [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 0, y: 900, width: 1920, height: 1080)],
    scales: [2, 1])

@Test func convertsPointsBothWays() {
    #expect(single.appKit(fromTopLeft: CGPoint(x: 10, y: 0)) == CGPoint(x: 10, y: 900))
    #expect(single.appKit(fromTopLeft: CGPoint(x: 10, y: 900)) == CGPoint(x: 10, y: 0))
    for space in [single, sideBySide, stacked] {
        for p in [CGPoint(x: 0, y: 0), CGPoint(x: -1500, y: 40), CGPoint(x: 300, y: -700), CGPoint(x: 1439.5, y: 899.5)] {
            #expect(space.topLeft(fromAppKit: space.appKit(fromTopLeft: p)) == p)
        }
    }
}

@Test func convertsRectsByTheirOppositeEdge() {
    let r = CGRect(x: 100, y: 50, width: 200, height: 30)          // 50 pt below the top edge
    let a = single.appKit(fromTopLeft: r)
    #expect(a == CGRect(x: 100, y: 820, width: 200, height: 30))
    #expect(single.topLeft(fromAppKit: a) == r)
}

@Test func displayAboveMainHasNegativeTopLeftY() {
    // A window at the bottom-left corner of the upper display.
    let p = stacked.topLeft(fromAppKit: CGPoint(x: 10, y: 905))
    #expect(p.y == -5)
    #expect(stacked.screenIndex(containingAppKit: stacked.appKit(fromTopLeft: p)) == 1)
}

@Test func findsTheRightDisplay() {
    #expect(sideBySide.screenIndex(containingAppKit: CGPoint(x: 700, y: 400)) == 0)
    #expect(sideBySide.screenIndex(containingAppKit: CGPoint(x: -700, y: 400)) == 1)
    // Off every display (the gap under the left one): nearest wins.
    #expect(sideBySide.screenIndex(containingAppKit: CGPoint(x: -100, y: -200)) == 1)
}

@Test func snapsToEachDisplaysPixels() {
    #expect(CoordinateSpace.snap(CGPoint(x: 10.3, y: 20.8), scale: 2) == CGPoint(x: 10.5, y: 21))
    #expect(CoordinateSpace.snap(CGPoint(x: 10.3, y: 20.8), scale: 1) == CGPoint(x: 10, y: 21))
}

@Test func findsWhereALineLeavesADisplay() {
    let exit = sideBySide.exitPoint(from: CGPoint(x: 700, y: 400), to: CGPoint(x: -700, y: 400), leaving: 0)
    #expect(abs(exit.x) < 0.01 && exit.y == 400)
}
