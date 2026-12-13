import Foundation

/// Keeps a task from running away: step, time and image budgets, repeated failures, the same
/// action over and over, and actions that change nothing. Pure, so it's unit-tested.
struct Watchdog {
    var maxSteps = 30
    var maxDuration: TimeInterval = 240
    var maxImages = 15
    var maxConsecutiveFailures = 3
    var maxIdentical = 3
    var maxNoChange = 4

    private(set) var steps = 0
    private(set) var images = 0
    private var failures = 0
    private var lastAction = ""
    private var identical = 0
    private var noChange = 0
    let started: Date

    init(started: Date = Date()) { self.started = started }

    /// Why the task must stop before this call runs, or nil to go ahead. `finish` always may.
    func check(tool: String, now: Date = Date()) -> String? {
        guard tool != "finish" else { return nil }
        if steps >= maxSteps { return "step limit reached (\(maxSteps) steps)" }
        if now.timeIntervalSince(started) >= maxDuration { return "time limit reached (\(Int(maxDuration / 60)) minutes)" }
        return nil
    }

    /// Records a finished call. Returns why the task should stop, if it's looping or failing.
    mutating func record(tool: String, argsKey: String, mutating: Bool, isError: Bool,
                         changedAnything: Bool?, image: Bool) -> String? {
        steps += 1
        if image { images += 1 }
        if images > maxImages { return "image limit reached (\(maxImages) screenshots)" }

        failures = isError ? failures + 1 : 0
        if failures >= maxConsecutiveFailures { return "\(failures) actions in a row failed" }

        guard mutating else { return nil }
        let key = tool + "|" + argsKey
        identical = key == lastAction ? identical + 1 : 1
        lastAction = key
        if identical >= maxIdentical { return "the same action was tried \(identical) times" }

        if !isError {
            noChange = changedAnything == false ? noChange + 1 : 0
            if noChange >= maxNoChange { return "\(noChange) actions in a row changed nothing on screen" }
        }
        return nil
    }
}
