import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Developer probe, run by hand with the user's OK: `Pill --craprobe <out file>`. Answers how Cra
/// shows the active tab and how switching works: window title vs sidebar state, the command
/// bar's tree (⌘L, then Esc: no tab is created or closed), and Tabs ▸ Next/Previous Tab through
/// the menu (then back). Records titles and roles only; types nothing into pages.
extension AppDelegate {
    func runCraProbe(out: String) {
        DispatchQueue.global().async {
            var log: [String] = []
            CraProbe.run { log.append($0) }
            try? log.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

enum CraProbe {
    static func attr(_ e: AXUIElement, _ k: String) -> AnyObject? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }
    static func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
    static func str(_ e: AXUIElement, _ k: String) -> String { (attr(e, k) as? String) ?? "" }
    static func attrNames(_ e: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyAttributeNames(e, &names)
        return (names as? [String]) ?? []
    }

    static func run(_ say: (String) -> Void) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "dk.kildahl.cra").first else { say("Cra not running"); return }
        let pid = app.processIdentifier
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 3)
        _ = app.activate()
        Thread.sleep(forTimeInterval: 0.6)

        func windowsSummary(_ tag: String) {
            let wins = (attr(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            let focused = attr(ax, kAXFocusedWindowAttribute).map { $0 as! AXUIElement }
            say("[\(tag)] windows=\(wins.count) frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
            for w in wins {
                let isFocused = focused.map { CFEqual($0, w) } ?? false
                say("  window subrole=\(str(w, kAXSubroleAttribute)) title=“\(str(w, kAXTitleAttribute).prefix(70))” focused=\(isFocused) main=\(attr(w, kAXMainAttribute) as? Bool ?? false)")
            }
        }

        // 1. What marks the active tab in the sidebar? Look at every attribute of the rows.
        windowsSummary("start")
        if let w = attr(ax, kAXFocusedWindowAttribute).map({ $0 as! AXUIElement }) {
            var rows: [AXUIElement] = []
            func walk(_ e: AXUIElement, _ d: Int) {
                guard d < 8, rows.count < 60 else { return }
                if str(e, kAXRoleAttribute) == "AXWebArea" { return }
                if str(e, kAXRoleAttribute) == "AXButton", !str(e, kAXDescriptionAttribute).isEmpty || !str(e, kAXTitleAttribute).isEmpty,
                   str(e, kAXRoleAttribute) != "AXWindow" { rows.append(e) }
                for c in kids(e) { walk(c, d + 1) }
            }
            walk(w, 0)
            let wt = str(w, kAXTitleAttribute)
            say("sidebar-ish buttons=\(rows.count)")
            for r in rows.prefix(40) {
                let label = str(r, kAXDescriptionAttribute).isEmpty ? str(r, kAXTitleAttribute) : str(r, kAXDescriptionAttribute)
                var extras: [String] = []
                for n in attrNames(r) where !["AXRole", "AXRoleDescription", "AXChildren", "AXParent", "AXWindow", "AXTopLevelUIElement",
                                                "AXPosition", "AXSize", "AXFrame", "AXDescription", "AXTitle", "AXChildrenInNavigationOrder",
                                                "AXActivationPoint", "AXHelp"].contains(n) {
                    if let v = attr(r, n) { extras.append("\(n)=\(String(describing: v).prefix(40))") }
                }
                let match = !label.isEmpty && wt.hasPrefix(String(label.prefix(20)))
                say("  row “\(label.prefix(45))” titleMatch=\(match) \(extras.joined(separator: " "))")
            }
        }

        // 2. Cycle Tabs ▸ Next Tab until the title comes back; Cra in the background (Finder in front).
        _ = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        Thread.sleep(forTimeInterval: 0.5)
        guard let w = attr(ax, kAXFocusedWindowAttribute).map({ $0 as! AXUIElement }) else { return }
        let start = str(w, kAXTitleAttribute)
        var seen: [String] = []
        for i in 0..<40 {
            guard let hit = MenuBar.read(pid: pid).first(where: { $0.item.path.count == 2 && MenuBar.same($0.item.path[0], "Tabs") && MenuBar.same($0.item.path[1], "Next Tab") }) else { say("no Next Tab"); break }
            let t0 = Date()
            _ = AXUIElementPerformAction(hit.ref, kAXPressAction as CFString)
            var title = str(w, kAXTitleAttribute)
            while Date().timeIntervalSince(t0) < 1.5 {
                Thread.sleep(forTimeInterval: 0.05)
                title = str(w, kAXTitleAttribute)
                if title != (seen.last ?? start) { break }
            }
            seen.append(title)
            say("next \(i + 1): “\(title.prefix(60))” after \(Int(Date().timeIntervalSince(t0) * 1000)) ms frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
            if title == start { break }
        }
        say("cycle length=\(seen.count) back-to-start=\(seen.last == start)")
        _ = app.activate()
        windowsSummary("end")
    }
}
