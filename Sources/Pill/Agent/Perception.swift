import AppKit
import ApplicationServices

/// The window the agent works in: an app, and the task's own window in it (`window`, pinned
/// when the task starts: see `TaskWindow`), or a window title to pick it by (the self-tests point
/// it at Pill's test window that way). With neither, the app's focused window.
struct AgentTarget {
    let pid: pid_t
    var windowTitle: String?
    /// The task's window. Tools observe and act here even when the user is in another window of
    /// the same app, or the app isn't in front.
    var window: AXUIElement?
    /// Its CGWindowID, when found, for telling input into it from input into the app's other windows.
    var windowID: Int?

    init(pid: pid_t, windowTitle: String? = nil, window: AXUIElement? = nil, windowID: Int? = nil) {
        self.pid = pid
        self.windowTitle = windowTitle
        self.window = window
        self.windowID = windowID
    }

    static func frontmost() -> AgentTarget? {
        NSWorkspace.shared.frontmostApplication.map { AgentTarget(pid: $0.processIdentifier) }
    }

    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }
}

/// One element as the model sees it. Frames are global screen points, origin at the top left
/// of the main display (the Accessibility convention).
struct ElementInfo {
    let role: String
    let subrole: String?
    let title: String?
    let detail: String?
    let value: String?
    let frame: CGRect
    let enabled: Bool
    let focused: Bool
    let actions: [String]

    var isSecure: Bool { role == "AXSecureTextField" || subrole == "AXSecureTextField" }
    var label: String { [title, detail, value].compactMap { $0 }.first { !$0.isEmpty } ?? "" }

    /// Interactive controls first, then labelled text, then the rest.
    var priority: Int {
        if Perception.interactiveRoles.contains(role) || actions.contains("AXPress") { return 0 }
        if !label.isEmpty { return 1 }
        return 2
    }

    func with(actions: [String]) -> ElementInfo {
        ElementInfo(role: role, subrole: subrole, title: title, detail: detail, value: value, frame: frame,
                    enabled: enabled, focused: focused, actions: actions)
    }

    func json(id: String) -> [String: Any] {
        var o: [String: Any] = ["id": id, "role": role.replacingOccurrences(of: "AX", with: "")]
        if let subrole { o["subrole"] = subrole.replacingOccurrences(of: "AX", with: "") }
        if let title, !title.isEmpty { o["title"] = title }
        if let detail, !detail.isEmpty { o["description"] = detail }
        if let value, !value.isEmpty { o["value"] = value }
        o["frame"] = [Int(frame.minX), Int(frame.minY), Int(frame.width), Int(frame.height)]
        if !enabled { o["enabled"] = false }
        if focused { o["focused"] = true }
        let acts = actions.filter { $0 != "AXScrollToVisible" && $0 != "AXShowMenu" }
            .map { $0.replacingOccurrences(of: "AX", with: "") }
        if !acts.isEmpty { o["actions"] = acts }
        return o
    }
}

