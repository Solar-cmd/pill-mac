import AppKit

/// `/demo`: a plain benchmark window of ten fake everyday tasks, easy to hard. Each screen grades
/// itself; "Run with Claude" gives the task to /work in this window, and "Run all" does every task
/// in turn and keeps the score. Nothing here is real: no mail is sent, nothing is bought.
@MainActor
final class DemoWindow: NSWindow {
    static let title = "Pill Demo"
    /// The open demo window, if /demo was used.
    private(set) static var current: DemoWindow?
    static func open(onRun: @escaping (_ goal: String, _ nonstop: Bool) -> Bool, onRunSide: @escaping SideRun) {
        let w = current ?? DemoWindow()
        current = w
        w.onRun = onRun
        w.onRunSide = onRunSide
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// Starts /work on a goal in this window; true if it started.
    var onRun: ((_ goal: String, _ nonstop: Bool) -> Bool)?
    /// Starts a task beside others (Run all in parallel), in the window titled `windowTitle`;
    /// `done` gets whether it was stopped. False if it couldn't start (too many running).
    typealias SideRun = (_ goal: String, _ windowTitle: String, _ label: String, _ done: @escaping (_ stopped: Bool) -> Void) -> Bool
    var onRunSide: SideRun?
    /// Run all in parallel: task windows open, tasks waiting their turn.
    var parallel: DemoParallel?

    private(set) var index = 0
    var screens: [DemoScreen] = DemoScreens.all()
    var results: [Int: (pass: Bool, seconds: Int)] = [:]
    private var runningIndex: Int?
    var runStarted = Date()
    private var runningAll = false

    private let picker = NSPopUpButton()
    private let taskLabel = NSTextField(wrappingLabelWithString: "")
    let resultLabel = NSTextField(labelWithString: "")
    private let scoreLabel = NSTextField(labelWithString: "")
    let body = NSView()
    /// Stopwatch: this task's time while Claude works, and the whole Run all's.
    let stopwatch = NSTextField(labelWithString: "0:00.0")
    private let totalWatch = NSTextField(labelWithString: "")
    private var ticker: Timer?
    var runAllStarted: Date?
    /// The toolbar's controls, disabled while Claude works so it can't change task or reset.
    var topControls: [NSControl] = []
    /// The log sidebar (below the stopwatch, right of the task screen).
    private let logView = NSTextView()
    private let logScroll = NSScrollView()

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 720),
                   styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        title = Self.title
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true   // so the pill can follow the pointer over this window
        minSize = NSSize(width: 1300, height: 640)

