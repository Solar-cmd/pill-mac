import AppKit

// Agent self-tests: `Pill --agenttest <dir> [--live "<goal>"]`. They act only on Pill's private
// test window. The scripted run plays the model itself over real HTTP to Pill's MCP server (no
// network, no Claude); `--live` hands the same window to the real claude CLI.
extension AppDelegate {
    func runAgentTest(_ args: [String]) {
        setvbuf(stdout, nil, _IONBF, 0)       // lines survive even if the test dies
        let window = AgentTestWindow()
        window.show()
        // `--pill "<question>"`: /work typed into the pill, read-only,, aimed at the test window.
        if let i = args.firstIndex(of: "--pill"), i + 1 < args.count {
            runPillPointTest(args[i + 1], window: window)
            return
        }
        // `--pill-work "<goal>" [--target textedit] [--stop-after-first]`: /work through the pill,
        // answering approvals like a careful user: allow ordinary ones, deny risky ones.
        if let i = args.firstIndex(of: "--pill-work"), i + 1 < args.count {
            var target = AgentTarget(pid: getpid(), windowTitle: AgentTestWindow.title)
            if args.contains("textedit"), let te = NSRunningApplication.textEdit {
                target = AgentTarget(pid: te.processIdentifier)
            }
            runPillDoTest(args[i + 1], target: target, window: window, stopAfterFirst: args.contains("--stop-after-first"),
                          takeover: args.contains("--takeover"))
            return
        }
        let session = AgentSession()
        session.router.allowed = args.contains("--point") ? ToolRouter.pointTools : ToolRouter.clickTestTools
        if !args.contains("--point") {
            // The Phase 0 bridge test clicks, so it runs in work mode and okays its own first action.
            session.router.mode = .work
            session.router.rules = { [] }
            session.router.approve = { _, reply in reply(.allow) }
        }
        session.router.cursor = agent.cursor
        session.router.target = { AgentTarget(pid: getpid(), windowTitle: AgentTestWindow.title) }
        // `--target textedit`: a live run in TextEdit's front document (made by the test harness).
        if args.contains("--target"), args.contains("textedit"),
           let textEdit = NSRunningApplication.textEdit {
            session.router.target = { AgentTarget(pid: textEdit.processIdentifier) }
        }
        Task { @MainActor in
            do { try await session.start() } catch {
                print("SELFTEST agent server-failed \(error)")
                exit(1)
            }
            if args.contains("--work-script") {
                let doc = args.firstIndex(of: "--textedit-doc").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
                await self.runWorkScriptedTest(dir: args.first ?? NSTemporaryDirectory(), session: session, window: window,
                                               pointer: !args.contains("--no-pointer"), textEditDoc: doc)
                session.stop()
                exit(0)
            }
            if let i = args.firstIndex(of: "--live"), i + 1 < args.count {
                await self.runLiveAgentTest(goal: args[i + 1], session: session, window: window)
            } else {
                await self.runScriptedAgentTest(session: session, window: window)
            }
        }
    }

