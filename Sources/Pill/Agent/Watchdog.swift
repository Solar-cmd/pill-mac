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
    /// Hard ceiling for `maxSteps` when the budget grows with progress.
    var ceilingSteps = 30
    var extendsOnProgress = false

    private(set) var steps = 0
    private(set) var images = 0
    private var failures = 0
    private var lastAction = ""
    private var identical = 0
    private var lastChanged = false
    private var noChange = 0
    private var changesSinceCheckpoint = 0
    let started: Date

    init(started: Date = Date()) { self.started = started }

    /// Auto mode: starts at 30 steps, earns +15 whenever it runs low after real changes (or at a
    /// productive checkpoint), capped at 300 steps / 30 minutes.
    static func auto(started: Date = Date()) -> Watchdog {
        var w = Watchdog(started: started)
        w.maxSteps = 30
        w.maxDuration = 1800
        w.maxImages = 60
        w.ceilingSteps = 300
        w.extendsOnProgress = true
        return w
    }

    var stepsLeft: Int { max(0, maxSteps - steps) }

    /// Called at a checkpoint. Grows the step budget by 15 (up to the ceiling) if something changed
    /// since the previous checkpoint. Returns true if the budget grew.
    mutating func checkpoint() -> Bool {
        guard extendsOnProgress, changesSinceCheckpoint > 0, maxSteps < ceilingSteps else { return false }
        maxSteps = min(maxSteps + 15, ceilingSteps)
        changesSinceCheckpoint = 0
        return true
    }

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
        if !isError && changedAnything == true { changesSinceCheckpoint += 1 }
        // Auto mode: progress earns steps by itself, so a long task that keeps changing things
        // (a 50-question test) isn't cut off just because Claude didn't call checkpoint.
        if steps >= maxSteps - 5 { _ = checkpoint() }
        // A repeat only counts when the last try changed nothing: clicking "Next" through a
        // 50-question test is progress, clicking the same dead button is a loop.
        let key = tool + "|" + argsKey
        identical = key == lastAction && !lastChanged ? identical + 1 : 1
        lastAction = key
        lastChanged = !isError && changedAnything == true
        if identical >= maxIdentical { return "the same action was tried \(identical) times" }

        if !isError {
            noChange = changedAnything == false ? noChange + 1 : 0
            if noChange >= maxNoChange { return "\(noChange) actions in a row changed nothing on screen" }
        }
        return nil
    }
}
