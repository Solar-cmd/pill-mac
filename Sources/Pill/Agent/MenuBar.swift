import AppKit
import ApplicationServices

/// The `menu` tool: list an app's menu bar commands, and press one through Accessibility. A press
/// works with the app in the background and never moves the pointer; the policy sees it as a
/// click on a menu item with that title (`Policy.menuRequests`).
enum MenuBar {
    /// One command in the menu bar: its path ("Tabs", "Next Tab"), shortcut in the key tool's
    /// words ("cmd+option+right"), and state.
    struct Item {
        let path: [String]
        let shortcut: String?
        let enabled: Bool
        let checked: Bool

        var title: String { path.last ?? "" }

        /// "Tabs > Next Tab (cmd+option+right)", with " [disabled]" for a disabled item and " ✓" for a checked one.
        var line: String {
            path.joined(separator: " > ") + (shortcut.map { " (\($0))" } ?? "") + (checked ? " ✓" : "") + (enabled ? "" : " [disabled]")
        }
    }

    enum Match: Equatable {
        case found(Int)
        case notFound(suggestions: [Int])
        case ambiguous([Int])
    }

    /// "Tabs > Next Tab" (or with ▸) → ["Tabs", "Next Tab"]; empty parts dropped.
    static func parts(_ path: String) -> [String] {
        path.replacingOccurrences(of: "▸", with: ">").split(separator: ">")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Titles compared without case, accents, or the difference between "…" and "...".
    static func same(_ a: String, _ b: String) -> Bool {
        fold(a) == fold(b)
    }

    private static func fold(_ s: String) -> String {
        s.replacingOccurrences(of: "...", with: "…").trimmingCharacters(in: .whitespaces)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Which item a path names: every part an exact title (any case). Failing that, the parts
    /// before the last exact and the last one part of exactly one title ("Tabs > Next" →
    /// "Tabs > Next Tab"). Two exact matches, or two partial ones, are ambiguous; with none, the
    /// items whose title contains the last part are suggested.
    static func match(_ path: String, in paths: [[String]]) -> Match {
        let wanted = parts(path)
        guard let last = wanted.last else { return .notFound(suggestions: []) }
        let head = wanted.dropLast()
        let exact = paths.indices.filter { i in
            paths[i].count == wanted.count && zip(paths[i], wanted).allSatisfy { same($0, $1) }
        }
        if exact.count == 1 { return .found(exact[0]) }
        if exact.count > 1 { return .ambiguous(exact) }
        let key = fold(last)
        let partial = paths.indices.filter { i in
            let p = paths[i]
            return p.count == wanted.count && zip(p.dropLast(), head).allSatisfy { same($0, $1) }
                && fold(p.last ?? "").contains(key)
        }
        if partial.count == 1 { return .found(partial[0]) }
        if partial.count > 1 { return .ambiguous(partial) }
        return .notFound(suggestions: Array(paths.indices.filter { fold(paths[$0].last ?? "").contains(key) }.prefix(5)))
    }

    /// Items listed by `list` with `filter`: those whose path contains it (any case).
    static func filtered(_ items: [Item], _ filter: String?) -> [Item] {
        guard let f = filter?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty else { return items }
        let key = fold(f)
        return items.filter { fold($0.path.joined(separator: " > ")).contains(key) }
    }

    // MARK: Shortcuts

    /// Menu glyphs (Carbon's kMenu…Glyph) for keys without a character.
    static let glyphs: [Int: String] = [
        0x02: "tab", 0x04: "enter", 0x09: "space", 0x0A: "forwarddelete", 0x0B: "return", 0x17: "delete", 0x1B: "escape",
        0x62: "pageup", 0x64: "left", 0x65: "right", 0x68: "up", 0x6A: "down", 0x6B: "pagedown",
        0x6F: "f1", 0x70: "f2", 0x71: "f3", 0x72: "f4", 0x73: "f5", 0x74: "f6", 0x75: "f7", 0x76: "f8",
        0x77: "f9", 0x78: "f10", 0x79: "f11", 0x7A: "f12",
    ]

    /// AppKit's function-key characters (NSUpArrowFunctionKey …) and control characters.
    static let specialChars: [UInt32: String] = [
        0xF700: "up", 0xF701: "down", 0xF702: "left", 0xF703: "right",
        0xF704: "f1", 0xF705: "f2", 0xF706: "f3", 0xF707: "f4", 0xF708: "f5", 0xF709: "f6",
        0xF70A: "f7", 0xF70B: "f8", 0xF70C: "f9", 0xF70D: "f10", 0xF70E: "f11", 0xF70F: "f12",
        0xF728: "forwarddelete", 0xF729: "home", 0xF72B: "end", 0xF72C: "pageup", 0xF72D: "pagedown",
        0x08: "delete", 0x7F: "delete", 0x09: "tab", 0x0D: "return", 0x03: "enter", 0x1B: "escape", 0x20: "space",
    ]

    /// A menu item's shortcut in the key tool's words, from Accessibility's command character
    /// (or glyph) and modifier mask (1 shift, 2 option, 4 control, 8 no command). Nil without a key.
    static func shortcut(char: String?, glyph: Int?, modifiers: Int) -> String? {
        var key: String?
        if let char, let scalar = char.unicodeScalars.first, char.unicodeScalars.count == 1 {
            key = specialChars[scalar.value] ?? (scalar.properties.isWhitespace || scalar.value < 0x20 || (0xE000...0xF8FF).contains(scalar.value)
                ? nil : char.lowercased())
        }
        if key == nil, let glyph { key = glyphs[glyph] }
        guard let key else { return nil }
        var mods: [String] = []
        if modifiers & 8 == 0 { mods.append("cmd") }
        if modifiers & 4 != 0 { mods.append("ctrl") }
        if modifiers & 2 != 0 { mods.append("option") }
        if modifiers & 1 != 0 { mods.append("shift") }
        return (mods + [key]).joined(separator: "+")
    }

    // MARK: Reading the menu bar

    /// Menus whose items aren't the app's commands: the system's Services, and the Window menu's
    /// list of the app's windows (some of them the user's), which the caller drops by title.
    static let skippedSubmenus: Set<String> = ["Services"]

    /// The app's menu bar commands with their live elements, in menu order: no Apple menu, no
    /// separators, no Services; a submenu's items under its path (three levels at most). Items
    /// named like one of `windowTitles` (the app's open windows, in its Window menu) are left out.
    static func read(pid: pid_t, windowTitles: Set<String> = []) -> [(item: Item, ref: AXUIElement)] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        guard let bar = Perception.attr(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        var out: [(item: Item, ref: AXUIElement)] = []
        for top in children(bar as! AXUIElement) {
            let title = Perception.attr(top, kAXTitleAttribute) as? String ?? ""
            guard !title.isEmpty, title != "Apple" else { continue }
            for menu in children(top) { walk(menu, path: [title], windowTitles: windowTitles, into: &out) }
        }
        return out
    }

    private static let itemAttributes = [kAXTitleAttribute, kAXEnabledAttribute, kAXMenuItemCmdCharAttribute,
                                         kAXMenuItemCmdGlyphAttribute, kAXMenuItemCmdModifiersAttribute,
                                         kAXMenuItemMarkCharAttribute, kAXChildrenAttribute] as CFArray

    private static func walk(_ menu: AXUIElement, path: [String], windowTitles: Set<String>,
                             into out: inout [(item: Item, ref: AXUIElement)]) {
        guard out.count < 1500 else { return }
        for el in children(menu) {
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, itemAttributes, [], &values) == .success,
                  let v = values as? [AnyObject], v.count == 7 else { continue }
            let title = (v[0] as? String ?? "").trimmingCharacters(in: .whitespaces)
            if title.isEmpty { continue }                                  // a separator
            if path.first == "Window", windowTitles.contains(title) { continue }
            let submenus = (v[6] as? [AXUIElement]) ?? []
            if !submenus.isEmpty {
                guard path.count < 3, !skippedSubmenus.contains(title) else { continue }
                for sub in submenus { walk(sub, path: path + [title], windowTitles: windowTitles, into: &out) }
                continue
            }
            let mark = (v[5] as? String) ?? ""
            let item = Item(path: path + [title],
                            shortcut: shortcut(char: v[2] as? String, glyph: (v[3] as? NSNumber)?.intValue,
                                               modifiers: (v[4] as? NSNumber)?.intValue ?? 0),
                            enabled: (v[1] as? Bool) ?? true, checked: !mark.isEmpty)
            out.append((item, el))
        }
    }

    private static func children(_ el: AXUIElement) -> [AXUIElement] {
        (Perception.attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }
}

// MARK: The tool

extension ToolRouter {
    static let menuHelp = "The app's menu bar commands. action \"list\" lists them as “Menu > Item (shortcut)”, with [disabled] and ✓ marks; give filter to list only paths containing it. action \"press\" chooses one by path, e.g. \"Tabs > Next Tab\" (titles as listed, any case; a unique part of the last title is enough). It acts on your window. Pressing an enabled item while your window is the app's active one works in the background without the pointer, so prefer it to cmd shortcuts. Otherwise (and for a [disabled] item: apps often mark menu items disabled while in the background) it waits for a moment to bring your window forward and open the menu, then presses the item if it's enabled for your window. Returns what changed."

    static let staleMenuNote = "the app is in the background, so [disabled] marks and toggling titles (Show/Hide …) may be out of date; pressing a [disabled] item brings your window forward and opens its menu first, then presses it if it's enabled for your window"

    /// Whether the app's menus show their current state: only while it's the app in front.
    static func menusCurrent(_ t: AgentTarget) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == t.pid
    }

    /// The app's menu commands, minus its open windows' titles in its Window menu (they may be the user's).
    private func menuItems(_ t: AgentTarget) -> [(item: MenuBar.Item, ref: AXUIElement)] {
        let titles = Set(Perception.windows(of: t.pid).compactMap(Perception.title(of:)).filter { !$0.isEmpty })
        return MenuBar.read(pid: t.pid, windowTitles: titles)
    }

    func menu(_ args: [String: Any], _ note: CallNote) -> ToolResult {
        guard let t = currentTarget(), let app = t.app else { return .error(ToolError("no app to use the menus of")) }
        let name = app.localizedName ?? "the app"
        let all = menuItems(t)
        guard !all.isEmpty else { return .error(ToolError("\(name) shows no menu bar commands to Accessibility")) }
        if (args["action"] as? String) == "list" {
            note.decision = "read"
            note.approver = "-"
            let shown = MenuBar.filtered(all.map(\.item), args["filter"] as? String)
            let lines = shown.prefix(300).map(\.line)
            var out: [String: Any] = ["app": name, "items": Array(lines)]
            var notes: [String] = []
            if shown.count > lines.count { out["truncated"] = true; notes.append("give filter to see the rest") }
            if shown.isEmpty { notes.append("nothing matches the filter") }
            if !Self.menusCurrent(t) { notes.append(Self.staleMenuNote) }
            if !notes.isEmpty { out["note"] = notes.joined(separator: "; ") }
            return .json(out)
        }
        guard let path = (args["path"] as? String).flatMap({ MenuBar.parts($0).isEmpty ? nil : $0 }) else {
            return .error(ToolError("give path, e.g. \"Edit > Select All\""))
        }
        let paths = all.map(\.item.path)
        let found: (item: MenuBar.Item, ref: AXUIElement)
        switch MenuBar.match(path, in: paths) {
        case .found(let i): found = all[i]
        case .ambiguous(let ii):
            return .error(ToolError("“\(path)” matches more than one item: " + ii.prefix(5).map { "“\(all[$0].item.path.joined(separator: " > "))”" }.joined(separator: ", ")))
        case .notFound(let ii):
            let hint = ii.isEmpty ? "; use action list (with filter) to see the menus" : "; did you mean " + ii.map { "“\(all[$0].item.path.joined(separator: " > "))”" }.joined(separator: ", ")
            return .error(ToolError("\(name) has no menu item “\(path)”" + hint))
        }
        let item = found.item
        let shown = item.path.joined(separator: " > ")
        let requests = Policy.menuRequests(title: item.title, shortcut: item.shortcut, bundleID: app.bundleIdentifier ?? "",
                                           appName: name, windowTitle: registry.windowTitle)
        guard let req = Policy.strictest(requests, policyContext()) else { return .error(ToolError("nothing to press")) }
        if let e = gate(req, action: "choose “\(shown)” from \(name)'s menu", note: note) { return .error(e) }
        if isCancelled { return .error(ToolError("the task was stopped")) }
        note.extra["menu"] = shown

        // A menu command acts on the app's key window: in the background only while that's the
        // task's window (or a popup over it). Otherwise its window comes forward first, like a shortcut.
        if item.enabled, keysReach(t) {
            note.extra["method"] = "AXPress"
            return pressMenu(found.ref, shown: shown, target: t)
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != t.pid {
            let fr = Policy.Request(kind: .appActivate, bundleID: req.bundleID, appName: name, windowTitle: req.windowTitle)
            if let e = gate(fr, action: "bring \(name) forward to choose “\(shown)”", note: note) { return .error(e) }
        }
        return borrowScreen(t, note: note, focusWindow: popup(in: t) == nil) { interrupted in
            guard keysReach(t) else {
                return .error(ToolError("your window in \(name) couldn't be brought to the front, so “\(shown)” wasn't chosen"))
            }
            if interrupted() {
                return .error(isCancelled ? ToolError("the task was stopped") : Self.interrupted("“\(shown)” (not chosen)"))
            }
            note.extra["method"] = "AXPress-window"
            // Apps update a menu's items when it opens (or for a shortcut), not when they come
            // forward or are read through Accessibility, so [disabled] may be stale: open the
            // item's menu, wait for it to be enabled for the window now in front, then press it.
            note.extra["menus_opened"] = Self.openMenus(above: found.ref)
            let deadline = Date().addingTimeInterval(0.6)
            while (Perception.attr(found.ref, kAXEnabledAttribute) as? Bool) != true && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.03)
            }
            guard (Perception.attr(found.ref, kAXEnabledAttribute) as? Bool) == true else {
                Self.closeMenus(above: found.ref)
                return .error(ToolError("“\(shown)” is disabled for your window right now"))
            }
            if isCancelled { Self.closeMenus(above: found.ref); return .error(ToolError("the task was stopped")) }
            var result = pressMenu(found.ref, shown: shown, target: t)
            result.object?["method"] = "AXPress (your window brought forward)"
            return result
        }
    }

