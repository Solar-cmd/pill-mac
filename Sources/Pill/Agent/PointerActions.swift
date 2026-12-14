import AppKit
import ApplicationServices

// The mouse actions beyond a click: right-click (context menus), drag and drop, and hover. Like
// the click tool they run on the mutation queue, after the policy gate. Only a right-click on an
// element can run in the background (AXShowMenu); everything else borrows the screen.
extension ToolRouter {
    static let menuNote = "a context menu is open: click one of its items by id, or press escape to close it"

    // MARK: Right-click

    /// A right-click on an element: AXShowMenu first (background, no pointer), as safe as an
    /// Accessibility click; if the element can't show its menu that way, a real right-click.
    func rightClick(_ id: String, _ el: (info: ElementInfo, ref: AXUIElement), facts: Policy.Element,
                    target t: AgentTarget, app: NSRunningApplication, note: CallNote) -> ToolResult {
        let name = app.localizedName ?? "the app"
        let shown = facts.label.isEmpty ? id : facts.label
        let req = Policy.Request(kind: .rightClick, bundleID: app.bundleIdentifier ?? "", appName: name,
                                 windowTitle: registry.windowTitle, element: facts)
        if let e = gate(req, action: "right-click “\(shown)”", note: note) { return .error(e) }
        let center = CGPoint(x: el.info.frame.midX, y: el.info.frame.midY)
        var afterTry: Perception.Snapshot?
        if el.info.actions.contains("AXShowMenu") {
            showLabeled("Right-click", at: center)
            let before = try? Perception.snapshot(t, maxElements: 300)
            if isCancelled { return .error(ToolError("the task was stopped")) }
            Self.showMenuInBackground(el.ref)
            let items = waitForMenu(pid: t.pid, near: el.ref, at: center)
            afterTry = Self.settled(t, watching: el.ref)
            let changed = Self.changes(before, afterTry)
            // A menu we can see, or a window that changed, decides: some apps report success and
            // show nothing, others answer only once the menu has closed again.
            if !items.isEmpty || changed["any"] as? Bool == true {
                note.extra["method"] = "AXShowMenu"
                var out: [String: Any] = ["right_clicked": id, "method": "AXShowMenu", "changed": changed]
                if !items.isEmpty { out["menu"] = items; out["note"] = Self.menuNote }
                return .json(out)
            }
        }
        // Accessibility can't do it: a real right-click, which moves the pointer, so ask first.
        let pr = Policy.Request(kind: .pointerClick, bundleID: req.bundleID, appName: name, windowTitle: req.windowTitle, element: facts)
        let asked = Date()
        if let e = gate(pr, action: "right-click “\(shown)” with your pointer", note: note) { return .error(e) }
        let fresh = Date().timeIntervalSince(asked) < 0.25 ? afterTry : nil
        return pointerClick(at: center, style: ClickStyle(button: .right), target: t, note: note, before: fresh)
    }

    /// Sends AXShowMenu without waiting for the answer. Many apps answer only once the menu
    /// closes; a short timeout isn't the way round that, because Accessibility then sends the
    /// action again and the app opens the menu a second time after the first one closes. So it
    /// goes from its own thread, on its own reference to the element, with a long timeout.
    private static func showMenuInBackground(_ element: AXUIElement) {
        if Perception.isOwn(element) { _ = Perception.perform(element, kAXShowMenuAction); return }
        let ref = separateReference(to: element)
        AXUIElementSetMessagingTimeout(ref, 600)
        Thread.detachNewThread { _ = AXUIElementPerformAction(ref, kAXShowMenuAction as CFString) }
    }

