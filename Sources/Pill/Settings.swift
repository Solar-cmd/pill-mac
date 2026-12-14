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
    /// Whether Claude's cursor shows in the user's own screen sharing and recordings.
    /// (It's never in the screenshots Pill sends to Claude.)
    static var cursorInCapture: Bool {
        get { d.object(forKey: "cursorInCapture") as? Bool ?? true }
        set { d.set(newValue, forKey: "cursorInCapture") }
    }
    /// Auto mode (`/hands-free`): `/work` tasks skip permission prompts except the never-allowed list.
    static var handsFree: Bool {
        get { d.bool(forKey: "handsFree") }   // also reads "YES" from a launch argument
        set { d.set(newValue, forKey: "handsFree") }
    }
    /// /nodelay: /work runs as fast as it can: no cursor glide or typing pace, shorter waits,
    /// and Claude does a task in as few turns as it can. (Also reads -noDelay YES at launch.)
    static var noDelay: Bool {
        get { d.bool(forKey: "noDelay") }
        set { d.set(newValue, forKey: "noDelay") }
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
