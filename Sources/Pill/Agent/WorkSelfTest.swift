import AppKit

// `--agenttest <dir> --work-script`: the /work action scenarios, played over real HTTP to Pill's tool
// server in Pill's private test window. The test answers approvals itself.
// `--no-pointer` skips every step that moves the real pointer (pointer clicks, drag, hover, hold),
// for runs while someone is using the Mac. `--textedit-doc <title>`: also try the menu tool in that
// new, unsaved TextEdit document (the harness makes it before and closes it after, unsaved).
extension AppDelegate {
    @MainActor
    func runWorkScriptedTest(dir: String, session: AgentSession, window: AgentTestWindow, pointer: Bool = true,
                             textEditDoc: String? = nil) async {
        let router = session.router
        let server = session.server!
        let client = MCPTestClient(url: URL(string: server.url)!, token: server.token)
        let log = AuditLog(url: URL(fileURLWithPath: dir).appendingPathComponent("audit-test.jsonl"))
        log.clear()
        router.audit = log
        router.mode = .work
        router.allowed = ToolRouter.workTools
        router.cursor = agent.cursor
        router.rules = { [] }                  // ignore your saved always-allow rules
        var asked: [String] = []
        var answer: Approval.Answer = .allow
        var silent = false                     // don't answer at all (timeout test)
        router.approve = { a, reply in
            asked.append("\(a.risk.rawValue):\(a.action)")
            if !silent { reply(answer) }
        }
        var expired = 0
        router.onPromptExpired = { expired += 1 }
        var calls = 0
        router.onCall = { _, _, _ in calls += 1 }

        // Each section starts with a fresh watchdog (the error tests would otherwise trip it).
        func freshWatchdog() { router.resetWatchdog() }
        func ids() async -> [String: String] {
            let seen = await client.tool("observe", [:])
            var out: [String: String] = [:]
            for e in seen.json?["elements"] as? [[String: Any]] ?? [] {
                let key = (e["title"] as? String) ?? (e["description"] as? String) ?? (e["subrole"] as? String) ?? (e["role"] as? String) ?? ""
                if out[key] == nil, let id = e["id"] as? String { out[key] = id }
            }
            return out
        }
        var el = await ids()
        let press = el["Press me"] ?? "-", delete = el["Delete Everything"] ?? "-"
        let name = el["Name"] ?? el["TextField"] ?? "-", secure = el["SecureTextField"] ?? "-"
        print("SELFTEST work tools=\(router.specs.map(\.name)) ids press=\(press) delete=\(delete) name=\(name) secure=\(secure)")

        // 1. First action in a new app asks (medium); then the app is approved for the task.
        let first = await client.tool("click", ["element_id": press])
        let second = await client.tool("click", ["element_id": press])
        print("SELFTEST work safe-click asked=\(asked) first-error=\(first.isError) second-error=\(second.isError) presses=\(window.presses)")
        asked = []

        // 2. Destructive label: asks (high) every time; denial leaves it untouched.
        answer = .deny
        let denied = await client.tool("click", ["element_id": delete])
        print("SELFTEST work risky-deny asked=\(asked) error=[\(denied.text)] deletes=\(window.deletes)")
        asked = []
        answer = .always                       // "always" is refused for high risk: allows once
        let allowed = await client.tool("click", ["element_id": delete])
        print("SELFTEST work risky-allow asked=\(asked) error=\(allowed.isError) deletes=\(window.deletes)")
        asked = []

        // 3. Typing: a normal field works; the password field is refused with no keystrokes.
        answer = .allow
        el = await ids()
        let typed = await client.tool("type", ["text": "Ada Lovelace", "element_id": el["Name"] ?? name])
        print("SELFTEST work type error=\(typed.isError) method=\(typed.json?["method"] ?? "-") field=[\(window.nameField.stringValue)]")
        let secret = await client.tool("type", ["text": "hunter2", "element_id": el["SecureTextField"] ?? secure])
        print("SELFTEST work secure-type error=[\(secret.text)] field-empty=\(window.passwordField.stringValue.isEmpty) asked=\(asked)")

        // 3c. Typing like a person: a long sentence at slow speed (typos are near-certain) still
        //     ends up exactly right, fixed through Accessibility.
        let sentence = "Remember to bring the beautiful wonderful notebooks, the comfortable chairs, and several delicious sandwiches tomorrow afternoon before everybody arrives at the conference"
        await MainActor.run { window.nameField.stringValue = ""; agent.cursor.speed = .slow }
        router.resetWatchdog()
        let human = await client.tool("type", ["text": sentence, "element_id": el["Name"] ?? name])
        await MainActor.run { agent.cursor.speed = .normal }
        let humanValue = await MainActor.run { window.nameField.stringValue }
        print("SELFTEST work human-type exact=\(humanValue == sentence) error=\(human.isError) method=\(human.json?["method"] ?? "-")")
        await MainActor.run { window.nameField.stringValue = "Ada Lovelace" }
        router.resetWatchdog()

        // 4. Keys: unknown combos are refused, never guessed.
        let badKey = await client.tool("key", ["combo": "cmd+banana"])
        let twoKeys = await client.tool("key", ["combo": "a+b"])
        print("SELFTEST work key unknown=[\(badKey.text)] two=[\(twoKeys.isError)]")
        // A key press shows Claude's cursor on the focused field, labelled with the key.
        router.resetWatchdog()             // the refused combos above count as failures
        _ = await client.tool("key", ["combo": "end"])
        let (cursorAt, keyLabel) = await MainActor.run { (agent.cursor.position, agent.cursor.lastLabel) }
        let fieldFrame = await MainActor.run { window.nameField.window.map { w in w.convertToScreen(window.nameField.convert(window.nameField.bounds, to: nil)) } ?? .zero }
        let primaryH = await MainActor.run { NSScreen.screens.first?.frame.height ?? 0 }
        let fieldTopLeft = CGRect(x: fieldFrame.minX, y: primaryH - fieldFrame.maxY, width: fieldFrame.width, height: fieldFrame.height)
        print("SELFTEST work key-cursor label=[\(keyLabel ?? "-")] on-field=\(cursorAt.map { fieldTopLeft.insetBy(dx: -4, dy: -4).contains($0) } ?? false)")

        freshWatchdog()
        // 4b. observe with a query lists only matching elements; their IDs work like any others.
        let found = await client.tool("observe", ["query": "PRESS", "max_elements": 10])
        let hits = found.json?["elements"] as? [[String: Any]] ?? []
        let hitPress = hits.first { $0["title"] as? String == "Press me" }?["id"] as? String ?? "-"
        let q0 = window.presses
        let queryClick = await client.tool("click", ["element_id": hitPress])
        let byRole = (await client.tool("observe", ["query": "securetextfield"])).json?["elements"] as? [[String: Any]] ?? []
        let none = (await client.tool("observe", ["query": "no such thing"])).json?["elements"] as? [[String: Any]] ?? []
        print("SELFTEST work observe-query hits=\(hits.map { ($0["title"] ?? $0["value"]) as? String ?? "?" }) press=\(hitPress) by-role=\(byRole.count) none=\(none.count) click-error=\(queryClick.isError)\(queryClick.isError ? " [\(queryClick.text.prefix(80))]" : "") presses+\(window.presses - q0)")

        freshWatchdog()
        // 5. No answer within the timeout counts as denied, and the prompt is cleared.
        router.approvalTimeout = 1
        silent = true
        let t0 = Date()
        let x = Int(window.frame.minX) + 5   // x,y click: pointer, so it always asks
        let ty = Int(CoordinateSpace.current.topLeft(fromAppKit: CGPoint(x: 0, y: window.frame.maxY)).y) + 5
        let timedOut = await client.tool("click", ["x": x, "y": ty])
        print(String(format: "SELFTEST work timeout after=%.1fs", Date().timeIntervalSince(t0)) + " error=[\(timedOut.text)] expired=\(expired)")
        silent = false
        router.approvalTimeout = ToolRouter.defaultApprovalTimeout

        freshWatchdog()
        let previous = NSWorkspace.shared.frontmostApplication
        if pointer {
            // 6. Pointer fallback, approved: clicks Press me with the real pointer and puts it back.
            el = await ids()
            let pressFrame = await Self.frameOf(el["Press me"] ?? press, client: client)
            asked = []
            let before = window.presses
            let pointer = await client.tool("click", ["x": Int(pressFrame.midX), "y": Int(pressFrame.midY)])
            print("SELFTEST work pointer asked=\(asked) error=\(pointer.isError) text=[\(pointer.isError ? pointer.text : "")] presses+\(window.presses - before) pointer-restored=\(pointer.json?["pointer_restored"] ?? "-")")
            let frontAfterPointer = NSWorkspace.shared.frontmostApplication
            _ = previous?.activate()               // give the user's app its focus back

            // 6a. Borrowing the screen: a pointer click waits until the user has been idle (shortened
            // here), showing that in the pill; if they never are, it gives up and says why.
            var waits: [Bool] = []
            router.onScreenWait = { waits.append($0) }
            let busySince = Date()
            router.lastRealInput = { busySince }
            router.screenIdleNeeded = 0.8
            let beforeWait = window.presses
            let w0 = Date()
            let waitedClick = await client.tool("click", ["x": Int(pressFrame.midX), "y": Int(pressFrame.midY)])
            let waitedFor = Date().timeIntervalSince(w0)
            let frontAfterWait = NSWorkspace.shared.frontmostApplication
            router.lastRealInput = { Date() }      // busy all the time
            router.screenWaitLimit = 0.6
            let busy = await client.tool("click", ["x": Int(pressFrame.midX), "y": Int(pressFrame.midY)])
            router.lastRealInput = { nil }
            router.screenIdleNeeded = ScreenWait.idleNeeded
            router.screenWaitLimit = ScreenWait.limit
            try? await Task.sleep(for: .milliseconds(100))
            print(String(format: "SELFTEST work borrow waited=%.1fs", waitedFor) + " error=\(waitedClick.isError) presses+\(window.presses - beforeWait) shown=\(waits) front-given-back=\(frontAfterPointer?.processIdentifier == previous?.processIdentifier && frontAfterWait?.processIdentifier == previous?.processIdentifier) busy=[\(busy.text.prefix(120))]")
            _ = previous?.activate()
        } else {
            print("SELFTEST work pointer skipped (--no-pointer)")
        }

        freshWatchdog()
        // 6b. You took over: actions wait while paused, run once you let go, and give up if you don't.
        let pause = PauseState()
        router.waitWhilePaused = { pause.waitUntilResumed(limit: 1.5) }
        el = await ids()
        let pressID = el["Press me"] ?? press
        pause.set(true)
        let held0 = window.presses
        async let heldClick = client.tool("click", ["element_id": pressID])
        try? await Task.sleep(for: .milliseconds(600))
        let whilePaused = window.presses - held0
        pause.set(false)
        let held = await heldClick
        pause.set(true)
        let gaveUp = await client.tool("click", ["element_id": pressID])
        pause.set(false)
        router.waitWhilePaused = { true }
        print("SELFTEST work pause ran-while-paused=\(whilePaused) ran-after=\(window.presses - held0) held-error=\(held.isError) gave-up=[\(gaveUp.text.prefix(60))]")

        // 6b'. Only input into the task's app pauses: a real scroll over the test window does; one
        // beside it, over whatever else is there, doesn't. Fed through the monitor's input path
        // (`inject`) rather than posted, so the user's pointer never moves.
        let testTarget = AgentTarget(pid: getpid(), windowTitle: AgentTestWindow.title)
        let monitor = RealInputMonitor()
        // Keyed by where they happened: your own input during the test may arrive too.
        var decisions: [(CGPoint, Bool)] = []
        monitor.onRealInput = { event in
            MainActor.assumeIsolated { decisions.append((event.location, RealInputMonitor.pausesTask(event, target: testTarget))) }
        }
        let decided = { (spot: CGPoint) in
            decisions.first { hypot($0.0.x - spot.x, $0.0.y - spot.y) < 1 }.map { "\($0.1)" } ?? "-"
        }
        let tapped = monitor.start()
        window.orderFrontRegardless()          // above the user's app again, which got the front back
        try? await Task.sleep(for: .milliseconds(150))
        let space = CoordinateSpace.current
        let topLeft = space.topLeft(fromAppKit: CGPoint(x: window.frame.minX, y: window.frame.maxY))
        let inside = CGPoint(x: topLeft.x + window.frame.width / 2, y: topLeft.y + window.frame.height / 2)
        let beside = CGPoint(x: topLeft.x + window.frame.width + 150, y: inside.y)
        let pointer0 = CGEvent(source: nil)?.location ?? .zero
        for spot in [inside, beside] {
            monitor.inject(.init(kind: .scroll, location: spot))
            try? await Task.sleep(for: .milliseconds(50))
        }
        monitor.stop()
        let pointer1 = CGEvent(source: nil)?.location ?? .zero
        let keyHere = RealInputMonitor.pausesTask(.key, frontmost: getpid(), keyWindowIsTask: true, hit: nil, target: getpid(), taskWindow: nil)
        print("SELFTEST work takeover-where tap=\(tapped) over-task-window=\(decided(inside)) beside-it=\(decided(beside)) pointer-moved=\(hypot(pointer1.x - pointer0.x, pointer1.y - pointer0.y) > 1) key-into-task-app=\(keyHere)")

        // 6c. Loops and budgets: the same action three times, changing nothing, trips it; then only finish runs.
        var limits: [String] = []
        router.onLimit = { limits.append($0) }
        router.resetWatchdog()
        for _ in 0..<3 { _ = await client.tool("key", ["combo": "f5"]) }
        let blocked = await client.tool("observe", [:])
        router.resetWatchdog(maxSteps: 2)
        _ = await client.tool("observe", [:]); _ = await client.tool("observe", [:])
        let overBudget = await client.tool("observe", [:])
        let finishAllowed = await client.tool("finish", ["summary": "limit test", "success": false])
        router.resetWatchdog()
        print("SELFTEST work limits loop=[\(limits.first ?? "-")] blocked=[\(blocked.text.prefix(70))] budget=[\(overBudget.text.prefix(50))] finish-ok=\(!finishAllowed.isError)")

        freshWatchdog()
        // 6b. Auto mode: no prompts, deny rules still win, checkpoints earn steps only after a change.
        router.autoMode = true
        router.resetWatchdog(auto: true)
        asked = []
        el = await ids()
        let autoDeletes0 = window.deletes
        _ = await client.tool("click", ["element_id": el["Delete Everything"] ?? delete])
        let autoAsked = asked
        try? await Task.sleep(for: .milliseconds(200))
        let autoApprover = log.lines(task: router.taskID).last { ($0["tool"] as? String) == "click" }?["approver"] as? String ?? "-"
        let autoSecret = await client.tool("type", ["text": "hunter2", "element_id": el["SecureTextField"] ?? secure])
        let autoSecretDenied = autoSecret.isError && window.passwordField.stringValue.isEmpty
        _ = await client.tool("click", ["element_id": el["Press me"] ?? press])
        let cp1 = await client.tool("checkpoint", ["note": "pressed"])
        let cp2 = await client.tool("checkpoint", ["note": "pressed again"])
        let ext1 = cp1.json?["budget_extended"] as? Bool ?? false
        let left1 = cp1.json?["steps_left"] as? Int ?? 0
        let ext2 = cp2.json?["budget_extended"] as? Bool ?? true
        // Typing alone is progress: a type that changes the field, then a checkpoint, earns steps.
        let autoTyped = await client.tool("type", ["text": " Hopper", "element_id": el["Name"] ?? name])
        let cpTyped = await client.tool("checkpoint", ["note": "typed a name"])
        let typedExtends = !autoTyped.isError && cpTyped.json?["budget_extended"] as? Bool == true
        print("SELFTEST work auto asked=\(autoAsked) deletes+\(window.deletes - autoDeletes0) approver=\(autoApprover) secure-denied=\(autoSecretDenied) extended=\(ext1 && left1 > 30) then=\(ext2) typed-extends=\(typedExtends)")
        router.autoMode = false
        freshWatchdog()
        asked = []

        // 6d. More mouse actions, all in the test window: right-click (context menu), drag a
        //     slider, ⌘-click, hover and press-and-hold. Each pointer one asks and puts the pointer back.
        if pointer {
            await runMouseScenarios(client: client, router: router, window: window, asked: { asked }, clearAsked: { asked = [] })
            _ = previous?.activate()
        } else {
            print("SELFTEST work mouse skipped (--no-pointer)")
        }
        freshWatchdog()
        asked = []

        // 6e. One window per task: pinned to window 1 while the user is in window 2 of the same app.
        await runWindowPinScenario(client: client, router: router, window: window, asked: { asked }, clearAsked: { asked = [] })
        _ = previous?.activate()
        freshWatchdog()
        asked = []

        // 6f. A popup Claude's window opens (a command bar, a dialog) counts as part of it.
        await runPopupScenario(client: client, router: router, window: window, asked: { asked }, clearAsked: { asked = [] })
        _ = previous?.activate()
        freshWatchdog()
        asked = []

        // 6g. The menu tool, in a new unsaved TextEdit document the harness made (`--textedit-doc`).
        if let textEditDoc {
            await runMenuScenario(docTitle: textEditDoc, client: client, router: router)
        } else {
            print("SELFTEST work menu skipped (no --textedit-doc)")
        }
        freshWatchdog()
        asked = []

        // 7. Stop: a pending approval is answered "stopped" at once; nothing runs afterwards.
        silent = true
        router.approvalTimeout = 10
        let deleteID = el["Delete Everything"] ?? delete
        async let pending = client.tool("click", ["element_id": deleteID])
        try? await Task.sleep(for: .milliseconds(300))
        let s0 = Date()
        router.cancel()
        let stopped = await pending
        let stopMs = Date().timeIntervalSince(s0) * 1000
        let after = await client.tool("click", ["element_id": el["Press me"] ?? press])
        print(String(format: "SELFTEST work stop answered-in=%.0fms", stopMs) + " error=[\(stopped.text)] then=[\(after.text)] deletes=\(window.deletes)")

        // 8. Audit: one line per tool call, typed text never written.
        try? await Task.sleep(for: .milliseconds(200))
        let lines = log.lines(task: router.taskID)
        let raw = (try? String(contentsOf: log.url, encoding: .utf8)) ?? ""
        let mode = (try? FileManager.default.attributesOfItem(atPath: log.url.path)[.posixPermissions] as? Int) ?? 0
        let deciders = lines.compactMap { $0["approver"] as? String }.filter { $0 != "-" }
        print("SELFTEST work audit lines=\(lines.count) calls=\(calls) mode=\(String(mode, radix: 8)) has-typed-text=\(raw.contains("Lovelace") || raw.contains("hunter2")) approvers=\(Set(deciders).sorted())")
    }

