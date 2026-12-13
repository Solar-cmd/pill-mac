import AppKit
import ScreenCaptureKit

// Part of `--agenttest`: Claude's cursor and the pointing tools, in Pill's test window.
// Checks the cursor lands where it should on every display, that it shows in the user's own
// captures only when allowed, and never in what Pill sends Claude.
extension AppDelegate {
    @MainActor
    func runCursorTest(session: AgentSession, client: MCPTestClient, window: AgentTestWindow) async {
        let cursor = agent.cursor
        let router = session.router
        cursor.speed = .fast

        // Point mode lists only the read-only tools and refuses click outright.
        router.allowed = ToolRouter.pointTools
        let list = await client.rpc("tools/list", [:])
        let names = ((list?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        let click = await client.rpc("tools/call", ["name": "click", "arguments": ["element_id": "e1"]])
        print("SELFTEST cursor point-tools=\(names) click-refused=\(click == nil)")

        // Highlight the button; the cursor should go to its center, on the window's display.
        let seen = await client.tool("observe", [:])
        let press = (seen.json?["elements"] as? [[String: Any]] ?? []).first { $0["title"] as? String == "Press me" }
        let id = press?["id"] as? String ?? "-"
        let badAim = await client.tool("highlight", ["element_id": id, "x": 1])
        let lit = await client.tool("highlight", ["element_id": id, "label": "Press me", "ms": 6000])
        let space = CoordinateSpace.current
        guard let f = Self.rect(lit.json?["highlighted"]) else {
            print("SELFTEST cursor highlight-failed [\(lit.text)] [\(badAim.text)]")
            return
        }
        let center = CGPoint(x: f.midX, y: f.midY)
        let pos = cursor.position ?? .zero
        let screen = space.screenIndex(containingAppKit: space.appKit(fromTopLeft: center)) ?? -1
        print("SELFTEST cursor highlight error=\(lit.isError) bad-aim=[\(badAim.text)] on-target=\(hypot(pos.x - center.x, pos.y - center.y) < 1) screen=\(screen) visible=\(cursor.visibleScreens) presses=\(window.presses)")

        // The ring is drawn (overlay render), the window server shows it to the user's own
        // captures when allowed, and never in Pill's captures for Claude.
        let ringArea = f.insetBy(dx: -10, dy: -10)
        let drawn = cursor.snapshot(screen: screen).flatMap { img -> Int? in
            let sf = space.topLeft(fromAppKit: space.screens[screen])
            return Self.orange(in: img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                               region: ringArea.offsetBy(dx: -sf.minX, dy: -sf.minY), scale: 1)
        } ?? -1
        // A close-up of the ring and cursor, for looking at the design.
        if let i = CommandLine.arguments.firstIndex(of: "--agenttest"), i + 1 < CommandLine.arguments.count,
           let img = cursor.snapshot(screen: screen, scale: 3)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let sf = space.topLeft(fromAppKit: space.screens[screen])
            let crop = f.insetBy(dx: -40, dy: -50).offsetBy(dx: -sf.minX, dy: -sf.minY)
                .applying(CGAffineTransform(scaleX: 3, y: 3))
            if let part = img.cropping(to: crop) {
                let rep = NSBitmapImageRep(cgImage: part)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]).appendingPathComponent("cursor.png"))
            }
        }
        try? await Task.sleep(for: .milliseconds(250))
        cursor.includeInCapture = true
        let shared = await Self.captureOrange(ringArea, excludePill: false)
        cursor.includeInCapture = false
        try? await Task.sleep(for: .milliseconds(250))
        let hidden = await Self.captureOrange(ringArea, excludePill: false)
        cursor.includeInCapture = true
        try? await Task.sleep(for: .milliseconds(250))
        let forClaude = await Self.captureOrange(ringArea, excludePill: true)
        let winFrame = space.topLeft(fromAppKit: window.frame)
        let windowShot = WindowGrab.jpeg(pid: getpid(), frame: winFrame)
            .flatMap { NSImage(data: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        let inWindowShot = windowShot.map { Self.orange(in: $0, region: CGRect(x: 0, y: 0, width: $0.width, height: $0.height), scale: 1) } ?? -1
        print("SELFTEST cursor capture drawn=\(drawn > 20) user-capture=\(shared > 20) hidden-when-off=\(hidden == 0) screen-for-claude=\(forClaude) window-for-claude=\(inWindowShot)")

        // Every display: the cursor shows on that one only, and crossing fades between them.
        var landed: [String] = []
        let before = cursor.crossings
        for (i, s) in space.screens.enumerated() {
            let target = space.topLeft(fromAppKit: CGPoint(x: s.midX.rounded(), y: s.midY.rounded()))
            let r = await client.tool("move", ["x": Int(target.x), "y": Int(target.y)])
            let p = cursor.position ?? .zero
            landed.append("\(i):scale\(Int(space.scales[i]))=\(!r.isError && p == target && cursor.visibleScreens == [i])")
        }
        let offScreen = await client.tool("move", ["x": 99_999, "y": 99_999])
        print("SELFTEST cursor displays=\(space.screens.count) landed=\(landed) crossings=\(cursor.crossings - before) off-screen=[\(offScreen.text)]")

        // Gone when done: no windows left, nothing animating.
        cursor.hide(after: 0)
        try? await Task.sleep(for: .milliseconds(700))
        // Whatever of yours is behind the test window may have orange in it: compare with the
        // same capture once the cursor is gone.
        let baseline = await Self.captureOrange(ringArea, excludePill: true)
        print("SELFTEST cursor hidden overlays=\(cursor.overlayCount) screen-for-claude-vs-baseline=\(forClaude - baseline)")

        // Real input vs Pill's own: zero-length scrolls (no effect anywhere), one tagged.
        let monitor = RealInputMonitor()
        let tapped = monitor.start()
        for tagged in [true, false] {
            if let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0) {
                (tagged ? PillEvent.tagged(e) : e).post(tap: .cgSessionEventTap)
            }
            try? await Task.sleep(for: .milliseconds(150))
            if tagged { print("SELFTEST cursor input tap=\(tapped) own=\(monitor.ownEventsSeen) real-after-own=\(monitor.lastRealInput != nil)") }
        }
        print("SELFTEST cursor input real=\(monitor.lastRealInput != nil)")
        monitor.stop()
    }

    private static func rect(_ v: Any?) -> CGRect? {
        guard let a = v as? [Int], a.count == 4 else { return nil }
        return CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
    }

    /// Captures a global top-left rectangle of the screen and counts Claude-orange pixels.
    @MainActor
    private static func captureOrange(_ area: CGRect, excludePill: Bool) async -> Int {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return -1 }
        let center = CGPoint(x: area.midX, y: area.midY)
        guard let display = content.displays.first(where: { $0.frame.contains(center) }) else { return -1 }
        let me = excludePill ? content.applications.filter { $0.processID == getpid() } : []
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let local = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        let scale = CGFloat(filter.pointPixelScale)
        config.sourceRect = local
        config.width = Int(local.width * scale)
        config.height = Int(local.height * scale)
        config.showsCursor = false
        guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return -1 }
        return orange(in: img, region: CGRect(x: 0, y: 0, width: img.width, height: img.height), scale: 1)
    }

    /// Pixels close to #D97757 in a region (image pixels, top-left origin).
    static func orange(in image: CGImage?, region: CGRect, scale: CGFloat) -> Int {
        guard let image else { return -1 }
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return -1 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let r = region.applying(CGAffineTransform(scaleX: scale, y: scale)).intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !r.isNull else { return 0 }
        var n = 0
        for y in Int(r.minY)..<Int(r.maxY) {
            for x in Int(r.minX)..<Int(r.maxX) {
                let i = (y * w + x) * 4
                if px[i + 3] > 200, abs(Int(px[i]) - 217) < 30, abs(Int(px[i + 1]) - 119) < 30, abs(Int(px[i + 2]) - 87) < 30 { n += 1 }
            }
        }
        return n
    }
}