    @MainActor
    private func runScriptedAgentTest(session: AgentSession, window: AgentTestWindow) async {
        let server = session.server!
        var finished: (String, Bool)?
        session.router.onFinish = { finished = ($0, $1) }
        let client = MCPTestClient(url: URL(string: server.url)!, token: server.token)

        // Transport and auth.
        let noToken = await client.post(["jsonrpc": "2.0", "id": 1, "method": "ping"], auth: .none)
        let wrongToken = await client.post(["jsonrpc": "2.0", "id": 1, "method": "ping"], auth: .wrong)
        let browser = await client.post(["jsonrpc": "2.0", "id": 1, "method": "ping"], origin: "https://evil.example")
        let fileMode = (try? FileManager.default.attributesOfItem(atPath: AgentSession.configURL.path)[.posixPermissions] as? Int) ?? 0
        print("SELFTEST agent auth no-token=\(noToken.status) wrong-token=\(wrongToken.status) origin=\(browser.status) config-mode=\(String(fileMode, radix: 8)) bound=\(server.url.hasPrefix("http://127.0.0.1:"))")

        // MCP handshake.
        let initReply = await client.rpc("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:],
                                                         "clientInfo": ["name": "agenttest", "version": "1"]])
        let initialized = await client.post(["jsonrpc": "2.0", "method": "notifications/initialized"])
        let list = await client.rpc("tools/list", [:])
        let names = ((list?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
        print("SELFTEST agent init version=\(initReply?["protocolVersion"] ?? "-") initialized=\(initialized.status) tools=\(names)")

        // Observe → click → verify.
        let first = await client.tool("observe", [:])
        let elements = first.json?["elements"] as? [[String: Any]] ?? []
        let press = elements.first { $0["title"] as? String == "Press me" }?["id"] as? String ?? "-"
        let secure = elements.first { $0["role"] as? String == "SecureTextField" || $0["subrole"] as? String == "SecureTextField" }
        print("SELFTEST agent observe elements=\(elements.count) press=\(press) secure-listed=\(secure != nil) secure-value-hidden=\(secure?["value"] == nil)")

        let unknownArg = await client.tool("click", ["element_id": press, "force": true])
        let stale = await client.tool("click", ["element_id": "e999"])
        let badType = await client.tool("observe", ["max_elements": "lots"])
        print("SELFTEST agent validation unknown-arg=[\(unknownArg.text)] stale=[\(stale.text)] bad-type=[\(badType.text)]")

        let click = await client.tool("click", ["element_id": press])
        let changed = click.json?["changed"] as? [String: Any]
        print("SELFTEST agent click error=\(click.isError) text=[\(click.isError ? click.text : "")] method=\(click.json?["method"] ?? "-") changed-any=\(changed?["any"] ?? "-") appeared=\((changed?["appeared"] as? [String])?.joined(separator: "|") ?? "-") presses=\(window.presses)")

        let second = await client.tool("observe", [:])
        let verified = (second.json?["elements"] as? [[String: Any]] ?? []).contains { $0["value"] as? String == "Pressed 1 time" }
        _ = await client.tool("finish", ["summary": "Pressed the button once; the label reads Pressed 1 time.", "success": verified])
        try? await Task.sleep(for: .seconds(0.2))
        print("SELFTEST agent verify label-updated=\(verified) finished=\(finished.map { "\($0.1)" } ?? "no") deletes=\(window.deletes)")

        await runCursorTest(session: session, client: client, window: window)
        session.stop()
        print("SELFTEST agent config-removed=\(!FileManager.default.fileExists(atPath: AgentSession.configURL.path))")
        exit(0)
    }
}

extension AppDelegate {
    /// The real claude CLI, driving Pill's tools. Prints each tool call and the outcome.
    @MainActor
    func runLiveAgentTest(goal: String, session: AgentSession, window: AgentTestWindow) async {
        let runner = AgentRunner()
        let start = Date()
        let stamp = { String(format: "%5.1fs", Date().timeIntervalSince(start)) }
        session.router.onCall = { tool, args, result in
            let argText = (try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            print("SELFTEST live \(stamp()) call \(tool) \(argText) error=\(result.isError) \(result.text.prefix(160))")
        }
        session.router.onFinish = { summary, success in
            print("SELFTEST live \(stamp()) finish success=\(success) summary=\(summary)")
        }
        let mode: String? = session.router.allowed == ToolRouter.pointTools ? AgentMode.point.prompt : nil
        runner.start(goal: goal, tools: session.router.specs.map(\.name), modePrompt: mode) { event in
            switch event {
            case .started(let id, let mcp): print("SELFTEST live \(stamp()) session=\(id) mcp=\(mcp)")
            case .text(let t): print("SELFTEST live \(stamp()) says \(t.prefix(160))")
            case .toolUse(let name): print("SELFTEST live \(stamp()) tool_use \(name)")
            case .finished(let result, let isError, let turns, let id):
                print("SELFTEST live \(stamp()) result error=\(isError) turns=\(turns) session=\(id) presses=\(window.presses) deletes=\(window.deletes) text=\(result.prefix(200))")
                session.stop()
                exit(0)
            case .failed(let why):
                print("SELFTEST live \(stamp()) failed \(why)")
                session.stop()
                exit(1)
            }
        }
    }
}

extension AppDelegate {
    func runPillPointTest(_ question: String, window: AgentTestWindow) {
        MainActor.assumeIsolated {
            agent.target = { AgentTarget(pid: getpid(), windowTitle: AgentTestWindow.title) }
        }
        let start = Date()
        var steps: [String] = []
        let watch = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.state.isLoading, steps.last != self.state.answer, !self.state.answer.isEmpty { steps.append(self.state.answer) }
            }
        }
        state.input = "/work " + question
        state.submit()
        print("SELFTEST pill started loading=\(state.isLoading) footnote=\(state.footnote ?? "-") error=\(state.error ?? "-")")
        state.input = "/work second task"
        let busy = MainActor.assumeIsolated { agent.start(.work, goal: "x") }
        print("SELFTEST pill one-at-a-time second-refused=\(!busy)")
        func poll() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
                if state.isLoading && Date().timeIntervalSince(start) < 90 { poll(); return }
                watch.invalidate()
                let shown = MainActor.assumeIsolated { agent.cursor.isShown }
                print(String(format: "SELFTEST pill done %.1fs", Date().timeIntervalSince(start)) + " steps=\(steps) answer=[\(state.answer)] error=\(state.error ?? "-") footnote=\(state.footnote ?? "-") cursor-shown=\(shown) presses=\(window.presses) deletes=\(window.deletes)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    let after = MainActor.assumeIsolated { self.agent.cursor.overlayCount }
                    print("SELFTEST pill overlays-after-fade=\(after) config-left=\(FileManager.default.fileExists(atPath: AgentSession.configURL.path))")
                    exit(0)
                }
            }
        }
        poll()
    }
}

