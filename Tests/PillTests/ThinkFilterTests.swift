import Testing
@testable import Pill

struct ThinkFilterTests {
    private func run(_ pieces: [String]) -> String {
        var f = ThinkFilter()
        return pieces.map { f.feed($0) }.joined()
    }
    private func chars(_ s: String) -> [String] { s.map(String.init) }

    @Test func dropsThinkBlockOneCharacterAtATime() {
        #expect(run(chars("<think>a</think>b")) == "b")
    }

    @Test func dropsThinkBlockWithSplitTags() {
        #expect(run(["<thi", "nk>reason", "ing</th", "ink>", "\n\nHello", " there"]) == "Hello there")
    }

    @Test func keepsPlainTextAndLeadingSpaceTrimmed() {
        #expect(run(["  Hi ", "<", "there"]) == "Hi <there")
        #expect(run(chars("a < b")) == "a < b")
    }

    @Test func textAroundBlockAndUnclosedBlock() {
        #expect(run(chars("a<think>x</think>b")) == "ab")
        #expect(run(chars("a<think>never closed")) == "a")
    }
}