    /// The same element through a reference of its own (from its parent's children), so a
    /// timeout set on it doesn't touch the registry's reference; the element itself if not found.
    private static func separateReference(to element: AXUIElement) -> AXUIElement {
        guard let parent = Perception.attr(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return element }
        let siblings = (Perception.attr(parent as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        return siblings.first { CFEqual($0, element) && $0 !== element } ?? element
    }

    /// The items of a context menu open in the app (as the app's child, or the element's), each
    /// registered under an ID (m1, m2 …) that click takes. Waits up to 0.6 s for it to appear.
    /// `point`: where it was opened (a menu pops up beside it).
    func waitForMenu(pid: pid_t, near element: AXUIElement?, at point: CGPoint?) -> [[String: Any]] {
        let deadline = Date().addingTimeInterval(0.6)
        repeat {
            if let menu = Self.openMenu(pid: pid, near: element, at: point) {
                let items: [(info: ElementInfo, ref: AXUIElement)] = ((Perception.attr(menu, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
                    .prefix(60)
                    .compactMap { item in Perception.info(item).map { ($0, item) } }
                    .filter { $0.info.role == "AXMenuItem" && !$0.info.label.isEmpty }
                guard !items.isEmpty else { return [] }
                let ids = registry.add(items, prefix: "m")
                return zip(ids, items).map { id, e in e.info.json(id: id) }
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        return []
    }

    private static func openMenu(pid: pid_t, near element: AXUIElement?, at point: CGPoint?) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        let isMenu = { (e: AXUIElement) in Perception.attr(e, kAXRoleAttribute) as? String == "AXMenu" }
        for parent in [element, app].compactMap({ $0 }) {
            for child in (Perception.attr(parent, kAXChildrenAttribute) as? [AXUIElement]) ?? [] where isMenu(child) {
                return child
            }
        }
        // Not every app lists an open context menu among its children: look just beside where it
        // pops up (below and to the right of the click, or flipped near a screen edge).
        guard let point else { return nil }
        for (dx, dy) in [(14, 12), (14, -12), (-14, 12), (-14, -12)] {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(point.x) + Float(dx), Float(point.y) + Float(dy), &hit) == .success,
                  var cur = hit else { continue }
            for _ in 0..<3 {
                if isMenu(cur) { return cur }
                guard let up = Perception.attr(cur, kAXParentAttribute), CFGetTypeID(up) == AXUIElementGetTypeID() else { break }
                cur = up as! AXUIElement
            }
        }
        return nil
    }

    // MARK: Drag

    /// An end of a drag, resolved: where it is, and what's there for the policy and the approval.
    private struct DragEnd {
        let point: CGPoint
        let facts: Policy.Element?
        /// “Archive”, or “x, y” when there's no label.
        var shown: String {
            let l = facts?.label ?? ""
            return l.isEmpty ? "\(Int(point.x)), \(Int(point.y))" : "“\(l)”"
        }
    }

    private func dragEnd(_ aim: Aim) -> Result<DragEnd, ToolError> {
        switch aim {
        case .element(let id):
            switch registry.resolve(id) {
            case .failure(let e): return .failure(e)
            case .success(let el):
                guard el.info.enabled else { return .failure(ToolError("element \(id) is disabled")) }
                return .success(DragEnd(point: CGPoint(x: el.info.frame.midX, y: el.info.frame.midY), facts: Self.facts(el.info)))
            }
        case .point(let p): return .success(DragEnd(point: p, facts: Self.dropTarget(at: p).element))
        case .rect: return .failure(ToolError("give an element ID or x and y"))
        }
    }

    /// What's under a global top-left point: the app whose window is there (Pill's overlays
    /// skipped), the window's title and the element, read through Accessibility.
    static func dropTarget(at p: CGPoint) -> Policy.Drop {
        guard let pid = windowOwner(at: p), let app = NSRunningApplication(processIdentifier: pid) else { return Policy.Drop() }
        var drop = Policy.Drop(bundleID: app.bundleIdentifier ?? "", appName: app.localizedName ?? "")
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.5)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(axApp, Float(p.x), Float(p.y), &hit) == .success, let hit {
            drop.element = Perception.info(hit).map(facts)
            if let w = Perception.attr(hit, kAXWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() {
                drop.windowTitle = Perception.attr(w as! AXUIElement, kAXTitleAttribute) as? String ?? ""
            }
        }
        return drop
    }

    func drag(_ args: [String: Any], _ note: CallNote) -> ToolResult {
        let ends: (from: Aim, to: Aim)
        switch Self.dragEnds(args) {
        case .failure(let e): return .error(e)
        case .success(let e): ends = e
        }
        let byElement = [ends.from, ends.to].contains { if case .element = $0 { true } else { false } }
        guard let t = byElement ? registry.target : currentTarget(), let app = t.app else {
            return .error(ToolError(byElement ? "observe first" : "no app to drag in"))
        }
        let from: DragEnd, to: DragEnd
        switch (dragEnd(ends.from), dragEnd(ends.to)) {
        case (.failure(let e), _), (_, .failure(let e)): return .error(e)
        case (.success(let a), .success(let b)): from = a; to = b
        }
        let space = DispatchQueue.main.sync { MainActor.assumeIsolated { CoordinateSpace.current } }
        for p in [from.point, to.point] where !space.screens.contains(where: { $0.contains(space.appKit(fromTopLeft: p)) }) {
            return .error(ToolError("that spot is off every display"))
        }
        let name = app.localizedName ?? "the app"
        var drop = Self.dropTarget(at: to.point)
        if case .element = ends.to {
            // The element is in the observed window: name it as observe did.
            drop = Policy.Drop(bundleID: app.bundleIdentifier ?? "", appName: name, windowTitle: registry.windowTitle, element: to.facts)
        }
        let mods = Self.canonicalModifiers(args["modifiers"] as? [String] ?? [])
        let sym = Self.modifierSymbols(mods)
        let holdMs = args["hold_ms"] as? Int ?? 150
        let duration = Double(args["duration_ms"] as? Int ?? 600) / 1000
        let req = Policy.Request(kind: .drag, bundleID: app.bundleIdentifier ?? "", appName: name,
                                 windowTitle: registry.windowTitle, element: from.facts, drop: drop)
        let action = "\(sym.isEmpty ? "" : sym + "-")drag \(from.shown) to \(to.shown) with your pointer"
        if let e = gate(req, action: action, note: note) { return .error(e) }
        note.extra["method"] = "pointer"
        if !mods.isEmpty { note.extra["modifiers"] = mods }
        let before = try? Perception.snapshot(t, maxElements: 300)

        return borrowScreen(t, note: note) { interrupted in
            if isCancelled { return .error(ToolError("the task was stopped")) }
            guard Self.lands(at: from.point, in: t, popup: popupNumber(t)) else {
                return .error(ToolError("another window covers where the drag starts, so Pill didn't drag; observe again"))
            }
            // With the app in front, what's under the drop spot must still be what was approved.
            let now = Self.dropTarget(at: to.point)
            guard now.bundleID == drop.bundleID, Policy.isTrash(now) == Policy.isTrash(drop) else {
                return .error(ToolError("what's under the drop spot changed, so Pill didn't drag; observe again"))
            }
            showLabeled(sym.isEmpty ? "Drag" : "\(sym) Drag", at: from.point)
            if interrupted() { return .error(isCancelled ? ToolError("the task was stopped") : Self.interrupted("the drag")) }
            let home = CGEvent(source: nil)?.location ?? from.point
            let src = CGEventSource(stateID: .privateState)
            let flags = Self.eventFlags(mods)
            func post(_ type: CGEventType, _ at: CGPoint) {
                guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: at, mouseButton: .left) else { return }
                e.setIntegerValueField(.mouseEventClickState, value: 1)
                if !flags.isEmpty { e.flags = flags }
                PillEvent.tagged(e).post(tap: .cghidEventTap)
            }
            func restore() -> Bool {
                post(.mouseMoved, home)
                Thread.sleep(forTimeInterval: 0.03)
                let at = CGEvent(source: nil)?.location ?? .zero
                let ok = hypot(at.x - home.x, at.y - home.y) < 1.5
                note.extra["pointer_restored"] = ok
                return ok
            }
            post(.mouseMoved, from.point)
            Thread.sleep(forTimeInterval: 0.03)
            post(.leftMouseDown, from.point)
            let held = Date()
            while Date().timeIntervalSince(held) * 1000 < Double(holdMs), !interrupted() { Thread.sleep(forTimeInterval: 0.02) }
            let path = Self.dragPath(from: from.point, to: to.point)
            let step = duration / Double(path.count)
            if let cursor {
                Task { @MainActor in
                    cursor.state = .acting
                    await cursor.move(to: to.point, duration: duration)
                    cursor.state = .acting
                    cursor.pulse(at: to.point)
                    try? await Task.sleep(for: .milliseconds(200))
                    cursor.state = .idle
                }
            }
            var aborted = interrupted()
            if !aborted {
                for p in path {
                    if interrupted() { aborted = true; break }
                    post(.leftMouseDragged, p)
                    Thread.sleep(forTimeInterval: step)
                }
            }
            if aborted {
                // Let go where it started, not wherever it had got to: that drops nothing anywhere new.
                post(.leftMouseDragged, from.point)
                Thread.sleep(forTimeInterval: 0.05)
                post(.leftMouseUp, from.point)
                _ = restore()
                if isCancelled { return .error(ToolError("the task was stopped (the drag was put back where it started)")) }
                return .error(Self.interrupted("the drag (it was put back where it started)"))
            }
            Thread.sleep(forTimeInterval: 0.15)     // the drop target notices the pointer resting there
            post(.leftMouseUp, to.point)
            Thread.sleep(forTimeInterval: 0.05)
            let restored = restore()
            var out: [String: Any] = ["dragged": ["from": [Int(from.point.x), Int(from.point.y)], "to": [Int(to.point.x), Int(to.point.y)]],
                                      "method": "pointer", "pointer_restored": restored]
            if !mods.isEmpty { out["modifiers"] = mods }
            out["changed"] = Self.changes(before, Self.settled(t))
            return .json(out)
        }
    }

    // MARK: Hover

    /// Rests the real pointer over a spot so hover menus and tooltips open, looks at what
    /// appeared while it's still there, then puts the pointer back.
    func hover(_ args: [String: Any], _ note: CallNote) -> ToolResult {
        let ms = args["ms"] as? Int ?? 600
        let p: CGPoint, facts: Policy.Element?, t: AgentTarget
        switch Self.aim(args, wantsRect: false) {
        case .failure(let e): return .error(e)
        case .success(.rect): return .error(ToolError("give element_id, or x and y"))
        case .success(.element(let id)):
            guard let rt = registry.target else { return .error(ToolError("observe first")) }
            switch registry.resolve(id) {
            case .failure(let e): return .error(e)
            case .success(let el): p = CGPoint(x: el.info.frame.midX, y: el.info.frame.midY); facts = Self.facts(el.info); t = rt
            }
        case .success(.point(let pt)):
            guard let ct = currentTarget() else { return .error(ToolError("no app to hover in")) }
            p = pt; facts = Self.dropTarget(at: pt).element; t = ct
        }
        guard let app = t.app else { return .error(ToolError("the app is no longer running")) }
        let label = facts?.label ?? ""
        let req = Policy.Request(kind: .hover, bundleID: app.bundleIdentifier ?? "", appName: app.localizedName ?? "the app",
                                 windowTitle: registry.windowTitle, element: facts)
        let action = label.isEmpty ? "rest your pointer at \(Int(p.x)), \(Int(p.y))" : "rest your pointer on “\(label)”"
        if let e = gate(req, action: action, note: note) { return .error(e) }
        note.extra["method"] = "pointer"
        let before = try? Perception.snapshot(t, maxElements: 300)

        return borrowScreen(t, note: note) { interrupted in
            if isCancelled { return .error(ToolError("the task was stopped")) }
            guard Self.lands(at: p, in: t, popup: popupNumber(t)) else {
                return .error(ToolError("another window covers that spot, so Pill didn't hover; observe again"))
            }
            showAction(at: p, pulse: false)       // Claude's cursor glides there and stays
            if interrupted() { return .error(isCancelled ? ToolError("the task was stopped") : Self.interrupted("hovering")) }
            let home = CGEvent(source: nil)?.location ?? p
            let src = CGEventSource(stateID: .privateState)
            func move(_ at: CGPoint) {
                guard let e = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left) else { return }
                PillEvent.tagged(e).post(tap: .cghidEventTap)
            }
            // Arrive with a little movement: tracking areas and web pages see the pointer come in.
            move(CGPoint(x: p.x - 8, y: p.y - 4))
            Thread.sleep(forTimeInterval: 0.03)
            move(p)
            let start = Date()
            while Date().timeIntervalSince(start) * 1000 < Double(ms), !interrupted() { Thread.sleep(forTimeInterval: 0.02) }
            let cut = interrupted()
            let after = cut ? nil : Self.settled(t)     // while the pointer is still there
            move(home)
            Thread.sleep(forTimeInterval: 0.03)
            let now = CGEvent(source: nil)?.location ?? .zero
            let restored = hypot(now.x - home.x, now.y - home.y) < 1.5
            note.extra["pointer_restored"] = restored
            if cut { return .error(isCancelled ? ToolError("the task was stopped") : Self.interrupted("hovering")) }
            return .json(["hovered": [Int(p.x), Int(p.y)], "ms": ms, "method": "pointer", "pointer_restored": restored,
                          "changed": Self.changes(before, after)])
        }
    }

    // MARK: Cursor

    /// A ringed label at a point ("Right-click", "⌘ Click", "Drag").
    func showLabeled(_ label: String, at p: CGPoint) {
        showLabeled(label, on: CGRect(x: p.x - 14, y: p.y - 14, width: 28, height: 28))
    }
}
