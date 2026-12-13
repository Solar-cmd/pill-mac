import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = AppState()
    private var panel: PillPanel!
    private var host: NSHostingView<PillView>!
    private let doubleShift = DoubleShiftDetector()
    private var selfTestWatch: AnyCancellable?

    // Cursor following
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var pillSize = Metrics.emptySize
    private var pillTopLeft = NSPoint.zero
    private var windowUnderCursor: NSRect?
    private var frameCount = 0
    private var followCursor = true
    private let cursorGap = CGSize(width: 18, height: 16)   // pill corner offset from the pointer

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()

        panel = PillPanel()
        panel.onCancel = { [weak self] in self?.hide() }
        state.onEscape = { [weak self] in self?.hide() }
        state.onSettingsChanged = { [weak self] in self?.applySettings() }

        host = NSHostingView(rootView: PillView(state: state) { [weak self] size in self?.pillSize = size })
        host.sizingOptions = []
        panel.contentView = host
        // Fixed transparent canvas: only the pill inside it animates.
        panel.setContentSize(Metrics.canvasSize)
        applySettings()

        let link = host.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        displayLink = link

        doubleShift.onTrigger = { [weak self] in self?.toggle() }
        doubleShift.start()

        if let i = CommandLine.arguments.firstIndex(of: "--selftest") {
            runSelfTest(Array(CommandLine.arguments[(i + 1)...]))
            return
        }

        // No Dock or menu bar icon, so open once on launch to show it's running.
        present()
        state.answer = "Pill is running. Double-tap Shift anytime to ask. Type /help for settings, /quit to quit."
    }

    func applicationWillTerminate(_ notification: Notification) {
        state.local.shutdown()
    }

    /// Hidden main menu so ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z work in the text field.
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }

    // MARK: Show / hide

    private func toggle() {
        if panel.isVisible && state.isShown {
            if panel.isKeyWindow { hide() } else { focus() }   // visible but you clicked away: take keys back
        } else {
            present()
        }
    }

    private func present(focus takeFocus: Bool = true) {
        state.reset()
        state.isShown = false
        updatePlacement(snap: true)
        if takeFocus {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(state.textView)
        } else {
            panel.orderFrontRegardless()   // self-test: never take the user's keyboard
        }
        displayLink?.isPaused = !followCursor
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { self.state.isShown = true }
        }
    }

    private func focus() {
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(state.textView)
    }

    private func hide() {
        state.cancel()
        withAnimation(.easeIn(duration: 0.14)) { state.isShown = false }
        after(0.15) {
            guard !self.state.isShown else { return }
            self.panel.orderOut(nil)
            self.displayLink?.isPaused = true
        }
    }

    // MARK: Cursor following

    @objc private func tick(_ link: CADisplayLink) {
        let dt = lastTick == 0 ? 1.0 / 60 : min(link.timestamp - lastTick, 0.1)
        lastTick = link.timestamp
        updatePlacement(snap: false, dt: dt)
    }

    /// Eases the pill's own top-left corner toward a spot just off the pointer. Near the right
    /// or bottom edge it switches to the other side of the pointer; because only this one point
    /// is eased, the switch is a smooth slide rather than a jump. The pill always stays on screen.
    private func updatePlacement(snap: Bool, dt: CFTimeInterval = 1.0 / 60) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let w = pillSize.width, h = pillSize.height
        let gap = cursorGap

        // Keep the pill inside the app window under the cursor (refreshed ~10×/s);
        // fall back to the screen over the desktop or when the window is too small.
        frameCount += 1
        if snap || frameCount % 6 == 0 { windowUnderCursor = Self.appWindow(containing: mouse) }
        var vf = screen?.visibleFrame ?? .zero
        if let win = windowUnderCursor?.intersection(vf), !win.isNull,
           win.width >= w + gap.width + 24, win.height >= h + gap.height + 24 {
            vf = win
        }

        // Which side of the pointer, with hysteresis so it doesn't flicker at the edge.
        let fitsRight = mouse.x + gap.width + w <= vf.maxX - 8
        let roomyRight = mouse.x + gap.width + w <= vf.maxX - 60
        let flipX = state.flipX ? !roomyRight : !fitsRight
        let fitsBelow = mouse.y - gap.height - h >= vf.minY + 8
        let roomyBelow = mouse.y - gap.height - h >= vf.minY + 60
        let flipY = state.flipY ? !roomyBelow : !fitsBelow
        if flipX != state.flipX { state.flipX = flipX }
        if flipY != state.flipY { state.flipY = flipY }

        // Target top-left of the pill, clamped on screen.
        var left = flipX ? mouse.x - gap.width - w : mouse.x + gap.width
        var top = flipY ? mouse.y + gap.height + h : mouse.y - gap.height
        left = min(max(left, vf.minX + 6), vf.maxX - w - 6)
        top = min(max(top, vf.minY + h + 6), vf.maxY - 6)

        if snap {
            pillTopLeft = NSPoint(x: left, y: top)
        } else {
            let k = 1 - exp(-dt * 20)                 // frame-rate independent easing
            pillTopLeft.x += (left - pillTopLeft.x) * k
            pillTopLeft.y += (top - pillTopLeft.y) * k
            if abs(left - pillTopLeft.x) < 0.2 { pillTopLeft.x = left }
            if abs(top - pillTopLeft.y) < 0.2 { pillTopLeft.y = top }
        }

        // The pill sits at the canvas's top-left, inset by the margin.
        let m = Metrics.margin
        let px = screen?.backingScaleFactor ?? 2          // snap to physical pixels, not points
        let origin = NSPoint(x: ((pillTopLeft.x - m) * px).rounded() / px,
                             y: ((pillTopLeft.y + m - Metrics.canvasSize.height) * px).rounded() / px)
        if origin != panel.frame.origin { panel.setFrameOrigin(origin) }
    }

    /// Frame (Cocoa coordinates) of the frontmost normal app window containing `point`.
    /// Window positions are readable without any permission.
    private static func appWindow(containing point: NSPoint) -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let me = ProcessInfo.processInfo.processIdentifier
        for info in list {   // front to back
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != me,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let dict = info[kCGWindowBounds as String] as! CFDictionary?,
                  let r = CGRect(dictionaryRepresentation: dict),
                  r.width > 80, r.height > 60 else { continue }
            let rect = NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
            if rect.contains(point) { return rect }
        }
        return nil
    }

    private func applySettings() {
        panel.apply(hideFromCapture: Settings.hideFromCapture, aboveEverything: Settings.aboveEverything)
    }

    // MARK: Self-test (no screen-recording permission needed)
    // Pill.app/Contents/MacOS/Pill --selftest <out-dir> "<question>" [--local]
    // Saves PNGs of the pill (drawn by the app itself) and prints frames + the answer.

    private func runSelfTest(_ args: [String]) {
        let dir = URL(fileURLWithPath: args.first ?? NSTemporaryDirectory())
        let question = args.count > 1 ? args[1] : "Why is the sky blue?"
        let forceLocal = args.contains("--local")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        followCursor = false
        panel.allowsKey = false
        present(focus: false)
        after(0.4) {
            self.snapshot("1-empty", dir)
            self.state.textView?.string = question
            self.state.inputEdited(question)
            self.after(0.4) {
                self.snapshot("2-typed", dir)
                let started = Date()
                self.state.submit(forceLocal: forceLocal)
                self.after(0.3) { self.snapshot("3-thinking", dir) }
                self.selfTestWatch = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
                    .filter { _ in !self.state.isLoading && self.state.hasAnswer }.first().sink { _ in
                    self.after(0.7) {
                        self.snapshot("4-answer", dir)
                        if let i = args.firstIndex(of: "--then"), i + 1 < args.count {
                            print("SELFTEST first=\(self.state.answer)")
                            let follow = args[i + 1]
                            self.state.textView?.string = follow
                            self.state.inputEdited(follow)
                            self.after(0.5) {
                                self.snapshot("5-replying", dir)
                                self.state.submit(forceLocal: forceLocal)
                                self.selfTestWatch = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
                                    .filter { _ in !self.state.isLoading && self.state.hasAnswer }.first().sink { _ in
                                        self.after(0.7) {
                                            self.snapshot("6-followup", dir)
                                            print("SELFTEST history=\(self.state.history.count)")
                                            print("SELFTEST followup=\(self.state.error ?? self.state.answer)")
                                            self.state.local.shutdown()
                                            exit(0)
                                        }
                                    }
                            }
                            return
                        }
                        print("SELFTEST seconds=\(String(format: "%.1f", Date().timeIntervalSince(started)))")
                        print("SELFTEST footnote=\(self.state.footnote ?? "-")")
                        print("SELFTEST error=\(self.state.error ?? "-")")
                        print("SELFTEST answer=\(self.state.answer)")
                        self.state.local.shutdown()
                        exit(0)
                    }
                }
            }
        }
    }

    private func after(_ s: TimeInterval, _ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: block)
    }

    private func snapshot(_ name: String, _ dir: URL) {
        guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        print("SELFTEST \(name) frame=\(Int(panel.frame.width))x\(Int(panel.frame.height)) key=\(panel.isKeyWindow)")
    }
}
