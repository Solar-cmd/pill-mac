import AppKit
import Carbon
import CoreImage
import ScreenCaptureKit
import Combine
import SwiftUI

// Self-tests: run the real app headlessly (it never takes your keyboard), save PNG snapshots of
// the pill as drawn by the app itself, and print SELFTEST lines. Used during development.
extension AppDelegate {
    // MARK: Self-test (no screen-recording permission needed)
    // Pill.app/Contents/MacOS/Pill --selftest <out-dir> "<question>" [--local]
    // Saves PNGs of the pill (drawn by the app itself) and prints frames + the answer.

    func runSelfTest(_ args: [String]) {
        let dir = URL(fileURLWithPath: args.first ?? NSTemporaryDirectory())
        let question = args.count > 1 ? args[1] : "Why is the sky blue?"
        let forceLocal = args.contains("--local")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        followCursor = false
        panel.allowsKey = false
        present(focus: false)
        if args.contains("--edge") {
            runEdgeTests(dir)
            return
        }
        if args.contains("--capturetest") {
            Task { @MainActor in await self.runCaptureTest() }
            return
        }
        if args.contains("--keystest") {
            runKeysTest(dir)
            return
        }
        if args.contains("--typing") {
            // Types a sentence key by key (like a person) and samples the text view's line count
            // at 240 Hz: a single-line sentence briefly showing 2 lines is the wrap flicker.
            panel.allowsKey = true
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(state.textView)
            let sentence = Array("what is the population of the largest city in japan")
            var i = 0, samples = 0, wrapped = 0, maxLines = 0
            let sampler = Timer(timeInterval: 1.0 / 240, repeats: true) { _ in
                guard let tv = self.state.textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
                lm.ensureLayout(for: tc)
                var lines = 0
                lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(for: tc)) { _, _, _, _, _ in lines += 1 }
                samples += 1
                maxLines = max(maxLines, lines)
                let fits = Metrics.width(tv.string, font: Metrics.inputFont) + 12 <= Metrics.maxInner - Metrics.chipWidth(self.state.chip)
                if lines > 1 && fits { wrapped += 1 }
            }
            RunLoop.main.add(sampler, forMode: .common)
            Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { t in
                guard i < sentence.count else {
                    t.invalidate()
                    self.after(0.6) {
                        sampler.invalidate()
                        print("SELFTEST typing samples=\(samples) wrapped-samples=\(wrapped) maxLines=\(maxLines) colorSets=\(PillTextField.colorSets)")
                        exit(0)
                    }
                    return
                }
                self.state.textView?.insertText(String(sentence[i]), replacementRange: NSRange(location: NSNotFound, length: 0))
                i += 1
            }
            return
        }
        if args.contains("--selection") {
            after(1.0) {
                print("SELFTEST ax-allowed=\(Selection.isAllowed) frontmost=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")")
                print("SELFTEST selection=\(self.state.selectionAtOpen ?? "-")")
                print("SELFTEST selection-now=\(Selection.read() ?? "-")")
                exit(0)
            }
            return
        }
        if args.contains("--commands") {
            // These commands change real settings; put them back exactly as they were (absent stays absent).
            let savedSettings = SavedSettings(["model", "backend", "hideFromCapture", "handsFree"])
            after(0.4) {
                self.state.inputEdited("/")
                self.after(0.5) {
                    self.snapshot("c1-list", dir)
                    print("SELFTEST shown=\(self.state.shownHints.map(\.name)) total=\(self.state.commandHints.count)")
                    for _ in 0..<(ProcessInfo.processInfo.environment["PILL_HINT_STEPS"].flatMap(Int.init) ?? 8) { _ = self.state.moveHint(1) }
                    self.after(0.5) {
                        self.snapshot("c2-scrolled", dir)
                        print("SELFTEST selected=\(self.state.selectedHint?.name ?? "-") shown=\(self.state.shownHints.map(\.name))")
                        self.state.inputEdited("/scr")
                        _ = self.state.completeHint()
                        self.state.inputEdited("what app is this")
                        self.after(0.5) {
                            self.snapshot("c3-chip", dir)
                            print("SELFTEST chip=\(self.state.chip ?? "-") input=\(self.state.input)")
                            self.state.reset()
                            self.state.inputEdited("/long why")
                            print("SELFTEST typed-chip=\(self.state.chip ?? "-") input=\(self.state.input)")
                            _ = self.state.removeChip()
                            print("SELFTEST after-backspace chip=\(self.state.chip ?? "-")")
                            self.state.input = ""
                            self.state.inputEdited("/hide ")
                            self.state.submit()
                            print("SELFTEST hide-toggle=\(Settings.hideFromCapture) msg=\(self.state.answer)")
                            self.state.inputEdited("/hide ")
                            self.state.submit()
                            print("SELFTEST hide-toggle=\(Settings.hideFromCapture)")
                            // Tab tag = one message; Enter = this conversation; saved default untouched.
                            let saved = Settings.model
                            self.state.inputEdited("/opus ")
                            self.state.inputEdited("say hi")
                            self.state.submit()
                            print("SELFTEST oneoff footnote=\(self.state.footnote ?? "-") convo-model=\(self.state.model) saved=\(Settings.model)")
                            self.state.reset()
                            self.state.inputEdited("/haiku")
                            self.state.submitOrComplete()
                            print("SELFTEST enter convo-model=\(self.state.model) saved=\(Settings.model) msg=\(self.state.answer)")
                            self.state.reset()
                            print("SELFTEST after-close convo-model=\(self.state.model) saved-unchanged=\(Settings.model == saved)")
                            self.state.inputEdited("/son")
                            print("SELFTEST defaultable=\(self.state.defaultableCommand ?? "-")")
                            _ = self.state.saveAsDefault()
                            print("SELFTEST shift-enter saved=\(Settings.model) msg=\(self.state.answer) input='\(self.state.input)'")
                            // /hands-free on|off keeps its argument through Enter.
                            Settings.handsFree = false
                            self.state.reset()
                            self.state.input = "/hands-free off"
                            self.state.submitOrComplete()
                            let offWhileOff = Settings.handsFree
                            self.state.reset()
                            self.state.input = "/hands-free on"
                            self.state.submitOrComplete()
                            let on = Settings.handsFree
                            self.state.reset()
                            self.state.input = "/hands-free maybe"
                            self.state.submitOrComplete()
                            let unknownKept = Settings.handsFree
                            print("SELFTEST handsfree off-while-off=\(offWhileOff) on=\(on) unknown-arg-kept=\(unknownKept) msg=\(self.state.answer)")
                            savedSettings.restore()
                            print("SELFTEST settings-restored=\(savedSettings.isRestored)")
                            // No `claude` left running: the one-off question and any warm process.
                            self.state.claude.cancel()
                            self.state.claude.discardWarm()
                            exit(0)
                        }
                    }
                }
            }
            return
        }
        after(0.4) {
            self.snapshot("1-empty", dir)
            self.state.textView?.string = question
            self.state.inputEdited(question)
            let typingDelay = ProcessInfo.processInfo.environment["PILL_TYPING_DELAY"].flatMap(Double.init) ?? 0.4
            self.after(typingDelay) {
                self.snapshot("2-typed", dir)
                let started = Date()
                self.state.submit(forceLocal: forceLocal)
                var ttft: AnyCancellable?
                ttft = self.state.$answer.filter { !$0.isEmpty }.first().sink { _ in
                    print("SELFTEST first-word=\(String(format: "%.2f", Date().timeIntervalSince(started)))s")
                    _ = ttft
                }
                self.after(0.3) { self.snapshot("3-thinking", dir) }
                self.selfTestWatch = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
                    .filter { _ in !self.state.isLoading && self.state.hasAnswer }.first().sink { _ in
                    self.after(0.7) {
                        self.snapshot("4-answer", dir)
                        if args.contains("--scroll") {
                            print("SELFTEST maxScroll=\(Int(self.state.answerMaxScroll)) scrolled=\(self.state.scrollAnswer(by: 220))")
                            self.after(0.6) {
                                self.snapshot("4b-scrolled", dir)
                                print("SELFTEST footnote=\(self.state.footnote ?? "-") words=\(self.state.answer.split(separator: " ").count)")
                                exit(0)
                            }
                            return
                        }
                        if let i = args.firstIndex(of: "--then"), i + 1 < args.count {
                            print("SELFTEST first=\(self.state.answer)")
                            let follow = args[i + 1]
                            self.state.textView?.string = follow
                            self.state.inputEdited(follow)
                            self.after(0.5) {
                                self.snapshot("5-replying", dir)
                                self.state.submit(forceLocal: forceLocal)
                                self.selfTestWatch = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
                                    .filter { _ in !self.state.isLoading && self.state.hasAnswer }.first().sink { _ in
                                        self.after(0.7) {
                                            self.snapshot("6-followup", dir)
                                            print("SELFTEST history=\(self.state.history.count)")
                                            print("SELFTEST followup=\(self.state.error ?? self.state.answer)")
                                            self.state.claude.discardWarm()
                                            self.state.local.shutdown()
                                            exit(0)
                                        }
                                    }
                            }
                            return
                        }
                        print("SELFTEST seconds=\(String(format: "%.1f", Date().timeIntervalSince(started)))")
                        print("SELFTEST footnote=\(self.state.footnote ?? "-")")
                        print("SELFTEST error=\(self.state.error ?? "-")")
                        print("SELFTEST answer=\(self.state.answer)")
                        print("SELFTEST question-color=\(self.state.textView?.textColor?.alphaComponent ?? -1) dimmed-state=\(self.state.showingAnsweredMessage) sel=\(self.state.textView?.selectedRange().length ?? -1)")
                        self.state.claude.discardWarm()
                        self.state.local.shutdown()
                        exit(0)
                    }
                }
            }
        }
    }

    func snapshot(_ name: String, _ dir: URL) {
        guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        print("SELFTEST \(name) frame=\(Int(panel.frame.width))x\(Int(panel.frame.height)) key=\(panel.isKeyWindow)")
    }

    /// Edge cases and stress: retry after an error, offline images, a huge paste, a very long
    /// streamed answer, and concurrent offline-model warm-ups.
    func runEdgeTests(_ dir: URL) {
        func ms(_ block: () -> Void) -> String {
            let t = Date(); block(); return String(format: "%.1fms", Date().timeIntervalSince(t) * 1000)
        }
        after(0.4) {
            let s = self.state
            // 1. Enter on a failed message retries it.
            s.inputEdited("what is 1+1")
            s.lastSubmitted = s.input
            s.error = "Claude didn't answer."
            s.submit()
            print("SELFTEST retry-after-error loading=\(s.isLoading)")
            s.reset()

            // 2. Images while offline give a clear message.
            s.isOnline = false
            s.inputEdited("/screen what is this")
            s.submit()
            print("SELFTEST offline-screen error=\(s.error ?? "-") loading=\(s.isLoading)")
            s.reset()
            s.isOnline = true

            // 3. A 20,000-character paste: time to lay out the pill.
            let big = String(repeating: "lorem ipsum dolor sit amet ", count: 740)
            s.textView?.string = big
            print("SELFTEST paste-20k first-layout=\(ms { s.inputEdited(big); self.host.layoutSubtreeIfNeeded() }) " +
                  "next-key=\(ms { s.textView?.string = big + "x"; s.inputEdited(big + "x"); self.host.layoutSubtreeIfNeeded() })")
            self.snapshot("e1-paste", dir)
            s.reset()

            // 4. A ~2,500-word answer streamed in small pieces: worst update cost.
            s.lastSubmitted = "q"; s.input = "q"; s.isLoading = true
            var worst = 0.0, total = 0.0
            let words = (0..<2500).map { i in i % 120 == 119 ? "end.\n\n" : "word\(i) " }
            for chunk in stride(from: 0, to: words.count, by: 25) {
                s.answer += words[chunk..<min(chunk + 25, words.count)].joined()
                let t = Date(); self.host.layoutSubtreeIfNeeded(); let d = Date().timeIntervalSince(t)
                worst = max(worst, d); total += d
            }
            s.isLoading = false
            print("SELFTEST long-answer updates=100 worst=\(String(format: "%.1f", worst * 1000))ms avg=\(String(format: "%.1f", total * 10))ms")
            self.after(0.5) {
                self.snapshot("e2-long-answer", dir)
                s.reset()
                // 5. Two warm-ups and a question at once must start only one model server.
                guard LocalRunner.isInstalled else { print("SELFTEST local-dedupe skipped"); exit(0) }
                s.local.warmUp(); s.local.warmUp()
                s.local.run(prompt: "Say OK.", onDelta: { _ in }, onFinish: { err in
                    let p = Process(); let out = Pipe()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
                    p.arguments = ["-f", "llama-server -m"]; p.standardOutput = out
                    try? p.run(); p.waitUntilExit()
                    let n = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                        .split(separator: "\n").count ?? -1
                    print("SELFTEST local-dedupe servers=\(n) error=\(err ?? "-")")
                    s.local.shutdown()
                    exit(0)
                })
            }
        }
    }

    /// Keys routed the way the event tap routes them, while the panel is visible but not key.
    func runKeysTest(_ dir: URL) {
        after(0.6) {
            self.pillHasKeys = true
            self.state.keysWithoutFocus = true
            self.caretView?.drawsCaretWithoutFocus = true
            for ch in "hi there" { self.typeKey(String(ch), code: ch == " " ? 49 : 0) }
            self.after(0.2) {
                self.typeKey("\u{7f}", code: 51)                                    // Delete
                let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
                self.typeKey(left, code: 123, flags: [.function, .numericPad])       // as macOS sends ←
                self.typeKey("X", code: 7, flags: .shift)
                self.after(0.3) {
                    let text = self.state.textView?.string ?? "-"
                    let caret = self.caretView?.caretFrame ?? .zero
                    self.snapshot("k1-caret", dir)
                    print("SELFTEST keystest text=[\(text)] input=[\(self.state.input)] key=\(self.panel.isKeyWindow) caret=\(Int(caret.width))x\(Int(caret.height))")
                    let passF5 = !self.typeKey("", code: 96, flags: .function)
                    let passCmdW = !self.typeKey("w", code: 13, flags: .command)
                    let passCtrl = !self.typeKey("a", code: 0, flags: .control)
                    print("SELFTEST keystest passthrough f5=\(passF5) cmdW=\(passCmdW) ctrlA=\(passCtrl)")
                    self.typeKey("a", code: 0, flags: .command)
                    print("SELFTEST keystest selectall=\(self.state.textView?.selectedRange().length ?? -1)")
                    self.after(0.2) {
                        self.snapshot("k2-selection", dir)
                        // Secure input is detected (enabled here by this process itself), and the
                        // notice shows over an answer as a footnote without touching the answer.
                        EnableSecureEventInput()
                        let detected = IsSecureEventInputEnabled()
                        DisableSecureEventInput()
                        self.state.answer = "4"
                        self.state.notice(Self.secureInputNote)
                        print("SELFTEST keystest secure-input detected=\(detected) answer=\(self.state.answer) footnote-set=\(self.state.footnote == Self.secureInputNote)")
                        self.state.answer = ""
                        self.typeKey(String(UnicodeScalar(27)), code: 53)              // Esc
                        self.after(0.4) {
                            print("SELFTEST keystest esc shown=\(self.state.isShown) visible=\(self.panel.isVisible) keys=\(self.pillHasKeys)")
                            // What still runs while hidden (see DoubleShiftDetector for its modes).
                            print("SELFTEST keystest hidden mouseMonitor=\(self.mouseMonitor != nil) clickMonitor=\(self.clickMonitor != nil) doubleShift=\(self.doubleShift.mode)")
                            exit(0)
                        }
                    }
                }
            }
        }
    }

    @discardableResult
    func typeKey(_ characters: String, code: CGKeyCode, flags: NSEvent.ModifierFlags = []) -> Bool {
        guard let e = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters.lowercased(),
            isARepeat: false, keyCode: code
        ) else { return false }
        return handleKey(e)
    }

    /// Whether a screen recorder sees the pill as /hide is toggled: a recording stream of the
    /// whole display runs throughout (like QuickTime or a meeting app), and the pill's area is
    /// compared with the pill shown and hidden. Needs Screen Recording, so launch with
    /// `open -n Pill.app --stdout … --args …`.
    @MainActor
    func runCaptureTest() async {
        state.answer = "Capture test: this pill should show up in recordings unless /hide is on."
        try? await Task.sleep(for: .seconds(0.8))
        guard ScreenGrab.hasPermission else { print("SELFTEST capture no-permission"); exit(1) }
        panel.apply(hideFromCapture: true, aboveEverything: true)
        let probe = StreamProbe()
        guard let screen = panel.screen ?? NSScreen.main, await probe.start(screen: screen) else {
            print("SELFTEST capture stream-failed"); exit(1)
        }
        try? await Task.sleep(for: .seconds(1.5))
        for hide in [true, false, true, false] {
            panel.apply(hideFromCapture: hide, aboveEverything: true)
            try? await Task.sleep(for: .seconds(0.6))
            let shown = probe.latest
            panel.orderOut(nil)
            try? await Task.sleep(for: .seconds(0.6))
            let hidden = probe.latest
            panel.orderFrontRegardless()
            let diff = pillDifference(shown.map { ($0, screen.frame) }, hidden.map { ($0, screen.frame) })
            print("SELFTEST capture stream hide=\(hide) visible-in-recording=\(diff > 8) diff=\(String(format: "%.1f", diff))")
        }
        await probe.stop()
        exit(0)
    }

    /// Mean per-channel difference (0–255) over the pill's area between two captures.
    private func pillDifference(_ a: (image: CGImage, screen: NSRect)?, _ b: (image: CGImage, screen: NSRect)?) -> Double {
        guard let a, let b, let pa = Self.rgba(a.image), let pb = Self.rgba(b.image) else { return -1 }
        let w = a.image.width, h = a.image.height
        let sx = Double(w) / a.screen.width, sy = Double(h) / a.screen.height
        let x0 = Int((pillTopLeft.x - a.screen.minX) * sx), y0 = Int((a.screen.maxY - pillTopLeft.y) * sy)
        let x1 = min(w, x0 + Int(pillSize.width * sx)), y1 = min(h, y0 + Int(pillSize.height * sy))
        var total = 0.0, n = 0.0
        for y in max(0, y0)..<max(max(0, y0), y1) {
            for x in max(0, x0)..<max(max(0, x0), x1) {
                let i = (y * w + x) * 4
                total += Double(abs(Int(pa[i]) - Int(pb[i])) + abs(Int(pa[i + 1]) - Int(pb[i + 1])) + abs(Int(pa[i + 2]) - Int(pb[i + 2]))) / 3
                n += 1
            }
        }
        return n > 0 ? total / n : -1
    }

    /// An image's pixels as RGBA bytes, top-left origin.
    static func rgba(_ image: CGImage) -> [UInt8]? {
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let ctx = CGContext(data: &px, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return px
    }
}

