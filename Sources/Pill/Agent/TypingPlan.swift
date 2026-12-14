import Foundation

/// How Claude types: a word at a time with human-ish pauses, and now and then a typo that it
/// notices and fixes with backspace. Pure (the randomness is injected), so it's unit-tested.
enum TypingStep: Equatable {
    case insert(String)
    case backspace(Int)
    case pause(TimeInterval)
}

enum TypingPlan {
    /// Chance that a plain word gets a typo, by speed. Fast and instant never make typos.
    static func typoChance(_ speed: CursorSpeed) -> Double {
        switch speed {
        case .slow: 0.08
        case .normal: 0.05
        case .fast, .instant: 0
        }
    }

    /// Splits text into words, each with the spaces/punctuation that follow it, and new lines on
    /// their own: "Hi there.\nOk" → ["Hi ", "there.", "\n", "Ok"].
    static func chunks(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inSpace = false
        for ch in text {
            if ch == "\n" {
                if !cur.isEmpty { out.append(cur); cur = "" }
                out.append("\n")
                inSpace = false
                continue
            }
            if ch == " " || ch == "\t" {
                cur.append(ch)
                inSpace = true
            } else {
                if inSpace { out.append(cur); cur = "" }
                cur.append(ch)
                inSpace = false
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Only plain words get typos: letters only (an apostrophe is fine), at least 4 of them.
    /// Never numbers, links, emails, code or anything with symbols in it.
    static func canTypo(_ word: String) -> Bool {
        let core = word.trimmingCharacters(in: CharacterSet(charactersIn: " \t.,;:!?\"()"))
        guard core.count >= 4 else { return false }
        return core.allSatisfy { $0.isLetter || $0 == "'" } && core.unicodeScalars.allSatisfy { $0.isASCII }
    }

    /// A key next to `c` on a US keyboard, for a believable slip.
    static func neighbor(of c: Character, pick: Double) -> Character {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        let lower = Character(c.lowercased())
        for row in rows {
            let r = Array(row)
            guard let i = r.firstIndex(of: lower) else { continue }
            let options = [i > 0 ? r[i - 1] : nil, i < r.count - 1 ? r[i + 1] : nil].compactMap { $0 }
            let n = options[min(options.count - 1, Int(pick * Double(options.count)))]
            return c.isUppercase ? Character(n.uppercased()) : n
        }
        return c
    }

    /// The steps that type `text`. `random` returns values in 0..<1. Long texts speed up so the
    /// whole thing takes at most about 40 s (at normal speed); `instant` is one insert.
    static func steps(for text: String, speed: CursorSpeed, allowTypos: Bool,
                      random: () -> Double) -> [TypingStep] {
        guard speed != .instant else { return [.insert(text)] }
        let words = chunks(text)
        let factor = speed.factor
        // Seconds per character before speeding up: about 0.045 s (≈ 260 characters a minute).
        let base = 0.045 * factor
        let budget = 40 * factor
        let scale = min(1, budget / max(0.001, Double(text.count) * base + Double(words.count) * 0.08 * factor))
        var out: [TypingStep] = []
        for (i, w) in words.enumerated() {
            if i > 0 {
                var gap = (0.05 + Double(w.count) * base) * (0.7 + 0.6 * random())
                if let prev = words[i - 1].trimmingCharacters(in: .whitespaces).last, ".!?".contains(prev) { gap += 0.25 * factor }
                if words[i - 1] == "\n" || w == "\n" { gap += 0.2 * factor }
                out.append(.pause(gap * scale))
            }
            if allowTypos, canTypo(w), random() < typoChance(speed) {
                let letters = Array(w)
                // Slip somewhere in the middle, type up to two more letters, notice, fix it.
                let at = 1 + Int(random() * Double(max(1, letters.count - 3)))
                let extra = min(letters.count - at - 1, Int(random() * 3))
                let wrong = neighbor(of: letters[at], pick: random())
                if wrong != letters[at] {
                    out.append(.insert(String(letters[..<at]) + String(wrong) + String(letters[(at + 1)..<(at + 1 + extra)])))
                    out.append(.pause((0.25 + 0.3 * random()) * factor * scale))
                    out.append(.backspace(1 + extra))
                    out.append(.pause(0.12 * factor * scale))
                    out.append(.insert(String(letters[at...])))
                    continue
                }
            }
            out.append(.insert(w))
        }
        return out
    }

    /// What the steps produce, for tests: applies inserts and backspaces to an empty string.
    static func result(of steps: [TypingStep]) -> String {
        var s = ""
        for step in steps {
            switch step {
            case .insert(let t): s += t
            case .backspace(let n): s.removeLast(min(n, s.count))
            case .pause: break
            }
        }
        return s
    }
}
