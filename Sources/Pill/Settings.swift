import Foundation

enum Settings {
    private static let d = UserDefaults.standard

    static var hideFromCapture: Bool {
        get { d.object(forKey: "hideFromCapture") as? Bool ?? true }
        set { d.set(newValue, forKey: "hideFromCapture") }
    }
    static var aboveEverything: Bool {
        get { d.object(forKey: "aboveEverything") as? Bool ?? true }
        set { d.set(newValue, forKey: "aboveEverything") }
    }
    /// Claude CLI model alias: haiku / sonnet / opus
    static var model: String {
        get { d.string(forKey: "model") ?? "sonnet" }
        set { d.set(newValue, forKey: "model") }
    }
    /// auto (Claude, local when offline) / local / claude
    static var backend: String {
        get { d.string(forKey: "backend") ?? "auto" }
        set { d.set(newValue, forKey: "backend") }
    }
}

struct SlashCommand {
    let name: String
    let args: String
    let help: String
    var usage: String { "/\(name)" }
}
