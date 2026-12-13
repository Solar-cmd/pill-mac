import AppKit
import UniformTypeIdentifiers

// Phase 0 probes: `Pill --agentprobe <timeout-default|timeout-raised|image|resume|pointer>`.
// Each answers one question about the installed CLI or macOS with evidence, then exits.
// Only Pill's own test window is ever acted on.
extension AppDelegate {
    func runAgentProbe(_ kind: String) {
        Task { @MainActor in
            switch kind {
            case "pointer": await self.probePointer()
            case "pointer-textedit": await self.probePointerTextEdit()
            case "keys-textedit": await self.probeKeysTextEdit()
            case "observe-textedit":
                guard let te = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first else { exit(1) }
                let snap = await Task.detached { try? Perception.snapshot(AgentTarget(pid: te.processIdentifier), maxElements: 60) }.value
                print("PROBE textedit window=\(snap?.windowTitle ?? "-")")
                for (i, e) in (snap?.elements ?? []).enumerated() { print("PROBE textedit e\(i + 1) \(e.info.json(id: ""))") }
                exit(0)
            default: await self.probeCLI(kind)
            }
        }
    }

    @MainActor
    private func probeCLI(_ kind: String) async {
        let tools = ProbeTools()
        let server = MCPServer(tools: tools)
        do {
            try await server.start()
            try server.writeConfig(to: AgentSession.configURL)
        } catch { print("PROBE server-failed \(error)"); exit(1) }
        let start = Date()
        let finishOrExit: (String) -> Void = { line in
            print("PROBE \(kind) \(line) after=\(String(format: "%.1f", Date().timeIntervalSince(start)))s")
            server.stop()
            exit(0)
        }
        let runner = AgentRunner()
        let goal: String
        var timeout: Int? = 60_000
        switch kind {
        case "timeout-default", "timeout-raised":
            if kind == "timeout-default" { timeout = nil }
            goal = "Call the slow tool exactly once with ms set to 30000. Then call finish with summary set to exactly what it returned (or its error), and success true only if it returned normally."
        case "image":
            goal = "Call the swatch tool once, look at the image it returns, then call finish with summary set to the image's color as one word."
        case "resume":
            goal = "Remember this codeword: PLUM. Call finish with summary 'noted' and success true."
        default:
            print("PROBE unknown kind"); exit(1)
        }
        var sessionID = ""
        tools.onFinish = { summary, success in
            if kind != "resume" { finishOrExit("finish success=\(success) summary=[\(summary)]") }
        }
        let names = tools.specs.map(\.name)
        runner.start(goal: goal, tools: names, toolTimeoutMs: timeout) { event in
            switch event {
            case .started(let id, let mcp): sessionID = id; print("PROBE \(kind) session=\(id) mcp=\(mcp)")
            case .finished(let result, let isError, _, let id):
                guard kind == "resume" else { finishOrExit("result error=\(isError) text=[\(result.prefix(200))]"); return }
                // Second run: a fresh process that resumes the first session.
                let second = AgentRunner()
                tools.onFinish = { summary, _ in
                    finishOrExit("resumed-from=\(id) same-id=\(id == sessionID) recalled=\(summary.uppercased().contains("PLUM")) summary=[\(summary)]")
                }
                second.start(goal: "What was the codeword I gave you earlier? Call finish with summary set to the codeword.",
                             tools: names, resume: id) { e in
                    if case .failed(let why) = e { finishOrExit("resume-failed \(why)") }
                }
            case .failed(let why): finishOrExit("failed \(why)")
            default: break
            }
        }
    }

    /// Does a click posted to one app's process (not the system-wide event stream) land without
    /// moving the user's pointer or activating the app?
    @MainActor
    private func probePointer() async {
        let window = AgentTestWindow()
        // A button that takes the first click in an inactive window, unlike a standard one.
        let eager = FirstMouseButton(title: "Probe", target: nil, action: nil)
        var eagerPresses = 0
        eager.onPress = { eagerPresses += 1 }
        (window.contentView as? NSStackView)?.addArrangedSubview(eager)
        window.show()
        try? await Task.sleep(for: .seconds(0.5))
        let target = AgentTarget(pid: getpid(), windowTitle: AgentTestWindow.title)
        let snap = await Task.detached { try? Perception.snapshot(target, maxElements: 50) }.value
        let wanted = CommandLine.arguments.contains("--eager") ? "Probe" : "Press me"
        guard let button = snap?.elements.first(where: { $0.info.title == wanted })?.info else {
            print("PROBE pointer no-button"); exit(1)
        }
        let point = CGPoint(x: button.frame.midX, y: button.frame.midY)   // AX and CGEvent share global top-left
        let before = CGEvent(source: nil)?.location ?? .zero
        let source = CGEventSource(stateID: .privateState)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { continue }
            e.setIntegerValueField(.eventSourceUserData, value: PillEvent.tag)
            // Without a window number the app has no window to route the click to.
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
            e.postToPid(getpid())
        }
        try? await Task.sleep(for: .seconds(0.6))
        let after = CGEvent(source: nil)?.location ?? .zero
        let movedToTarget = hypot(after.x - point.x, after.y - point.y) < 2
        print("PROBE pointer button=\(wanted) presses=\(window.presses) eager-presses=\(eagerPresses) pointer-before=\(Int(before.x)),\(Int(before.y)) pointer-after=\(Int(after.x)),\(Int(after.y)) moved-to-target=\(movedToTarget) pill-activated=\(NSApp.isActive)")
        exit(0)
    }
}

