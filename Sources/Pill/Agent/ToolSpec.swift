import Foundation

/// A tool the agent can call: its name, what it's for, and its arguments. The JSON schema the
/// model sees and the argument validation both come from this one description.
struct ToolSpec {
    /// One argument. Validation is strict: wrong types, out-of-range values and unknown
    /// arguments are refused before a tool runs.
    struct Param {
        /// `list`: an array of distinct values from a fixed set, e.g. modifier keys.
        /// `actions`: a list of tool calls (`{"tool": name, ...its arguments}`) from a fixed set
        /// of tools; each is checked against its own spec when it runs.
        enum Kind { case string(maxLength: Int), integer(min: Int, max: Int), boolean, choice([String]), list([String]),
                    actions(tools: [String], max: Int) }
        let name: String
        let kind: Kind
        let required: Bool
        let help: String
    }

    /// Whether the tool changes anything. Mutating calls run one at a time and
    /// go through the policy engine; read-only calls may run alongside each other.
    let mutates: Bool
    let name: String
    let help: String
    let params: [Param]

    var schema: [String: Any] {
        var props: [String: Any] = [:]
        for p in params {
            var s: [String: Any] = ["description": p.help]
            switch p.kind {
            case .string(let max): s["type"] = "string"; s["maxLength"] = max
            case .integer(let lo, let hi): s["type"] = "integer"; s["minimum"] = lo; s["maximum"] = hi
            case .boolean: s["type"] = "boolean"
            case .choice(let values): s["type"] = "string"; s["enum"] = values
            case .list(let values):
                s["type"] = "array"; s["items"] = ["type": "string", "enum": values]; s["uniqueItems"] = true
                s["maxItems"] = values.count
            case .actions(let tools, let max):
                s["type"] = "array"
                s["minItems"] = 1
                s["maxItems"] = max
                s["items"] = ["type": "object", "required": ["tool"],
                              "properties": ["tool": ["type": "string", "enum": tools]],
                              "additionalProperties": true] as [String: Any]
            }
            props[p.name] = s
        }
        return ["type": "object", "properties": props,
                "required": params.filter(\.required).map(\.name),
                "additionalProperties": false]
    }

    var listing: [String: Any] { ["name": name, "description": help, "inputSchema": schema] }

    /// The arguments, checked against the spec, or a sentence the model can act on.
    func validate(_ args: [String: Any]) -> Result<[String: Any], ToolError> {
        let known = Set(params.map(\.name))
        if let extra = args.keys.sorted().first(where: { !known.contains($0) }) {
            return .failure(ToolError("unknown argument '\(extra)' for \(name)"))
        }
        var out: [String: Any] = [:]
        for p in params {
            guard let v = args[p.name], !(v is NSNull) else {
                if p.required { return .failure(ToolError("missing required argument '\(p.name)' for \(name)")) }
                continue
            }
            switch p.kind {
            case .string(let max):
                guard let s = v as? String else { return .failure(ToolError("'\(p.name)' must be a string")) }
                guard s.count <= max else { return .failure(ToolError("'\(p.name)' is longer than \(max) characters")) }
                out[p.name] = s
            case .integer(let lo, let hi):
                // JSON numbers arrive as NSNumber; refuse booleans and fractions.
                guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      n.doubleValue == n.doubleValue.rounded() else {
                    return .failure(ToolError("'\(p.name)' must be an integer"))
                }
                guard (lo...hi).contains(n.intValue) else {
                    return .failure(ToolError("'\(p.name)' must be between \(lo) and \(hi)"))
                }
                out[p.name] = n.intValue
            case .boolean:
                guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                    return .failure(ToolError("'\(p.name)' must be true or false"))
                }
                out[p.name] = n.boolValue
            case .choice(let values):
                guard let s = v as? String, values.contains(s) else {
                    return .failure(ToolError("'\(p.name)' must be one of: \(values.joined(separator: ", "))"))
                }
                out[p.name] = s
            case .list(let values):
                guard let a = v as? [Any], a.allSatisfy({ $0 is String }) else {
                    return .failure(ToolError("'\(p.name)' must be a list of: \(values.joined(separator: ", "))"))
                }
                let items = a.map { $0 as! String }
                if let bad = items.first(where: { !values.contains($0) }) {
                    return .failure(ToolError("'\(p.name)' can't contain “\(bad)”; use: \(values.joined(separator: ", "))"))
                }
                guard Set(items).count == items.count else { return .failure(ToolError("'\(p.name)' lists something twice")) }
                out[p.name] = items
            case .actions(let tools, let max):
                guard let a = v as? [Any], let steps = a as? [[String: Any]], steps.count == a.count, !steps.isEmpty else {
                    return .failure(ToolError("'\(p.name)' must be a list of objects like {\"tool\": \"click\", \"element_id\": \"e3\"}"))
                }
                guard steps.count <= max else { return .failure(ToolError("'\(p.name)' has more than \(max) steps")) }
                for (i, step) in steps.enumerated() {
                    guard let t = step["tool"] as? String, tools.contains(t) else {
                        return .failure(ToolError("step \(i + 1) needs \"tool\", one of: \(tools.joined(separator: ", "))"))
                    }
                }
                out[p.name] = steps
            }
        }
        return .success(out)
    }
}

/// A failed tool call, phrased for the model ("element e12 no longer exists; observe again").
struct ToolError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// What a tool returns: text (JSON for structured results) and, sometimes, an image.
struct ToolResult {
    /// A structured result, kept as a dictionary until it's sealed (or `text` is read), so the
    /// router can read and add to it and the JSON is encoded once.
    var object: [String: Any]? { didSet { sealed = false } }
    private var plain: String
    /// `plain` holds `object` encoded (sealed), so reading `text` doesn't encode it again.
    private var sealed = false
    var imageJPEG: Data?
    var isError = false

    init(text: String, imageJPEG: Data? = nil, isError: Bool = false) {
        plain = text
        self.imageJPEG = imageJPEG
        self.isError = isError
    }

    /// What the model gets: plain text, or `object` as JSON.
    var text: String {
        get { sealed ? plain : object.map(Self.encode) ?? plain }
        set { plain = newValue; object = nil }
    }

    /// Encodes `object` now, so later reads of `text` don't encode it again.
    /// The object stays readable (steps reads each step's result); later changes to it unseal.
    mutating func seal() {
        guard let object else { return }
        plain = Self.encode(object)
        sealed = true
    }

    static func error(_ e: ToolError) -> ToolResult { ToolResult(text: e.message, isError: true) }

    /// Adds a note about the task's window (it closed, or Claude followed a new one): a
    /// `window_note` field in a structured result, after the message in a plain one.
    mutating func add(note: String) {
        if object != nil { object?["window_note"] = note } else { text = text + " (note: \(note))" }
    }

    static func json(_ object: Any) -> ToolResult {
        guard let dict = object as? [String: Any] else { return ToolResult(text: encode(object)) }
        var r = ToolResult(text: "")
        r.object = dict
        return r
    }

    private static func encode(_ object: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    var content: [[String: Any]] {
        var c: [[String: Any]] = [["type": "text", "text": text]]
        if let imageJPEG {
            c.append(["type": "image", "data": imageJPEG.base64EncodedString(), "mimeType": "image/jpeg"])
        }
        return c
    }
}
