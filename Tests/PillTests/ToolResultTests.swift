import Foundation
import Testing
@testable import Pill

/// The old router path: encode, decode, add elapsed_ms, encode again.
private func roundTripped(_ r: ToolResult, elapsed: Int) -> String {
    var obj = (try? JSONSerialization.jsonObject(with: Data(r.text.utf8))) as! [String: Any]
    obj["elapsed_ms"] = elapsed
    return ToolResult.json(obj).text
}

@Test func structuredResultsEncodeOnceWithTheSameText() {
    let samples: [[String: Any]] = [
        ["clicked": "e1", "method": "AXPress", "changed": ToolRouter.changes(nil, nil)],
        ["pressed": "cmd+a", "method": "select all (Accessibility)", "selected_chars": 12],
        ["scrolled": true, "position": (0.3333 * 100).rounded() / 100, "at_end": false, "at_start": false],
        ToolRouter.typedResult("Ada / Lovelace “quoted” ✓\n", method: "keys", before: "a", after: "Ada / Lovelace"),
        ["app": ["name": "Text/Edit", "pid": 42], "window": ["title": "Untitled", "frame": [0, -20, 800, 600]],
         "elements": [["id": "e1", "role": "Button", "frame": [1, 2, 3, 4]]], "truncated": false, "note": "x"],
    ]
    for sample in samples {
        var r = ToolResult.json(sample)
        let old = roundTripped(r, elapsed: 17)
        r.object?["elapsed_ms"] = 17
        r.seal()
        #expect(r.object != nil)   // still readable after sealing (steps reads it)
        #expect(r.text == old)
    }
}

@Test func changedAnyIsReadableWithoutParsing() {
    let typed = ToolResult.json(ToolRouter.typedResult("hi", method: "keys", before: "", after: "hi"))
    #expect((typed.object?["changed"] as? [String: Any])?["any"] as? Bool == true)
    let same = ToolResult.json(ToolRouter.typedResult("hi", method: "keys", before: "x", after: "x"))
    #expect((same.object?["changed"] as? [String: Any])?["any"] as? Bool == false)
    let unreadable = ToolResult.json(ToolRouter.typedResult("hi", method: "keys", before: nil, after: nil))
    #expect(unreadable.object?["changed"] == nil)
    var plain = ToolResult(text: "done")
    plain.seal()
    #expect(plain.text == "done" && plain.object == nil)
    #expect(ToolResult.error(ToolError("nope")).text == "nope")
}
