import AppKit
import Testing
@testable import Pill

/// The pill after a /work task answered: the sent message is in the input, tagged `work`.
@MainActor
private func answeredWorkPill() -> (AppState, NSTextView, PillTextField.Coordinator) {
    let state = AppState()
    state.chip = "work"
    state.input = "open safari"
    state.lastSubmitted = "open safari"
    state.answer = "Safari is open."
    let tv = NSTextView()
    let coordinator = PillTextField.Coordinator(state: state)
    tv.delegate = coordinator
    tv.string = state.input
    return (state, tv, coordinator)
}

// Delete over the selected answered message removes its text but keeps the tag;
// a second Delete (caret at the start) removes the tag.
@MainActor @Test func deleteOverAnsweredMessageKeepsTagThenRemovesIt() {
    let (state, tv, _) = answeredWorkPill()
    tv.setSelectedRange(NSRange(location: 0, length: (tv.string as NSString).length))   // selectMessage()
    tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    #expect(state.input == "")
    #expect(state.chip == "work")
    #expect(tv.selectedRange() == NSRange(location: 0, length: 0))
    tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    #expect(state.chip == nil)
}

// Typing over the selection keeps the tag too, so the reply goes out as /work.
@MainActor @Test func typingOverAnsweredMessageKeepsTag() {
    let (state, tv, _) = answeredWorkPill()
    tv.setSelectedRange(NSRange(location: 0, length: (tv.string as NSString).length))
    tv.insertText("now close it", replacementRange: tv.selectedRange())
    #expect(state.input == "now close it")
    #expect(state.chip == "work")
}
