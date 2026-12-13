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
        try? await Task.sleep(for: .milliseconds(Self.reduceMotion ? 150 : 140))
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
    func snapshot(screen i: Int) -> NSImage? { i < overlays.count ? overlays[i].snapshot() : nil }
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
        // A classic arrow, tip at the layer's origin, pointing up and left.
        let p = CGMutablePath()
        let pts: [CGPoint] = [(0, 0), (0, -19), (4.8, -14.6), (8.2, -22), (11.4, -20.6), (8.1, -13.4), (14.2, -13.4)]
            .map { CGPoint(x: $0.0, y: $0.1) }
        p.addLines(between: pts)
        p.closeSubpath()
        arrow.path = p
        arrow.fillColor = AgentCursor.orange
        arrow.strokeColor = CGColor.white
        arrow.lineWidth = contrast ? 2.6 : 1.6
        arrow.lineJoin = .round
        arrow.shadowColor = CGColor.black
        arrow.shadowOpacity = contrast ? 0.55 : 0.32
        arrow.shadowRadius = 3
        arrow.shadowOffset = CGSize(width: 0, height: -1.5)
        arrow.contentsScale = scale

        chipText.fontSize = 11
        chipText.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        chipText.foregroundColor = CGColor.white
        chipText.alignmentMode = .center
        chipText.contentsScale = scale
        chip.cornerRadius = 8
        chip.borderColor = CGColor.white
        chip.borderWidth = contrast ? 1.5 : 1
        chip.addSublayer(chipText)

        cursor.addSublayer(arrow)
        cursor.addSublayer(chip)
        cursor.opacity = 0
        cursor.actions = ["position": NSNull(), "opacity": NSNull()]   // only explicit animations
        root.addSublayer(cursor)
    }

    private func buildRing(in root: CALayer) {
        ring.strokeColor = AgentCursor.orange
        ring.fillColor = AgentCursor.orange.copy(alpha: 0.12)
        ring.lineWidth = AgentCursor.increaseContrast ? 3 : 2
        ring.opacity = 0
        ring.contentsScale = scale
        ringText.fontSize = 11
        ringText.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        ringText.foregroundColor = CGColor.white
        ringText.contentsScale = scale
        ringLabel.backgroundColor = AgentCursor.orange
        ringLabel.cornerRadius = 6
        ringLabel.addSublayer(ringText)
        ringLabel.opacity = 0
        root.addSublayer(ring)
        root.addSublayer(ringLabel)
    }

    func setState(_ state: CursorState) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chipText.string = state.chipText
        let w = ceil((state.chipText as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).width) + 14
        chip.frame = CGRect(x: 12, y: -40, width: w, height: 17)
        chipText.frame = CGRect(x: 0, y: 1.5, width: w, height: 14)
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
        let rect = CGRect(origin: o, size: r.size).insetBy(dx: -4, dy: -4)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.path = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ring.opacity = 1
        if let label, !label.isEmpty {
            let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            let w = ceil((label as NSString).size(withAttributes: [.font: font]).width) + 12
            // Above the ring if there's room, otherwise below; never on top of the target.
            let above = rect.maxY + 22 < frame.height
            ringLabel.frame = CGRect(x: rect.minX, y: above ? rect.maxY + 4 : rect.minY - 22, width: w, height: 18)
            ringText.string = label
            ringText.frame = CGRect(x: 0, y: 2, width: w, height: 14)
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

    func snapshot() -> NSImage? {
        guard let layer = contentView?.layer else { return nil }
        let w = Int(frame.width), h = Int(frame.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        layer.render(in: ctx)
        return ctx.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: w, height: h)) }
    }
}
