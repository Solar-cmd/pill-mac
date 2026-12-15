import AppKit
import Carbon
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    var panel: PillPanel!
    var host: NSHostingView<PillView>!
    let doubleShift = DoubleShiftDetector()
    var selfTestWatch: AnyCancellable?

    // Cursor following
    var displayLink: CADisplayLink?
    var lastTick: CFTimeInterval = 0
    var pillSize = Metrics.emptySize
    var pillTopLeft = NSPoint.zero
    var settledFrames = 0
    var mouseMonitor: Any?
    /// Global monitors never see events sent to Pill's own windows (the demo window), so each
    /// watcher also has a local monitor for those.
    var localMouseMonitor: Any?
    var localClickMonitor: Any?
    var termSource: DispatchSourceSignal?
    /// Whether your typing goes to the pill. Tracked here because a non-activating panel can
    /// still report itself as key after you click into another app.
    var pillHasKeys = false
    /// Borrows keystrokes for the pill without taking focus (needs Accessibility).
    var keyCapture: KeyCapture!
    var askedForTrust = false
    var clickMonitor: Any?
    /// Clicking anywhere hands the keyboard back (off in self-tests, so your clicks can't disturb them).
    var releasesKeysOnClick = false
    /// Claude's cursor and agent tasks (/work). Main-thread only, like everything here.
    var agent: AgentController!
    /// Tasks running beside the main one (see AppDelegate+Parallel).
    var sideAgents: [AgentController] = []
    /// /nodelay with the demo open: side tasks with Claude already started, one per demo task.
    var sideWarm: [AgentController] = []
    var demoCloseWatch: NSObjectProtocol?
    /// Whose approval or question the pill shows, and the ones waiting their turn.
    var promptOwner: AgentController?
    var promptQueue: [(owner: AgentController, show: () -> Void)] = []
    /// While borrowing keys: watches for a password field turning on secure input.
    var secureInputTimer: Timer?
    static let secureInputNote = "A password field has secure input on, so Pill took the keyboard this time. Click back into your app when you're done."
    var followCursor = true
    let cursorGap = CGSize(width: 18, height: 16)   // pill corner offset from the pointer

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        ClaudeRunner.resolveInBackground()   // the login-shell PATH lookup never runs on the main thread
        LocalRunner.killStrayServers()   // left over from a force-quit
        keyCapture = KeyCapture()
        keyCapture.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }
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
        MainActor.assumeIsolated {
            agent = AgentController()
            agent.onStep = { [weak self] text in
                self?.state.agentStep(text)
                DemoLog.post(text, task: "Pill")
            }
            agent.onDone = { [weak self] text, success in
                self?.state.agentDone(text, success: success)
                MainActor.assumeIsolated { DemoWindow.current?.workFinished(stopped: false) }
            }
            // An approval or question takes the keyboard back (without focus), so ↩ and ⎋ answer
            // it even after Claude brought another app forward or you clicked elsewhere.
            agent.onApproval = { [weak self] approval, _ in
                guard let self else { return }
                self.showPrompt(from: self.agent) { self.state.showApproval(approval) }
            }
            agent.onQuestion = { [weak self] question, _ in
                guard let self else { return }
                self.showPrompt(from: self.agent) { self.state.showQuestion(question) }
            }
            agent.onPromptCleared = { [weak self] in
                guard let self else { return }
                self.promptQueue.removeAll { $0.owner === self.agent }
                if self.promptOwner === self.agent || self.promptOwner == nil { self.promptAnswered() }
            }
            agent.pillHasKeys = { [weak self] in self?.pillHasKeys ?? false }
            agent.onPaused = { [weak self] paused in self?.state.agentPaused(paused) }
            agent.onProgress = { [weak self] step, limit in self?.state.agentProgress(step, of: limit) }
        }
        state.onAgentTask = { [weak self] mode, goal, followUp in
            MainActor.assumeIsolated {
                guard let self else { return false }
                return self.agent.start(mode, goal: goal, followUp: followUp)
            }
        }
        state.onStopAgent = { [weak self] in
            MainActor.assumeIsolated {
                // Only a task that's running was stopped: a fresh pill clears through here too.
                if self?.agent.isRunning == true { DemoWindow.current?.workFinished(stopped: true) }
                self?.agent.stop()
            }
        }
        // /demo: its tasks run as /work pinned to the demo window, with the pill showing progress.
        state.onOpenDemo = { [weak self] in
            MainActor.assumeIsolated {
                // /nodelay: Run all's first task shouldn't wait for Claude to start.
                defer { if Settings.noDelay { self?.agent.prewarm(nonstop: true); self?.prewarmSideTasks() } }
                DemoWindow.open { goal, nonstop in
                    guard let self else { return false }
                    self.agent.nonstopNext = nonstop
                    self.present(focus: false)
                    let normal = self.agent.target
                    self.agent.target = { AgentTarget(pid: getpid(), windowTitle: DemoWindow.title) }
                    self.state.startAgent(.work, goal: goal)
                    self.agent.target = normal
                    self.agent.nonstopNext = false
                    // Run all: the next task's Claude starts while this one works.
                    if nonstop, self.state.isLoading { self.agent.prewarm(nonstop: true) }
                    return self.state.isLoading
                } onRunSide: { [weak self] goal, windowTitle, label, done in
                    guard let self else { return false }
                    return self.startSideTask(goal: goal, target: AgentTarget(pid: getpid(), windowTitle: windowTitle),
                                              nonstop: true, label: label) { text, _ in
                        done(text == AppDelegate.stoppedByYou)
                    } != nil
                }
            }
        }
        // Esc on a running task and /stop: side tasks stop too (a fresh pill never stops them).
        state.onWarmUp = { [weak self] in MainActor.assumeIsolated { self?.agent.prewarm() } }
        state.onStopAll = { [weak self] in
            MainActor.assumeIsolated {
                DemoWindow.current?.parallel?.stopAll()
                self?.stopSideTasks()
            }
        }
        state.agentRunning = { [weak self] in
            MainActor.assumeIsolated { (self?.agent.isRunning ?? false) || (self?.runningSideTasks ?? 0) > 0 }
        }
        state.onResumeAgent = { [weak self] in
            MainActor.assumeIsolated {
                guard let agent = self?.agent else { return "Not ready." }
                if agent.isRunning { agent.resumeFromPause(); return "Claude is already working; carrying on." }
                return agent.resume()
            }
        }
        // Answers go to the task whose prompt is showing; then the next waiting prompt shows.
        state.onApprovalAnswer = { [weak self] a in
            MainActor.assumeIsolated {
                guard let self else { return }
                (self.promptOwner ?? self.agent).answerApproval(a)
                self.promptAnswered()
            }
        }
        state.onQuestionAnswer = { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                (self.promptOwner ?? self.agent).answerQuestion(t)
                self.promptAnswered()
            }
        }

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

        doubleShift.onTrigger = { [weak self] in self?.toggle() }
        doubleShift.start()

        // Timed Run all with real Claude, in the demo window only (pair with --no-screen); writes a report.
        if let i = CommandLine.arguments.firstIndex(of: "--demorun"), i + 1 < CommandLine.arguments.count {
            let out = CommandLine.arguments[i + 1]
            MainActor.assumeIsolated {
                state.onOpenDemo?()
                // --record <file.mov>: film the demo window (Pill's own windows only) for a video.
                var recorder: DemoRecorder?
                if let r = CommandLine.arguments.firstIndex(of: "--record"), r + 1 < CommandLine.arguments.count,
                   let window = DemoWindow.current {
                    let rec = DemoRecorder()
                    recorder = rec
                    let url = URL(fileURLWithPath: CommandLine.arguments[r + 1])
                    Task { @MainActor in
                        do { try await rec.start(window: window, to: url) } catch { print("DEMORECORD failed: \(error)") }
                    }
                }
                let finish = { (text: String) in
                    let log = DemoLog.shared.lines.joined(separator: "\n")
                    try? (text + "\n\n" + log + "\n").write(toFile: out, atomically: true, encoding: .utf8)
                    if let recorder { recorder.stop { NSApp.terminate(nil) } } else { NSApp.terminate(nil) }
                }
                // With --record, hold the finished window on screen a little longer for the video.
                let hold = recorder == nil ? 0.5 : 2.5
                DemoWindow.current?.onRunAllFinished = { text in DispatchQueue.main.asyncAfter(deadline: .now() + hold) { finish(text) } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 600) { finish("timed out after 10 minutes") }
                // --parallel: Run all in parallel instead (give the ready Claudes a moment to start).
                if CommandLine.arguments.contains("--parallel") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { DemoWindow.current?.runAllParallel() }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { DemoWindow.current?.runAll() }
                }
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--demochoose"), i + 1 < CommandLine.arguments.count {
            MainActor.assumeIsolated { runDemoChooseTest(out: CommandLine.arguments[i + 1]) }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--demomenuprobe"), i + 1 < CommandLine.arguments.count {
            MainActor.assumeIsolated { DemoWindow.menuProbe(out: CommandLine.arguments[i + 1]) }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--demoprobe"), i + 1 < CommandLine.arguments.count {
            MainActor.assumeIsolated { DemoWindow.probe(out: CommandLine.arguments[i + 1]) }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--craprobe"), i + 1 < CommandLine.arguments.count {
            runCraProbe(out: CommandLine.arguments[i + 1])
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--appmap"), i + 2 < CommandLine.arguments.count {
            runAppMap(CommandLine.arguments[i + 1], out: CommandLine.arguments[i + 2])
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--agentprobe"), i + 1 < CommandLine.arguments.count {
            runAgentProbe(CommandLine.arguments[i + 1])
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--agenttest") {
            runAgentTest(Array(CommandLine.arguments[(i + 1)...]))
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--selftest") {
            runSelfTest(Array(CommandLine.arguments[(i + 1)...]))
            return
        }

        // Switching apps or clicking anywhere hands the keyboard back; the pill stays visible.
        // (Not in self-tests, so your own clicks can't disturb them.)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.processIdentifier != ProcessInfo.processInfo.processIdentifier { self?.releaseKeyboard() }
        }
        releasesKeysOnClick = true

        // No Dock or menu bar icon, so open once on launch to show it's running.
        present()
        state.answer = "Pill is running. Double-tap Shift anytime to ask. Type /help for settings, /quit to quit."
        if !KeyCapture.isTrusted {
            state.answer += "\n\nTo type here without switching focus from your app, allow Pill in System Settings → Privacy & Security → Accessibility, then reopen Pill. Until then, Pill takes the keyboard while it's open."
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        keyCapture?.stop()
        MainActor.assumeIsolated { agent?.stop(); agent?.dropWarm(); stopSideTasks(); dropSideWarm() }
        state.saveLastChat()
        state.claude.discardWarm()
        state.local.shutdown()
    }

    /// Hidden main menu so ⌘C / ⌘V / ⌘X / ⌘A / ⌘Z work in the text field.
    func installEditMenu() {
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

    func toggle() {
        if panel.isVisible && state.isShown {
            // Open and typing → close. Open but you clicked away → take the keyboard back.
            let typingHere = pillHasKeys && (state.keysWithoutFocus || panel.isKeyWindow)
            if typingHere { hide() } else { focus() }
        } else {
            present()
        }
    }

    func present(focus takeFocus: Bool = true) {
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
        panel.orderFrontRegardless()       // never activates Pill or makes the panel key
        if takeFocus { focus() }
        displayLink?.isPaused = !followCursor
        watchMouse(followCursor)
        doubleShift.recheck(retry: true)   // e.g. Accessibility was just granted
        state.prepare()   // start Claude (or the local model) while you type
        DispatchQueue.main.async {
            self.panel.alphaValue = 1
            withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { self.state.isShown = true }
        }
    }

    /// Directs typing at the pill. With Accessibility, keystrokes are borrowed through an event
    /// tap and the app you're in keeps its focus; without it, the panel becomes the key window.
    func focus() {
        askForTrustOnce()
        pillHasKeys = true
        if releasesKeysOnClick { watchClicks(true) }
        panel.makeFirstResponder(state.textView)
        // Secure input (a focused password field) hides keystrokes from event taps, so they'd go
        // to that field instead. Take the keyboard then, and say why.
        let secure = IsSecureEventInputEnabled()
        if !secure, KeyCapture.isTrusted, keyCapture.start() {
            panel.allowsKey = false
            state.keysWithoutFocus = true
            caretView?.drawsCaretWithoutFocus = true
            watchSecureInput()
        } else {
            takeKeyboard()
            if secure && KeyCapture.isTrusted { state.notice(Self.secureInputNote) }
        }
    }

    /// The fallback: the panel becomes the key window (Pill still doesn't activate).
    func reclaimKeys() {
        guard state.isShown, !pillHasKeys else { return }
        focus()
    }

    func takeKeyboard() {
        keyCapture.stop()
        secureInputTimer?.invalidate()
        secureInputTimer = nil
        state.keysWithoutFocus = false
        caretView?.drawsCaretWithoutFocus = false
        panel.allowsKey = true
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(state.textView)
    }

    /// Secure input can turn on while you type (a password prompt appears), so check while borrowing.
    func watchSecureInput() {
        secureInputTimer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.pillHasKeys, self.state.keysWithoutFocus, IsSecureEventInputEnabled() else { return }
            self.takeKeyboard()
            self.state.notice(Self.secureInputNote)
        }
        RunLoop.main.add(t, forMode: .common)
        secureInputTimer = t
    }

    /// Hands the keyboard back to the app you're in; the pill stays where it is.
    func releaseKeyboard() {
        guard pillHasKeys else { return }
        keyCapture.stop()
        secureInputTimer?.invalidate()
        secureInputTimer = nil
        pillHasKeys = false
        watchClicks(false)
        state.keysWithoutFocus = false
        caretView?.drawsCaretWithoutFocus = false
        if panel.isKeyWindow { panel.resignKey() }
    }

    func askForTrustOnce() {
        guard !KeyCapture.isTrusted, !askedForTrust else { return }
        askedForTrust = true
        KeyCapture.requestTrust()
    }

    var caretView: CaretTextView? { state.textView as? CaretTextView }

    /// A key-down borrowed by the event tap. Returns true when the pill used it (it's swallowed);
    /// false lets it through to the app you're in.
    func handleKey(_ event: NSEvent) -> Bool {
        guard pillHasKeys, state.isShown, let tv = state.textView else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Arrows, Home/End, Page Up/Down and Forward Delete carry the Fn flag too.
        let navigation: Set<CGKeyCode> = [115, 116, 117, 119, 121, 123, 124, 125, 126]

        if flags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": tv.copy(nil); return true
            case "v": tv.paste(nil); return true
            case "x": tv.cut(nil); return true
            case "a": tv.selectAll(nil); return true
            case "z":
                if flags.contains(.shift) { tv.undoManager?.redo() } else { tv.undoManager?.undo() }
                return true
            default: break
            }
            // ⌘←/→/↑/↓ and ⌘Delete edit the text like in any field; other ⌘ shortcuts go to your app.
            if !navigation.contains(event.keyCode) && event.keyCode != 51 { return false }
        }
        if flags.contains(.control) { return false }
        if flags.contains(.function) && !navigation.contains(event.keyCode) { return false }   // F-keys

        KeyRouting.modifiers = flags
        tv.keyDown(with: event)
        KeyRouting.modifiers = []
        return true
    }

    func hide() {
        state.saveLastChat()
        releaseKeyboard()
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
            self.watchMouse(false)
        }
    }

    /// Mouse movement can be watched without any permission; it resumes tracking after a pause.
    /// Only while the pill is out and following the pointer, so moving the mouse costs nothing otherwise.
    func watchMouse(_ on: Bool) {
        if on, mouseMonitor == nil {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            ) { [weak self] _ in self?.wakeTracking() }
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            ) { [weak self] e in
                if e.window !== self?.panel { self?.wakeTracking() }
                return e
            }
        } else if !on, let m = mouseMonitor {
            NSEvent.removeMonitor(m)
            mouseMonitor = nil
            if let l = localMouseMonitor { NSEvent.removeMonitor(l) }
            localMouseMonitor = nil
        }
    }

    /// A click anywhere hands the keyboard back; watched only while the pill holds it.
    func watchClicks(_ on: Bool) {
        if on, clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in self?.releaseKeyboard() }
            localClickMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] e in
                if e.window !== self?.panel { self?.releaseKeyboard() }   // a click in the pill keeps its keys
                return e
            }
        } else if !on, let m = clickMonitor {
            NSEvent.removeMonitor(m)
            clickMonitor = nil
            if let l = localClickMonitor { NSEvent.removeMonitor(l) }
            localClickMonitor = nil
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

    func wakeTracking() {
        guard followCursor, panel != nil, panel.isVisible, let link = displayLink, link.isPaused else { return }
        settledFrames = 0
        lastTick = 0
        link.isPaused = false
    }

    /// Eases the pill's own top-left corner toward a spot just off the pointer. Near the right
    /// or bottom edge it switches to the other side of the pointer; because only this one point
    /// is eased, the switch is a smooth slide rather than a jump. The pill always stays on screen.
    @discardableResult
    func updatePlacement(snap: Bool, dt: CFTimeInterval = 1.0 / 60) -> Bool {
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
        let flipY = state.hintsOpen && !state.commandHints.isEmpty ? state.flipY : (state.flipY ? !roomyBelow : !fitsBelow)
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

    func applySettings() {
        panel.apply(hideFromCapture: Settings.hideFromCapture, aboveEverything: Settings.aboveEverything)
        state.refreshHints()
        MainActor.assumeIsolated { agent?.cursor.includeInCapture = Settings.cursorInCapture }
    }

    func after(_ s: TimeInterval, _ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: block)
    }

}