    /// The mouse actions beyond a click (`--work-script` 6d). Approvals are allowed.
    @MainActor
    private func runMouseScenarios(client: MCPTestClient, router: ToolRouter, window: AgentTestWindow,
                                   asked: () -> [String], clearAsked: () -> Void) async {
        func ids() async -> [String: String] {
            let seen = await client.tool("observe", [:])
            var out: [String: String] = [:]
            for e in seen.json?["elements"] as? [[String: Any]] ?? [] {
                let key = (e["title"] as? String) ?? (e["description"] as? String) ?? (e["role"] as? String) ?? ""
                if out[key] == nil, let id = e["id"] as? String { out[key] = id }
            }
            return out
        }
        func short(_ r: MCPTestClient.ToolReply) -> String { r.isError ? "[\(r.text.prefix(90))]" : "ok" }
        let label = { self.agent.cursor.lastLabel ?? "-" }
        // Each pointer step gives the front back to your app, which may then cover the test window.
        func raise() async {
            router.resetWatchdog()             // one failed step mustn't block the next
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(150))
        }
        router.resetWatchdog()
        clearAsked()
        var el = await ids()
        let options = el["Options"] ?? "-", probe = el["Probe pad"] ?? "-", level = el["Level"] ?? "-"
        print("SELFTEST work mouse ids options=\(options) probe=\(probe) level=\(level)")

