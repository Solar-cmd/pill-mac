import Foundation

/// The `steps` tool: several actions in one model turn. Each step goes through `call` like a
/// tool of its own (validation, policy and approvals, watchdog, audit), so batching saves model
/// turns without skipping a check. It stops where the screen did something the model should see.
extension ToolRouter {
    func steps(_ list: [[String: Any]], finish: String? = nil) async -> ToolResult {
        var done: [[String: Any]] = []
        var stopped: String?
        batching = true
        for (i, raw) in list.enumerated() {
            if let why = await runStep(i, raw, into: &done) { stopped = why; break }
        }
        batching = false
        // Nothing ran at all because the first step was malformed: an error, like a bad call.
        if done.isEmpty, let stopped { return .error(ToolError(stopped)) }
        let ok = done.filter { $0["error"] == nil }.count
        var out: [String: Any] = ["ran": ok, "of": list.count, "results": done]
        if let stopped {
            out["stopped"] = stopped
            out["note"] = done.count < list.count ? "the remaining steps didn't run; observe before going on" : "observe before going on"
        }
        // No-delay: the window as the batch left it, so no observe turn is needed.
        if noDelay, done.contains(where: { ($0["changed"] as? [String: Any])?["any"] as? Bool == true }), out["finished"] == nil {
            let look = await call(Self.allSpecs.first { $0.name == "observe" }!, arguments: [:])
            if !look.isError, look.imageJPEG == nil { out["observe"] = look.text }
        }
        if noDelay, stopped == nil, let finish, !finish.isEmpty, ok == list.count {
            // Every step went through as planned: the task ends here (no-delay mode).
            DispatchQueue.main.async { self.onFinish?(finish, true) }
            out["finished"] = true
        }
        return .json(out)
    }

    /// Runs one step and adds its result; returns why the batch stops here, or nil to go on.
    private func runStep(_ i: Int, _ raw: [String: Any], into done: inout [[String: Any]]) async -> String? {
        if isCancelled { return "the task was stopped" }
        let name = raw["tool"] as? String ?? ""
        guard Self.stepTools.contains(name), allowed.contains(name),
              let spec = Self.allSpecs.first(where: { $0.name == name }) else { return "step \(i + 1): \(name) can't be a step" }
        var args = raw
        args["tool"] = nil
        let valid: [String: Any]
        switch spec.validate(args) {
        case .failure(let e): return "step \(i + 1) (\(name)): \(e.message)"
        case .success(let a): valid = a
        }
        let r = await call(spec, arguments: valid)
        var entry: [String: Any] = ["step": i + 1, "tool": name]
        if r.isError {
            entry["error"] = r.text
            done.append(entry)
            return "step \(i + 1) failed"
        }
        if let changed = r.object?["changed"] { entry["changed"] = changed }
        for k in ["chose", "value", "typed", "menu_items", "note"] { if let v = r.object?[k] { entry[k] = v } }
        done.append(entry)
        return Self.stopAfter(r.object).map { "step \(i + 1) \($0)" }
    }

    /// Why a batch should stop after a step that worked: it opened a menu, a window or a dialog.
    static func stopAfter(_ result: [String: Any]?) -> String? {
        guard let result else { return nil }
        if result["menu_items"] != nil { return "opened a menu" }
        if (result["note"] as? String)?.contains("not exactly what you typed") == true { return "typed text didn't come out as given" }
        if let note = result["note"] as? String, note.contains("window") { return "changed windows" }
        let appeared = ((result["changed"] as? [String: Any])?["appeared"] as? [String]) ?? []
        if appeared.contains(where: { $0.hasPrefix("Sheet") || $0.hasPrefix("Window") || $0.hasPrefix("Dialog") || $0.hasPrefix("Menu") }) {
            return "opened something new"
        }
        return nil
    }
}

extension ToolRouter {
    /// An observe of the task's window, run by Pill before Claude starts (audited like any
    /// call). Nil if it failed or is huge (Claude then observes itself).
    func firstLook() async -> String? {
        guard allowed.contains("observe"), let spec = Self.allSpecs.first(where: { $0.name == "observe" }),
              case .success(let args) = spec.validate([:]) else { return nil }
        let r = await call(spec, arguments: args)
        guard !r.isError, r.imageJPEG == nil else { return nil }
        let text = r.text
        return text.count <= 40_000 ? text : nil
    }
}
