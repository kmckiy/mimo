import Foundation

/// A gate for the two raw, independent transcripts. Neither spelling rules
/// nor a language model should run before this check. Return no guessed text.
enum RecoveryAgreement {
    static func accepts(tiny: String, parakeet: String) -> Bool {
        guard let a = key(tiny), let b = key(parakeet) else { return false }
        return a == b
    }

    private static let endings: Set<Character> = [".", ",", "!", "?", "…"]
    private static let quotes: [Character: Character] = [
        "\"": "\"", "«": "»", "“": "”", "„": "“", "‹": "›", "‘": "’", "'": "'"
    ]

    private static func key(_ text: String) -> String? {
        // Canonical composition preserves diacritics (все ≠ всё). Compatibility
        // folding or stripping punctuation could merge IDs, numbers and words.
        let normalized = text.precomposedStringWithCanonicalMapping.lowercased()
        var body = normalized.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")[...]
        while let last = body.last, endings.contains(last) || last == " " { body.removeLast() }
        // Strip a matched pair around the whole utterance only. In particular
        // keep unpaired apostrophes, contractions, and leading decimal points.
        if body.count >= 2, let first = body.first, let close = quotes[first], body.last == close {
            let inside = body.dropFirst().dropLast()
            if !inside.contains(first), !inside.contains(close) {
                body = inside
                while body.first == " " { body.removeFirst() }
                while let last = body.last, endings.contains(last) || last == " " { body.removeLast() }
            }
        }

        // Bracketed annotations can be decoder placeholders, e.g. [silence].
        guard body.first != "[", body.first != "<" else { return nil }

        var result = ""
        var hasWord = false
        for scalar in body.unicodeScalars {
            switch scalar {
            case "’", "‘", "ʼ": result.append("'")
            case "‐", "‑", "−": result.append("-")
            default:
                switch scalar.properties.generalCategory {
                case .control, .format, .privateUse, .unassigned, .surrogate:
                    return nil
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter:
                    hasWord = true
                default: break
                }
                result.unicodeScalars.append(scalar)
            }
        }
        return hasWord ? result : nil
    }
}
