import AppKit

// `--demochoose <file>`: drives the demo through Pill's real tool server (no Claude): picks
// dropdown options with click's choose, and checks timing and the menu listing of a plain click.
extension AppDelegate {
    @MainActor func runDemoChooseTest(out: String) {
        let w = DemoWindow()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Safety: whatever happens, close menus and quit after 20 s.
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 20)
            try? "TIMEOUT".appending("\n").write(toFile: out + ".timeout", atomically: true, encoding: .utf8)
            exit(2)
        }
        let session = AgentSession()
        session.router.allowed = ToolRouter.workTools.union(["finish"])
        session.router.mode = .work
        session.router.rules = { [] }
        session.router.approve = { _, reply in reply(.allow) }
        let title = DemoWindow.title
        session.router.target = { AgentTarget(pid: getpid(), windowTitle: title) }
        Task { @MainActor in
            var lines: [String] = [] {
                didSet { try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) }
            }
            func done() { try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8); session.stop(); exit(0) }
            do { try await session.start() } catch { lines.append("server failed"); done() }
            let client = MCPTestClient(url: URL(string: session.server!.url)!, token: session.server!.token)
            func id(of label: String, role: String) async -> String? {
                let r = await client.tool("observe", [:])
                guard let o = try? JSONSerialization.jsonObject(with: Data(r.text.utf8)) as? [String: Any],
                      let els = o["elements"] as? [[String: Any]] else { return nil }
                return els.first { ($0["role"] as? String)?.contains(role) == true && "\($0)".contains(label) }?["id"] as? String
            }
            // 1. choose Canada in Country.
            lines.append("started")
            if let c = await id(of: "Country", role: "PopUp") {
                lines.append("found \(c)")
                let t0 = Date()
                let r = await client.tool("click", ["element_id": c, "choose": "canada"])
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                lines.append("choose ms=\(ms) error=\(r.isError) result=\(r.text.prefix(200))")
            } else { lines.append("no Country popup") }
            // 2. An option that isn't there.
            if let c = await id(of: "Country", role: "PopUp") {
                let r = await client.tool("click", ["element_id": c, "choose": "Narnia"])
                lines.append("missing error=\(r.isError) result=\(r.text.prefix(200))")
            }
            // 3. choose on something that isn't a dropdown.
            if let b = await id(of: "Submit", role: "Button") {
                let r = await client.tool("click", ["element_id": b, "choose": "x"])
                lines.append("not-dropdown error=\(r.isError) result=\(r.text.prefix(140))")
            }
            // 4. A plain click on the dropdown lists the open menu's items with IDs; click one.
            if let c = await id(of: "Country", role: "PopUp") {
                let r = await client.tool("click", ["element_id": c])
                let o = (try? JSONSerialization.jsonObject(with: Data(r.text.utf8))) as? [String: Any]
                let items = (o?["menu_items"] as? [[String: Any]]) ?? []
                lines.append("plain-click items=\(items.map { $0["title"] as? String ?? "" })")
                if let mex = items.first(where: { ($0["title"] as? String) == "Mexico" })?["id"] as? String {
                    let r2 = await client.tool("click", ["element_id": mex])
                    lines.append("item-click error=\(r2.isError) result=\(r2.text.prefix(120))")
                }
            }
            // 5. The whole form in one steps call, then the grader.
            let r0 = await client.tool("observe", [:])
            let els = ((try? JSONSerialization.jsonObject(with: Data(r0.text.utf8))) as? [String: Any])?["elements"] as? [[String: Any]] ?? []
            func find(_ text: String, _ role: String) -> String {
                els.first { ($0["role"] as? String)?.contains(role) == true && "\($0)".contains(text) }?["id"] as? String ?? "?"
            }
            let steps: [[String: Any]] = [
                ["tool": "type", "element_id": find("Full name", "TextField"), "text": "Jordan Lee"],
                ["tool": "type", "element_id": find("Email", "TextField"), "text": "jordan.lee@example.com"],
                ["tool": "type", "element_id": find("Phone", "TextField"), "text": "555-0142"],
                ["tool": "click", "element_id": find("Country", "PopUp"), "choose": "Canada"],
                ["tool": "click", "element_id": find("Subscribe", "CheckBox")],
                ["tool": "click", "element_id": find("Submit", "Button")],
            ]
            let t1 = Date()
            let rs = await client.tool("steps", ["steps": steps])
            let o5 = (try? JSONSerialization.jsonObject(with: Data(rs.text.utf8))) as? [String: Any]
            lines.append("steps ms=\(Int(Date().timeIntervalSince(t1) * 1000)) error=\(rs.isError) ran=\(o5?["ran"] ?? "?")/\(o5?["of"] ?? "?") stopped=\(o5?["stopped"] ?? "-")")
            let graded = w.screen(0).check()
            lines.append("grader pass=\(graded.0) \(graded.1)")
            // 5b. Human typing (with typos) into a demo field, several times.
            let nameField = w.screen(0).view.subviewsDeep().compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "Full name" }
            for k in 0..<6 {
                nameField?.stringValue = ""
                let r = await client.tool("type", ["element_id": find("Full name", "TextField"), "text": "Jordan Lee Smithson"])
                let o = (try? JSONSerialization.jsonObject(with: Data(r.text.utf8))) as? [String: Any]
                lines.append("type \(k): field=“\(nameField?.stringValue ?? "?")” error=\(r.isError) method=\(o?["method"] ?? "?") value_now=\(o?["value_now"] ?? "-")")
            }
            // 6. A bad step stops the batch and says so.
            let bad = await client.tool("steps", ["steps": [["tool": "click", "element_id": "e999"], ["tool": "click", "element_id": find("Submit", "Button")]]])
            lines.append("bad-step error=\(bad.isError) \(bad.text.prefix(160))")
            let notAllowed = await client.tool("steps", ["steps": [["tool": "app", "action": "quit"]]])
            lines.append("not-allowed error=\(notAllowed.isError) \(notAllowed.text.prefix(120))")
            try? await Task.sleep(for: .milliseconds(300))
            let screen = w.screen(0)
            let popup = screen.view.subviewsDeep().compactMap { $0 as? NSPopUpButton }.first
            lines.append("country now=\(popup?.titleOfSelectedItem ?? "?")")
            done()
        }
    }
}

extension NSView {
    func subviewsDeep() -> [NSView] { subviews + subviews.flatMap { $0.subviewsDeep() } }
}
