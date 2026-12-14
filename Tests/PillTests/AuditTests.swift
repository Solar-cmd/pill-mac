import Foundation
import Testing
@testable import Pill

@Test func auditWritesPrivateLinesPerTask() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pill-audit-\(UUID().uuidString)")
    let log = AuditLog(url: dir.appendingPathComponent("audit.jsonl"))
    defer { try? FileManager.default.removeItem(at: dir) }
    log.write(.init(task: "t1", step: 1, tool: "observe"))
    log.write(.init(task: "t1", step: 2, tool: "type", target: "AXTextArea", decision: "allow", extra: ["text_chars": 5]))
    log.write(.init(task: "t2", step: 1, tool: "click", target: "Delete", risk: "high", decision: "ask", approver: "user", result: "denied by user"))
    let mode = try FileManager.default.attributesOfItem(atPath: log.url.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    #expect(log.lines(task: "t1").map { $0["tool"] as? String } == ["observe", "type"])
    #expect(log.lines(task: "t1")[1]["text_chars"] as? Int == 5)
    #expect(log.lastTask() == "t2")
    #expect(log.lines(task: "t2").first?["approver"] as? String == "user")
    log.clear()
    #expect(log.lines(task: "t1").isEmpty)
}

@Test func auditReopensAfterTheFileIsDeleted() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pill-audit-\(UUID().uuidString)")
    let log = AuditLog(url: dir.appendingPathComponent("audit.jsonl"))
    defer { try? FileManager.default.removeItem(at: dir) }
    log.write(.init(task: "t1", step: 1, tool: "observe"))
    try FileManager.default.removeItem(at: dir)          // folder and file gone behind the log's back
    log.write(.init(task: "t2", step: 1, tool: "click"))
    let mode = try FileManager.default.attributesOfItem(atPath: log.url.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    #expect(log.lines(task: "t1").isEmpty)
    #expect(log.lines(task: "t2").count == 1)
    log.clear()
    log.write(.init(task: "t3", step: 1, tool: "key"))
    #expect(log.lastTask() == "t3")
    #expect(log.lines(task: "t2").isEmpty)
}

@Test func auditRollsOverPastTwoMegabytes() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pill-audit-\(UUID().uuidString)")
    let log = AuditLog(url: dir.appendingPathComponent("audit.jsonl"))
    defer { try? FileManager.default.removeItem(at: dir) }
    let old = dir.appendingPathComponent("audit.1.jsonl")
    let pad = String(repeating: "x", count: 290)
    var n = 0
    while !FileManager.default.fileExists(atPath: old.path), n < 20_000 {
        n += 1
        log.write(.init(task: "t", step: n, tool: "observe", result: pad))
    }
    #expect(FileManager.default.fileExists(atPath: old.path))
    log.write(.init(task: "after", step: 1, tool: "observe"))
    let size = try FileManager.default.attributesOfItem(atPath: log.url.path)[.size] as? Int ?? 0
    let mode = try FileManager.default.attributesOfItem(atPath: log.url.path)[.posixPermissions] as? Int
    #expect(size < 2_000)
    #expect(mode == 0o600)
    #expect(log.lines(task: "after").count == 1)
}