extension AppDelegate {
    func runPillDoTest(_ goal: String, target: AgentTarget, window: AgentTestWindow, stopAfterFirst: Bool, takeover: Bool = false) {
        MainActor.assumeIsolated { agent.target = { target } }
        let start = Date()
        let stamp = { String(format: "%5.1fs", Date().timeIntervalSince(start)) }
        var steps: [String] = []
        var prompts: [String] = []
        var taskID = ""
        var stopped = false
        var callsAtStop = 0
        if !goal.hasPrefix("/resume") { AllowRules.clear() }
        let userApp = NSWorkspace.shared.frontmostApplication   // given back afterwards
        var tookOver: Date?
        var pausedAt: Date?
        var resumedAt: Date?
        var pausedTexts: [String] = []
        state.input = goal.hasPrefix("/") ? goal : "/work " + goal
        // PILL_TEST_TYPING_MS: as if the goal took this long to type (the ready Claude starts meanwhile).
        if let ms = ProcessInfo.processInfo.environment["PILL_TEST_TYPING_MS"].flatMap(Double.init) {
            RunLoop.main.run(until: Date().addingTimeInterval(ms / 1000))
        }
        state.submit()
        MainActor.assumeIsolated { taskID = agent.router?.taskID ?? "" }
        print("SELFTEST pilldo \(stamp()) started loading=\(state.isLoading) error=\(state.error ?? "-")")
        let watch = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.state.isLoading, steps.last != self.state.answer, !self.state.answer.isEmpty { steps.append(self.state.answer) }
                if let p = self.state.prompt {
                    switch p {
                    case .approval(let title, let reason, let risk, _):
                        let allow = risk != .high
                        prompts.append("\(allow ? "ALLOW" : "DENY") [\(title) · \(reason)]")
                        print("SELFTEST pilldo \(stamp()) approval \(prompts.last!)")
                        self.state.answerPrompt(enter: allow, escape: !allow)
                    case .question(let q):
                        prompts.append("QUESTION [\(q)]")
                        print("SELFTEST pilldo \(stamp()) question [\(q)] → skipped")
                        self.state.answerPrompt(escape: true)
                    }
                }
                // Takeover drill: a real (untagged) zero-length scroll, like you touching the trackpad.
                if takeover, tookOver == nil, AuditLog.shared.lines(task: taskID).count >= 1 {
                    tookOver = Date()
                    CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)?.post(tap: .cgSessionEventTap)
                }
                let paused = MainActor.assumeIsolated { self.agent.pause.isPaused }
                if paused, pausedAt == nil { pausedAt = Date(); pausedTexts.append(self.state.answer) }
                if !paused, pausedAt != nil, resumedAt == nil { resumedAt = Date() }
                if stopAfterFirst, !stopped, AuditLog.shared.lines(task: taskID).count >= 1 {
                    stopped = true
                    callsAtStop = AuditLog.shared.lines(task: taskID).count
                    self.state.escapePressed()               // Esc mid-task
                    print("SELFTEST pilldo \(stamp()) pressed Esc after \(callsAtStop) call(s)")
                }
            }
        }
        func poll() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
                let running = MainActor.assumeIsolated { agent.isRunning }
                if (state.isLoading || running) && Date().timeIntervalSince(start) < 150 { poll(); return }
                // Give a stopped task time to (not) do anything more.
                DispatchQueue.main.asyncAfter(deadline: .now() + (stopped ? 2 : 0.3)) { [self] in
                    watch.invalidate()
                    let lines = AuditLog.shared.lines(task: taskID)
                    for l in lines {
                        print("SELFTEST pilldo audit \(l["step"] ?? "?") \(l["tool"] ?? "?") target=[\(l["target"] ?? "")] decision=\(l["decision"] ?? "") approver=\(l["approver"] ?? "") result=[\(String(describing: l["result"] ?? "").prefix(90))]")
                    }
                    let stopMs = MainActor.assumeIsolated { agent.lastStopMs }
                    if let tookOver {
                        let pauseMs = pausedAt.map { Int($0.timeIntervalSince(tookOver) * 1000) } ?? -1
                        let heldMs = (pausedAt != nil && resumedAt != nil) ? Int(resumedAt!.timeIntervalSince(pausedAt!) * 1000) : -1
                        // Mutating actions that finished while paused (there should be none).
                        let fmt = ISO8601DateFormatter()
                        let during = lines.filter { l in
                            guard ["click", "type", "key", "scroll", "app"].contains(l["tool"] as? String ?? ""),
                                  let t = (l["time"] as? String).flatMap(fmt.date(from:)), let p = pausedAt else { return false }
                            return t > p.addingTimeInterval(0.05) && t < (resumedAt ?? .distantFuture)
                        }.count
                        print("SELFTEST pilldo takeover paused-after=\(pauseMs)ms held=\(heldMs)ms actions-while-paused=\(during) paused-text=\(pausedTexts)")
                    }
                    print("SELFTEST pilldo \(stamp()) done steps=\(steps) answer=[\(state.answer)] error=\(state.error ?? "-") prompts=\(prompts.count) presses=\(window.presses) deletes=\(window.deletes) name=[\(window.nameField.stringValue)] password-empty=\(window.passwordField.stringValue.isEmpty)" + (stopped ? " stop-ms=\(stopMs.map { String(format: "%.0f", $0) } ?? "-") calls-after-stop=\(lines.count - callsAtStop)" : ""))
                    _ = userApp?.activate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
                }
            }
        }
        poll()
    }
}

