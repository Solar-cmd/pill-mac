import Foundation

/// The last 20 agent tasks (goal, outcome, summary, steps, Claude session), in
/// ~/Library/Application Support/Pill/tasks.json, mode 0600. `/resume` continues the last
/// unfinished one; `/log` shows the last one.
enum TaskStore {
    struct Record: Codable {
        var id: String
        var goal: String
        var started: Date
        var ended: Date
        var outcome: String          // done / failed / stopped / limit / paused
        var summary: String
        var steps: Int
        var sessionID: String?
    }

    static var url: URL { AgentSession.supportDirectory.appendingPathComponent("tasks.json") }

    static func all() -> [Record] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode([Record].self, from: data)) ?? []
    }

    static func add(_ r: Record) {
        var list = all()
        list.append(r)
        list = Array(list.suffix(20))
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? e.encode(list) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    static var last: Record? { all().last }

    static func clear() { try? FileManager.default.removeItem(at: url) }
}
