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
