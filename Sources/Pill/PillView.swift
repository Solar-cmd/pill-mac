import AppKit
import SwiftUI

enum Metrics {
    static let inputFont = NSFont.systemFont(ofSize: 17)
    static let answerFont = NSFont.systemFont(ofSize: 15)
    static let answerLineSpacing: CGFloat = 3
    static let hintFont = NSFont.systemFont(ofSize: 13)
    static let chipFont = NSFont.systemFont(ofSize: 14, weight: .medium)
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let codeHPad: CGFloat = 11, codeVPad: CGFloat = 8, partSpacing: CGFloat = 8

    /// Natural width of an answer (prose and code blocks), before capping.
    static func answerWidth(_ s: String) -> CGFloat {
        AnswerParts.split(s).map { part -> CGFloat in
            switch part {
            case .text(let t): width(t, font: answerFont) + 4
            case .code(let c): width(c, font: codeFont) + codeHPad * 2 + 4
            }
        }.max() ?? 0
    }

    /// Height of an answer wrapped to `w`.
    static func answerHeight(_ s: String, width w: CGFloat) -> CGFloat {
        let parts = AnswerParts.split(s)
        let sum = parts.reduce(CGFloat(0)) { acc, part in
            switch part {
            case .text(let t): acc + height(t, font: answerFont, width: w, lineSpacing: answerLineSpacing)
            case .code(let c): acc + height(c, font: codeFont, width: w - codeHPad * 2) + codeVPad * 2
            }
        }
        return sum + partSpacing * CGFloat(max(parts.count - 1, 0))
    }
    static let chipGap: CGFloat = 7
    /// Space the tag takes in front of the text, including the gap.
    static func chipWidth(_ name: String?) -> CGFloat {
        guard let name else { return 0 }
        return width("/" + name, font: chipFont) + 16 + chipGap
    }

    static let hPad: CGFloat = 22
    static let vPad: CGFloat = 16
    static let cornerRadius: CGFloat = 27

    static let minInner: CGFloat = 96
    static let maxInner: CGFloat = 360
    static let maxInputHeight: CGFloat = 190
    static let maxAnswerHeight: CGFloat = 360

    /// Transparent room around the pill inside the fixed window (for the shadow).
    static let margin: CGFloat = 34
    static var canvasSize: CGSize {
        CGSize(width: maxInner + hPad * 2 + margin * 2, height: 760)
    }

    static var lineHeight: CGFloat { NSLayoutManager().defaultLineHeight(for: inputFont) }
    static var emptySize: CGSize {
        CGSize(width: minInner + hPad * 2, height: ceil(lineHeight) + vPad * 2)
    }

    // Layout runs several times per streamed update; cache measurements (bounded).
    private static var widthCache: [String: CGFloat] = [:]
    private static var heightCache: [String: CGFloat] = [:]

    private static func cached(_ cache: inout [String: CGFloat], _ key: String, _ make: () -> CGFloat) -> CGFloat {
        if let v = cache[key] { return v }
        if cache.count > 256 { cache.removeAll(keepingCapacity: true) }
        let v = make()
        cache[key] = v
        return v
    }

    /// Widest line when laid out without wrapping.
    static func width(_ s: String, font: NSFont) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        return cached(&widthCache, "\(font.pointSize)|\(s)") { measureWidth(s, font: font) }
    }

    static func height(_ s: String, font: NSFont, width: CGFloat, lineSpacing: CGFloat = 0) -> CGFloat {
        cached(&heightCache, "\(font.pointSize)|\(width)|\(lineSpacing)|\(s)") {
            measureHeight(s, font: font, width: width, lineSpacing: lineSpacing)
        }
    }

    private static func measureWidth(_ s: String, font: NSFont) -> CGFloat {
        let r = (s as NSString).boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: [.font: font])
        return ceil(r.width)
    }

    /// Height when wrapped to `width`, measured the same way NSTextView lays it out.
    private static func measureHeight(_ s: String, font: NSFont, width: CGFloat, lineSpacing: CGFloat) -> CGFloat {
        let lm = NSLayoutManager()
        guard !s.isEmpty else { return ceil(lm.defaultLineHeight(for: font)) }
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        let storage = NSTextStorage(string: s, attributes: [.font: font, .paragraphStyle: para])
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        lm.addTextContainer(container)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: container)
        var h = lm.usedRect(for: container).height
        if s.hasSuffix("\n") { h += lm.defaultLineHeight(for: font) }
        return ceil(h)
    }
}

