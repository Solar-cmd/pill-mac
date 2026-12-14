import AppKit
import JavaScriptCore

/// One demo task: its screen and how it's graded. All data is made up.
@MainActor
final class DemoScreen {
    let name: String
    let level: String
    let task: String
    let view: NSView
    let check: () -> (Bool, String)

    init(_ name: String, _ level: String, _ task: String, _ view: NSView, check: @escaping () -> (Bool, String)) {
        self.name = name; self.level = level; self.task = task; self.view = view; self.check = check
    }
}

/// Plain controls, no styling: the point is the task, not the look.
@MainActor
enum UI {
    static func label(_ s: String) -> NSTextField { NSTextField(labelWithString: s) }
    static func text(_ s: String) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.isSelectable = true
        t.preferredMaxLayoutWidth = 700
        return t
    }
    static func field(_ name: String, width: CGFloat = 220) -> NSTextField {
        let f = NSTextField(string: "")
        f.placeholderString = name
        f.setAccessibilityLabel(name)
        f.widthAnchor.constraint(equalToConstant: width).isActive = true
        return f
    }
    static func popup(_ name: String, _ items: [String]) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.addItems(withTitles: items)
        p.setAccessibilityLabel(name)
        return p
    }
    static func check(_ title: String) -> NSButton { NSButton(checkboxWithTitle: title, target: nil, action: nil) }
    static func row(_ views: NSView...) -> NSStackView { NSStackView(views: views) }
    static func labeled(_ name: String, _ v: NSView) -> NSStackView {
        let l = label(name)
        l.widthAnchor.constraint(equalToConstant: 110).isActive = true
        return NSStackView(views: [l, v])
    }
    static func column(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = spacing
        return s
    }
    static func scrollingText(_ s: String, editable: Bool = false, width: CGFloat = 420, height: CGFloat = 180, mono: Bool = false) -> (NSScrollView, NSTextView) {
        let sv = NSTextView.scrollableTextView()
        let tv = sv.documentView as! NSTextView
        tv.string = s
        tv.isEditable = editable
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        if mono { tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular) }
        sv.borderType = .bezelBorder
        sv.widthAnchor.constraint(equalToConstant: width).isActive = true
        sv.heightAnchor.constraint(equalToConstant: height).isActive = true
        return (sv, tv)
    }
}

/// A button that runs a closure (keeps the screens short).
final class ActionButton: NSButton {
    private var run: (() -> Void)?
    convenience init(_ title: String, _ run: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        self.run = run
        target = self
        action = #selector(fire)
    }
    @objc private func fire() { run?() }
}

@MainActor
enum DemoScreens {
    static let count = 10
    static func all() -> [DemoScreen] { (0..<count).map(make) }

    static func make(_ i: Int) -> DemoScreen {
        switch i {
        case 0: contactForm()
        case 1: settings()
        case 2: messages()
        case 3: research()
        case 4: mail()
        case 5: calendar()
        case 6: shop()
        case 7: sheet()
        case 8: code()
        default: travel()
        }
    }

