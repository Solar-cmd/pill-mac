import AppKit
import QuartzCore

/// What Claude's cursor is doing. Shown by the chip's words as well as its color.
enum CursorState {
    case idle, moving, acting, waiting, typing, error, done

    var chipText: String {
        switch self {
        case .idle, .moving, .acting: "Claude"
        case .waiting: "Claude · waiting"
        case .typing: "Claude · typing"
        case .error: "Claude · error"
        case .done: "Claude · done"
        }
    }

    var chipColor: CGColor {
        switch self {
        case .waiting: CGColor(red: 0.91, green: 0.65, blue: 0.18, alpha: 1)   // amber
        case .error: CGColor(red: 0.80, green: 0.27, blue: 0.24, alpha: 1)
        default: AgentCursor.orange
        }
    }
}

/// Claude's own cursor: a drawn arrow, separate from the real pointer, which it never moves.
/// One transparent, click-through overlay window per display, created when the cursor appears
/// and closed once it fades out, so nothing runs or redraws while it's idle. Every motion is a
/// Core Animation animation; there's no display link.
@MainActor
final class AgentCursor {
    nonisolated static let orange = CGColor(red: 0xD9 / 255.0, green: 0x77 / 255.0, blue: 0x57 / 255.0, alpha: 1)

    var speed: CursorSpeed = .normal
    /// Whether the user's own screen sharing and recordings show the cursor. Screenshots Pill
    /// sends to Claude never do: they capture one window, or exclude Pill entirely.
    var includeInCapture = true { didSet { overlays.forEach { $0.sharingType = includeInCapture ? .readOnly : .none } } }
    var state: CursorState = .idle { didSet { overlays.forEach { $0.setState(state) } } }

    private var overlays: [CursorOverlay] = []
    /// Global top-left position of the arrow's tip, and the display it's on.
    private(set) var position: CGPoint?
    private(set) var screenIndex = 0
    private var hideWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?
    /// Cross-display moves so far (the self-test checks the fade happened).
    private(set) var crossings = 0

    var isShown: Bool { !overlays.isEmpty }