struct PillView: View {
    @ObservedObject var state: AppState
    @Namespace private var hintNS
    @State private var answerScroll = ScrollPosition(edge: .top)
    @State private var scrollY: CGFloat = 0
    @State private var maxScroll: CGFloat = 0
    var onSize: (CGSize) -> Void

    private var answerText: String {
        (state.error ?? state.answer).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hintLines: [String] { state.commandHints.map { "\($0.usage)   \($0.help)" } }
    private var chipW: CGFloat { Metrics.chipWidth(state.chip) }

    private var innerWidth: CGFloat {
        let iw = chipW + Metrics.width(state.input, font: Metrics.inputFont) + 12   // room for the caret
        let aw = answerText.isEmpty ? 0 : Metrics.answerWidth(answerText)
        let hw = hintLines.map { Metrics.width($0, font: Metrics.hintFont) + 8 }.max() ?? 0
        return min(max(iw, aw, hw, Metrics.minInner), Metrics.maxInner)
    }

    private func layoutKey(_ w: CGFloat, _ inputH: CGFloat) -> String {
        "\(w)|\(inputH)|\(state.chip ?? "")|\(state.hintStart)|\(answerText.count)|\(state.isLoading)|\(state.commandHints.map(\.name))|\(state.footnote ?? "")|\(state.isComposingReply)|\(state.defaultableCommand != nil)"
    }

    private var cornerAnchor: UnitPoint {
        switch (state.flipX, state.flipY) {
        case (false, false): .topLeading
        case (true, false): .topTrailing
        case (false, true): .bottomLeading
        case (true, true): .bottomTrailing
        }
    }

    var body: some View {
        let w = innerWidth
        let inputH = min(Metrics.height(state.input, font: Metrics.inputFont, width: w - chipW), Metrics.maxInputHeight)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 0) {
                if let chip = state.chip {
                    CommandChip(name: chip)
                        .padding(.trailing, Metrics.chipGap)
                        .transition(.scale(scale: 0.8, anchor: .leading).combined(with: .opacity))
                }
                PillTextField(state: state)
                    .frame(width: w - chipW, height: inputH)
                    // The text box takes its new size at once; only the pill outline springs.
                    // Animating it made the last word wrap to a second line for a moment.
                    .transaction { $0.animation = nil }
            }

            if !hintLines.isEmpty {
                let selected = state.selectedHint?.name
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(state.shownHints, id: \.name) { c in
                        let isSel = c.name == selected
                        let isLastShown = c.name == state.shownHints.last?.name
                            && state.commandHints.count > state.shownHints.endIndex
                        HStack(spacing: 10) {
                            Text(c.usage).foregroundStyle(Color.white.opacity(isSel ? 1 : 0.75))
                            Text(c.help).foregroundStyle(Color.white.opacity(isSel ? 0.6 : 0.4))
                            Spacer(minLength: isLastShown ? 28 : 0)   // room for the "+N" count
                        }
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background {
                            if isSel {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.white.opacity(0.12))
                                    .matchedGeometryEffect(id: "hintSelection", in: hintNS)
                            }
                        }
                    }
                }
                .animation(.spring(response: 0.26, dampingFraction: 0.86), value: selected)
                .overlay(alignment: .bottomTrailing) {
                    let more = state.commandHints.count - state.shownHints.endIndex
                    if more > 0 {
                        Text("+\(more)").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.35))
                            .padding(.trailing, 8).padding(.bottom, 4)
                    }
                }
                .frame(width: w + 16, alignment: .leading)
                .padding(.horizontal, -8)
                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
            }

            if state.defaultableCommand != nil && !state.isLoading {
                Text(state.chip == nil ? "↩ this chat   ⇥ one message   ⇧↩ default"
                                       : "type a message, or ↩ this chat   ⇧↩ default")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .frame(width: w, alignment: .leading)
                    .transition(.opacity)
            }

            if state.isLoading && state.answer.isEmpty {
                ThinkingDots()
                    .frame(width: w, height: 16, alignment: .leading)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
            }

            if !answerText.isEmpty {
                let ah = Metrics.answerHeight(answerText, width: w)
                if ah > Metrics.maxAnswerHeight {
                    ScrollView(.vertical, showsIndicators: false) { answerLabel }
                        .scrollPosition($answerScroll)
                        .onScrollGeometryChange(for: CGFloat.self,
                                                of: { max(0, $0.contentSize.height - $0.containerSize.height) }) { _, v in
                            maxScroll = v
                            state.answerMaxScroll = v
                        }
                        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, v in scrollY = v }
                        .mask(scrollFade)
                        .frame(width: w, height: Metrics.maxAnswerHeight)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
                } else {
                    answerLabel.frame(width: w, alignment: .leading)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
                }
            }

            let canScroll = !answerText.isEmpty && maxScroll > 1 && state.answerMaxScroll > 1
            let hasCode = !state.isLoading && !AnswerParts.code(in: answerText).isEmpty
                && state.footnote?.hasPrefix("Copied") != true
            let note = [state.footnote, hasCode ? "⌘C copies code" : nil, canScroll ? "↑↓ to scroll" : nil]
                .compactMap { $0 }.joined(separator: " · ")
            if !note.isEmpty, !answerText.isEmpty {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .frame(width: w, alignment: .leading)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Metrics.hPad)
        .padding(.vertical, Metrics.vPad)
        .background(PillBackground(glow: state.isLoading))
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { onSize($0) })
        // Open / close: grow out of the cursor corner, slightly blurred.
        .scaleEffect(state.isShown ? 1 : 0.86, anchor: cornerAnchor)
        .opacity(state.isShown ? 1 : 0)
        .blur(radius: state.isShown ? 0 : 5)
        // The window never resizes; only the pill springs between sizes.
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: layoutKey(w, inputH))
        .padding(Metrics.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: state.answerScrollY) { _, y in
            withAnimation(.smooth(duration: 0.22)) { answerScroll.scrollTo(y: y) }
        }
    }

    /// Fades the top / bottom edge of a scrollable answer when there's more that way.
    private var scrollFade: some View {
        let moreAbove = scrollY > 1, moreBelow = scrollY < maxScroll - 1
        return LinearGradient(stops: [
            .init(color: moreAbove ? .clear : .black, location: 0),
            .init(color: .black, location: 0.12),
            .init(color: .black, location: 0.82),
            .init(color: moreBelow ? .clear : .black, location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    private var answerLabel: some View {
        let opacity = state.error != nil ? 0.6 : state.isComposingReply ? 0.45 : 0.92
        return VStack(alignment: .leading, spacing: Metrics.partSpacing) {
            ForEach(Array(AnswerParts.split(answerText).enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let t):
                    Text(MarkdownCache.render(t))
                        .font(.system(size: 15))
                        .lineSpacing(Metrics.answerLineSpacing)
                        .foregroundStyle(Color.white.opacity(opacity))
                        .contentTransition(.identity)      // streamed words appear without crossfading
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code(let c):
                    Text(c)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Color(red: 1.0, green: 0.93, blue: 0.86).opacity(opacity))
                        .contentTransition(.identity)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Metrics.codeHPad)
                        .padding(.vertical, Metrics.codeVPad)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black.opacity(0.28)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Command tag

struct CommandChip: View {
    let name: String
    var body: some View {
        Text("/" + name)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color(red: 1.0, green: 0.84, blue: 0.70))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.13)))
            .fixedSize()
            .offset(y: -0.5)
    }
}

// MARK: - Background

struct PillBackground: View {
    var glow = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
        ZStack {
            VisualEffect()
            Color(red: 0.20, green: 0.18, blue: 0.16).opacity(0.45)   // warm dark tint
        }
        .clipShape(shape)
        .shadow(color: .black.opacity(0.35), radius: 16, x: 0, y: 8)
        .overlay(
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.07)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1)
        )
        .overlay {
            if glow {
                // A soft highlight that travels around the edge while Claude is thinking.
                TimelineView(.animation) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate
                    let angle = (t.truncatingRemainder(dividingBy: 2.2) / 2.2) * 360
                    shape.strokeBorder(
                        AngularGradient(
                            colors: [.clear, .clear,
                                     Color(red: 1.0, green: 0.82, blue: 0.66).opacity(0.55),
                                     .white.opacity(0.75), .clear],
                            center: .center,
                            angle: .degrees(angle)),
                        lineWidth: 1.5)
                }
                .transition(.opacity.animation(.easeInOut(duration: 0.3)))
            }
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

