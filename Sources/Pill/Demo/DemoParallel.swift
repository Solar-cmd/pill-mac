import AppKit

/// Run all in parallel: each task gets a window of its own and a /work task beside the others
/// (up to `AppDelegate.maxSideTasks` at once; the rest wait their turn). Each is graded when its
/// task ends; the stopwatch shows the whole run.
@MainActor
final class DemoParallel {
    private unowned let demo: DemoWindow
    private var waiting: [Int]
    private var windows: [Int: NSWindow] = [:]
    private var started: [Int: Date] = [:]
    private(set) var stoppedAll = false

    static func windowTitle(_ i: Int, _ name: String) -> String { "Pill Demo · \(i + 1). \(name)" }

    init(demo: DemoWindow) {
        self.demo = demo
        waiting = Array(demo.screens.indices)
    }

    func begin() {
        launchWaiting()
    }

    /// Starts waiting tasks while there's room; tries again shortly if none could start.
    private func launchWaiting() {
        var launchedAny = false
        while let i = waiting.first, !stoppedAll {
            guard launch(i) else { break }
            waiting.removeFirst()
            launchedAny = true
        }
        if !waiting.isEmpty, !launchedAny, windows.isEmpty == false || !stoppedAll {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.launchWaiting() }
        }
    }

    private func launch(_ i: Int) -> Bool {
        let s = demo.screens[i]
        let title = Self.windowTitle(i, s.name)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560), styleMask: [.titled, .resizable],
                         backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        w.acceptsMouseMovedEvents = true
        let task = UI.text("Task: " + s.task)
        s.view.removeFromSuperview()
        let stack = UI.column([task, s.view], spacing: 12)
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        w.contentView = stack
        // Cascade from the demo window's corner so each is visible.
        let n = CGFloat(windows.count)
        w.setFrameTopLeftPoint(NSPoint(x: demo.frame.minX + 40 + n * 36, y: demo.frame.maxY - 40 - n * 36))
        w.orderFront(nil)
        let goal = "In the \"\(title)\" window: \(s.task) Use only the controls in that window."
        let ok = demo.onRunSide?(goal, title, "\(i + 1). \(s.name)") { [weak self] stopped in
            MainActor.assumeIsolated { self?.finished(i, stopped: stopped) }
        } ?? false
        if !ok {
            w.contentView = nil
            w.close()
            return false
        }
        windows[i] = w
        started[i] = Date()
        DemoLog.shared.add("Started in its own window", task: "\(i + 1). \(s.name)")
        return true
    }

    private func finished(_ i: Int, stopped: Bool) {
        guard let w = windows[i] else { return }
        windows[i] = nil
        let s = demo.screens[i]
        let (pass, why) = s.check()
        let took = Date().timeIntervalSince(started[i] ?? Date())
        demo.results[i] = (pass, Int(took))
        DemoLog.shared.add((stopped ? "Stopped. " : "") + "Graded: \(pass ? "PASS" : "FAIL")" + (pass ? "" : " - \(why)")
                           + " in \(DemoWindow.clock(took))", task: "\(i + 1). \(s.name)")
        w.contentView = nil
        s.view.removeFromSuperview()
        w.close()
        if stopped { stopAll() }
        if !stoppedAll { launchWaiting() }
        if windows.isEmpty && (waiting.isEmpty || stoppedAll) { demo.parallelFinished() }
    }

    /// Esc or /stop: nothing new starts; running tasks are being stopped by the pill.
    func stopAll() {
        stoppedAll = true
        waiting.removeAll()
    }
}

extension DemoWindow {
    @objc func runAllParallel() {
        guard parallel == nil else { return }
        results = [:]
        screens = DemoScreens.all()
        runAllStarted = Date()
        runStarted = Date()
        startTicking()
        topControls.forEach { $0.isEnabled = false }
        body.subviews.forEach { $0.removeFromSuperview() }
        resultLabel.stringValue = "Running all \(screens.count) tasks in parallel, \(AppDelegate.maxSideTasks) at a time, each in its own window. Esc in the pill or /stop stops them."
        DemoLog.shared.add("Run all in parallel started (\(screens.count) tasks, \(AppDelegate.maxSideTasks) at a time)")
        let p = DemoParallel(demo: self)
        parallel = p
        p.begin()
    }

    func parallelFinished() {
        parallel = nil
        stopTicking()
        topControls.forEach { $0.isEnabled = true }
        let total = runAllStarted.map { Date().timeIntervalSince($0) } ?? 0
        runAllStarted = nil
        stopwatch.stringValue = Self.clock(total)
        let passed = results.values.filter(\.pass).count
        show(0)
        let line = "Run all in parallel finished: \(passed)/\(screens.count) passed in \(Self.clock(total)) (one after another would be the sum: \(Self.clock(Double(results.values.map(\.seconds).reduce(0, +)))))"
        resultLabel.stringValue = line
        DemoLog.shared.add(line)
        onRunAllFinished?(report(total: total))
    }
}
