import AppKit

/// Screen coordinates. macOS uses two global spaces for the same desktop:
/// - **Global top-left** (Accessibility, CGEvent, CGWindowList, ScreenCaptureKit): origin at the
///   top left of the primary display, y grows downward.
/// - **AppKit** (NSScreen, NSWindow, NSEvent.mouseLocation): origin at the bottom left of the
///   primary display, y grows upward.
/// The primary display is the one whose AppKit frame starts at (0, 0) (it holds the menu bar).
/// Everything here is pure so it can be tested with made-up display layouts.
struct CoordinateSpace {
    /// AppKit frames of every display; the first one at (0, 0) is primary.
    let screens: [CGRect]
    /// Backing scale of each display, in the same order.
    let scales: [CGFloat]

    static var current: CoordinateSpace {
        CoordinateSpace(screens: NSScreen.screens.map(\.frame), scales: NSScreen.screens.map(\.backingScaleFactor))
    }

    var primaryHeight: CGFloat { (screens.first { $0.origin == .zero } ?? screens.first ?? .zero).height }

    func appKit(fromTopLeft p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primaryHeight - p.y) }
    func topLeft(fromAppKit p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primaryHeight - p.y) }

    func appKit(fromTopLeft r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    func topLeft(fromAppKit r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// The display holding an AppKit point, or the nearest one if it's between displays.
    func screenIndex(containingAppKit p: CGPoint) -> Int? {
        if let i = screens.firstIndex(where: { $0.contains(p) }) { return i }
        return screens.indices.min { distance(p, screens[$0]) < distance(p, screens[$1]) }
    }

    /// A point (in a display's own coordinates) rounded to that display's physical pixels.
    static func snap(_ p: CGPoint, scale: CGFloat) -> CGPoint {
        CGPoint(x: (p.x * scale).rounded() / scale, y: (p.y * scale).rounded() / scale)
    }

    /// Where the straight line from `a` to `b` (AppKit) leaves display `index`: the point to
    /// fade out at when the cursor crosses to another display.
    func exitPoint(from a: CGPoint, to b: CGPoint, leaving index: Int) -> CGPoint {
        let frame = screens[index]
        var lo: CGFloat = 0, hi: CGFloat = 1
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if frame.contains(lerp(a, b, mid)) { lo = mid } else { hi = mid }
        }
        return lerp(a, b, lo)
    }

    private func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    private func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }
}
