import CoreGraphics
import Foundation

/// How fast Claude's cursor travels. `instant` jumps, but a target is still highlighted.
enum CursorSpeed: String, CaseIterable {
    case slow, normal, fast, instant

    var factor: Double {
        switch self {
        case .slow: 1.5
        case .normal: 1
        case .fast: 0.6
        case .instant: 0
        }
    }
}

/// The path and timing of one cursor move: a minimum-jerk glide (smooth start and stop, like a
/// hand) along a slight arc, ending with a 1–2 pt settle past the target. Pure, so it's tested.
enum CursorMotion {
    /// 220 ms for short hops up to 450 ms for long moves, then scaled by speed: quick enough to
    /// feel instant, slow enough to follow.
    static func duration(distance: CGFloat, speed: CursorSpeed) -> TimeInterval {
        (0.22 + 0.23 * Double(min(distance, 1200) / 1200)) * speed.factor
    }

    /// Minimum-jerk progress: 0 → 1 with zero velocity and acceleration at both ends.
    static func ease(_ t: CGFloat) -> CGFloat {
        let t = min(max(t, 0), 1)
        return t * t * t * (10 + t * (-15 + 6 * t))
    }

    /// Keyframes (points and their times, 0…1) from `a` to `b`.
    static func keyframes(from a: CGPoint, to b: CGPoint, samples: Int = 36) -> [(point: CGPoint, time: CGFloat)] {
        let dx = b.x - a.x, dy = b.y - a.y
        let dist = hypot(dx, dy)
        guard dist > 0.5 else { return [(b, 1)] }
        let ux = dx / dist, uy = dy / dist
        // Bow to one side, a little more on long moves; nothing at either end.
        let bow = min(40, dist * 0.08)
        let settle = min(1.5, dist * 0.01)
        let glide: CGFloat = 0.9      // share of the time spent gliding; the rest settles
        var frames: [(CGPoint, CGFloat)] = []
        for i in 0...samples {
            let t = CGFloat(i) / CGFloat(samples)
            let s = ease(t) * (1 + settle / dist)           // run a hair past the target…
            let off = bow * sin(.pi * min(s, 1))
            frames.append((CGPoint(x: a.x + dx * s - uy * off, y: a.y + dy * s + ux * off), t * glide))
        }
        frames.append((b, 1))                               // …and settle back onto it
        return frames
    }
}
