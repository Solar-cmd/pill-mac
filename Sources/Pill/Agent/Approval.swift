import AppKit

/// An approval the pill shows: "Claude wants to click “Export” in Keynote".
struct Approval {
    enum Answer { case allow, always, deny, timeout, stopped }

    let action: String        // "click “Export”"
    let appName: String
    let reason: String
    let risk: Policy.Risk
    let alwaysable: Bool

    var title: String { "Claude wants to \(action) in \(appName)" }
}

/// Saved "always allow" rules (UserDefaults). `/allow` lists and revokes them.
enum AllowRules {
    private static let key = "agentAllowRules"
    static var all: Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
    static func add(_ rule: String) { UserDefaults.standard.set(Array(all.union([rule])).sorted(), forKey: key) }
    static func remove(_ rule: String) { UserDefaults.standard.set(Array(all.subtracting([rule])).sorted(), forKey: key) }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    /// "Any action in TextEdit", "type in TextEdit (“Name”)".
    static func describe(_ rule: String) -> String {
        let p = rule.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 3 else { return rule }
        let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: p[0])
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? p[0]
        if p[1] == "any" { return "Any action in \(app)" }
        let kind = p[1].replacingOccurrences(of: "app_", with: "").replacingOccurrences(of: "_", with: " ")
        return p[2] == "*" ? "\(kind) in \(app)" : "\(kind) “\(p[2])” in \(app)"
    }
}

/// What one tool call decided, for the audit log.
final class CallNote: @unchecked Sendable {
    var target = ""
    var risk = ""
    var decision = "allow"
    var approver = "policy"
    var extra: [String: Any] = [:]
}

/// A value set once from any thread.
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false
    private(set) var value: T
    init(_ v: T) { value = v }
    func setOnce(_ v: T) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !set else { return false }
        set = true
        value = v
        return true
    }
}