        picker.target = self
        picker.action = #selector(picked)
        let prev = NSButton(title: "Previous", target: self, action: #selector(previous))
        let next = NSButton(title: "Next", target: self, action: #selector(nextTask))
        let run = NSButton(title: "Run with Claude", target: self, action: #selector(runOne))
        let runAll = NSButton(title: "Run all nonstop", target: self, action: #selector(runEvery))
        let runParallel = NSButton(title: "Run all in parallel", target: self, action: #selector(runAllParallel))
        let check = NSButton(title: "Check", target: self, action: #selector(checkNow))
        let reset = NSButton(title: "Reset", target: self, action: #selector(resetTask))
        topControls = [picker, prev, next, run, runAll, runParallel, check, reset]
        stopwatch.font = .monospacedDigitSystemFont(ofSize: 40, weight: .regular)
        totalWatch.font = .monospacedDigitSystemFont(ofSize: 20, weight: .regular)
        let watchTitle = NSTextField(labelWithString: "Stopwatch")
        let side = NSStackView(views: [watchTitle, stopwatch, totalWatch])
        side.orientation = .vertical
        side.alignment = .leading
        side.translatesAutoresizingMaskIntoConstraints = false
        let top = NSStackView(views: [picker, prev, next, run, runAll, runParallel, check, reset, scoreLabel])
        taskLabel.isSelectable = true
        taskLabel.preferredMaxLayoutWidth = 720
        body.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView(views: [top, taskLabel, resultLabel, NSBox.separator(), body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        contentView = stack
        // The stopwatch and the log sit in a column right of the task's screen.
        let logHeading = NSTextField(labelWithString: "Log")
        let clearLog = NSButton(title: "Clear log", target: self, action: #selector(clearLogTapped))
        logView.isEditable = false
        logView.isSelectable = true
        logView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.isVerticallyResizable = true
        logView.isHorizontallyResizable = false
        logView.autoresizingMask = [.width]
        logView.textContainer?.widthTracksTextView = true
        logView.setAccessibilityLabel("Log")
        logScroll.documentView = logView
        logScroll.hasVerticalScroller = true
        logScroll.borderType = .bezelBorder
        logScroll.translatesAutoresizingMaskIntoConstraints = false
        let logHeader = NSStackView(views: [logHeading, clearLog])
        logHeader.orientation = .horizontal
        logHeader.translatesAutoresizingMaskIntoConstraints = false
        stack.addSubview(side)
        stack.addSubview(logHeader)
        stack.addSubview(logScroll)
        NSLayoutConstraint.activate([
            body.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24 - 380),
            side.topAnchor.constraint(equalTo: body.topAnchor, constant: 4),
            side.leadingAnchor.constraint(equalTo: body.trailingAnchor, constant: 16),
            side.widthAnchor.constraint(equalToConstant: 360),
            logHeader.topAnchor.constraint(equalTo: side.bottomAnchor, constant: 16),
            logHeader.leadingAnchor.constraint(equalTo: side.leadingAnchor),
            logScroll.topAnchor.constraint(equalTo: logHeader.bottomAnchor, constant: 6),
            logScroll.leadingAnchor.constraint(equalTo: side.leadingAnchor),
            logScroll.trailingAnchor.constraint(equalTo: side.trailingAnchor),
            logScroll.bottomAnchor.constraint(equalTo: stack.bottomAnchor, constant: -12),
            logScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
        // The stopwatch and log change all the time: hidden from Accessibility so Claude's
        // "has the screen settled?" check after each action doesn't wait them out (and so
        // they aren't in its observe).
        for v: NSView in [watchTitle, stopwatch, totalWatch, logHeading, logHeader, logScroll, logView] {
            v.setAccessibilityElement(false)
            v.setAccessibilityHidden(true)
            (v as? NSControl)?.cell?.setAccessibilityElement(false)
        }
        side.setAccessibilityChildren(side.arrangedSubviews.filter { $0.isAccessibilityElement() })
        DemoLog.shared.onChange = { [weak self] in self?.refreshLog() }
        refreshLog()
        show(0)
        center()
    }

    // MARK: Log

    @objc private func clearLogTapped() { DemoLog.shared.clear() }

    private var shownLines = 0
    private func refreshLog() {
        let clip = logScroll.contentView
        let atBottom = clip.bounds.maxY >= logView.frame.height - 8
        let lines = DemoLog.shared.lines
        let storage = logView.textStorage!
        // Add just the new lines; rebuild only after a clear or when old lines were dropped.
        if lines.count >= shownLines, lines.count < DemoLog.maxLines, shownLines > 0 || storage.length == 0 {
            let new = lines.dropFirst(shownLines).map { $0 + "\n" }.joined()
            storage.append(NSAttributedString(string: new, attributes: [.font: logView.font!, .foregroundColor: NSColor.textColor]))
        } else {
            logView.string = lines.map { $0 + "\n" }.joined()
        }
        shownLines = lines.count
        if atBottom { logView.scrollToEndOfDocument(nil) }
    }

    // MARK: Screens

    func show(_ i: Int) {
        index = max(0, min(screens.count - 1, i))
        picker.removeAllItems()
        for (n, s) in screens.enumerated() {
            let mark = results[n].map { ($0.pass ? " ✓ " : " ✗ ") + Self.clock(Double($0.seconds)) } ?? ""
            picker.addItem(withTitle: "\(n + 1). \(s.name) (\(s.level))\(mark)")
        }
        picker.selectItem(at: index)
        let s = screens[index]
        taskLabel.stringValue = "Task: " + s.task
        resultLabel.stringValue = results[index].map { ($0.pass ? "Passed" : "Not passed") + " in " + Self.clock(Double($0.seconds)) } ?? ""
        body.subviews.forEach { $0.removeFromSuperview() }
        let v = s.view
        v.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: body.leadingAnchor), v.topAnchor.constraint(equalTo: body.topAnchor),
            v.trailingAnchor.constraint(lessThanOrEqualTo: body.trailingAnchor), v.bottomAnchor.constraint(lessThanOrEqualTo: body.bottomAnchor),
        ])
        if runningIndex == nil { stopwatch.stringValue = Self.clock(Double(results[index]?.seconds ?? 0)) }
        let passed = results.values.filter(\.pass).count
        scoreLabel.stringValue = "Score: \(passed)/\(screens.count)"
        // Lay the new screen out now: Claude's first look comes right after, and controls that
        // shift into place a moment later would read as "moved since observe".
        contentView?.layoutSubtreeIfNeeded()
    }

    @objc private func picked() { show(picker.indexOfSelectedItem) }
    @objc private func previous() { show(index - 1) }
    @objc private func nextTask() { show(index + 1) }

    @objc private func resetTask() {
        screens[index] = DemoScreens.make(index)
        results[index] = nil
        show(index)
    }

    @objc private func checkNow() {
        let (pass, why) = screens[index].check()
        resultLabel.stringValue = pass ? "Passed" : "Not passed: \(why)"
    }

    // MARK: Running with Claude

    @objc private func runOne() { runningAll = false; start(index) }

    /// Timed test runs (--demorun): told when Run all ends, with a report.
    var onRunAllFinished: ((String) -> Void)?
    private var runTotal: TimeInterval = 0
    func runAll() { runEvery() }

    /// Per task: pass or fail and its time, then the total.
    func report(total: TimeInterval) -> String {
        var lines = screens.indices.map { i -> String in
            let r = results[i]
            return String(format: "%2d %-14@ %@ %5.1fs", i + 1, screens[i].name as NSString,
                          r.map { $0.pass ? "pass" : "FAIL" } ?? "----", Double(r?.seconds ?? 0))
        }
        lines.append(String(format: "passed %d/%d in %.1fs", results.values.filter(\.pass).count, screens.count, total))
        return lines.joined(separator: "\n")
    }

    @objc private func runEvery() {
        runAllStarted = Date()
        DemoLog.shared.add("Run all started (\(screens.count) tasks)")
        results = [:]
        screens = DemoScreens.all()
        runningAll = true
        start(0)
    }

    private func start(_ i: Int) {
        show(i)
        runningIndex = i
        runStarted = Date()
        startTicking()
        resultLabel.stringValue = "Claude is working on this… (Esc in the pill stops it)"
        DemoLog.shared.add("Task started: \(screens[i].name) (\(screens[i].level)) - \(screens[i].task)", task: screens[i].name)
        let goal = "In the \"\(Self.title)\" window: \(screens[i].task) Use only the controls below the task line."
        topControls.forEach { $0.isEnabled = false }
        contentView?.layoutSubtreeIfNeeded()
        if onRun?(goal, runningAll) != true {
            topControls.forEach { $0.isEnabled = true }
            stopTicking()
            runningIndex = nil
            runningAll = false
            resultLabel.stringValue = "Couldn't start Claude (is a task already running, or local mode on?)"
            DemoLog.shared.add("Couldn't start Claude (task already running, or local mode on?)", task: screens[i].name)
        }
    }

    /// A /work task ended (done, failed or stopped): grade the task it was on; with Run all, go on.
    func workFinished(stopped: Bool) {
        guard let i = runningIndex else { return }
        runningIndex = nil
        topControls.forEach { $0.isEnabled = true }
        let took = Date().timeIntervalSince(runStarted)
        stopTicking()
        stopwatch.stringValue = Self.clock(took)
        let (pass, why) = screens[i].check()
        results[i] = (pass, Int(Date().timeIntervalSince(runStarted)))
        DemoLog.shared.add((stopped ? "Task stopped. " : "") + "Graded: \(pass ? "PASS" : "FAIL")" + (pass ? "" : " - \(why)") + " in \(Self.clock(took))", task: screens[i].name)
        show(i)
        resultLabel.stringValue = (pass ? "Passed" : "Not passed: \(why)") + " · " + Self.clock(Double(results[i]!.seconds))
        runTotal = runAllStarted.map { Date().timeIntervalSince($0) } ?? 0
        guard runningAll, !stopped else {
            if runningAll {
                DemoLog.shared.add("Run all stopped at task \(i + 1) (\(results.values.filter(\.pass).count)/\(screens.count) passed so far)")
                onRunAllFinished?("stopped at task \(i + 1)\n" + report(total: runAllStarted.map { Date().timeIntervalSince($0) } ?? 0))
            }
            runningAll = false; runAllStarted = nil; return
        }
        if i + 1 < screens.count {
            DispatchQueue.main.asyncAfter(deadline: .now() + (Settings.noDelay ? 0.05 : 0.3)) { [weak self] in self?.start(i + 1) }
        } else {
            runningAll = false
            runAllStarted = nil
            onRunAllFinished?(report(total: runTotal))
            let passed = results.values.filter(\.pass).count
            let total = results.values.map(\.seconds).reduce(0, +)
            DemoLog.shared.add("Run all finished: \(passed)/\(screens.count) passed in \(total / 60)m \(total % 60)s")
            resultLabel.stringValue = "Run all finished: \(passed)/\(screens.count) passed in \(total / 60)m \(total % 60)s"
        }
    }

    func startTicking() {
        ticker?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)   // keeps running while a menu is open
        ticker = t
        tick()
    }

    func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        stopwatch.stringValue = Self.clock(Date().timeIntervalSince(runStarted))
        totalWatch.stringValue = runAllStarted.map { "All tasks " + Self.clock(Date().timeIntervalSince($0)) } ?? ""
    }

    /// 0:07.3 / 2:14.0
    static func clock(_ s: Double) -> String {
        let t = max(0, s)
        return String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }

    /// For tests: the screen at `i`.
    func screen(_ i: Int) -> DemoScreen { screens[i] }
}

extension NSBox {
    static func separator() -> NSBox {
        let b = NSBox()
        b.boxType = .separator
        return b
    }
}

extension DemoWindow {
    /// `--demoprobe <file>`: opens each screen and writes what Accessibility shows of it (what /work sees).
    static func probe(out: String) {
        let w = DemoWindow()
        w.makeKeyAndOrderFront(nil)
        var lines: [String] = []
        func step(_ i: Int) {
            guard i < DemoScreens.count else {
                try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
                return
            }
            w.show(i)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let t = AgentTarget(pid: getpid(), windowTitle: DemoWindow.title)
                if let snap = try? Perception.snapshot(t, maxElements: 300, query: nil) {
                    let labels = snap.elements.map { e in "\(e.info.role) \(e.info.title ?? e.info.detail ?? e.info.value ?? "")" }
                    lines.append("screen \(i + 1) \(w.screen(i).name): elements=\(snap.elements.count) truncated=\(snap.truncated)")
                    lines += labels.map { "  " + $0.prefix(90) }
                    let watch = snap.elements.first { $0.info.role == "AXStaticText" && ($0.info.value ?? $0.info.title ?? "").hasPrefix("0:00") }
                    let toolbarBottom = snap.elements.filter { $0.info.role == "AXButton" && $0.info.title == "Reset" }.map(\.info.frame.maxY).first ?? 0
                    let side = snap.elements.filter { $0.info.frame.minX >= (watch?.info.frame.minX ?? .infinity) - 1 && $0.info.frame.minY > toolbarBottom }
                    let sideBox = side.map(\.info.frame).reduce(CGRect.null) { $0.union($1) }
                    let hits = snap.elements.filter { e in !side.contains { $0.info.frame == e.info.frame } && e.info.frame.minY > toolbarBottom + 40 && e.info.frame.intersects(sideBox) }
                    lines.append("  LAYOUT stopwatch-area=\(sideBox) overlapping=\(hits.map { $0.info.role + " " + ($0.info.title ?? $0.info.detail ?? "") })")
                } else { lines.append("screen \(i + 1): snapshot failed") }
                step(i + 1)
            }
        }
        step(0)
    }
}

extension DemoWindow {
    /// `--demomenuprobe <file>`: opens the Country menu through Accessibility and writes how it shows up.
    static func menuProbe(out: String) {
        let w = DemoWindow()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let pid = getpid()
        let title = DemoWindow.title
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.8)
            var lines: [String] = []
            let app = AXUIElementCreateApplication(pid)
            func a(_ e: AXUIElement, _ k: String) -> CFTypeRef? { Perception.attr(e, k) }
            func desc(_ e: AXUIElement) -> String {
                "\(a(e, kAXRoleAttribute) as? String ?? "?")/\(a(e, kAXSubroleAttribute) as? String ?? "") “\(a(e, kAXTitleAttribute) as? String ?? a(e, kAXDescriptionAttribute) as? String ?? "")”"
            }
            func dump(_ e: AXUIElement, _ d: Int) {
                guard d < 6 else { return }
                lines.append(String(repeating: "  ", count: d) + desc(e))
                for c in (a(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { dump(c, d + 1) }
            }
            var country: AXUIElement?
            func find(_ e: AXUIElement, _ d: Int) {
                guard country == nil, d < 12 else { return }
                if a(e, kAXRoleAttribute) as? String == "AXPopUpButton", a(e, kAXDescriptionAttribute) as? String == "Country" { country = e; return }
                for c in (a(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { find(c, d + 1) }
            }
            for win in (a(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] { find(win, 0) }
            guard let c = country else { lines.append("no Country popup"); try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8); exit(0) }
            lines.append("before: popup children:"); dump(c, 1)
            let cc = c
            DispatchQueue.main.async { AXUIElementPerformAction(cc, kAXPressAction as CFString) }
            Thread.sleep(forTimeInterval: 0.8)
            let wins = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }
                .map { "layer=\($0[kCGWindowLayer as String] ?? "?") name=\($0[kCGWindowName as String] ?? "")" }
            lines.append("on-screen windows: \(wins)")
            lines.append("after press: popup subtree:"); dump(c, 1)
            if let snap = try? Perception.snapshot(AgentTarget(pid: pid, windowTitle: title), maxElements: 300, query: nil) {
                lines.append("observe lists: " + snap.elements.filter { $0.info.role == "AXMenuItem" }.map { $0.info.title ?? "" }.joined(separator: ", "))
            }
            var ch: CFTypeRef?
            lines.append("children err=\(AXUIElementCopyAttributeValue(c, kAXChildrenAttribute as CFString, &ch).rawValue) count=\((ch as? [AXUIElement])?.count ?? -1)")
            if let f = a(app, kAXFocusedUIElementAttribute) { lines.append("focused element: " + desc(f as! AXUIElement)) }
            if let f = a(app, kAXFocusedWindowAttribute) { lines.append("focused window: " + desc(f as! AXUIElement)) }
            lines.append("app children:")
            for ch in (a(app, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { lines.append("  " + desc(ch)) }
            // Pick Canada through Accessibility, then read the value.
            var picked = "no AXMenuItem Canada found"
            for m in (a(c, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                for item in (a(m, kAXChildrenAttribute) as? [AXUIElement]) ?? [] where a(item, kAXTitleAttribute) as? String == "Canada" {
                    picked = "press Canada: \(Perception.perform(item, kAXPressAction).rawValue)"
                }
            }
            Thread.sleep(forTimeInterval: 0.5)
            lines.append(picked + " · value now “\(a(c, kAXValueAttribute) as? String ?? "?")”")
            try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
            exit(0)
        }
    }
}