// MARK: - Thinking indicator

struct ThinkingDots: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    let wave = (sin(t * 5 - Double(i) * 0.8) + 1) / 2      // 0...1
                    Circle()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                        .opacity(0.25 + 0.6 * wave)
                        .offset(y: -2.5 * wave)
                }
            }
        }
    }
}

// MARK: - Text input (NSTextView for the thick caret and Enter / Shift+Enter handling)

final class CaretTextView: NSTextView {
    private let caretWidth: CGFloat = 3
    var onCopyWithoutSelection: (() -> Void)?

    override func copy(_ sender: Any?) {
        if selectedRange().length == 0, let handler = onCopyWithoutSelection {
            handler()
        } else {
            super.copy(sender)
        }
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var r = rect
        r.size.width = caretWidth
        super.drawInsertionPoint(in: r, color: color, turnedOn: flag)
    }

    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        var r = rect
        r.size.width += caretWidth - 1
        super.setNeedsDisplay(r, avoidAdditionalLayout: flag)
    }
}

struct PillTextField: NSViewRepresentable {
    @ObservedObject var state: AppState

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false

        let tv = CaretTextView(frame: .zero)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = Metrics.inputFont
        tv.textColor = .white
        tv.insertionPointColor = .white
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.delegate = context.coordinator
        tv.selectedTextAttributes = [.backgroundColor: NSColor.white.withAlphaComponent(0.16),
                                     .foregroundColor: NSColor.white]
        tv.onCopyWithoutSelection = { [weak state] in state?.copyAnswer() }

