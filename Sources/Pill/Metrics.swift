import AppKit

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
            case .text(let t): width(t, font: answerFont, cached: false) + 4
            case .code(let c): width(c, font: codeFont, cached: false) + codeHPad * 2 + 4
            }
        }.max() ?? 0
    }

    /// Height of an answer wrapped to `w`.
    /// Text this long always runs past `maxAnswerHeight` / `maxInputHeight` (a line holds at most
    /// ~55 characters, and both caps are under 18 lines), so it needs no measuring.
    static let surelyTallChars = 1_200

    static func answerHeight(_ s: String, width w: CGFloat) -> CGFloat {
        if s.count > surelyTallChars { return .greatestFiniteMagnitude }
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
    /// `cached: false` for one-off text (an answer is measured once, when it changes).
    static func width(_ s: String, font: NSFont, cached useCache: Bool = true) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        // Any line over ~70 characters is wider than the pill can get: skip measuring long text.
        if s.utf8.count > 70, s.split(separator: "\n", omittingEmptySubsequences: true).contains(where: { $0.count > 70 }) {
            return maxInner * 4
        }
        if !useCache { return measureWidth(s, font: font) }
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