    init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaysChanged() }
        }
    }

    // MARK: Moving

    /// Glides to a global top-left point. Returns when it arrives.
    func move(to target: CGPoint, speed: CursorSpeed? = nil) async {
        cancelHide()
        let space = CoordinateSpace.current
        ensureOverlays()
        let dest = space.appKit(fromTopLeft: target)
        let destScreen = space.screenIndex(containingAppKit: dest) ?? 0
        let speed = Self.reduceMotion ? .instant : (speed ?? self.speed)
        guard let from = position.map(space.appKit(fromTopLeft:)) else {
            // First appearance: fade in at the target.
            place(at: dest, screen: destScreen, space: space)
            await overlays[destScreen].fade(in: true, duration: 0.15)
            return
        }
        state = .moving
        defer { if state == .moving { state = .idle } }
        if speed == .instant {
            await overlays[screenIndex].fade(in: false, duration: 0.1)
            place(at: dest, screen: destScreen, space: space)
            await overlays[destScreen].fade(in: true, duration: 0.1)
            return
        }
        let total = CursorMotion.duration(distance: hypot(dest.x - from.x, dest.y - from.y), speed: speed)
        if destScreen == screenIndex {
            await overlays[screenIndex].glide(from: from, to: dest, duration: total, space: space)
        } else {
            // Leave this display at its edge, fade, and come in from the other display's edge.
            crossings += 1
            let exit = space.exitPoint(from: from, to: dest, leaving: screenIndex)
            let entry = space.exitPoint(from: dest, to: from, leaving: destScreen)
            await overlays[screenIndex].glide(from: from, to: exit, duration: total * 0.5, space: space)
            await overlays[screenIndex].fade(in: false, duration: 0.1)
            place(at: entry, screen: destScreen, space: space)
            await overlays[destScreen].fade(in: true, duration: 0.1)
            await overlays[destScreen].glide(from: entry, to: dest, duration: total * 0.5, space: space)
        }
        position = target
        screenIndex = destScreen
    }

    /// Rings a global top-left rectangle, with a label beside it (never over it). Returns once
    /// the ring has been on screen for at least 120 ms; it fades on its own after `duration`.
    func highlight(_ rect: CGRect, label: String?, duration: TimeInterval) async {
        cancelHide()
        ensureOverlays()
        let space = CoordinateSpace.current
        let r = space.appKit(fromTopLeft: rect)
        let i = space.screenIndex(containingAppKit: CGPoint(x: r.midX, y: r.midY)) ?? 0
        overlays[i].showHighlight(r, label: label, duration: duration, space: space)
        try? await Task.sleep(for: .milliseconds(100))
    }

    /// A ring spreading from a point: where a click or other action landed.
    func pulse(at point: CGPoint) {
        guard isShown else { return }
        let space = CoordinateSpace.current
        let p = space.appKit(fromTopLeft: point)
        if let i = space.screenIndex(containingAppKit: p) { overlays[i].ripple(at: p) }
    }

    /// Fades out and closes the overlays after `delay` seconds.
    func hide(after delay: TimeInterval) {
        cancelHide()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { @MainActor in
                    await withTaskGroup(of: Void.self) { g in
                        for o in self.overlays { g.addTask { await o.fade(in: false, duration: 0.25, everything: true) } }
                    }
                    self.teardown()
                }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Gone at once (Stop, quit).
    func teardown() {
        cancelHide()
        overlays.forEach { $0.close() }
        overlays = []
        position = nil
        state = .idle
    }

    private func cancelHide() {
        hideWork?.cancel()
        hideWork = nil
    }

    private func place(at p: CGPoint, screen: Int, space: CoordinateSpace) {
        for (i, o) in overlays.enumerated() where i != screen { o.setCursorVisible(false) }
        overlays[screen].setCursor(at: p, space: space)
        position = space.topLeft(fromAppKit: p)
        screenIndex = screen
    }

    private func ensureOverlays() {
        guard overlays.isEmpty else { return }
        overlays = NSScreen.screens.map { CursorOverlay(screen: $0, state: state, inCapture: includeInCapture) }
    }

    /// A display was plugged in, removed or rearranged: rebuild and keep the cursor where it was
    /// (or on the nearest display).
    private func displaysChanged() {
        guard isShown else { return }
        let keep = position
        overlays.forEach { $0.close() }
        overlays = []
        position = nil
        ensureOverlays()
        if let keep {
            let space = CoordinateSpace.current
            let p = space.appKit(fromTopLeft: keep)
            let i = space.screenIndex(containingAppKit: p) ?? 0
            let f = space.screens[i]
            place(at: CGPoint(x: min(max(p.x, f.minX), f.maxX - 1), y: min(max(p.y, f.minY + 1), f.maxY)), screen: i, space: space)
            overlays[i].setCursorVisible(true)
        }
    }

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var increaseContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    // MARK: Self-test access

    /// The overlay for a display, drawn to an image (model values, i.e. where things end up).
    func snapshot(screen i: Int, scale: CGFloat = 1) -> NSImage? { i < overlays.count ? overlays[i].snapshot(scale: scale) : nil }
    /// Which overlays currently show the cursor.
    var visibleScreens: [Int] { overlays.indices.filter { overlays[$0].cursorVisible } }
    var overlayCount: Int { overlays.count }
}

/// One display's overlay: a transparent window above everything that never takes clicks,
/// focus, or a place in Mission Control, holding the cursor and highlight layers.
@MainActor
private final class CursorOverlay: NSPanel {
    private let cursor = CALayer()
    private let arrow = CAShapeLayer()
    private let chip = CALayer()
    private let chipText = CATextLayer()
    private let ring = CAShapeLayer()
    private let ringLabel = CALayer()
    private let ringText = CATextLayer()
    private let origin: CGPoint
    private let scale: CGFloat
    private var ringWork: DispatchWorkItem?
    private(set) var cursorVisible = false