        scroll.documentView = tv
        state.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != state.input {
            tv.string = state.input
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        }
        // Re-colouring restyles and redraws all the text, so only do it when the colour changes.
        let color = state.showingAnsweredMessage ? NSColor.white.withAlphaComponent(0.55) : NSColor.white
        if tv.textColor != color {
            tv.textColor = color
            Self.colorSets += 1
        }
    }
    static var colorSets = 0

    final class Coordinator: NSObject, NSTextViewDelegate {
        let state: AppState
        init(state: AppState) { self.state = state }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            state.inputEdited(tv.string)
        }

        func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
            if sel == #selector(NSResponder.insertNewline(_:)) {
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    if !state.saveAsDefault() { tv.insertNewlineIgnoringFieldEditor(nil) }
                } else {
                    state.submitOrComplete()
                }
                return true
            }
            // ↑/↓ pick a slash command; otherwise they scroll a tall answer (single-line input only,
            // so multi-line typing keeps normal caret movement). Page Up/Down always scroll.
            let singleLine = !tv.string.contains("\n")
            if sel == #selector(NSResponder.moveUp(_:)) {
                return state.moveHint(-1) || (singleLine && state.scrollAnswer(by: -60))
            }
            if sel == #selector(NSResponder.moveDown(_:)) {
                return state.moveHint(1) || (singleLine && state.scrollAnswer(by: 60))
            }
            if sel == #selector(NSResponder.pageUp(_:)) || sel == #selector(NSResponder.scrollPageUp(_:)) {
                return state.scrollAnswer(by: -220)
            }
            if sel == #selector(NSResponder.pageDown(_:)) || sel == #selector(NSResponder.scrollPageDown(_:)) {
                return state.scrollAnswer(by: 220)
            }
            if sel == #selector(NSResponder.deleteBackward(_:)), tv.selectedRange() == NSRange(location: 0, length: 0) {
                return state.removeChip()
            }
            if sel == #selector(NSResponder.insertTab(_:)) {
                _ = state.completeHint()
                return true                     // never insert a tab character
            }
            if sel == #selector(NSResponder.cancelOperation(_:)) {
                state.onEscape?()
                return true
            }
            return false
        }
    }
}

/// Inline-markdown parsing of the answer, remembered for the last text (layout asks repeatedly).
enum MarkdownCache {
    private static var cache: [String: AttributedString] = [:]

    static func render(_ text: String) -> AttributedString {
        if let v = cache[text] { return v }
        if cache.count > 32 { cache.removeAll(keepingCapacity: true) }
        let v = (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        cache[text] = v
        return v
    }
}
