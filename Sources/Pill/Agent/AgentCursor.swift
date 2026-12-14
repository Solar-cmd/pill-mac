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
    /// The last ring label shown ("⏎ Return"), for the self-test.
    private(set) var lastLabel: String?
    private(set) var screenIndex = 0
    private var hideWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?
    /// Cross-display moves so far (the self-test checks the fade happened).
    private(set) var crossings = 0

    var isShown: Bool { !overlays.isEmpty }
    /// The app Claude is working in: over another app's window the cursor turns translucent.
    var ownerPID: pid_t?
    var coverTimer: Timer?
    var covered = false
    func setOverlaysAlpha(_ a: CGFloat) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Self.reduceMotion ? 0 : 0.15
            overlays.forEach { $0.animator().alphaValue = a }
        }
    }

    init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaysChanged() }
        }
    }

    // MARK: Moving

    /// Glides to a global top-left point. Returns when it arrives. `duration`: take exactly this
    /// long (a drag, keeping pace with the real pointer) instead of the speed's usual time.
    func move(to target: CGPoint, speed: CursorSpeed? = nil, duration: TimeInterval? = nil) async {
        cancelHide()
        let space = CoordinateSpace.current
        ensureOverlays()
        let dest = space.appKit(fromTopLeft: target)
        let destScreen = space.screenIndex(containingAppKit: dest) ?? 0
        let speed = Self.reduceMotion ? .instant : (speed ?? self.speed)
        guard let from = position.map(space.appKit(fromTopLeft:)) else {
            // First appearance: fade in at the target.
            place(at: dest, screen: destScreen, space: space)
            if speed == .instant {   // no-delay: don't wait for the fade-in
                let o = overlays[destScreen]
                Task { @MainActor in await o.fade(in: true, duration: 0.15) }
            } else {
                await overlays[destScreen].fade(in: true, duration: 0.15)
            }
            return
        }
        state = .moving
        defer { if state == .moving { state = .idle } }
        if speed == .instant {   // a jump: no glide, no fade
            place(at: dest, screen: destScreen, space: space)
            updateCover()
            return
        }
        let total = duration ?? CursorMotion.duration(distance: hypot(dest.x - from.x, dest.y - from.y), speed: speed)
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
        updateCover()
    }

    /// Rings a global top-left rectangle, with a label beside it (never over it). Returns once
    /// the ring has been on screen for at least 120 ms; it fades on its own after `duration`.
    func highlight(_ rect: CGRect, label: String?, duration: TimeInterval) async {
        cancelHide()
        ensureOverlays()
        let space = CoordinateSpace.current
        let r = space.appKit(fromTopLeft: rect)
        let i = space.screenIndex(containingAppKit: CGPoint(x: r.midX, y: r.midY)) ?? 0
        lastLabel = label
        overlays[i].showHighlight(r, label: label, duration: duration, space: space)
        if speed != .instant { try? await Task.sleep(for: .milliseconds(100)) }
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
        stopWatchingCover()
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
        covered = false   // new overlays start opaque; the next check fades them if needed
        watchCover()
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