    init(screen: NSScreen, state: CursorState, inCapture: Bool) {
        origin = screen.frame.origin
        scale = screen.backingScaleFactor
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        sharingType = inCapture ? .readOnly : .none
        setFrame(screen.frame, display: false)

        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        contentView = view
        let root = view.layer!
        buildRing(in: root)
        buildCursor(in: root)
        setState(state)
        orderFrontRegardless()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private func buildCursor(in root: CALayer) {
        let contrast = AgentCursor.increaseContrast
        // A modern arrowhead with soft, rounded corners; tip at the layer's origin, pointing up-left.
        arrow.path = Self.roundedArrow
        arrow.fillColor = AgentCursor.orange
        arrow.strokeColor = CGColor.white
        arrow.lineWidth = contrast ? 2.5 : 1.75
        arrow.lineJoin = .round
        arrow.shadowColor = CGColor.black
        arrow.shadowOpacity = contrast ? 0.5 : 0.25
        arrow.shadowRadius = 4
        arrow.shadowOffset = CGSize(width: 0, height: -2)
        arrow.contentsScale = scale

        chipText.fontSize = Self.chipFont.pointSize
        chipText.font = Self.chipFont
        chipText.foregroundColor = CGColor.white
        chipText.alignmentMode = .center
        chipText.contentsScale = scale
        chip.borderColor = CGColor.white
        chip.borderWidth = contrast ? 1.5 : 1
        chip.shadowColor = CGColor.black
        chip.shadowOpacity = contrast ? 0.4 : 0.18
        chip.shadowRadius = 4
        chip.shadowOffset = CGSize(width: 0, height: -1.5)
        chip.addSublayer(chipText)

        cursor.addSublayer(arrow)
        cursor.addSublayer(chip)
        cursor.opacity = 0
        cursor.actions = ["position": NSNull(), "opacity": NSNull()]   // only explicit animations
        root.addSublayer(cursor)
    }

    static let chipFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    /// Arrowhead outline with every corner rounded (y up, tip at the origin).
    static let roundedArrow: CGPath = {
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: 0.4, y: -19.5), CGPoint(x: 6, y: -14), CGPoint(x: 14.2, y: -13.2)]
        // Small radii on the sharp corners (a big one there eats the tip), a softer inner notch.
        let radii: [CGFloat] = [1.1, 1.3, 2.0, 1.3]
        let p = CGMutablePath()
        let n = pts.count
        let start = CGPoint(x: (pts[n - 1].x + pts[0].x) / 2, y: (pts[n - 1].y + pts[0].y) / 2)
        p.move(to: start)
        for i in 0..<n {
            p.addArc(tangent1End: pts[i], tangent2End: pts[(i + 1) % n], radius: radii[i])
        }
        p.closeSubpath()
        return p
    }()

    private func buildRing(in root: CALayer) {
        ring.strokeColor = AgentCursor.orange
        ring.fillColor = AgentCursor.orange.copy(alpha: 0.12)
        ring.lineWidth = AgentCursor.increaseContrast ? 3 : 2
        ring.opacity = 0
        ring.contentsScale = scale
        ringText.fontSize = Self.chipFont.pointSize
        ringText.font = Self.chipFont
        ringText.foregroundColor = CGColor.white
        ringText.contentsScale = scale
        ringLabel.backgroundColor = AgentCursor.orange
        ringLabel.cornerRadius = 10
        ringLabel.borderColor = CGColor.white
        ringLabel.borderWidth = 1
        ringLabel.shadowColor = CGColor.black
        ringLabel.shadowOpacity = 0.18
        ringLabel.shadowRadius = 4
        ringLabel.shadowOffset = CGSize(width: 0, height: -1.5)
        ringLabel.addSublayer(ringText)
        ringLabel.opacity = 0
        root.addSublayer(ring)
        root.addSublayer(ringLabel)
    }

    func setState(_ state: CursorState) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chipText.string = state.chipText
        // A capsule tucked under the arrow's right side.
        let w = ceil((state.chipText as NSString).size(withAttributes: [.font: Self.chipFont]).width) + 18
        chip.frame = CGRect(x: 13, y: -38, width: w, height: 20)
        chip.cornerRadius = 10
        chipText.frame = CGRect(x: 0, y: 3, width: w, height: 15)
        chip.backgroundColor = state.chipColor
        chip.removeAnimation(forKey: "pulse")
        if state == .waiting {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1; a.toValue = 0.55; a.duration = 0.7
            a.autoreverses = true; a.repeatCount = .infinity
            chip.add(a, forKey: "pulse")
        }
        cursor.transform = state == .acting ? CATransform3DMakeScale(0.9, 0.9, 1) : CATransform3DIdentity
        CATransaction.commit()
    }

    /// Global AppKit point → this window's layer, snapped to its pixels.
    private func local(_ p: CGPoint) -> CGPoint {
        CoordinateSpace.snap(CGPoint(x: p.x - origin.x, y: p.y - origin.y), scale: scale)
    }

    func setCursor(at p: CGPoint, space: CoordinateSpace) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursor.position = local(p)
        CATransaction.commit()
    }

    func setCursorVisible(_ visible: Bool) {
        cursorVisible = visible
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursor.opacity = visible ? 1 : 0
        CATransaction.commit()
    }

    func glide(from a: CGPoint, to b: CGPoint, duration: TimeInterval, space: CoordinateSpace) async {
        let frames = CursorMotion.keyframes(from: local(a), to: local(b))
        let anim = CAKeyframeAnimation(keyPath: "position")
        anim.values = frames.map { NSValue(point: $0.point) }
        anim.keyTimes = frames.map { NSNumber(value: Double($0.time)) }
        anim.duration = duration
        anim.calculationMode = .linear
        await run {
            self.cursor.position = self.local(b)   // the model value is the destination
            self.cursor.add(anim, forKey: "glide")
        }
    }

    func fade(in show: Bool, duration: TimeInterval, everything: Bool = false) async {
        if show { cursorVisible = true }
        let layers = everything ? [cursor, ring, ringLabel] : [cursor]
        await run {
            for l in layers {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = l.presentation()?.opacity ?? l.opacity
                a.toValue = show ? 1 : 0
                a.duration = duration
                l.opacity = show ? 1 : 0
                l.add(a, forKey: "fade")
            }
        }
        if !show { cursorVisible = false }
    }

    func showHighlight(_ r: CGRect, label: String?, duration: TimeInterval, space: CoordinateSpace) {
        ringWork?.cancel()
        let o = local(CGPoint(x: r.minX, y: r.minY))
        let rect = CGRect(origin: o, size: r.size).insetBy(dx: -5, dy: -5)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.path = CGPath(roundedRect: rect, cornerWidth: 9, cornerHeight: 9, transform: nil)
        ring.opacity = 1
        if let label, !label.isEmpty {
            let w = ceil((label as NSString).size(withAttributes: [.font: Self.chipFont]).width) + 18
            // Above the ring if there's room, otherwise below; never on top of the target.
            let above = rect.maxY + 22 < frame.height
            ringLabel.frame = CGRect(x: rect.minX, y: above ? rect.maxY + 6 : rect.minY - 26, width: w, height: 20)
            ringText.string = label
            ringText.frame = CGRect(x: 0, y: 3, width: w, height: 15)
            ringText.alignmentMode = .center
            ringLabel.opacity = 1
        } else {
            ringLabel.opacity = 0
        }
        CATransaction.commit()
        if !AgentCursor.reduceMotion {
            let a = CABasicAnimation(keyPath: "lineWidth")
            a.fromValue = ring.lineWidth * 2.5; a.toValue = ring.lineWidth; a.duration = 0.35
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(a, forKey: "pop")
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                for l in [self.ring, self.ringLabel] {
                    let a = CABasicAnimation(keyPath: "opacity")
                    a.fromValue = 1; a.toValue = 0; a.duration = 0.3
                    l.opacity = 0
                    l.add(a, forKey: "fade")
                }
            }
        }
        ringWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func ripple(at p: CGPoint) {
        let dot = CAShapeLayer()
        let c = local(p)
        dot.path = CGPath(ellipseIn: CGRect(x: -14, y: -14, width: 28, height: 28), transform: nil)
        dot.position = c
        dot.fillColor = nil
        dot.strokeColor = AgentCursor.orange
        dot.lineWidth = 2
        dot.contentsScale = scale
        contentView?.layer?.addSublayer(dot)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.3; grow.toValue = 1.2
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [grow, fade]
        g.duration = AgentCursor.reduceMotion ? 0.2 : 0.45
        dot.opacity = 0
        CATransaction.begin()
        CATransaction.setCompletionBlock { dot.removeFromSuperlayer() }
        dot.add(g, forKey: "ripple")
        CATransaction.commit()
    }

    /// Runs layer changes in one transaction and waits for its animations to finish.
    private func run(_ changes: @escaping () -> Void) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            CATransaction.begin()
            CATransaction.setCompletionBlock { cont.resume() }
            changes()
            CATransaction.commit()
        }
    }

    func snapshot(scale: CGFloat = 1) -> NSImage? {
        guard let layer = contentView?.layer else { return nil }
        let w = Int(frame.width * scale), h = Int(frame.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        layer.render(in: ctx)
        return ctx.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: w, height: h)) }
    }
}