/// A running display recording that keeps its latest frame.
final class StreamProbe: NSObject, SCStreamOutput {
    private var stream: SCStream?
    private let ci = CIContext()
    private let lock = NSLock()
    private var frame: CGImage?
    var latest: CGImage? { lock.lock(); defer { lock.unlock() }; return frame }

    func start(screen: NSScreen) async -> Bool {
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == id }) else { return false }
        let config = SCStreamConfiguration()
        config.width = display.width
        config.height = display.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        config.showsCursor = false
        let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: nil)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: .global())
            try await s.startCapture()
        } catch { return false }
        stream = s
        try? await Task.sleep(for: .seconds(0.5))
        return true
    }

    func stop() async { try? await stream?.stopCapture() }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let px = buffer.imageBuffer,
              let img = ci.createCGImage(CIImage(cvPixelBuffer: px), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(px), height: CVPixelBufferGetHeight(px)))
        else { return }
        lock.lock(); frame = img; lock.unlock()
    }
}

/// Saved values of a few settings keys, as stored (not launch arguments), to put back after a self-test.
struct SavedSettings {
    let values: [String: Any?]
    private static var stored: [String: Any] {
        UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
    }

    init(_ keys: [String]) {
        let stored = Self.stored
        values = Dictionary(uniqueKeysWithValues: keys.map { ($0, stored[$0]) })
    }

    func restore() {
        for (key, value) in values {
            if let value { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    var isRestored: Bool {
        let stored = Self.stored
        return values.allSatisfy { key, value in
            switch (value, stored[key]) {
            case (nil, nil): true
            case let (a?, b?): (a as? NSObject)?.isEqual(b) == true
            default: false
            }
        }
    }
}