    /// Opens the menus an item is in, from the menu bar down (each press from its own thread, as
    /// opening a menu may not answer until it closes). Returns how many it asked to open.
    static func openMenus(above item: AXUIElement) -> Int {
        var chain: [AXUIElement] = []
        var el = item
        while let parent = Perception.attr(el, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID(), chain.count < 6 {
            let p = parent as! AXUIElement
            let role = Perception.attr(p, kAXRoleAttribute) as? String
            if role == "AXMenuBar" { break }
            if role == "AXMenuBarItem" || role == "AXMenuItem" { chain.insert(p, at: 0) }
            el = p
        }
        for opener in chain {
            Thread.detachNewThread {
                AXUIElementSetMessagingTimeout(opener, 600)
                _ = AXUIElementPerformAction(opener, kAXPressAction as CFString)
            }
            Thread.sleep(forTimeInterval: 0.12)
        }
        return chain.count
    }

    /// Closes the menus `openMenus` opened, innermost first.
    static func closeMenus(above item: AXUIElement) {
        var menus: [AXUIElement] = []
        var el = item
        while let parent = Perception.attr(el, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID(), menus.count < 6 {
            let p = parent as! AXUIElement
            let role = Perception.attr(p, kAXRoleAttribute) as? String
            if role == "AXMenuBar" { break }
            if role == "AXMenu" { menus.append(p) }
            el = p
        }
        for m in menus { AXUIElementPerformAction(m, kAXCancelAction as CFString) }
    }

    /// Presses a menu item and reports what changed. The press goes from its own thread on its own
    /// long timeout: an item that opens a modal dialog answers only once the dialog closes, and a
    /// short timeout would make Accessibility send the press a second time.
    private func pressMenu(_ ref: AXUIElement, shown: String, target t: AgentTarget) -> ToolResult {
        let before = lookSnapshot(t)
        let done = DispatchSemaphore(value: 0)
        let box = Box<AXError>(.cannotComplete)
        Thread.detachNewThread {
            AXUIElementSetMessagingTimeout(ref, 600)
            _ = box.setOnce(AXUIElementPerformAction(ref, kAXPressAction as CFString))
            done.signal()
        }
        let answered = done.wait(timeout: .now() + 1.0) == .success
        let changed = Self.changes(before, settledLook(t))
        var out: [String: Any] = ["chose": shown, "method": "AXPress", "changed": changed]
        if answered, box.value != .success, changed["any"] as? Bool != true {
            out["note"] = "the app refused it or nothing visible changed; it may be disabled for your window right now"
        } else if !answered {
            out["note"] = "the app is still busy with it (perhaps a dialog it opened); observe to see"
        }
        return .json(out)
    }
}
