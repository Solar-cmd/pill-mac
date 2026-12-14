import Foundation
import Testing
@testable import Pill

// A known install location always wins over the login shell's answer.
@Test func shellLookupNeverOverridesAKnownPath() {
    #expect(ClaudeRunner.pathAfterLookup(cached: "/opt/homebrew/bin/claude", found: "/weird/claude") == "/opt/homebrew/bin/claude")
    #expect(ClaudeRunner.pathAfterLookup(cached: nil, found: "/weird/claude") == "/weird/claude")
    #expect(ClaudeRunner.pathAfterLookup(cached: nil, found: nil) == nil)
}

// The background lookup checks the known locations first: the first executable one is used.
@Test func knownPathPicksTheFirstExecutableCandidate() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pill-claude-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let plain = dir.appendingPathComponent("plain").path
    let exe = dir.appendingPathComponent("exe").path
    FileManager.default.createFile(atPath: plain, contents: Data())
    FileManager.default.createFile(atPath: exe, contents: Data(), attributes: [.posixPermissions: 0o755])
    #expect(ClaudeRunner.knownPath(in: [dir.appendingPathComponent("missing").path, plain, exe]) == exe)
    #expect(ClaudeRunner.knownPath(in: [plain]) == nil)
}
