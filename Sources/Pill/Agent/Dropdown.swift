import AppKit
import ApplicationServices

/// Dropdowns in one step: `click` with `choose` opens a popup button's menu, picks the item by
/// title and lets the menu close, in about a third of a second. Without it a dropdown took two
/// clicks, an observe and two or three model turns (6–8 s in the demo).
enum Dropdown {
    static let roles: Set<String> = ["AXPopUpButton", "AXMenuButton"]

    /// Item titles as they appear, without separators or blank entries.
    static func titles(_ items: [AXUIElement]) -> [String] {
        items.map { (Perception.attr($0, kAXTitleAttribute) as? String) ?? "" }
    }

    /// The menu a popup button opened (its AXMenu child), waiting up to `limit`.
    static func openMenu(of popup: AXUIElement, limit: TimeInterval = 1.0) -> AXUIElement? {
        let deadline = Date().addingTimeInterval(limit)
        repeat {
            for child in (Perception.attr(popup, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            where Perception.attr(child, kAXRoleAttribute) as? String == "AXMenu" { return child }
            Thread.sleep(forTimeInterval: 0.03)
        } while Date() < deadline
        return nil
    }

    static func items(of menu: AXUIElement) -> [AXUIElement] {
        ((Perception.attr(menu, kAXChildrenAttribute) as? [AXUIElement]) ?? []).filter {
            Perception.attr($0, kAXRoleAttribute) as? String == "AXMenuItem"
                && !((Perception.attr($0, kAXTitleAttribute) as? String) ?? "").isEmpty
        }
    }

    /// Presses without waiting for the answer: in another app, opening a menu may not answer
    /// until it closes (and a short timeout makes Accessibility send it again).
    static func pressDetached(_ e: AXUIElement) {
        if Perception.isOwn(e) { _ = Perception.perform(e, kAXPressAction); return }
        AXUIElementSetMessagingTimeout(e, 600)
        Thread.detachNewThread { _ = AXUIElementPerformAction(e, kAXPressAction as CFString) }
    }

    static func cancel(_ menu: AXUIElement) { _ = Perception.perform(menu, kAXCancelAction) }
}

extension ToolRouter {
    /// Opens the dropdown `el` and picks the item titled `wanted` (exact, then starts with, then contains).
    func choose(_ id: String, _ el: (info: ElementInfo, ref: AXUIElement), wanted: String, target t: AgentTarget,
                app: NSRunningApplication, note: CallNote) -> ToolResult {
        let name = app.localizedName ?? "the app"
        let before = lookSnapshot(t)
        Dropdown.pressDetached(el.ref)
        // A menu that was just closing can swallow the press: try once more.
        var opened = Dropdown.openMenu(of: el.ref, limit: 0.3)
        if opened == nil {
            Dropdown.pressDetached(el.ref)
            opened = Dropdown.openMenu(of: el.ref, limit: 0.8)
        }
        guard var menu = opened else {
            return .error(ToolError("\(id)'s menu didn't open where Accessibility can see it; click \(id) without choose, then observe"))
        }
        let items = Dropdown.items(of: menu)
        let titles = Dropdown.titles(items)
        guard let k = TaskWindow.pick(titles, matching: wanted) else {
            Dropdown.cancel(menu)
            return .error(ToolError("\(id) has no option “\(wanted)”; its options: " + titles.prefix(40).map { "“\($0)”" }.joined(separator: ", ")))
        }
        guard (Perception.attr(items[k], kAXEnabledAttribute) as? Bool) != false else {
            Dropdown.cancel(menu)
            return .error(ToolError("“\(titles[k])” is disabled in \(id)'s menu"))
        }
        // The option is its own decision (an item may be risky even if the dropdown isn't).
        var item = items[k]
        if let info = Perception.info(item) {
            let req = Policy.Request(kind: .click, bundleID: app.bundleIdentifier ?? "", appName: name,
                                     windowTitle: registry.windowTitle, element: Self.facts(info))
            // Asking takes a while, and answering in the pill would close the menu: close it
            // first, ask, then open it again for the pick.
            let asks: Bool
            if case .ask = Policy.evaluate(req, policyContext(rules: rules())) { asks = true } else { asks = false }
            if asks { Dropdown.cancel(menu) }
            if let e = gate(req, action: "choose “\(titles[k])” in “\(el.info.label.isEmpty ? id : el.info.label)”", note: note) {
                if !asks { Dropdown.cancel(menu) }
                return .error(e)
            }
            if asks {
                Dropdown.pressDetached(el.ref)
                guard let again = Dropdown.openMenu(of: el.ref),
                      let k2 = TaskWindow.pick(Dropdown.titles(Dropdown.items(of: again)), matching: titles[k]) else {
                    return .error(ToolError("\(id)'s menu didn't open again after approval; observe and try again"))
                }
                menu = again
                item = Dropdown.items(of: again)[k2]
            }
        }
        if isCancelled { Dropdown.cancel(menu); return .error(ToolError("the task was stopped")) }
        Dropdown.pressDetached(item)
        note.extra["method"] = "AXPress (menu)"
        note.extra["chose"] = titles[k]
        let after = settledLook(t, watching: el.ref)
        var out: [String: Any] = ["clicked": id, "chose": titles[k], "method": "AXPress (menu)", "changed": Self.changes(before, after)]
        if let v = Perception.attr(el.ref, kAXValueAttribute) as? String { out["value"] = v }
        if Dropdown.openMenu(of: el.ref, limit: 0) != nil { out["note"] = "the menu is still open; observe to see why" }
        return .json(out)
    }

    /// After a plain click: the menu it opened, its items given IDs so one can be clicked without
    /// another observe. Nil when no menu opened.
    func openedMenu(by el: AXUIElement, target t: AgentTarget, look: Perception.Snapshot?) -> [[String: Any]]? {
        guard let look, Dropdown.openMenu(of: el, limit: 0) != nil else { return nil }
        let ids = registry.replace(with: look, target: t)
        let items = zip(ids, look.elements).filter { $0.1.info.role == "AXMenuItem" && !$0.1.info.label.isEmpty }
        guard !items.isEmpty else { return nil }
        return items.prefix(60).map { ["id": $0.0, "title": $0.1.info.label] }
    }
}