/// Reads what's on screen through Accessibility: a compact, prioritized outline of a window.
/// Must not run on the main thread: Accessibility calls into Pill's own windows are answered
/// by the main thread.
enum Perception {
    static let interactiveRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea", "AXSecureTextField",
        "AXPopUpButton", "AXMenuButton", "AXComboBox", "AXSlider", "AXLink", "AXMenuItem",
        "AXIncrementor", "AXDisclosureTriangle", "AXSearchField", "AXTab", "AXColorWell",
    ]
    static let maxValueLength = 80
    /// Text meant to be read (a label, a message, an article) is kept far longer than a control's
    /// value, so Claude can read it from observe instead of asking for a screenshot.
    static let maxTextLength = 1000
    static let textRoles: Set<String> = ["AXStaticText", "AXTextArea"]

    /// An element's value as observe shows it: cut to the role's limit, with … where it was cut.
    static func shown(_ value: String, role: String) -> String {
        let limit = textRoles.contains(role) ? maxTextLength : maxValueLength
        return value.count > limit ? String(value.prefix(limit)) + "…" : value
    }
    private static let maxVisited = 4000

    struct Snapshot {
        let appName: String
        let bundleID: String
        let pid: pid_t
        let windowTitle: String
        let windowFrame: CGRect
        /// Kept elements in document order, with their live references.
        let elements: [(info: ElementInfo, ref: AXUIElement)]
        let truncated: Bool
        /// A popup over the window (`ToolRouter.popup(in:)`), whose elements come first in `elements`.
        var popup: Popup? = nil

        struct Popup {
            let title: String
            let frame: CGRect
            /// How many of `elements`, from the start, are the popup's.
            let count: Int
        }

        /// Changes when anything the model could see changes; used to wait for the UI to settle.
        var digest: Int {
            var h = Hasher()
            h.combine(windowTitle)
            for e in elements {
                h.combine(e.info.role); h.combine(e.info.label); h.combine(e.info.value)
                h.combine(e.info.enabled); h.combine(e.info.focused)
            }
            return h.finalize()
        }
    }

    enum Failure: Error { case noApp, noWindow, notTrusted }

    static func window(of target: AgentTarget) throws -> AXUIElement {
        guard AXIsProcessTrusted() else { throw Failure.notTrusted }
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        let windows = (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        if let title = target.windowTitle {
            guard let w = windows.first(where: { attr($0, kAXTitleAttribute) as? String == title }) else {
                throw Failure.noWindow
            }
            return w
        }
        // The task's own window while it's open (see `ToolRouter.keepWindow` for when it closes).
        if let w = target.window, isAlive(w) { return w }
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let v = attr(app, name), CFGetTypeID(v) == AXUIElementGetTypeID() {
                return v as! AXUIElement
            }
        }
        guard let first = windows.first else { throw Failure.noWindow }
        return first
    }

    /// Asks Chromium and Electron apps to expose their web content to Accessibility (they only
    /// do when asked). Never for Pill itself (its own calls would wait on the main thread).
    static func exposeWebContent(_ pid: pid_t) {
        guard pid != getpid(), AXIsProcessTrusted() else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// Whether an element answers `observe`'s query: a case-insensitive match on its role
    /// (with or without "AX"), title, description or value.
    static func matches(_ i: ElementInfo, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return [i.role, i.subrole, i.title, i.detail, i.value].contains { $0?.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// Which elements to list, in reading order. Without a query: the most useful first
    /// (interactive, then labelled), up to `max`. With one: only the matches, so one the cap
    /// would otherwise hide still makes the list. `order` is each element's place in the walk.
    static func pick<T>(_ found: [(info: ElementInfo, ref: T, order: Int)], max: Int, query: String?) -> [(info: ElementInfo, ref: T, order: Int)] {
        let pool = query.map { q in found.filter { matches($0.info, query: q) } } ?? found
        return Array(pool.sorted { ($0.info.priority, $0.order) < ($1.info.priority, $1.order) }.prefix(max))
            .sorted { $0.order < $1.order }
    }

    /// `query`: list only elements matching it (see `matches`), searched over the whole walk,
    /// including ones scrolled out of the window.
    static func snapshot(_ target: AgentTarget, maxElements: Int, query: String? = nil) throws -> Snapshot {
        guard let app = target.app else { throw Failure.noApp }
        let window = try window(of: target)
        let root = read(window, children: true)
        let winInfo = root.info
        let query = query.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        var found: [(info: ElementInfo, ref: AXUIElement, order: Int)] = []
        // Breadth-first, in document order; `next` walks the queue instead of removing from its front.
        var queue: [AXUIElement] = root.children
        var next = 0
        var visited = 1
        while next < queue.count, visited < maxVisited {
            let el = queue[next]
            next += 1
            visited += 1
            let r = read(el, children: true)
            // Action names cost another call each, so only for elements still in the running.
            if el != window, let i = r.info {
                if let query {
                    // A search: every match, on screen or scrolled out of view.
                    if onScreenAndNamed(i, in: nil), matches(i, query: query) {
                        found.append((i.with(actions: actions(el)), el, found.count))
                    }
                } else if onScreenAndNamed(i, in: winInfo?.frame) {
                    let full = i.with(actions: actions(el))
                    if full.priority < 2 { found.append((full, el, found.count)) }
                }
            }
            queue.append(contentsOf: r.children)
        }
        // Keep the most useful elements, then put them back in reading order.
        let kept = pick(found, max: maxElements, query: query)
        return Snapshot(appName: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "",
                        pid: target.pid, windowTitle: winInfo?.title ?? "",
                        windowFrame: winInfo?.frame ?? .zero,
                        elements: kept.map { ($0.info, $0.ref) },
                        truncated: found.count > maxElements || visited >= maxVisited)
    }

    /// A cheap fingerprint of the target window, for polling while it settles: which window and
    /// its title, how many top-level children it has, the focused element and its value, and the
    /// acted-on element's value, title and enabled state. A handful of calls where `snapshot`
    /// walks the whole tree; it only says when to take the snapshot, which is what gets compared.
    static func glance(_ target: AgentTarget, watching acted: AXUIElement? = nil) -> Int {
        var h = Hasher()
        guard let window = try? window(of: target) else { h.combine("no window"); return h.finalize() }
        h.combine(CFHash(window))
        h.combine(attr(window, kAXTitleAttribute) as? String)
        h.combine((attr(window, kAXChildrenAttribute) as? [AXUIElement])?.count ?? -1)
        let focused = attr(AXUIElementCreateApplication(target.pid), kAXFocusedUIElementAttribute)
        if let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
            h.combine(CFHash(focused))
            hash(attr(focused as! AXUIElement, kAXValueAttribute), into: &h)
        } else {
            h.combine("no focus")
        }
        if let acted {
            for name in [kAXValueAttribute, kAXTitleAttribute, kAXEnabledAttribute] { hash(attr(acted, name), into: &h) }
        }
        return h.finalize()
    }

    /// Strings in full (CFHash looks at only part of a long one), numbers by value.
    private static func hash(_ v: AnyObject?, into h: inout Hasher) {
        switch v {
        case nil: h.combine(0)
        case let s as String: h.combine(s)
        case let n as NSNumber: h.combine(n.stringValue)
        case let v?: h.combine(CFHash(v))
        }
    }

    /// Visible, sized, and not a plain container. Listed only if also interactive or labelled
    /// (`priority < 2`, which needs the actions); unlabelled containers are walked through.
    private static func onScreenAndNamed(_ i: ElementInfo, in window: CGRect?) -> Bool {
        guard i.frame.width >= 1, i.frame.height >= 1 else { return false }
        if let window, !window.intersects(i.frame) { return false }
        return !["AXGroup", "AXScrollArea", "AXSplitGroup", "AXLayoutArea", "AXUnknown"].contains(i.role)
    }

    private static let infoNames = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                    kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute,
                                    kAXFocusedAttribute]
    private static let infoAttributes = infoNames as CFArray
    private static let walkAttributes = (infoNames + [kAXChildrenAttribute]) as CFArray

    /// An element with its actions, as tools see it; nil if it can't be read.
    static func info(_ el: AXUIElement) -> ElementInfo? {
        read(el, children: false).info?.with(actions: actions(el))
    }

    static func actions(_ el: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyActionNames(el, &names)
        return (names as? [String]) ?? []
    }

    /// One batched read of an element's attributes (no actions yet) and, if asked, its children.
    private static func read(_ el: AXUIElement, children: Bool) -> (info: ElementInfo?, children: [AXUIElement]) {
        var values: CFArray?
        let count = infoNames.count + (children ? 1 : 0)
        guard AXUIElementCopyMultipleAttributeValues(el, children ? walkAttributes : infoAttributes, [], &values) == .success,
              let v = values as? [AnyObject], v.count == count else {
            return (nil, children ? (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [] : [])
        }
        var kids: [AXUIElement] = []
        if children {
            if let k = v[infoNames.count] as? [AXUIElement] { kids = k }
            else if !hasNone(v[infoNames.count]) { kids = (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
        }
        guard let role = v[0] as? String else { return (nil, kids) }
        let secure = role == "AXSecureTextField" || (v[1] as? String) == "AXSecureTextField"
        let info = ElementInfo(
            role: role,
            subrole: v[1] as? String,
            title: v[2] as? String,
            detail: v[3] as? String,
            // Never read what's typed in a password field.
            value: secure ? nil : (v[4] as? String).map { shown($0, role: role) }
                ?? (v[4] as? NSNumber).map(\.stringValue),
            frame: CGRect(origin: point(v[5]) ?? .zero, size: size(v[6]) ?? .zero),
            enabled: (v[7] as? Bool) ?? true,
            focused: (v[8] as? Bool) ?? false,
            actions: []
        )
        return (info, kids)
    }

    /// A batched read's answer for an attribute the element simply lacks (as opposed to an error
    /// worth asking again for on its own).
    private static func hasNone(_ v: AnyObject) -> Bool {
        guard CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError else { return false }
        var err = AXError.success
        guard AXValueGetValue(v as! AXValue, .axError, &err) else { return false }
        return err == .noValue || err == .attributeUnsupported
    }

    static func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    private static func point(_ v: AnyObject) -> CGPoint? {
        guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    private static func size(_ v: AnyObject) -> CGSize? {
        guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }
}

/// Maps the IDs in the latest snapshot (`e1`, `e2` …) to live elements. IDs are only valid
/// until the next `observe`; before acting, an element is re-read and refused if it's gone,
/// changed, or moved more than 8 points.
final class ElementRegistry {
    private let lock = NSLock()
    private var entries: [String: (info: ElementInfo, ref: AXUIElement)] = [:]
    private(set) var target: AgentTarget?
    /// The observed window's title (for the policy's settings-pane check).
    private(set) var windowTitle = ""

    /// The same element keeps its ID from one observe to the next; new ones get new numbers. So an
    /// ID Claude remembers never silently points at a different element after the window
    /// changes. IDs from the previous observe still work while their element exists.
    private var idOf: [AXUIElement: String] = [:]
    private var previous: [String: (info: ElementInfo, ref: AXUIElement)] = [:]
    private var nextID = 1

    func replace(with snapshot: Perception.Snapshot, target: AgentTarget) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if let old = self.target, old.pid != target.pid {   // another app: start over
            idOf = [:]; previous = [:]; entries = [:]
        }
        let current = entries.filter { $0.key.hasPrefix("e") }
        self.target = target
        windowTitle = snapshot.windowTitle
        var fresh: [String: (info: ElementInfo, ref: AXUIElement)] = [:]
        var newIDOf: [AXUIElement: String] = [:]
        var ids: [String] = []
        for e in snapshot.elements {
            var id = idOf[e.ref] ?? ""
            if id.isEmpty || fresh[id] != nil { id = "e\(nextID)"; nextID += 1 }
            fresh[id] = e
            newIDOf[e.ref] = id
            ids.append(id)
        }
        // One observe back stays reachable (resolve re-reads it and refuses it if gone or moved).
        previous = current.filter { fresh[$0.key] == nil }
        idOf = newIDOf
        for (id, e) in previous where idOf[e.ref] == nil { idOf[e.ref] = id }
        entries = fresh.merging(previous) { new, _ in new }
        return ids
    }

    /// Adds elements outside the observed window (an open context menu's items) under IDs
    /// `prefix`1, `prefix`2 … that work like any others until the next observe.
    func add(_ more: [(info: ElementInfo, ref: AXUIElement)], prefix: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        entries = entries.filter { !$0.key.hasPrefix(prefix) }
        var ids: [String] = []
        for (i, e) in more.enumerated() {
            let id = "\(prefix)\(i + 1)"
            entries[id] = e
            ids.append(id)
        }
        return ids
    }

    func resolve(_ id: String) -> Result<(info: ElementInfo, ref: AXUIElement), ToolError> {
        lock.lock()
        let entry = entries[id]
        lock.unlock()
        guard let entry else { return .failure(ToolError("no element \(id) in the latest observe; observe again")) }
        guard let now = Perception.info(entry.ref) else {
            return .failure(ToolError("element \(id) no longer exists; observe again"))
        }
        guard now.role == entry.info.role, now.title == entry.info.title else {
            return .failure(ToolError("element \(id) changed since observe; observe again"))
        }
        // Same element, same role and title: if it only shifted (a layout pass, a scroll), act on
        // it where it is now. `now` carries its current frame, so pointer actions aim there.
        return .success((now, entry.ref))
    }
}

extension Perception {
    /// Whether an element is in one of Pill's own windows (the demo, the test windows).
    static func isOwn(_ e: AXUIElement) -> Bool {
        var pid: pid_t = 0
        return AXUIElementGetPid(e, &pid) == .success && pid == getpid()
    }

    /// Performs an Accessibility action. In Pill's own windows it must run on the main thread:
    /// from another thread a popup button's menu never opens. It goes asynchronously there (a
    /// menu holds the main thread while open), so it reports success and the look after decides.
    static func perform(_ e: AXUIElement, _ action: String) -> AXError {
        guard isOwn(e), !Thread.isMainThread else { return AXUIElementPerformAction(e, action as CFString) }
        // Async so a menu it opens can track; waited for (briefly) so the press is done before
        // another task reads our windows (see OwnApp).
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { _ = AXUIElementPerformAction(e, action as CFString); done.signal() }
        _ = done.wait(timeout: .now() + 1)
        return .success
    }
}
