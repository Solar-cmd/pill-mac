import AppKit
import SwiftUI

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
