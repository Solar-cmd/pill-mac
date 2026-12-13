import AppKit
import ApplicationServices

/// The window the agent works in: an app, and optionally a window title to pick among its
/// windows. Normally the frontmost app's focused window; tests point it at Pill's test window.
struct AgentTarget {
    let pid: pid_t
    var windowTitle: String?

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
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let v = attr(app, name), CFGetTypeID(v) == AXUIElementGetTypeID() {
                return v as! AXUIElement
            }
        }
        guard let first = windows.first else { throw Failure.noWindow }
        return first
    }

    static func snapshot(_ target: AgentTarget, maxElements: Int) throws -> Snapshot {
        guard let app = target.app else { throw Failure.noApp }
        let window = try window(of: target)
        let winInfo = info(window)
        var found: [(info: ElementInfo, ref: AXUIElement, order: Int)] = []
        var queue: [AXUIElement] = [window]
        var visited = 0
        while !queue.isEmpty, visited < maxVisited {
            let el = queue.removeFirst()
            visited += 1
            if el != window, let i = info(el), keep(i, in: winInfo?.frame) {
                found.append((i, el, found.count))
            }
            if let kids = attr(el, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: kids) }
        }
        // Keep the most useful elements, then put them back in reading order.
        let kept = found.sorted { ($0.info.priority, $0.order) < ($1.info.priority, $1.order) }
            .prefix(maxElements)
            .sorted { $0.order < $1.order }
        return Snapshot(appName: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "",
                        pid: target.pid, windowTitle: winInfo?.title ?? "",
                        windowFrame: winInfo?.frame ?? .zero,
                        elements: kept.map { ($0.info, $0.ref) },
                        truncated: found.count > maxElements || visited >= maxVisited)
    }

    /// Visible, sized, and either interactive or labelled. Unlabelled containers are walked
    /// through but not listed.
    private static func keep(_ i: ElementInfo, in window: CGRect?) -> Bool {
        guard i.frame.width >= 1, i.frame.height >= 1 else { return false }
        if let window, !window.intersects(i.frame) { return false }
        if ["AXGroup", "AXScrollArea", "AXSplitGroup", "AXLayoutArea", "AXUnknown"].contains(i.role) { return false }
        return i.priority < 2
    }

    static func info(_ el: AXUIElement) -> ElementInfo? {
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                     kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute,
                     kAXFocusedAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, names, [], &values) == .success,
              let v = values as? [AnyObject], v.count == 9, let role = v[0] as? String else { return nil }
        var actionNames: CFArray?
        AXUIElementCopyActionNames(el, &actionNames)
        let secure = role == "AXSecureTextField" || (v[1] as? String) == "AXSecureTextField"
        return ElementInfo(
            role: role,
            subrole: v[1] as? String,
            title: v[2] as? String,
            detail: v[3] as? String,
            // Never read what's typed in a password field.
            value: secure ? nil : (v[4] as? String).map { String($0.prefix(maxValueLength)) }
                ?? (v[4] as? NSNumber).map(\.stringValue),
            frame: CGRect(origin: point(v[5]) ?? .zero, size: size(v[6]) ?? .zero),
            enabled: (v[7] as? Bool) ?? true,
            focused: (v[8] as? Bool) ?? false,
            actions: (actionNames as? [String]) ?? []
        )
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

    func replace(with snapshot: Perception.Snapshot, target: AgentTarget) -> [String] {
        lock.lock(); defer { lock.unlock() }
        entries = [:]
        self.target = target
        windowTitle = snapshot.windowTitle
        var ids: [String] = []
        for (i, e) in snapshot.elements.enumerated() {
            let id = "e\(i + 1)"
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
        let moved = hypot(now.frame.midX - entry.info.frame.midX, now.frame.midY - entry.info.frame.midY)
        guard moved <= 8 else { return .failure(ToolError("element \(id) moved since observe; observe again")) }
        return .success((now, entry.ref))
    }
}
