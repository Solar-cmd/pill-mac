import AppKit

// `--work-script` scenarios for popups over the task's window (a panel in Pill's own process) and
// the menu tool (in a new, unsaved TextEdit document the harness made: `--textedit-doc <title>`).
extension AppDelegate {
    /// A floating panel opened over the task's window after the task started counts as part of
    /// it: observe lists it first, type and plain keys go to its field, input into it pauses.
    @MainActor
    func runPopupScenario(client: MCPTestClient, router: ToolRouter, window: AgentTestWindow,
                          asked: () -> [String], clearAsked: () -> Void) async {
        router.resetWatchdog()
        clearAsked()
        let me = getpid()
        let title = AgentTestWindow.title
        guard let pinned = await Task.detached(operation: {
            (try? Perception.window(of: AgentTarget(pid: me, windowTitle: title))).map { AgentTarget(pid: me).pinned(to: $0) }
        }).value else {
            print("SELFTEST work popup error=[test window not found]")
            return
        }
        let oldTarget = router.target
        router.target = { pinned }
        defer {
            router.target = oldTarget
            router.lock.withLock { router._retarget = nil }
        }
        window.nameField.stringValue = ""
        window.makeKeyAndOrderFront(nil)
        // The task starts now: the windows open at this moment are the user's.
        func startTask() async {
            router.lock.withLock { router._startWindows[me] = nil }
            _ = await Task.detached { router.noteStartWindows(me) }.value
        }

        func makePanel() -> (NSPanel, NSTextField) {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 60), styleMask: [.titled, .utilityWindow],
                                backing: .buffered, defer: false)
            panel.title = "Pill Agent Popup"
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false        // the test's Pill isn't the app in front
            panel.isReleasedWhenClosed = false
            let field = NSTextField(string: "")
            field.placeholderString = "Search or Enter URL"
            field.setAccessibilityLabel("Command bar")
            field.frame = NSRect(x: 10, y: 18, width: 240, height: 24)
            panel.contentView?.addSubview(field)
            panel.setFrameTopLeftPoint(NSPoint(x: window.frame.minX + 40, y: window.frame.maxY - 60))
            return (panel, field)
        }

        // Already open when the task started: not Claude's.
        let (early, earlyField) = makePanel()
        early.makeKeyAndOrderFront(nil)
        early.makeFirstResponder(earlyField)
        try? await Task.sleep(for: .milliseconds(200))
        await startTask()
        let before = await client.tool("observe", [:])
        early.close()
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(150))

        // Opened after the task started, over its window: Claude's.
        let (panel, field) = makePanel()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        try? await Task.sleep(for: .milliseconds(250))
        let sub = await Task.detached { () -> String in
            let w = Perception.appWindow(me, kAXFocusedWindowAttribute)
            return w.flatMap { Perception.attr($0, kAXSubroleAttribute) as? String } ?? "-"
        }.value
        let seen = await client.tool("observe", [:])
        let popup = seen.json?["popup"] as? [String: Any]
        let elements = seen.json?["elements"] as? [[String: Any]] ?? []
        let first = elements.first
        print("SELFTEST work popup-observe subrole=\(sub) heading=[\(popup?["heading"] ?? "-")] title=[\(popup?["title"] ?? "-")] first-in-popup=\(first?["in_popup"] as? Bool ?? false) first=[\(first?["description"] ?? first?["role"] ?? "-")] window-still-listed=\(elements.contains { $0["title"] as? String == "Press me" }) early-panel-ignored=\(before.json?["popup"] == nil)")

        let typed = await client.tool("type", ["text": "example.com"])
        try? await Task.sleep(for: .milliseconds(150))
        print("SELFTEST work popup-type error=\(typed.isError)\(typed.isError ? " [\(typed.text.prefix(100))]" : "") method=\(typed.json?["method"] ?? "-") field=[\(field.stringValue)] window-field=[\(window.nameField.stringValue)] asked=\(asked())")
        clearAsked()

        let pressed = await client.tool("key", ["combo": "x"])
        try? await Task.sleep(for: .milliseconds(250))
        print("SELFTEST work popup-key error=\(pressed.isError)\(pressed.isError ? " [\(pressed.text.prefix(100))]" : "") method=\(pressed.json?["method"] ?? "-") field=[\(field.stringValue)] window-field=[\(window.nameField.stringValue)]")
        clearAsked()

        // The user's input into Claude's popup pauses the task, as input into its window does.
        let current = router.currentPopup
        let space = CoordinateSpace.current
        let tl = space.topLeft(fromAppKit: CGPoint(x: panel.frame.minX, y: panel.frame.maxY))
        let center = CGPoint(x: tl.x + panel.frame.width / 2, y: tl.y + panel.frame.height / 2)
        let clickPauses = RealInputMonitor.pausesTask(.init(kind: .click, location: center), target: pinned, popup: current)
        let clickWithout = RealInputMonitor.pausesTask(.init(kind: .click, location: center), target: pinned, popup: nil)
        let list = { CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] }
        let keyIsTask = RealInputMonitor.keyWindowIsTask(pinned, popup: current, list: list)
        let keyWithout = RealInputMonitor.keyWindowIsTask(pinned, popup: nil, list: list)
        print("SELFTEST work popup-pause remembered=\(current?.windowNumber == panel.windowNumber) click-pauses=\(clickPauses) without-popup=\(clickWithout) key-counts=\(keyIsTask) without-popup=\(keyWithout)")

        panel.close()
        // A standard window the user opens over Claude's never counts.
        let theirs = AgentTestWindow(title: AgentTestWindow.title + " 3")
        theirs.setFrameTopLeftPoint(NSPoint(x: window.frame.minX + 30, y: window.frame.maxY - 30))
        theirs.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(200))
        let after = await client.tool("observe", [:])
        print("SELFTEST work popup-standard counted=\(after.json?["popup"] != nil) title=[\((after.json?["window"] as? [String: Any])?["title"] ?? "-")]")
        theirs.close()
    }

    /// The menu tool in a new, unsaved TextEdit document (made and closed by the harness).
    @MainActor
    func runMenuScenario(docTitle: String, client: MCPTestClient, router: ToolRouter) async {
        router.resetWatchdog()
        guard let te = NSRunningApplication.textEdit else { print("SELFTEST work menu error=[TextEdit isn't running]"); return }
        let pid = te.processIdentifier
        guard let pinned = await Task.detached(operation: { () -> AgentTarget? in
            guard case .success(let w) = ToolRouter.findWindow(docTitle, pid: pid, appName: "TextEdit"),
                  Perception.title(of: w) == docTitle else { return nil }
            return AgentTarget(pid: pid).pinned(to: w)
        }).value else {
            print("SELFTEST work menu error=[no TextEdit document “\(docTitle)”]")
            return
        }
        let oldTarget = router.target, oldApprove = router.approve
        var asked: [String] = []
        var answer: Approval.Answer = .allow
        router.approve = { a, reply in asked.append("\(a.risk.rawValue):\(a.action)"); reply(answer) }
        router.target = { pinned }
        defer {
            router.target = oldTarget
            router.approve = oldApprove
            router.lock.withLock { router._retarget = nil }
        }
        let reach = await Task.detached { router.keysReach(pinned) }.value

        let listed = await client.tool("menu", ["action": "list", "filter": "select all"])
        let all = await client.tool("menu", ["action": "list"])
        let allItems = all.json?["items"] as? [String] ?? []
        print("SELFTEST work menu-list error=\(listed.isError) items=\(listed.json?["items"] as? [String] ?? []) total=\(allItems.count) apple-menu=\(allItems.contains { $0.hasPrefix("Apple >") }) services=\(allItems.contains { $0.contains("Services >") }) note=[\(String((all.json?["note"] as? String ?? "-").prefix(40)))] keys-reach=\(reach)")

        // Some text in the document, then Edit > Select All (by a part of its title): the
        // document's selection then covers all of it.
        let seen = await client.tool("observe", [:])
        let area = (seen.json?["elements"] as? [[String: Any]] ?? []).first { $0["role"] as? String == "TextArea" }?["id"] as? String ?? "-"
        let text = "Pill menu test"
        let typed = await client.tool("type", ["element_id": area, "text": text])
        asked = []
        let selection = { await Task.detached { () -> Int in
            guard case .success(let el) = router.registry.resolve(area),
                  let v = Perception.attr(el.ref, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return -1 }
            var r = CFRange()
            return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r.length : -1
        }.value }
        let before = await selection()
        let pressed = await client.tool("menu", ["action": "press", "path": "Edit > Select A"])
        try? await Task.sleep(for: .milliseconds(200))
        let after = await selection()
        print("SELFTEST work menu-press typed=\(!typed.isError) error=\(pressed.isError)\(pressed.isError ? " [\(pressed.text.prefix(100))]" : "") chose=[\(pressed.json?["chose"] ?? "-")] method=\(pressed.json?["method"] ?? "-") selected-before=\(before) selected-after=\(after) all=\(after == text.count) asked=\(asked)")
        asked = []

        // Nothing to redo: still disabled once its menu is open, so it's not pressed and the menu closes.
        let redo = await client.tool("menu", ["action": "press", "path": "Edit > Redo"])
        let menuLeftOpen = await Task.detached { () -> Bool in
            let app = AXUIElementCreateApplication(pid)
            guard let bar = Perception.attr(app, kAXMenuBarAttribute) else { return false }
            let tops = (Perception.attr(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            return tops.contains { (Perception.attr($0, kAXSelectedAttribute) as? Bool) == true }
        }.value
        print("SELFTEST work menu-disabled error=[\(redo.text.prefix(80))] menu-left-open=\(menuLeftOpen) asked=\(asked)")
        asked = []

        let missing = await client.tool("menu", ["action": "press", "path": "Format > Make Purple"])
        let twice = await client.tool("menu", ["action": "press", "path": "Edit > Find > Find"])
        print("SELFTEST work menu-match missing=[\(missing.text.prefix(110))] ambiguous=[\(twice.text.prefix(110))] asked=\(asked)")
        asked = []

        // A destructive label asks every time (here denied, so nothing is pressed).
        router.resetWatchdog()
        answer = .deny
        let delete = await client.tool("menu", ["action": "press", "path": "Edit > Find > Find and Replace…"])
        print("SELFTEST work menu-risky asked=\(asked) error=[\(delete.text.prefix(70))]")
    }
}
