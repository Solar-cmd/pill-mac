import CoreGraphics
import Testing
@testable import Pill

@Test func durationScalesWithDistanceAndSpeed() {
    #expect(CursorMotion.duration(distance: 0, speed: .normal) == 0.22)
    #expect(abs(CursorMotion.duration(distance: 5000, speed: .normal) - 0.45) < 1e-9)
    #expect(CursorMotion.duration(distance: 600, speed: .normal) > 0.22)
    #expect(CursorMotion.duration(distance: 600, speed: .slow) > CursorMotion.duration(distance: 600, speed: .normal))
    #expect(CursorMotion.duration(distance: 600, speed: .fast) < CursorMotion.duration(distance: 600, speed: .normal))
    #expect(CursorMotion.duration(distance: 600, speed: .instant) == 0)
}

@Test func easeStartsAndEndsAtRest() {
    #expect(CursorMotion.ease(0) == 0 && CursorMotion.ease(1) == 1 && abs(CursorMotion.ease(0.5) - 0.5) < 1e-9)
    let h: CGFloat = 1e-4
    #expect(CursorMotion.ease(h) / h < 1e-3)                       // ~zero speed leaving…
    #expect((1 - CursorMotion.ease(1 - h)) / h < 1e-3)             // …and arriving
}

@Test func pathStartsAtStartEndsOnTargetAndSettles() {
    let a = CGPoint(x: 100, y: 100), b = CGPoint(x: 700, y: 400)
    let frames = CursorMotion.keyframes(from: a, to: b)
    #expect(frames.first!.point == a && frames.first!.time == 0)
    #expect(frames.last!.point == b && frames.last!.time == 1)
    // Times increase; progress toward the target never goes backwards before the settle.
    let dir = CGPoint(x: (b.x - a.x) / 670.82, y: (b.y - a.y) / 670.82)
    var lastProgress: CGFloat = -1
    for (p, _) in frames.dropLast() {
        let progress = (p.x - a.x) * dir.x + (p.y - a.y) * dir.y
        #expect(progress >= lastProgress - 1e-6)
        lastProgress = progress
    }
    // The overshoot before settling is 1–2 pt at most.
    let beyond = lastProgress - hypot(b.x - a.x, b.y - a.y)
    #expect(beyond > 0 && beyond <= 2)
    #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.time < $1.time })
}

@Test func pathArcsButOnlyALittle() {
    let frames = CursorMotion.keyframes(from: .zero, to: CGPoint(x: 1000, y: 0))
    let maxBow = frames.map { abs($0.point.y) }.max()!
    #expect(maxBow > 5 && maxBow <= 40)
}

@Test func tinyMovesJustLand() {
    let frames = CursorMotion.keyframes(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 10.2, y: 10))
    #expect(frames.count == 1 && frames[0].point == CGPoint(x: 10.2, y: 10))
}