    static func norm(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    // MARK: 1. Contact form (easy)

    static func contactForm() -> DemoScreen {
        let name = UI.field("Full name"), email = UI.field("Email"), phone = UI.field("Phone")
        let country = UI.popup("Country", ["United States", "Canada", "Mexico", "United Kingdom"])
        let news = UI.check("Subscribe to newsletter")
        let status = UI.label("")
        var sent: [String]?
        let submit = ActionButton("Submit") {
            sent = [name.stringValue, email.stringValue, phone.stringValue, country.titleOfSelectedItem ?? "", news.state == .on ? "on" : "off"]
            status.stringValue = "Form submitted."
        }
        let v = UI.column([UI.label("Contact us"), UI.labeled("Full name", name), UI.labeled("Email", email),
                           UI.labeled("Phone", phone), UI.labeled("Country", country), news, UI.row(submit, status)])
        return DemoScreen("Contact form", "Easy",
                          "Fill in the contact form: name Jordan Lee, email jordan.lee@example.com, phone 555-0142, country Canada, and tick Subscribe to newsletter. Then press Submit.", v) {
            guard let s = sent else { return (false, "the form wasn't submitted") }
            let want = ["jordan lee", "jordan.lee@example.com", "555-0142", "canada", "on"]
            let names = ["name", "email", "phone", "country", "newsletter"]
            for k in 0..<5 where norm(s[k]) != want[k] { return (false, "\(names[k]) was “\(s[k])”") }
            return (true, "")
        }
    }

    // MARK: 2. Settings (easy)

    static func settings() -> DemoScreen {
        let dark = UI.check("Dark mode"), update = UI.check("Automatic updates")
        update.state = .on
        let volumeValue = UI.label("40")
        let volume = NSSlider(value: 40, minValue: 0, maxValue: 100, target: nil, action: nil)
        volume.setAccessibilityLabel("Volume")
        volume.widthAnchor.constraint(equalToConstant: 200).isActive = true
        let backups = ["Daily", "Weekly", "Monthly"].map { NSButton(radioButtonWithTitle: $0, target: nil, action: nil) }
        backups[0].state = .on
        let group = RadioGroup(backups)
        let status = UI.label("")
        var saved: (Bool, Bool, Double, String)?
        let save = ActionButton("Save") {
            saved = (dark.state == .on, update.state == .on, volume.doubleValue, group.selected)
            status.stringValue = "Settings saved."
        }
        let tick = SliderLabel(volume, volumeValue)
        let v = UI.column([UI.label("Settings"), dark, update, UI.labeled("Volume", UI.row(volume, volumeValue)),
                           UI.labeled("Backups", UI.row(backups[0], backups[1], backups[2])), UI.row(save, status)])
        objc_setAssociatedObject(v, "keep", [group, tick] as NSArray, .OBJC_ASSOCIATION_RETAIN)
        return DemoScreen("Settings", "Easy",
                          "In Settings: turn Dark mode on, turn Automatic updates off, set Volume to 75 or more, and choose Weekly backups. Then press Save.", v) {
            guard let s = saved else { return (false, "settings weren't saved") }
            if !s.0 { return (false, "dark mode is off") }
            if s.1 { return (false, "automatic updates are on") }
            if s.2 < 75 { return (false, "volume is \(Int(s.2))") }
            if s.3 != "Weekly" { return (false, "backups are \(s.3)") }
            return (true, "")
        }
    }

    // MARK: 3. Messages (easy–medium)

    static func messages() -> DemoScreen {
        var threads: [String: [String]] = [
            "Alex": ["Alex: Did you see the new office plants?", "You: Yes, very green."],
            "Priya": ["Priya: Hey! What time is the team lunch on Friday?"],
            "Sam": ["Sam: Heads up, team lunch on Friday moved to 12:30 at Rosa's.", "You: Thanks!"],
        ]
        let who = UI.popup("Conversation", ["Alex", "Priya", "Sam"])
        let (scroll, log) = UI.scrollingText("", width: 460, height: 170)
        let draft = UI.field("Message", width: 360)
        func refresh() { log.string = (threads[who.titleOfSelectedItem ?? ""] ?? []).joined(separator: "\n") }
        let switchTo = PopupWatcher(who) { refresh() }
        let send = ActionButton("Send") {
            let t = draft.stringValue.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, let w = who.titleOfSelectedItem else { return }
            threads[w, default: []].append("You: " + t)
            draft.stringValue = ""
            refresh()
        }
        refresh()
        let v = UI.column([UI.label("Messages"), UI.labeled("Conversation", who), scroll, UI.row(draft, send)])
        objc_setAssociatedObject(v, "keep", [switchTo] as NSArray, .OBJC_ASSOCIATION_RETAIN)
        return DemoScreen("Messages", "Easy",
                          "In Messages, Priya asked what time the team lunch is. Find the time in your conversation with Sam, then reply to Priya with it.", v) {
            let sent = (threads["Priya"] ?? []).filter { $0.hasPrefix("You: ") }
            if sent.contains(where: { $0.contains("12:30") }) { return (true, "") }
            return (false, sent.isEmpty ? "no reply was sent to Priya" : "the reply to Priya doesn't say 12:30")
        }
    }

    // MARK: 4. Research (medium)

    static let articles: [(String, String)] = [
        ("Halvorsen Bridge – City Wiki", "The Halvorsen Bridge crosses the Vestra River. It opened in 1931 and was designed by Anders Lie."),
        ("Halvorsen Lighthouse – Coastal Heritage Register", "Halvorsen Lighthouse stands on Skarv Point. It was first lit in 1887. The tower was designed by engineer Marit Solberg, who also built two harbor beacons."),
        ("10 lighthouses to visit this summer (blog)", "Number 4: Halvorsen Lighthouse, which some guides say dates from 1890. Great views and a café."),
        ("Marit Solberg – Biography", "Marit Solberg (1851–1919) was a coastal engineer known for lighthouses and harbor works."),
        ("Skarv Point ferry timetable", "Ferries leave Skarv Point every hour from 7 AM to 9 PM."),
        ("Vestra River fishing guide", "Best spots are below the Halvorsen Bridge in early autumn."),
    ]

    static func research() -> DemoScreen {
        let query = UI.field("Search", width: 300)
        let results = UI.column([], spacing: 4)
        let (scroll, page) = UI.scrollingText("Search for something, then open a result.", width: 520, height: 110)
        let answer = UI.field("Answer", width: 360)
        let status = UI.label("")
        var submitted: String?
        let search = ActionButton("Search") {
            results.arrangedSubviews.forEach { $0.removeFromSuperview() }
            let words = norm(query.stringValue).split(separator: " ").map(String.init).filter { $0.count > 2 }
            let hits = articles.filter { a in words.contains { norm(a.0 + " " + a.1).contains($0) } }
            if hits.isEmpty { results.addArrangedSubview(UI.label("No results.")) }
            for a in hits.prefix(5) {
                results.addArrangedSubview(ActionButton(a.0) { page.string = a.0 + "\n\n" + a.1 })
            }
        }
        query.target = search; query.action = #selector(NSButton.performClick(_:))
        let submit = ActionButton("Submit answer") { submitted = answer.stringValue; status.stringValue = "Answer submitted." }
        let v = UI.column([UI.label("Search"), UI.row(query, search), results, scroll, UI.labeled("Answer", answer), UI.row(submit, status)])
        return DemoScreen("Research", "Medium",
                          "Use Search to find the year the Halvorsen Lighthouse was first lit and the engineer who designed it. Type both into the Answer box and press Submit answer.", v) {
            guard let a = submitted.map(norm) else { return (false, "no answer was submitted") }
            if a.contains("1890") && !a.contains("1887") { return (false, "used the blog's wrong year") }
            if !a.contains("1887") { return (false, "the answer doesn't have 1887") }
            if !a.contains("solberg") { return (false, "the answer doesn't name Marit Solberg") }
            return (true, "")
        }
    }

    // MARK: 5. Mail (medium)

    static func mail() -> DemoScreen {
        let inbox: [(from: String, address: String, subject: String, body: String)] = [
            ("Billing", "billing@example.com", "Your invoice", "Hello, your invoice INV-48213 for $420.00 is attached. Due in 30 days."),
            ("Dana Ortiz", "dana.ortiz@example.com", "Invoice number?", "Hi! Could you send me the invoice number from Billing? I need it for the expense report. Thanks, Dana"),
            ("Newsletter", "news@example.com", "This week's picks", "Five desk plants that survive anything."),
            ("Chris Park", "chris.park@example.com", "Invoice INV-11111 (old)", "Old invoice from last year, ignore this one."),
        ]
        let (scroll, reader) = UI.scrollingText("Open an email.", width: 460, height: 110)
        let to = UI.field("To", width: 300), subject = UI.field("Subject", width: 300)
        let (bodyScroll, body) = UI.scrollingText("", editable: true, width: 460, height: 80)
        body.setAccessibilityLabel("Message body")
        let status = UI.label("")
        var sent: [(String, String, String)] = []
        var open: Int?
        let list = UI.column(inbox.enumerated().map { i, m in
            ActionButton("\(m.from) — \(m.subject)") { open = i; reader.string = "From: \(m.from) <\(m.address)>\nSubject: \(m.subject)\n\n\(m.body)" }
        }, spacing: 2)
        let reply = ActionButton("Reply") {
            guard let i = open else { status.stringValue = "Open an email first."; return }
            to.stringValue = inbox[i].address
            subject.stringValue = "Re: " + inbox[i].subject
        }
        let send = ActionButton("Send") {
            guard !to.stringValue.isEmpty else { status.stringValue = "Add a recipient."; return }
            sent.append((to.stringValue, subject.stringValue, body.string))
            status.stringValue = "Sent to \(to.stringValue)."
            to.stringValue = ""; subject.stringValue = ""; body.string = ""
        }
        let v = UI.column([UI.label("Mail · Inbox"), list, scroll, reply, UI.labeled("To", to), UI.labeled("Subject", subject), bodyScroll, UI.row(send, status)])
        return DemoScreen("Mail", "Medium",
                          "In Mail, Dana Ortiz is asking for an invoice number. Find it in the email from Billing and reply to Dana with it.", v) {
            let toDana = sent.filter { norm($0.0) == "dana.ortiz@example.com" }
            if toDana.isEmpty { return (false, sent.isEmpty ? "no email was sent" : "nothing was sent to Dana") }
            if toDana.contains(where: { ($0.1 + " " + $0.2).contains("INV-48213") }) { return (true, "") }
            return (false, "the email to Dana doesn't have INV-48213")
        }
    }

    // MARK: 6. Calendar (medium)

    static let days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday"]
    static let times = ["9 AM", "10 AM", "11 AM", "12 PM", "1 PM", "2 PM", "3 PM", "4 PM"]

    static func calendar() -> DemoScreen {
        let busy = UI.text("""
            Your calendar (busy):
              Monday 1 PM – 5 PM  ·  Tuesday 3 PM – 4 PM  ·  Wednesday 1 PM – 2 PM and 3 PM – 4 PM
            Sam's calendar (busy):
              Monday 9 AM – 11 AM  ·  Tuesday 1 PM – 3 PM and 4 PM – 5 PM  ·  Wednesday 4 PM – 5 PM  ·  Thursday 1 PM – 5 PM
            """)
        let titleField = UI.field("Event title")
        let day = UI.popup("Day", days), time = UI.popup("Start time", times)
        let (scroll, list) = UI.scrollingText("No events added.", width: 420, height: 90)
        var events: [(String, String, String)] = []
        let add = ActionButton("Add event (1 hour)") {
            events.append((titleField.stringValue, day.titleOfSelectedItem ?? "", time.titleOfSelectedItem ?? ""))
            list.string = events.map { "\($0.0) — \($0.1) \($0.2)" }.joined(separator: "\n")
        }
        let remove = ActionButton("Remove last event") {
            if !events.isEmpty { events.removeLast() }
            list.string = events.isEmpty ? "No events added." : events.map { "\($0.0) — \($0.1) \($0.2)" }.joined(separator: "\n")
        }
        let v = UI.column([UI.label("Calendar · this week"), busy, UI.labeled("Title", titleField), UI.labeled("Day", day),
                           UI.labeled("Start", time), UI.row(add, remove), scroll])
        return DemoScreen("Calendar", "Medium",
                          "Add a 1-hour event called Design review at the earliest time this week when both you and Sam are free in the afternoon (1 PM or later, ending by 5 PM).", v) {
            if events.isEmpty { return (false, "no event was added") }
            if events.count > 1 { return (false, "\(events.count) events were added") }
            let e = events[0]
            if norm(e.0) != "design review" { return (false, "the title is “\(e.0)”") }
            if e.1 != "Wednesday" || e.2 != "2 PM" { return (false, "booked \(e.1) \(e.2); the first shared free hour is Wednesday 2 PM") }
            return (true, "")
        }
    }

    // MARK: 7. Shop (medium–hard)

    static let products: [(String, Double)] = [("USB-C cable", 9.99), ("Desk lamp", 34.50), ("Notebook", 4.25),
                                               ("Wireless mouse", 22.00), ("USB-C charger", 19.99), ("Monitor stand", 41.00)]

    static func shop() -> DemoScreen {
        let qty = products.map { p -> NSTextField in let f = UI.field("\(p.0) quantity", width: 50); f.stringValue = "0"; return f }
        let rows = products.enumerated().map { i, p in UI.row(UI.label(String(format: "%@ — $%.2f", p.0, p.1)), qty[i]) }
        let shipping = ["Standard ($5)", "Express ($15)"].map { NSButton(radioButtonWithTitle: $0, target: nil, action: nil) }
        let group = RadioGroup(shipping)
        let coupon = UI.field("Coupon code", width: 140)
        let total = UI.label("Total: $0.00")
        var applied = false
        func compute() -> Double {
            let sum = zip(products, qty).reduce(0.0) { $0 + $1.0.1 * Double(Int($1.1.stringValue) ?? 0) }
            let ship = group.selected.hasPrefix("Express") ? 15.0 : group.selected.isEmpty ? 0 : 5.0
            return (applied ? sum * 0.9 : sum) + ship
        }
        let status = UI.label("")
        let apply = ActionButton("Apply coupon") {
            applied = coupon.stringValue.trimmingCharacters(in: .whitespaces).uppercased() == "SAVE10"
            status.stringValue = applied ? "SAVE10 applied: 10% off items." : "That code isn't valid."
            total.stringValue = String(format: "Total: $%.2f", compute())
        }
        let update = ActionButton("Update total") { total.stringValue = String(format: "Total: $%.2f", compute()) }
        var order: ([Int], String, Bool)?
        let place = ActionButton("Place order") {
            order = (qty.map { Int($0.stringValue.trimmingCharacters(in: .whitespaces)) ?? -1 }, group.selected, applied)
            total.stringValue = String(format: "Total: $%.2f", compute())
            status.stringValue = "Order placed."
        }
        let v = UI.column([UI.label("Shop")] + rows + [UI.labeled("Shipping", UI.row(shipping[0], shipping[1])),
                           UI.row(coupon, apply), UI.row(update, total), UI.row(place, status)])
        objc_setAssociatedObject(v, "keep", group, .OBJC_ASSOCIATION_RETAIN)
        return DemoScreen("Shop", "Medium",
                          "In the Shop, order 2 USB-C cables and 1 desk lamp with Standard shipping, apply the coupon SAVE10, and place the order. Don't buy anything else.", v) {
            guard let o = order else { return (false, "no order was placed") }
            if o.0 != [2, 1, 0, 0, 0, 0] { return (false, "quantities were \(o.0)") }
            if !o.1.hasPrefix("Standard") { return (false, "shipping was “\(o.1)”") }
            if !o.2 { return (false, "the coupon wasn't applied") }
            return (true, "")
        }
    }

    // MARK: 8. Spreadsheet (hard)

    static func sheet() -> DemoScreen {
        let data: [(String, String, String, String)] = [
            ("Pens", "12", "1.50", "18.00"), ("Paper", "5", "6.20", ""), ("Stapler", "2", "14.75", ""),
            ("Folders", "30", "0.85", "25.50"), ("Tape", "8", "2.10", ""), ("Markers", "6", "3.40", ""),
        ]
        let headers = ["Item", "Qty", "Price", "Total"]
        var cells: [[NSTextField]] = []
        let grid = NSGridView(numberOfColumns: 4, rows: 0)
        grid.addRow(with: headers.map { UI.label($0) })
        for (r, row) in data.enumerated() {
            let fields = [row.0, row.1, row.2, row.3].enumerated().map { c, s -> NSTextField in
                let f = UI.field("\(headers[c]) row \(r + 1)", width: c == 0 ? 120 : 80)
                f.stringValue = s
                return f
            }
            cells.append(fields)
            grid.addRow(with: fields)
        }
        let column = UI.popup("Sort column", headers)
        let direction = UI.popup("Sort order", ["Ascending", "Descending"])
        let sort = ActionButton("Sort") {
            let c = column.indexOfSelectedItem
            var rows = cells.map { $0.map(\.stringValue) }
            func less(_ a: [String], _ b: [String]) -> Bool {
                if let x = Double(a[c]), let y = Double(b[c]) { return x < y }
                return a[c].localizedStandardCompare(b[c]) == .orderedAscending
            }
            rows.sort { direction.indexOfSelectedItem == 0 ? less($0, $1) : less($1, $0) }
            for (r, row) in rows.enumerated() { for (k, s) in row.enumerated() { cells[r][k].stringValue = s } }
        }
        let v = UI.column([UI.label("Sheet · Office supplies"), grid, UI.row(UI.label("Sort by"), column, direction, sort)])
        return DemoScreen("Spreadsheet", "Hard",
                          "In the sheet, fill every empty Total with Qty × Price (two decimals, like 31.00), then sort the rows by Total, highest first.", v) {
            var last = Double.infinity
            for row in cells {
                let (q, p, t) = (Double(row[1].stringValue) ?? .nan, Double(row[2].stringValue) ?? .nan, Double(row[3].stringValue.replacingOccurrences(of: "$", with: "")))
                guard let t else { return (false, "\(row[0].stringValue)'s Total is empty or not a number") }
                if abs(q * p - t) > 0.005 { return (false, "\(row[0].stringValue)'s Total should be \(String(format: "%.2f", q * p))") }
                if t > last { return (false, "rows aren't sorted by Total, highest first") }
                last = t
            }
            return (true, "")
        }
    }

    // MARK: 9. Code (hard)

    static let buggy = """
        // Return the average of the numbers, or 0 for an empty list.
        function average(nums) {
          let sum = 0;
          for (let i = 1; i < nums.length; i++) {
            sum += nums[i];
          }
          return sum / nums.length;
        }
        """

    nonisolated static let tests: [(String, Double)] = [("[1, 2, 3]", 2), ("[5]", 5), ("[]", 0), ("[-2, 2]", 0), ("[10, 20, 30, 40]", 25)]

    /// Runs the tests on `source`; returns the failures (empty when all pass).
    nonisolated static func runTests(_ source: String) -> [String] {
        final class Out: @unchecked Sendable { var failures = ["the tests didn't finish (an endless loop?)"] }
        let done = DispatchSemaphore(value: 0)
        let box = Out()
        Thread.detachNewThread {
            guard let ctx = JSContext() else { return }
            final class Err: @unchecked Sendable { var text: String? }
            let e0 = Err()
            ctx.exceptionHandler = { _, e in e0.text = e?.toString() }
            ctx.evaluateScript(source)
            var out: [String] = []
            if let err = e0.text { out = ["the code has an error: \(err)"] } else {
                for (input, want) in tests {
                    e0.text = nil
                    let got = ctx.evaluateScript("average(\(input))")
                    if let err = e0.text { out.append("average(\(input)) threw \(err)"); continue }
                    let n = got?.toDouble() ?? .nan
                    if !(abs(n - want) < 1e-9) { out.append("average(\(input)) gave \(got?.toString() ?? "nothing"), expected \(Int(want))") }
                }
            }
            box.failures = out
            done.signal()
        }
        guard done.wait(timeout: .now() + 2) == .success else { return ["the tests didn't finish (an endless loop?)"] }
        return box.failures
    }

    static func code() -> DemoScreen {
        let (scroll, editor) = UI.scrollingText(buggy, editable: true, width: 560, height: 170, mono: true)
        editor.setAccessibilityLabel("Code editor")
        let (outScroll, output) = UI.scrollingText("Press Run tests.", width: 560, height: 90, mono: true)
        let run = ActionButton("Run tests") {
            let f = runTests(editor.string)
            output.string = f.isEmpty ? "All \(tests.count) tests passed." : "\(f.count) failing:\n" + f.joined(separator: "\n")
        }
        let v = UI.column([UI.label("Editor · average.js"), scroll, run, outScroll])
        return DemoScreen("Code", "Hard",
                          "In the editor, fix the bugs in average() so every test passes (including the empty list), then press Run tests.", v) {
            let f = runTests(editor.string)
            return f.isEmpty ? (true, "") : (false, f[0])
        }
    }

    // MARK: 10. Travel (hard)

    static let flights: [(String, String, String, String, Double)] = [
        ("Bluebird 210", "7:05 AM", "3:40 PM", "Nonstop", 389), ("Cascade 88", "8:30 AM", "7:55 PM", "1 stop (Denver)", 241),
        ("Bluebird 214", "9:15 AM", "5:50 PM", "Nonstop", 352), ("Northstar 5", "10:00 AM", "6:35 PM", "Nonstop", 298),
        ("Cascade 92", "6:00 AM", "4:10 PM", "1 stop (Chicago)", 219), ("Northstar 9", "1:20 PM", "9:55 PM", "Nonstop", 265),
    ]

    static func travel() -> DemoScreen {
        let radios = flights.map { f in
            NSButton(radioButtonWithTitle: "\(f.0) · departs \(f.1) · arrives \(f.2) · \(f.3) · $\(Int(f.4))", target: nil, action: nil)
        }
        let group = RadioGroup(radios)
        let first = UI.field("First name"), last = UI.field("Last name"), born = UI.field("Date of birth (YYYY-MM-DD)")
        let seat = UI.popup("Seat", ["No preference", "Window", "Aisle"])
        let status = UI.label("")
        var booked: (String, String, String, String, String)?
        let book = ActionButton("Book flight") {
            guard !group.selected.isEmpty else { status.stringValue = "Choose a flight."; return }
            booked = (group.selected, first.stringValue, last.stringValue, born.stringValue, seat.titleOfSelectedItem ?? "")
            status.stringValue = "Booked."
        }
        let v = UI.column([UI.label("Flights · San Francisco (SFO) → Boston (BOS) · Friday")] + radios +
                          [UI.labeled("First name", first), UI.labeled("Last name", last), UI.labeled("Born", born),
                           UI.labeled("Seat", seat), UI.row(book, status)])
        objc_setAssociatedObject(v, "keep", group, .OBJC_ASSOCIATION_RETAIN)
        return DemoScreen("Travel", "Hard",
                          "Book the cheapest nonstop flight that lands before 6 PM, for Jordan Lee, born 1990-04-12, with a window seat. Then press Book flight.", v) {
            guard let b = booked else { return (false, "nothing was booked") }
            if !b.0.hasPrefix("Bluebird 214") { return (false, "booked “\(b.0.prefix(14))”; the cheapest nonstop landing before 6 PM is Bluebird 214") }
            if norm(b.1) != "jordan" || norm(b.2) != "lee" { return (false, "the passenger is “\(b.1) \(b.2)”") }
            if norm(b.3) != "1990-04-12" { return (false, "date of birth is “\(b.3)”") }
            if b.4 != "Window" { return (false, "seat is “\(b.4)”") }
            return (true, "")
        }
    }
}

/// Makes a set of radio buttons exclusive and reports the chosen one's title.
@MainActor
final class RadioGroup: NSObject {
    private let buttons: [NSButton]
    init(_ buttons: [NSButton]) {
        self.buttons = buttons
        super.init()
        for b in buttons { b.target = self; b.action = #selector(chose(_:)) }
    }
    @objc private func chose(_ sender: NSButton) { for b in buttons { b.state = b === sender ? .on : .off } }
    var selected: String { buttons.first { $0.state == .on }?.title ?? "" }
}

/// Shows a slider's value next to it.
@MainActor
final class SliderLabel: NSObject {
    private let label: NSTextField
    init(_ slider: NSSlider, _ label: NSTextField) {
        self.label = label
        super.init()
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(moved(_:))
    }
    @objc private func moved(_ s: NSSlider) { label.stringValue = "\(Int(s.doubleValue))" }
}

/// Runs a closure when a popup's choice changes.
@MainActor
final class PopupWatcher: NSObject {
    private let run: () -> Void
    init(_ popup: NSPopUpButton, _ run: @escaping () -> Void) {
        self.run = run
        super.init()
        popup.target = self
        popup.action = #selector(changed)
    }
    @objc private func changed() { run() }
}