extension AppDelegate {
    /// The same question against another app: one click on TextEdit's "bold" toggle, sent to
    /// TextEdit's process only. Reports whether it landed, moved the pointer, or changed apps.
    @MainActor
    func probePointerTextEdit() async {
        guard let te = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first else { exit(1) }
        let target = AgentTarget(pid: te.processIdentifier)
        let read = { await Task.detached { try? Perception.snapshot(target, maxElements: 80) }.value?
            .elements.first { $0.info.detail == "bold" }?.info }
        guard let bold = await read() else { print("PROBE pointer-textedit no-bold"); exit(1) }
        let point = CGPoint(x: bold.frame.midX, y: bold.frame.midY)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let windowID = windows.first { w in
            guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == te.processIdentifier,
                  let b = w[kCGWindowBounds as String], let r = CGRect(dictionaryRepresentation: b as! CFDictionary) else { return false }
            return r.contains(point)
        }?[kCGWindowNumber as String] as? Int ?? 0
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"
        let before = CGEvent(source: nil)?.location ?? .zero
        let source = CGEventSource(stateID: .privateState)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { continue }
            e.setIntegerValueField(.eventSourceUserData, value: PillEvent.tag)
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
            e.postToPid(te.processIdentifier)
        }
        try? await Task.sleep(for: .seconds(0.8))
        let after = CGEvent(source: nil)?.location ?? .zero
        let now = await read()
        print("PROBE pointer-textedit window=\(windowID) bold-before=\(bold.value ?? "-") bold-after=\(now?.value ?? "-") pointer-moved=\(hypot(after.x - before.x, after.y - before.y) > 1) at-target=\(hypot(after.x - point.x, after.y - point.y) < 2) front-before=\(front) front-after=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
        exit(0)
    }
}

/// Tools that exist only for the probes.
final class ProbeTools: ToolProvider, @unchecked Sendable {   // only onFinish, set before use
    var onFinish: ((String, Bool) -> Void)?

    let specs: [ToolSpec] = [
        ToolSpec(mutates: false, name: "slow", help: "Waits, then returns 'done'.",
                 params: [.init(name: "ms", kind: .integer(min: 0, max: 120_000), required: true, help: "How long to wait.")]),
        ToolSpec(mutates: false, name: "swatch", help: "Returns a small image of a solid color.", params: []),
        ToolSpec(mutates: false, name: "finish", help: "End the task.",
                 params: [.init(name: "summary", kind: .string(maxLength: 600), required: true, help: "Outcome."),
                          .init(name: "success", kind: .boolean, required: true, help: "Whether it worked.")]),
    ]

    func call(_ spec: ToolSpec, arguments: [String: Any]) async -> ToolResult {
        switch spec.name {
        case "slow":
            let ms = arguments["ms"] as? Int ?? 0
            try? await Task.sleep(for: .milliseconds(ms))
            return ToolResult(text: "done after \(ms) ms")
        case "swatch":
            var r = ToolResult(text: "Here is the image.")
            r.imageJPEG = Self.solid(red: 1, green: 0, blue: 1)
            return r
        default:
            let summary = arguments["summary"] as? String ?? ""
            let success = arguments["success"] as? Bool ?? false
            DispatchQueue.main.async { self.onFinish?(summary, success) }
            return ToolResult(text: "finished")
        }
    }

    private static func solid(red: CGFloat, green: CGFloat, blue: CGFloat) -> Data? {
        guard let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        guard let image = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

/// A button that acts on the click that would otherwise only activate its window.
private final class FirstMouseButton: NSButton {
    var onPress: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onPress?() }
}


extension AppDelegate {
    /// Can text reach TextEdit while it's in the background? Tries an Accessibility insert,
    /// then key events posted to its process. Reads the document after each.
    @MainActor
    func probeKeysTextEdit() async {
        guard let te = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first else {
            print("PROBE keys no-textedit"); exit(1)
        }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"
        let app = AXUIElementCreateApplication(te.processIdentifier)
        func textArea() -> AXUIElement? {
            guard let win = try? Perception.window(of: AgentTarget(pid: te.processIdentifier)) else { return nil }
            var queue = [win]
            while !queue.isEmpty {
                let e = queue.removeFirst()
                if Perception.attr(e, kAXRoleAttribute) as? String == "AXTextArea" { return e }
                queue += (Perception.attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            }
            return nil
        }
        func value() -> String { textArea().flatMap { Perception.attr($0, kAXValueAttribute) as? String } ?? "-" }
        guard let area = textArea() else { print("PROBE keys no-text-area"); exit(1) }
        _ = app
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(area, kAXSelectedTextAttribute as CFString, &settable)
        let ax = AXUIElementSetAttributeValue(area, kAXSelectedTextAttribute as CFString, "ax-insert " as CFString)
        try? await Task.sleep(for: .milliseconds(200))
        print("PROBE keys ax selected-text settable=\(settable.boolValue) err=\(ax.rawValue) value=[\(value())]")

        let source = CGEventSource(stateID: .privateState)
        for ch in "pid-keys" {
            var units = Array(String(ch).utf16)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                PillEvent.tagged(e).postToPid(te.processIdentifier)
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        try? await Task.sleep(for: .milliseconds(300))
        print("PROBE keys pid value=[\(value())] front-before=\(front) front-after=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
        func selection() -> String {
            guard let a = textArea(), let v = Perception.attr(a, kAXSelectedTextRangeAttribute) else { return "-" }
            var r = CFRange()
            AXValueGetValue(v as! AXValue, .cfRange, &r)
            return "\(r.location)+\(r.length)"
        }
        print("PROBE keys selection-before=\(selection())")
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }   // kVK_ANSI_A
            e.flags = .maskCommand
            PillEvent.tagged(e).postToPid(te.processIdentifier)
        }
        try? await Task.sleep(for: .milliseconds(300))
        print("PROBE keys cmd+a via pid selection=\(selection())")
        exit(0)
    }
}
