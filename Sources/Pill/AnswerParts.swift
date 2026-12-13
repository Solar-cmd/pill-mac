import Foundation

enum AnswerParts {
    enum Part: Hashable { case text(String), code(String) }

    private static var cacheKey = ""
    private static var cacheValue: [Part] = []

    static func split(_ s: String) -> [Part] {
        if s == cacheKey { return cacheValue }
        var parts: [Part] = []
        var buf: [Substring] = []
        var inCode = false
        func flush() {
            let joined = buf.joined(separator: "\n")
            if inCode {
                if !joined.isEmpty { parts.append(.code(joined)) }
            } else {
                let t = joined.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { parts.append(.text(t)) }
            }
            buf.removeAll()
        }
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flush()
                inCode.toggle()
            } else {
                buf.append(line)
            }
        }
        flush()   // an unclosed block while streaming still shows as code
        cacheKey = s
        cacheValue = parts
        return parts
    }

    static func code(in s: String) -> [String] {
        split(s).compactMap { if case .code(let c) = $0 { c } else { nil } }
    }
}

/// The last conversation, kept across restarts for /last.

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

enum LastChat {
    private static let key = "lastChat"

    static func save(_ turns: [AppState.Turn]) {
        guard !turns.isEmpty else { return }
        let pairs = turns.suffix(10).map { [$0.user, $0.assistant] }
        UserDefaults.standard.set(pairs, forKey: key)
    }

    static func load() -> [AppState.Turn] {
        let pairs = UserDefaults.standard.array(forKey: key) as? [[String]] ?? []
        return pairs.compactMap { $0.count == 2 ? AppState.Turn(user: $0[0], assistant: $0[1]) : nil }
    }
}

/// Highlighted text in the app you were using when the pill opened (needs Accessibility).
