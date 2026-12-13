import AppKit
import ServiceManagement
import UniformTypeIdentifiers

/// Start Pill when you log in. Uses macOS's login-item service; if that's refused (e.g. needs
/// approval in System Settings), falls back to a per-user LaunchAgent, which needs no approval.
enum LoginItem {
    private static var agentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/local.pill.ask.plist")
    }

    static var isOn: Bool {
        SMAppService.mainApp.status == .enabled || FileManager.default.fileExists(atPath: agentURL.path)
    }

    /// Returns a short message for the pill.
    static func set(_ on: Bool) -> String {
        if !on {
            try? SMAppService.mainApp.unregister()
            try? FileManager.default.removeItem(at: agentURL)
            return "Pill won't start when you log in."
        }
        if (try? SMAppService.mainApp.register()) != nil, SMAppService.mainApp.status == .enabled {
            return "Pill will start when you log in."
        }
        try? SMAppService.mainApp.unregister()
        let plist: [String: Any] = [
            "Label": "local.pill.ask",
            "ProgramArguments": ["/usr/bin/open", "-a", Bundle.main.bundlePath],
            "RunAtLoad": true,
        ]
        do {
            try FileManager.default.createDirectory(at: agentURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: agentURL)
            return "Pill will start when you log in."
        } catch {
            return "Couldn't turn on start at login: \(error.localizedDescription)"
        }
    }
}

/// What's on the clipboard, for /clip.
enum Clipboard {
    enum Content { case text(String), image(Data), empty }

    static let maxChars = 30_000

    static func read() -> Content {
        // Self-tests use a private pasteboard so they never touch your clipboard.
        let pb = ProcessInfo.processInfo.environment["PILL_TEST_PASTEBOARD"]
            .map { NSPasteboard(name: NSPasteboard.Name($0)) } ?? .general
        if let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(String(s.prefix(maxChars)))
        }
        if let image = NSImage(pasteboard: pb), let jpeg = jpeg(image) { return .image(jpeg) }
        return .empty
    }

    /// Scaled so the long edge is at most 1568 px, like screenshots.
    private static func jpeg(_ image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, 1568 / CGFloat(max(cg.width, cg.height)))
        let w = Int(CGFloat(cg.width) * scale), h = Int(CGFloat(cg.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor)              // transparent PNGs get a white backdrop
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let scaled = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}

/// Answers split into prose and ``` fenced code blocks.
enum AnswerParts {
    enum Part: Hashable { case text(String), code(String) }

    private static var cacheKey = ""
    private static var cacheValue: [Part] = []

    static func split(_ s: String) -> [Part] {
        if s == cacheKey { return cacheValue }
        var parts: [Part] = []
        var buf: [Substring] = []
        var inCode = false
        func flush() {
            let joined = buf.joined(separator: "\n")
            if inCode {
                if !joined.isEmpty { parts.append(.code(joined)) }
            } else {
                let t = joined.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { parts.append(.text(t)) }
            }
            buf.removeAll()
        }
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flush()
                inCode.toggle()
            } else {
                buf.append(line)
            }
        }
        flush()   // an unclosed block while streaming still shows as code
        cacheKey = s
        cacheValue = parts
        return parts
    }

    static func code(in s: String) -> [String] {
        split(s).compactMap { if case .code(let c) = $0 { c } else { nil } }
    }
}

/// The last conversation, kept across restarts for /last.
enum LastChat {
    private static let key = "lastChat"

    static func save(_ turns: [AppState.Turn]) {
        guard !turns.isEmpty else { return }
        let pairs = turns.suffix(10).map { [$0.user, $0.assistant] }
        UserDefaults.standard.set(pairs, forKey: key)
    }

    static func load() -> [AppState.Turn] {
        let pairs = UserDefaults.standard.array(forKey: key) as? [[String]] ?? []
        return pairs.compactMap { $0.count == 2 ? AppState.Turn(user: $0[0], assistant: $0[1]) : nil }
    }
}

/// Highlighted text in the app you were using when the pill opened (needs Accessibility).
enum Selection {
    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Reads the selection of the frontmost app (never Pill). Nil if nothing is highlighted,
    /// the app doesn't share it, or Pill doesn't have the Accessibility permission.
    static func read() -> String? {
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.25)          // never hang on a busy app
        // Electron apps (VS Code, Slack, …) only share their text when asked to.
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString,
                                            &selected) == .success,
              let text = selected as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return String(text.prefix(Clipboard.maxChars))
    }
}