        // Checks before anything runs: a right double click and a held right-click are refused.
        let badRight = await client.tool("click", ["element_id": probe, "button": "right", "count": 2])
        let badHold = await client.tool("click", ["element_id": probe, "button": "right", "hold_ms": 300])
        let badDrag = await client.tool("drag", ["from_element_id": level, "from_x": 1, "from_y": 2, "to_element_id": probe])
        print("SELFTEST work mouse-args right-double=\(short(badRight)) right-hold=\(short(badHold)) drag-both=\(short(badDrag)) asked=\(asked())")
        router.resetWatchdog()

        // Right-click: through Accessibility when the button offers it, else the pointer; the
        // menu's items come back with IDs, and clicking one fires it.
        await raise()
        let opens0 = window.menuOpens, actions0 = window.menuActions
        let rc = await client.tool("click", ["element_id": options, "button": "right"])
        let rcLabel = label()
        let items = rc.json?["menu"] as? [[String: Any]] ?? []
        var fired = "-"
        if let mark = items.first(where: { $0["title"] as? String == "Mark as read" })?["id"] as? String {
            let picked = await client.tool("click", ["element_id": mark])
            try? await Task.sleep(for: .milliseconds(200))
            fired = picked.isError ? "[\(picked.text.prefix(60))]" : "\(window.menuActions - actions0)"
        }
        window.closeMenus()
        print("SELFTEST work right-click result=\(short(rc)) method=\(rc.json?["method"] ?? "-") opened=\(window.menuOpens - opens0) items=\(items.compactMap { $0["title"] as? String }) item-fired=\(fired) label=[\(rcLabel)] asked=\(asked())")
        clearAsked()
        try? await Task.sleep(for: .milliseconds(300))

