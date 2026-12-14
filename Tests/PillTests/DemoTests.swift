import AppKit
import Testing
@testable import Pill

/// Solves each demo screen by setting its controls directly, to check the graders.
@MainActor
private struct Driver {
    let root: NSView
    func all() -> [NSView] {
        var out: [NSView] = []
        func walk(_ v: NSView) { out.append(v); v.subviews.forEach(walk) }
        walk(root)
        return out
    }
    func field(_ name: String) -> NSTextField { all().compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == name }! }
    func set(_ name: String, _ value: String) { field(name).stringValue = value }
    func popup(_ name: String, _ item: String) { all().compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityLabel() == name }!.selectItem(withTitle: item) }
    func press(_ title: String) { all().compactMap { $0 as? NSButton }.first { $0.title.hasPrefix(title) }!.performClick(nil) }
    func text(_ name: String) -> NSTextView { all().compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == name }! }
}

@MainActor @Test func everyDemoTaskFailsUntouched() {
    for s in DemoScreens.all() { #expect(s.check().0 == false, "\(s.name)") }
    #expect(DemoScreens.count == 10)
}

@MainActor @Test func everyDemoTaskPassesWhenSolved() {
    let s = DemoScreens.all()
    var d = Driver(root: s[0].view)
    d.set("Full name", "Jordan Lee"); d.set("Email", "jordan.lee@example.com"); d.set("Phone", "555-0142")
    d.popup("Country", "Canada"); d.press("Subscribe"); d.press("Submit")
    #expect(s[0].check().0, "\(s[0].check().1)")

    d = Driver(root: s[1].view)
    d.press("Dark mode"); d.press("Automatic updates")
    let slider = d.all().compactMap { $0 as? NSSlider }.first!
    slider.doubleValue = 80
    d.press("Weekly"); d.press("Save")
    #expect(s[1].check().0, "\(s[1].check().1)")

    d = Driver(root: s[2].view)
    d.popup("Conversation", "Priya")
    d.set("Message", "Lunch is at 12:30 at Rosa's"); d.press("Send")
    #expect(s[2].check().0, "\(s[2].check().1)")

    d = Driver(root: s[3].view)
    d.set("Search", "Halvorsen lighthouse"); d.press("Search")
    d.set("Answer", "1887, Marit Solberg"); d.press("Submit answer")
    #expect(s[3].check().0, "\(s[3].check().1)")

    d = Driver(root: s[4].view)
    d.press("Dana Ortiz"); d.press("Reply")
    d.text("Message body").string = "Hi Dana, it's INV-48213."
    d.press("Send")
    #expect(s[4].check().0, "\(s[4].check().1)")

    d = Driver(root: s[5].view)
    d.set("Event title", "Design review"); d.popup("Day", "Wednesday"); d.popup("Start time", "2 PM"); d.press("Add event")
    #expect(s[5].check().0, "\(s[5].check().1)")

    d = Driver(root: s[6].view)
    d.set("USB-C cable quantity", "2"); d.set("Desk lamp quantity", "1"); d.press("Standard")
    d.set("Coupon code", "save10"); d.press("Apply coupon"); d.press("Place order")
    #expect(s[6].check().0, "\(s[6].check().1)")

    d = Driver(root: s[7].view)
    for (r, t) in [(2, "31.00"), (3, "29.50"), (5, "16.80"), (6, "20.40")] { d.set("Total row \(r)", t) }
    d.popup("Sort column", "Total"); d.popup("Sort order", "Descending"); d.press("Sort")
    #expect(s[7].check().0, "\(s[7].check().1)")

    d = Driver(root: s[8].view)
    d.text("Code editor").string = "function average(nums) { if (nums.length === 0) return 0; let s = 0; for (const n of nums) s += n; return s / nums.length; }"
    #expect(s[8].check().0, "\(s[8].check().1)")

    d = Driver(root: s[9].view)
    d.press("Bluebird 214"); d.set("First name", "Jordan"); d.set("Last name", "Lee")
    d.set("Date of birth (YYYY-MM-DD)", "1990-04-12"); d.popup("Seat", "Window"); d.press("Book flight")
    #expect(s[9].check().0, "\(s[9].check().1)")
}

@MainActor @Test func demoGradersCatchCommonMistakes() {
    #expect(DemoScreens.runTests(DemoScreens.buggy).isEmpty == false)
    #expect(DemoScreens.runTests("function average(n) { while (true) {} }").first?.contains("didn't finish") == true)
    let s = DemoScreens.make(3)
    let d = Driver(root: s.view)
    d.set("Answer", "1890, Marit Solberg"); d.press("Submit answer")
    #expect(s.check().1.contains("blog"))
}

@MainActor @Test func demoStopwatchFormat() {
    #expect(DemoWindow.clock(7.34) == "0:07.3")
    #expect(DemoWindow.clock(134) == "2:14.0")
    #expect(DemoWindow.clock(-1) == "0:00.0")
}

@MainActor @Test func demoLogAddsCapsAndClears() {
    let log = DemoLog.shared
    log.clear()
    var changes = 0
    log.onChange = { changes += 1 }
    log.add("hello", task: "Form")
    #expect(log.lines.count == 1)
    #expect(log.lines[0].contains("[Form] hello"))
    for i in 0..<2100 { log.add("line \(i)") }
    #expect(log.lines.count == 2000)
    #expect(log.lines.last?.hasSuffix("line 2099") == true)
    log.clear()
    #expect(log.lines.isEmpty)
    #expect(changes == 2102)
    log.onChange = nil
}
