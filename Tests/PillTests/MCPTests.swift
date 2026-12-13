import Foundation
import Testing
@testable import Pill

// MARK: HTTP framing

@Test func parsesRequestSplitAcrossReads() throws {
    var p = HTTPRequestParser()
    let body = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
    let raw = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.utf8.count)\r\nAuthorization: Bearer x\r\n\r\n\(body)"
    let bytes = Array(raw.utf8)
    p.feed(Data(bytes[..<20]))
    #expect(try p.next() == nil)
    p.feed(Data(bytes[20...]))
    let req = try #require(try p.next())
    #expect(req.method == "POST" && req.path == "/mcp")
    #expect(req.headers["authorization"] == "Bearer x")
    #expect(String(data: req.body, encoding: .utf8) == body)
    #expect(try p.next() == nil)
}

@Test func parsesPipelinedRequests() throws {
    var p = HTTPRequestParser()
    p.feed(Data("POST /mcp HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}POST /mcp HTTP/1.1\r\nContent-Length: 0\r\n\r\n".utf8))
    #expect(try p.next()?.body.count == 2)
    #expect(try p.next()?.body.count == 0)
}

@Test func refusesMalformedOversizedAndChunked() {
    var bad = HTTPRequestParser()
    bad.feed(Data("NONSENSE\r\n\r\n".utf8))
    #expect(throws: HTTPRequestParser.Failure.malformed) { try bad.next() }

    var huge = HTTPRequestParser()
    huge.feed(Data("POST /mcp HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n".utf8))
    #expect(throws: HTTPRequestParser.Failure.tooLarge) { try huge.next() }

    var chunked = HTTPRequestParser()
    chunked.feed(Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8))
    #expect(throws: HTTPRequestParser.Failure.unsupported) { try chunked.next() }
}

// MARK: Auth and routing

private final class StubTools: ToolProvider {
    var calls: [(String, [String: Any])] = []
    let specs = [ToolSpec(mutates: true, name: "click", help: "Press.",
                          params: [.init(name: "element_id", kind: .string(maxLength: 12), required: true, help: "")])]
    func call(_ spec: ToolSpec, arguments: [String: Any]) async -> ToolResult {
        calls.append((spec.name, arguments))
        return .json(["ok": true])
    }
}

private func request(_ server: MCPServer, method: String = "POST", path: String = "/mcp",
                     auth: String?, origin: String? = nil, body: String = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#) async -> HTTPResponse {
    var headers: [String: String] = [:]
    if let auth { headers["authorization"] = auth }
    if let origin { headers["origin"] = origin }
    return await server.respond(to: HTTPRequest(method: method, path: path, headers: headers, body: Data(body.utf8)))
}

@Test func serverRequiresTheExactToken() async {
    let server = MCPServer(tools: StubTools())
    #expect(await request(server, auth: nil).status == 401)
    #expect(await request(server, auth: "Bearer wrong").status == 401)
    #expect(await request(server, auth: "Bearer \(server.token)x").status == 401)
    #expect(await request(server, auth: server.token).status == 401)            // missing "Bearer"
    #expect(await request(server, auth: "Bearer \(server.token)").status == 200)
}

@Test func serverRefusesBrowsersOtherPathsAndGet() async {
    let server = MCPServer(tools: StubTools())
    let auth = "Bearer \(server.token)"
    #expect(await request(server, auth: auth, origin: "https://example.com").status == 403)
    #expect(await request(server, path: "/", auth: auth).status == 404)
    #expect(await request(server, method: "GET", auth: auth).status == 405)
    #expect(await request(server, auth: auth, body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#).status == 202)
}

@Test func tokensAreLongAndUnique() {
    let a = MCPServer.randomToken(), b = MCPServer.randomToken()
    #expect(a.count == 64 && a != b)
}

// MARK: JSON-RPC

private func rpc(_ tools: ToolProvider, _ json: String) async -> [String: Any]? {
    await MCPProtocol(tools: tools).handle(Data(json.utf8))
}

@Test func negotiatesProtocolVersion() async {
    let known = await rpc(StubTools(), #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
    #expect((known?["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-03-26")
    let unknown = await rpc(StubTools(), #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
    #expect((unknown?["result"] as? [String: Any])?["protocolVersion"] as? String == MCPProtocol.supportedVersions[0])
}

@Test func rejectsBadJSONUnknownMethodsAndTools() async {
    let tools = StubTools()
    #expect((await rpc(tools, "not json")?["error"] as? [String: Any])?["code"] as? Int == -32700)
    #expect((await rpc(tools, #"{"id":1,"method":"ping"}"#)?["error"] as? [String: Any])?["code"] as? Int == -32600)
    #expect((await rpc(tools, #"{"jsonrpc":"2.0","id":1,"method":"nope"}"#)?["error"] as? [String: Any])?["code"] as? Int == -32601)
    #expect((await rpc(tools, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"rm"}}"#)?["error"] as? [String: Any])?["code"] as? Int == -32602)
    #expect(await rpc(tools, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    #expect(tools.calls.isEmpty)
}

@Test func invalidArgumentsNeverReachTheTool() async {
    let tools = StubTools()
    for args in [#"{}"#, #"{"element_id":5}"#, #"{"element_id":"e1","extra":1}"#, #"{"element_id":"e1234567890123"}"#] {
        let reply = await rpc(tools, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"click","arguments":"# + args + "}}")
        #expect((reply?["result"] as? [String: Any])?["isError"] as? Bool == true, "\(args)")
    }
    #expect(tools.calls.isEmpty)
    _ = await rpc(tools, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"click","arguments":{"element_id":"e1"}}}"#)
    #expect(tools.calls.count == 1)
}

// MARK: Validation

@Test func validatesTypesAndRanges() {
    let spec = ToolSpec(mutates: false, name: "t", help: "", params: [
        .init(name: "n", kind: .integer(min: 1, max: 10), required: false, help: ""),
        .init(name: "b", kind: .boolean, required: false, help: ""),
        .init(name: "c", kind: .choice(["a", "b"]), required: false, help: ""),
    ])
    func ok(_ a: [String: Any]) -> Bool {
        if case .success = spec.validate(a) { return true }
        return false
    }
    #expect(ok(["n": 5, "b": true, "c": "a"]))
    #expect(!ok(["n": 11]))
    #expect(!ok(["n": 2.5]))
    #expect(!ok(["n": true]))            // booleans aren't integers
    #expect(!ok(["b": 1]))               // nor integers booleans
    #expect(!ok(["c": "z"]))
    #expect(spec.schema["additionalProperties"] as? Bool == false)
}

// MARK: CLI stream parsing

@Test func readsSessionToolUseAndResultFromTheStream() {
    let initEvents = AgentRunner.events(from: ["type": "system", "subtype": "init", "session_id": "abc",
                                                "mcp_servers": [["name": "pill", "status": "connected"]]])
    guard case .started(let id, let mcp) = initEvents.first else { Issue.record("no start"); return }
    #expect(id == "abc" && mcp == "pill:connected")
    let use = AgentRunner.events(from: ["type": "assistant", "message": ["content": [["type": "tool_use", "name": "mcp__pill__click"]]]])
    guard case .toolUse(let name) = use.first else { Issue.record("no tool use"); return }
    #expect(name == "mcp__pill__click")
    let done = AgentRunner.events(from: ["type": "result", "result": "ok", "is_error": false, "num_turns": 3, "session_id": "abc"])
    guard case .finished(_, let isError, let turns, _) = done.first else { Issue.record("no result"); return }
    #expect(!isError && turns == 3)
}
