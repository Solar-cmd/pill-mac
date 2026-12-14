import AppKit
import ApplicationServices

/// Developer tool: `Pill --appmap <bundle id> <out file>` writes an app's menu commands (with
/// their shortcuts) and an outline of its front window's controls, so app guides can be written
/// from what the app really exposes. Read-only: opens no menus, presses nothing, and skips page
/// content (web areas and text values), so it records the app's interface, not what's in it.
extension AppDelegate {
    func runAppMap(_ bundleID: String, out: String) {
        DispatchQueue.global().async {
            let text = AppMap.describe(bundleID: bundleID)
            try? text.write(toFile: out, atomically: true, encoding: .utf8)
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

enum AppMap {
    static func describe(bundleID: String) -> String {
        guard AXIsProcessTrusted() else { return "Pill doesn't have Accessibility permission.\n" }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            return "\(bundleID) isn't running.\n"
        }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 2)
        var lines = ["# \(app.localizedName ?? bundleID) (\(bundleID))", "", "## Menus"]
        if let bar = attr(ax, kAXMenuBarAttribute) {
            for top in children(bar as! AXUIElement) {
                let title = attr(top, kAXTitleAttribute) as? String ?? ""
                guard title != "Apple", !title.isEmpty else { continue }
                lines.append("### \(title)")
                for menu in children(top) { menuItems(menu, depth: 0, into: &lines) }
            }
        }
        lines += ["", "## Windows"]
        let windows = (attr(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        for (i, w) in windows.enumerated() {
            lines.append("### Window \(i + 1): role=\(attr(w, kAXSubroleAttribute) as? String ?? "-")")
            var count = 0
            outline(w, depth: 0, count: &count, into: &lines)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func menuItems(_ menu: AXUIElement, depth: Int, into lines: inout [String]) {
        for item in children(menu) {
            let t = attr(item, kAXTitleAttribute) as? String ?? ""
            if t.isEmpty { continue }
            var sc = ""
            if let ch = attr(item, kAXMenuItemCmdCharAttribute) as? String, !ch.isEmpty {
                let m = (attr(item, kAXMenuItemCmdModifiersAttribute) as? Int) ?? 0
                sc = (m & 4 != 0 ? "⌃" : "") + (m & 2 != 0 ? "⌥" : "") + (m & 1 != 0 ? "⇧" : "") + (m & 8 == 0 ? "⌘" : "") + ch
            } else if let glyph = attr(item, kAXMenuItemCmdGlyphAttribute) as? Int, glyph != 0 {
                let m = (attr(item, kAXMenuItemCmdModifiersAttribute) as? Int) ?? 0
                sc = (m & 4 != 0 ? "⌃" : "") + (m & 2 != 0 ? "⌥" : "") + (m & 1 != 0 ? "⇧" : "") + (m & 8 == 0 ? "⌘" : "") + "glyph\(glyph)"
            }
            let pad = String(repeating: "  ", count: depth + 1)
            lines.append("\(pad)- \(t)\(sc.isEmpty ? "" : "  [\(sc)]")")
            for sub in children(item) where depth < 2 { menuItems(sub, depth: depth + 1, into: &lines) }
        }
    }

    private static func outline(_ e: AXUIElement, depth: Int, count: inout Int, into lines: inout [String]) {
        guard count < 500, depth < 14 else { return }
        count += 1
        let role = attr(e, kAXRoleAttribute) as? String ?? "?"
        let sub = attr(e, kAXSubroleAttribute) as? String
        let title = (attr(e, kAXTitleAttribute) as? String) ?? ""
        let desc = (attr(e, kAXDescriptionAttribute) as? String) ?? ""
        let help = (attr(e, kAXHelpAttribute) as? String) ?? ""
        let ident = (attr(e, kAXIdentifierAttribute) as? String) ?? ""
        var actions: CFArray?
        AXUIElementCopyActionNames(e, &actions)
        let acts = ((actions as? [String]) ?? []).filter { $0 != "AXScrollToVisible" && $0 != "AXShowDefaultUI" && $0 != "AXShowAlternateUI" }
        var frame = ""
        if let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) {
            var pt = CGPoint.zero, sz = CGSize.zero
            AXValueGetValue(p as! AXValue, .cgPoint, &pt); AXValueGetValue(s as! AXValue, .cgSize, &sz)
            frame = " @\(Int(pt.x)),\(Int(pt.y)) \(Int(sz.width))x\(Int(sz.height))"
        }
        let label = [title, desc, help].filter { !$0.isEmpty }.map { "“\($0.prefix(50))”" }.joined(separator: " ")
        lines.append(String(repeating: "  ", count: depth) + "\(role)\(sub.map { "/\($0)" } ?? "") \(label)"
                     + (ident.isEmpty ? "" : " id=\(ident.prefix(40))") + (acts.isEmpty ? "" : " acts=\(acts.joined(separator: ","))") + frame)
        // Page content stays private: don't walk into web pages or text.
        if role == "AXWebArea" || role == "AXTextArea" || role == "AXStaticText" { return }
        for c in children(e) { outline(c, depth: depth + 1, count: &count, into: &lines) }
    }

    private static func attr(_ e: AXUIElement, _ k: String) -> AnyObject? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }
    private static func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
}