        // Right-click on an element that shows its menu through Accessibility: in the background,
        // no pointer and no extra approval (the app is already approved for this task).
        el = await ids()
        let padOpens0 = window.menuOpens, padActions0 = window.menuActions
        let axRight = await client.tool("click", ["element_id": el["Probe pad"] ?? probe, "button": "right"])
        let padItems = axRight.json?["menu"] as? [[String: Any]] ?? []
        var padFired = "-"
        if let clear = padItems.first?["id"] as? String {
            let picked = await client.tool("click", ["element_id": clear])
            try? await Task.sleep(for: .milliseconds(200))
            padFired = picked.isError ? "[\(picked.text.prefix(60))]" : "\(window.menuActions - padActions0)"
        }
        window.closeMenus()
        print("SELFTEST work right-click-ax result=\(short(axRight)) method=\(axRight.json?["method"] ?? "-") opened=\(window.menuOpens - padOpens0) items=\(padItems.compactMap { $0["title"] as? String }) item-fired=\(padFired) asked=\(asked())")
        clearAsked()
        try? await Task.sleep(for: .milliseconds(300))

        await raise()
        // Drag: press on the slider, move to its right end, let go.
        el = await ids()
        let levelFrame = await Self.frameOf(el["Level"] ?? level, client: client)
        window.slider.doubleValue = 0
        let dragged = await client.tool("drag", ["from_element_id": el["Level"] ?? level,
                                                 "to_x": Int(levelFrame.maxX) - 3, "to_y": Int(levelFrame.midY)])
        let dragChanged = (dragged.json?["changed"] as? [String: Any])?["any"] as? Bool
        print("SELFTEST work drag result=\(short(dragged)) value=\(Int(window.slider.doubleValue)) changed=\(dragChanged.map(String.init) ?? "-") label=[\(label())] restored=\(dragged.json?["pointer_restored"] ?? "-") asked=\(asked())")
        clearAsked()

