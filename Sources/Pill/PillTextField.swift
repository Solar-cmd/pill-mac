import AppKit
import SwiftUI

// MARK: - Text input (NSTextView for the thick caret and Enter / Shift+Enter handling)

final class CaretTextView: NSTextView {
    private let caretWidth: CGFloat = 3
    var onCopyWithoutSelection: (() -> Void)?

    /// Set while the pill borrows keystrokes without being the key window. AppKit draws neither
    /// the insertion point nor the selection in a non-key window, so this view draws both.
    var drawsCaretWithoutFocus = false {
        didSet {
            guard drawsCaretWithoutFocus != oldValue else { return }
            updateOwnCaret()
            needsDisplay = true
        }
    }
    private lazy var ownCaret: NSView = {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 1
        v.isHidden = true
        addSubview(v)
        return v
    }()
    private var caretTimer: Timer?
    private var caretOn = true
    private var caretPending = false
    /// Where the self-drawn caret is (zero while it isn't shown).
    var caretFrame: NSRect { showsOwnCaret && selectedRange().length == 0 ? ownCaret.frame : .zero }

    override func copy(_ sender: Any?) {
        if selectedRange().length == 0, let handler = onCopyWithoutSelection {
            handler()
        } else {
            super.copy(sender)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        restartBlink()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard drawsCaretWithoutFocus else { return }
        needsDisplay = true
        restartBlink()
    }

    // The pill grows and wraps as you type; keep the caret on its glyph. Deferred, because the
    // layout manager resizes this view in the middle of laying out.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        restartBlink()
    }

    // Drawn over the text: AppKit paints its own dim "inactive" selection in a non-key window,
    // which would hide one drawn underneath. White text under a light wash stays white.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawOwnSelection()
    }

    private func drawOwnSelection() {
        guard drawsCaretWithoutFocus, window?.isKeyWindow != true, selectedRange().length > 0,
              let lm = layoutManager, let tc = textContainer else { return }
        let color = (selectedTextAttributes[.backgroundColor] as? NSColor) ?? NSColor.white.withAlphaComponent(0.16)
        color.setFill()
        let origin = textContainerOrigin
        let glyphs = lm.glyphRange(forCharacterRange: selectedRange(), actualCharacterRange: nil)
        lm.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, lineGlyphs, _ in
            let r = NSIntersectionRange(lineGlyphs, glyphs)
            guard r.length > 0 else { return }
            var f = lm.boundingRect(forGlyphRange: r, in: tc)
            f.origin.x += origin.x
            f.origin.y += origin.y
            NSBezierPath(roundedRect: f.insetBy(dx: -1, dy: -1), xRadius: 3, yRadius: 3).fill()
        }
    }

    private var showsOwnCaret: Bool {
        drawsCaretWithoutFocus && window?.isKeyWindow != true && window?.isVisible == true
    }

    private func updateOwnCaret() {
        if showsOwnCaret {
            if caretTimer == nil {
                let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    self.caretOn.toggle()
                    self.ownCaret.isHidden = !self.caretOn || self.selectedRange().length > 0   // blink only, no re-layout
                }
                RunLoop.main.add(t, forMode: .common)
                caretTimer = t
            }
            caretOn = true
        } else {
            caretTimer?.invalidate()
            caretTimer = nil
        }
        placeOwnCaret()
    }

    /// Shows the caret solid and places it once, after a key's text and selection changes land.
    private func restartBlink() {
        guard drawsCaretWithoutFocus, !caretPending else { return }
        caretPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.caretPending = false
            self.caretTimer?.invalidate()
            self.caretTimer = nil
            self.updateOwnCaret()
        }
    }

    private func placeOwnCaret() {
        guard showsOwnCaret, selectedRange().length == 0,
              let lm = layoutManager, let tc = textContainer else {
            ownCaret.isHidden = true
            return
        }
        lm.ensureLayout(for: tc)
        let text = string as NSString
        let loc = min(selectedRange().location, text.length)
        var rect: NSRect
        if text.length == 0 || (loc == text.length && text.hasSuffix("\n")) {
            rect = lm.extraLineFragmentRect
            rect.origin.x = 0
            if rect.height == 0 { rect.size.height = lm.defaultLineHeight(for: font ?? Metrics.inputFont) }
        } else if loc < text.length {
            let g = lm.glyphIndexForCharacter(at: loc)
            rect = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            rect.origin.x = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).minX
        } else {
            let g = lm.glyphIndexForCharacter(at: loc - 1)
            rect = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            rect.origin.x = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).maxX
        }
        let origin = textContainerOrigin
        ownCaret.frame = NSRect(x: rect.minX + origin.x, y: rect.minY + origin.y,
                                width: caretWidth, height: rect.height)
        ownCaret.layer?.backgroundColor = (insertionPointColor ?? .white).cgColor
        ownCaret.isHidden = !caretOn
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
                let shift = KeyRouting.modifiers.contains(.shift)
                    || NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                if shift {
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
                state.escapePressed()
                return true
            }
            // ⌥↩ on an approval: always allow this kind of action here.
            if sel == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), state.prompt != nil {
                return state.answerPrompt(always: true)
            }
            return false
        }
    }
}

/// Inline-markdown parsing of the answer, remembered for the last text (layout asks repeatedly).
