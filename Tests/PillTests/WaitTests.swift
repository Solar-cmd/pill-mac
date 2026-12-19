import Foundation
import Testing
@testable import Pill

@Test func aZeroLimitWaitChecksOnceWithoutSleeping() {
    var checks = 0
    let start = Date()
    let found = Wait.until(0) { checks += 1; return false }
    #expect(!found)
    #expect(checks == 1)
    #expect(Date().timeIntervalSince(start) < 0.01)
}

@Test func aWaitReturnsAsSoonAsTheValueAppearsAndNeverOverstays() {
    var n = 0
    #expect(Wait.value(1, every: 0.001) { n += 1; return n == 3 ? "ready" : nil } == "ready")
    let start = Date()
    #expect(!Wait.until(0.05, every: 0.04) { false })
    #expect(Date().timeIntervalSince(start) < 0.09)
}

@Test func linesSplitAcrossReadsAndManyPerRead() {
    let s = LineSplitter()
    #expect(s.feed(Data("{\"a\":".utf8)).isEmpty)
    let lines = s.feed(Data("1}\n{\"b\":2}\n{\"c\"".utf8)).map { String(decoding: $0, as: UTF8.self) }
    #expect(lines == ["{\"a\":1}", "{\"b\":2}"])
    #expect(s.feed(Data(":3}\n".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["{\"c\":3}"])
}