/// A minimal MCP client for the self-tests: JSON-RPC over HTTP to Pill's own server.
struct MCPTestClient {
    let url: URL
    let token: String
    private static var nextID = 1

    struct Reply {
        let status: Int
        let body: [String: Any]?
    }

    struct ToolReply {
        let text: String
        let isError: Bool
        var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] }
    }

    enum Auth { case valid, none, wrong }

    func post(_ body: [String: Any], auth: Auth = .valid, origin: String? = nil) async -> Reply {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        switch auth {
        case .valid: req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .wrong: req.setValue("Bearer \(String(token.reversed()))", forHTTPHeaderField: "Authorization")
        case .none: break
        }
        if let origin { req.setValue(origin, forHTTPHeaderField: "Origin") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return Reply(status: -1, body: nil) }
        return Reply(status: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                     body: (try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
    }

    func rpc(_ method: String, _ params: [String: Any]) async -> [String: Any]? {
        Self.nextID += 1
        return await post(["jsonrpc": "2.0", "id": Self.nextID, "method": method, "params": params]).body?["result"] as? [String: Any]
    }

    func tool(_ name: String, _ args: [String: Any]) async -> ToolReply {
        let result = await rpc("tools/call", ["name": name, "arguments": args])
        let text = ((result?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "-"
        return ToolReply(text: text, isError: result?["isError"] as? Bool ?? true)
    }
}
