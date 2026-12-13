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
    private var settledFrames = 0
    private var mouseMonitor: Any?
    private var termSource: DispatchSourceSignal?
    /// Whether your typing goes to the pill. Tracked here because a non-activating panel can
    /// still report itself as key after you click into another app.
    private var pillHasKeys = false
    private var followCursor = true
    private let cursorGap = CGSize(width: 18, height: 16)   // pill corner offset from the pointer

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        LocalRunner.killStrayServers()   // left over from a force-quit
        // Clicking into another app takes the keyboard away from the pill.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier != ProcessInfo.processInfo.processIdentifier { self?.pillHasKeys = false }
        }
        // `kill` / `pkill` from Terminal: clean up child processes before exiting.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { [weak self] in
            self?.state.claude.discardWarm()
            self?.state.local.shutdown()
            exit(0)
        }
        src.resume()
        termSource = src

        panel = PillPanel()
        panel.onCancel = { [weak self] in self?.hide() }
        state.onEscape = { [weak self] in self?.hide() }
        state.onSettingsChanged = { [weak self] in self?.applySettings() }

        host = NSHostingView(rootView: PillView(state: state) { [weak self] size in
            self?.pillSize = size
            self?.wakeTracking()
        })
        host.sizingOptions = []
        panel.contentView = host
        // Fixed transparent canvas: only the pill inside it animates.
        panel.setContentSize(Metrics.canvasSize)
        applySettings()

        let link = host.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        displayLink = link
        // Mouse movement can be watched without any permission; it resumes tracking after a pause.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        ) { [weak self] _ in self?.wakeTracking() }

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
        state.saveLastChat()
        state.claude.discardWarm()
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
            // Open and typing → close. Open but you clicked away → take the keyboard back.
            if pillHasKeys && panel.isKeyWindow { hide() } else { focus() }
        } else {
            present()
        }
    }

    private func present(focus takeFocus: Bool = true) {
        state.reset()
        state.isShown = false
        pillSize = Metrics.emptySize           // don't place using the previous answer's size
        // Grab what's highlighted in the app you're in, off the main thread (AX can be slow).
        DispatchQueue.global(qos: .userInitiated).async {
            let sel = Selection.read()
            DispatchQueue.main.async { self.state.selectionAtOpen = sel }
        }
        updatePlacement(snap: true)
        // Draw the empty pill before the window appears, and keep the window invisible until
        // then, so the previous pill's last frame can't flash on screen.
        panel.alphaValue = 0
        host.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        if takeFocus {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(state.textView)
            pillHasKeys = true
        } else {
            panel.orderFrontRegardless()   // self-test: never take the user's keyboard
        }
        displayLink?.isPaused = !followCursor
        state.prepare()   // start Claude (or the local model) while you type
        DispatchQueue.main.async {
            self.panel.alphaValue = 1
            withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { self.state.isShown = true }
        }
    }

    private func focus() {
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(state.textView)
        pillHasKeys = true
    }

    private func hide() {
        state.saveLastChat()
        pillHasKeys = false
        state.cancel()
        state.idle()
        withAnimation(.easeIn(duration: 0.14)) { state.isShown = false }
        after(0.15) {
            guard !self.state.isShown else { return }
            // Clear and redraw while invisible, so the window holds an empty frame, not the old answer.
            self.state.reset()
            self.host.layoutSubtreeIfNeeded()
            self.panel.displayIfNeeded()
            self.panel.orderOut(nil)
            self.displayLink?.isPaused = true
        }
    }

    // MARK: Cursor following

    @objc private func tick(_ link: CADisplayLink) {
        let dt = lastTick == 0 ? 1.0 / 60 : min(link.timestamp - lastTick, 0.1)
        lastTick = link.timestamp
        let settled = updatePlacement(snap: false, dt: dt)
        // Once the pill has caught up and stayed put, stop per-frame work until the mouse moves.
        settledFrames = settled ? settledFrames + 1 : 0
        if settledFrames > 20 { link.isPaused = true }
    }

    private func wakeTracking() {
        guard followCursor, panel != nil, panel.isVisible, let link = displayLink, link.isPaused else { return }
        settledFrames = 0
        lastTick = 0
        link.isPaused = false
    }

    /// Eases the pill's own top-left corner toward a spot just off the pointer. Near the right
    /// or bottom edge it switches to the other side of the pointer; because only this one point
    /// is eased, the switch is a smooth slide rather than a jump. The pill always stays on screen.
    @discardableResult
    private func updatePlacement(snap: Bool, dt: CFTimeInterval = 1.0 / 60) -> Bool {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? .zero
        let w = pillSize.width, h = pillSize.height
        let gap = cursorGap

        // Which side of the pointer, with hysteresis so it doesn't flicker at the edge.
        let fitsRight = mouse.x + gap.width + w <= vf.maxX - 8
        let roomyRight = mouse.x + gap.width + w <= vf.maxX - 60
        let flipX = state.flipX ? !roomyRight : !fitsRight
        let fitsBelow = mouse.y - gap.height - h >= vf.minY + 8
        let roomyBelow = mouse.y - gap.height - h >= vf.minY + 60
        // While the command list is open, don't jump above/below the cursor; the clamp below
        // just slides the pill up if the list would run off the bottom.
        let flipY = !state.commandHints.isEmpty ? state.flipY : (state.flipY ? !roomyBelow : !fitsBelow)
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
        return pillTopLeft.x == left && pillTopLeft.y == top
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
        if args.contains("--typing") {
            // Types a sentence key by key (like a person) and samples the text view's line count
            // at 240 Hz: a single-line sentence briefly showing 2 lines is the wrap flicker.
            panel.allowsKey = true
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(state.textView)
            let sentence = Array("what is the population of the largest city in japan")
            var i = 0, samples = 0, wrapped = 0, maxLines = 0
            let sampler = Timer(timeInterval: 1.0 / 240, repeats: true) { _ in
                guard let tv = self.state.textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
                lm.ensureLayout(for: tc)
                var lines = 0
                lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(for: tc)) { _, _, _, _, _ in lines += 1 }
                samples += 1
                maxLines = max(maxLines, lines)
                let fits = Metrics.width(tv.string, font: Metrics.inputFont) + 12 <= Metrics.maxInner - Metrics.chipWidth(self.state.chip)
                if lines > 1 && fits { wrapped += 1 }
            }
            RunLoop.main.add(sampler, forMode: .common)
            Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { t in
                guard i < sentence.count else {
                    t.invalidate()
                    self.after(0.6) {
                        sampler.invalidate()
                        print("SELFTEST typing samples=\(samples) wrapped-samples=\(wrapped) maxLines=\(maxLines) colorSets=\(PillTextField.colorSets)")
                        exit(0)
                    }
                    return
                }
                self.state.textView?.insertText(String(sentence[i]), replacementRange: NSRange(location: NSNotFound, length: 0))
                i += 1
            }
            return
        }
        if args.contains("--selection") {
            after(1.0) {
                print("SELFTEST ax-allowed=\(Selection.isAllowed) frontmost=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")")
                print("SELFTEST selection=\(self.state.selectionAtOpen ?? "-")")
                print("SELFTEST selection-now=\(Selection.read() ?? "-")")
                exit(0)
            }
            return
        }
        if args.contains("--commands") {
            after(0.4) {
                self.state.inputEdited("/")
                self.after(0.5) {
                    self.snapshot("c1-list", dir)
                    print("SELFTEST shown=\(self.state.shownHints.map(\.name)) total=\(self.state.commandHints.count)")
                    for _ in 0..<(ProcessInfo.processInfo.environment["PILL_HINT_STEPS"].flatMap(Int.init) ?? 8) { _ = self.state.moveHint(1) }
                    self.after(0.5) {
                        self.snapshot("c2-scrolled", dir)
                        print("SELFTEST selected=\(self.state.selectedHint?.name ?? "-") shown=\(self.state.shownHints.map(\.name))")
                        self.state.inputEdited("/scr")
                        _ = self.state.completeHint()
                        self.state.inputEdited("what app is this")
                        self.after(0.5) {
                            self.snapshot("c3-chip", dir)
                            print("SELFTEST chip=\(self.state.chip ?? "-") input=\(self.state.input)")
                            self.state.reset()
                            self.state.inputEdited("/long why")
                            print("SELFTEST typed-chip=\(self.state.chip ?? "-") input=\(self.state.input)")
                            _ = self.state.removeChip()
                            print("SELFTEST after-backspace chip=\(self.state.chip ?? "-")")
                            self.state.input = ""
                            self.state.inputEdited("/hide ")
                            self.state.submit()
                            print("SELFTEST hide-toggle=\(Settings.hideFromCapture) msg=\(self.state.answer)")
                            self.state.inputEdited("/hide ")
                            self.state.submit()
                            print("SELFTEST hide-toggle=\(Settings.hideFromCapture)")
                            // Tab tag = one message; Enter = this conversation; saved default untouched.
                            let saved = Settings.model
                            self.state.inputEdited("/opus ")
                            self.state.inputEdited("say hi")
                            self.state.submit()
                            print("SELFTEST oneoff footnote=\(self.state.footnote ?? "-") convo-model=\(self.state.model) saved=\(Settings.model)")
                            self.state.reset()
                            self.state.inputEdited("/haiku")
                            self.state.submitOrComplete()
                            print("SELFTEST enter convo-model=\(self.state.model) saved=\(Settings.model) msg=\(self.state.answer)")
                            self.state.reset()
                            print("SELFTEST after-close convo-model=\(self.state.model) saved-unchanged=\(Settings.model == saved)")
                            self.state.inputEdited("/son")
                            print("SELFTEST defaultable=\(self.state.defaultableCommand ?? "-")")
                            _ = self.state.saveAsDefault()
                            print("SELFTEST shift-enter saved=\(Settings.model) msg=\(self.state.answer) input='\(self.state.input)'")
                            exit(0)
                        }
                    }
                }
            }
            return
        }
        after(0.4) {
            self.snapshot("1-empty", dir)
            self.state.textView?.string = question
            self.state.inputEdited(question)
            let typingDelay = ProcessInfo.processInfo.environment["PILL_TYPING_DELAY"].flatMap(Double.init) ?? 0.4
            self.after(typingDelay) {
                self.snapshot("2-typed", dir)
                let started = Date()
                self.state.submit(forceLocal: forceLocal)
                var ttft: AnyCancellable?
                ttft = self.state.$answer.filter { !$0.isEmpty }.first().sink { _ in
                    print("SELFTEST first-word=\(String(format: "%.2f", Date().timeIntervalSince(started)))s")
                    _ = ttft
                }
                self.after(0.3) { self.snapshot("3-thinking", dir) }
                self.selfTestWatch = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
                    .filter { _ in !self.state.isLoading && self.state.hasAnswer }.first().sink { _ in
                    self.after(0.7) {
                        self.snapshot("4-answer", dir)
                        if args.contains("--scroll") {
                            print("SELFTEST maxScroll=\(Int(self.state.answerMaxScroll)) scrolled=\(self.state.scrollAnswer(by: 220))")
                            self.after(0.6) {
                                self.snapshot("4b-scrolled", dir)
                                print("SELFTEST footnote=\(self.state.footnote ?? "-") words=\(self.state.answer.split(separator: " ").count)")
                                exit(0)
                            }
                            return
                        }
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
                                            self.state.claude.discardWarm()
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
                        print("SELFTEST question-color=\(self.state.textView?.textColor?.alphaComponent ?? -1) dimmed-state=\(self.state.showingAnsweredMessage) sel=\(self.state.textView?.selectedRange().length ?? -1)")
                        self.state.claude.discardWarm()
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
