import AppKit
import ApplicationServices

/// The `tab` tool: which tab is showing in Claude's browser window, every tab's title, and
/// switching to one by title. Works by the browser's own "Next Tab" menu command and the window's
/// title (which is the showing tab's title), so it runs in the background and needs no pointer.
/// Learned from Cra, where the sidebar's tab rows can't be pressed and Chromium's tab strip is
/// hidden and stale, but Tabs ▸ Next Tab works with the app in the background (~0.1–0.3 s a tab).
enum BrowserTabs {
    /// Menu paths of "next tab" in browsers: Cra/Arc, Chrome/Brave/Edge, Safari.
    static let nextTabPaths: [[String]] = [["Tabs", "Next Tab"], ["Tab", "Select Next Tab"], ["Window", "Show Next Tab"],
                                           ["Tab", "Next Tab"], ["Window", "Select Next Tab"]]
    /// Browsers by bundle ID, for `observe` to name the showing tab.
    static let browsers: Set<String> = ["dk.kildahl.cra", "company.thebrowser.Browser", "com.google.Chrome", "com.brave.Browser",
                                        "com.microsoft.edgemac", "com.apple.Safari", "org.mozilla.firefox"]

    /// The index of the menu item to use for "next tab", if the app has one.
    static func nextTabIndex(_ paths: [[String]]) -> Int? {
        for want in nextTabPaths {
            if let i = paths.firstIndex(where: { $0.count == 2 && MenuBar.same($0[0], want[0]) && MenuBar.same($0[1], want[1]) }) { return i }
        }
        return nil
    }

    /// The step a cycle should stop at: `wanted` found (its index in `seen`), or nil to keep going.
    /// Titles match like windows do: exact, then starts with, then contains (any case).
    static func found(_ wanted: String, in seen: [String]) -> Int? { TaskWindow.pick(seen, matching: wanted) }
}

extension ToolRouter {
    func tab(_ args: [String: Any], _ note: CallNote) -> ToolResult {
        guard let t = currentTarget(), let app = t.app else { return .error(ToolError("no browser window to use")) }
        let name = app.localizedName ?? "the browser"
        let action = args["action"] as? String ?? "list"
        let wanted = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if action == "switch", wanted.isEmpty { return .error(ToolError("give title: part of the tab's title")) }
        let items = MenuBar.read(pid: t.pid)
        guard let i = BrowserTabs.nextTabIndex(items.map(\.item.path)) else {
            return .error(ToolError("\(name) has no Next Tab menu command; use observe and click its tabs instead"))
        }
        let next = items[i]
        let req = Policy.Request(kind: .click, bundleID: app.bundleIdentifier ?? "", appName: name, windowTitle: registry.windowTitle,
                                 element: Policy.Element(role: "AXMenuItem", label: next.item.title))
        let what = action == "switch" ? "switch \(name) to the tab “\(wanted.prefix(60))”" : "look through \(name)'s tabs"
        if let e = gate(req, action: what, note: note) { return .error(e) }
        if isCancelled { return .error(ToolError("the task was stopped")) }
        note.extra["tab_action"] = action

        // "Next Tab" acts on the app's key window: in the background only while that's Claude's.
        if keysReach(t) { return cycle(t, next: next.ref, action: action, wanted: wanted, name: name) }
        return borrowScreen(t, note: note, focusWindow: true) { interrupted in
            guard keysReach(t) else { return .error(ToolError("your \(name) window couldn't be brought to the front, so its tabs weren't changed")) }
            if interrupted() { return .error(isCancelled ? ToolError("the task was stopped") : Self.interrupted("the tab switch")) }
            return cycle(t, next: next.ref, action: action, wanted: wanted, name: name)
        }
    }

    private func cycle(_ t: AgentTarget, next: AXUIElement, action: String, wanted: String, name: String) -> ToolResult {
        let window = t.window
        func title() -> String { window.flatMap(Perception.title(of:)) ?? registry.windowTitle }
        let start = title()
        if action == "switch", let _ = BrowserTabs.found(wanted, in: [start]) {
            return .json(["active_tab": start, "switched": false, "note": "that tab is already showing"])
        }
        var seen = [start]
        AXUIElementSetMessagingTimeout(next, 3)
        for _ in 0..<80 {
            if isCancelled { return .error(ToolError("the task was stopped")) }
            let previous = seen.last ?? start
            let t0 = Date()
            _ = AXUIElementPerformAction(next, kAXPressAction as CFString)
            var now = title()
            while now == previous, Date().timeIntervalSince(t0) < 1.5 {
                Thread.sleep(forTimeInterval: 0.04)
                now = title()
            }
            if now == previous { break }                      // nothing moved: one tab, or the command is off
            if now == start { break }                         // all the way round
            seen.append(now)
            if action == "switch", let k = BrowserTabs.found(wanted, in: [now]), k == 0 {
                return .json(["active_tab": now, "switched": true,
                              "note": "the page in your window changed; observe to read it (element IDs from before no longer apply)"])
            }
        }
        // Back where it started (a list, or a title that wasn't found).
        let back = title()
        let tabs = seen.enumerated().map { i, s in i == 0 ? "\(s)  ← showing" : s }
        if action == "switch" {
            return .error(ToolError("no tab in your \(name) window is titled “\(wanted)”; its tabs: " + seen.prefix(40).map { "“\($0.prefix(60))”" }.joined(separator: ", ")
                                    + (back == start ? "" : ". Note: it stopped on “\(back)”")))
        }
        return .json(["active_tab": back, "tabs": Array(tabs.prefix(80)),
                      "note": back == start ? "listed by stepping through them; you're back on the tab you started on" : "the showing tab is now “\(back)”"])
    }
}