        await raise()
        // ⌘-click: the pad records the flags the click carried.
        el = await ids()
        let pad = el["Probe pad"] ?? probe
        let clicks0 = window.probe.clicks
        let cmd = await client.tool("click", ["element_id": pad, "modifiers": ["cmd"]])
        print("SELFTEST work cmd-click result=\(short(cmd)) clicks+\(window.probe.clicks - clicks0) flags=[\(window.probe.flagNames)] label=[\(label())] asked=\(asked())")
        clearAsked()

        await raise()
        // Hover: the pad's tracking area sees the pointer arrive; its tip shows while it rests there.
        let hovers0 = window.probe.hovers
        let hovered = await client.tool("hover", ["element_id": pad, "ms": 500])
        let appeared = ((hovered.json?["changed"] as? [String: Any])?["appeared"] as? [String]) ?? []
        try? await Task.sleep(for: .milliseconds(150))
        print("SELFTEST work hover result=\(short(hovered)) hovers+\(window.probe.hovers - hovers0) tip-appeared=\(appeared.contains { $0.contains("Hover tip shown") }) appeared=\(appeared) restored=\(hovered.json?["pointer_restored"] ?? "-") asked=\(asked())")
        clearAsked()

        await raise()
        // Press and hold: the pad measures how long the button was down.
        let held = await client.tool("click", ["element_id": pad, "hold_ms": 700])
        print("SELFTEST work hold result=\(short(held)) held-at-least-700=\(window.probe.lastHeldMs >= 700) measured=\(window.probe.lastHeldMs) reported=\(held.json?["held_ms"] ?? "-") label=[\(label())] asked=\(asked())")
        clearAsked()
    }

    /// Two of Pill's test windows (`--work-script` 6e): the task is pinned to the first by its
    /// Accessibility element, as a real task is, then the second becomes the key window, as when
    /// the user moves to another window of the app Claude works in. No real pointer events: the
    /// click is fed through the input monitor.
    @MainActor
    private func runWindowPinScenario(client: MCPTestClient, router: ToolRouter, window: AgentTestWindow,
                                      asked: () -> [String], clearAsked: () -> Void) async {
        router.resetWatchdog()
        clearAsked()
        var second: AgentTestWindow? = AgentTestWindow(title: AgentTestWindow.title + " 2")
        guard let two = second else { return }
        // Beside the first, never over it.
        two.setFrameTopLeftPoint(NSPoint(x: window.frame.maxX + 30, y: window.frame.maxY))
        window.orderFrontRegardless()
        two.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(200))
        let me = getpid()
        func pin(_ title: String) async -> AgentTarget? {
            await Task.detached {
                (try? Perception.window(of: AgentTarget(pid: me, windowTitle: title))).map { AgentTarget(pid: me).pinned(to: $0) }
            }.value
        }
        guard let pinned = await pin(AgentTestWindow.title) else {
            print("SELFTEST work window-pin error=[test window not found]")
            two.close()
            return
        }
        let oldTarget = router.target
        router.target = { pinned }

        // The user goes to window 2: it becomes Pill's key window (Pill isn't brought forward).
        window.nameField.stringValue = "one"
        two.nameField.stringValue = "two"
        window.makeFirstResponder(window.nameField)
        two.makeKeyAndOrderFront(nil)
        two.makeFirstResponder(two.nameField)
        try? await Task.sleep(for: .milliseconds(150))
        // What reading the app's focused window (the old way) would see now.
        let appFront = await Task.detached { (try? Perception.window(of: AgentTarget(pid: me))).flatMap(Perception.title(of:)) ?? "-" }.value

        // observe still reads window 1.
        let seen = await client.tool("observe", [:])
        let seenTitle = (seen.json?["window"] as? [String: Any])?["title"] as? String ?? "-"
        let names = (seen.json?["elements"] as? [[String: Any]] ?? []).compactMap { $0["value"] as? String }
        print("SELFTEST work window-observe error=\(seen.isError) title=[\(seenTitle)] reads-window1=\(names.contains("one") && !names.contains("two")) app-focused-window=[\(appFront)] id-found=\(pinned.windowID == window.windowNumber)")

        // A plain key goes to window 1's field, never window 2's.
        let one0 = window.nameField.stringValue, two0 = two.nameField.stringValue
        let pressed = await client.tool("key", ["combo": "x"])
        try? await Task.sleep(for: .milliseconds(250))
        let one1 = window.nameField.stringValue, two1 = two.nameField.stringValue
        print("SELFTEST work window-key error=\(pressed.isError)\(pressed.isError ? " [\(pressed.text.prefix(100))]" : "") method=\(pressed.json?["method"] ?? "-") window1-typed=\(one1 != one0) window2-untouched=\(two1 == two0) asked=\(asked())")
        clearAsked()

        // A click into window 2 doesn't pause the task; one into window 1 does.
        let monitor = RealInputMonitor()
        var decisions: [String: Bool] = [:]
        let space = CoordinateSpace.current
        func center(_ w: NSWindow) -> CGPoint {
            let tl = space.topLeft(fromAppKit: CGPoint(x: w.frame.minX, y: w.frame.maxY))
            return CGPoint(x: tl.x + w.frame.width / 2, y: tl.y + w.frame.height / 2)
        }
        window.orderFrontRegardless()
        two.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(150))
        let spots = ["window2": center(two), "window1": center(window)]
        monitor.onRealInput = { event in
            MainActor.assumeIsolated {
                if let name = spots.first(where: { hypot($0.value.x - event.location.x, $0.value.y - event.location.y) < 1 })?.key {
                    decisions[name] = RealInputMonitor.pausesTask(event, target: pinned)
                }
            }
        }
        monitor.inject(.init(kind: .click, location: spots["window2"]!))
        monitor.inject(.init(kind: .click, location: spots["window1"]!))
        let show = { (k: String) in decisions[k].map { "\($0)" } ?? "-" }
        print("SELFTEST work window-click into-window2-pauses=\(show("window2")) into-window1-pauses=\(show("window1"))")

        // Window 2 pinned, then closed: the task carries on in the app's front window and says so.
        if let pinned2 = await pin(two.title) {
            router.target = { pinned2 }
            two.close()
            second = nil
            try? await Task.sleep(for: .milliseconds(300))
            let after = await client.tool("observe", [:])
            print("SELFTEST work window-closed error=\(after.isError)\(after.isError ? " [\(after.text.prefix(80))]" : "") note=[\(after.json?["window_note"] as? String ?? "-")]")
        }
        second?.close()
        router.target = oldTarget
        router.lock.withLock { router._retarget = nil }
    }

    @MainActor
    static func frameOf(_ id: String, client: MCPTestClient) async -> CGRect {
        let seen = await client.tool("observe", [:])
        let e = (seen.json?["elements"] as? [[String: Any]] ?? []).first { $0["id"] as? String == id }
        let f = e?["frame"] as? [Int] ?? [0, 0, 0, 0]
        return CGRect(x: f[0], y: f[1], width: f[2], height: f[3])
    }
}
