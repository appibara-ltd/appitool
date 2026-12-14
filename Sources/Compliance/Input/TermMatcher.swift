import Foundation

/// Finds the words of a rulebook word list (`terms`) in text:
/// case-insensitive, whole words only, and a space or hyphen inside a term matches any run of spaces
/// and hyphens, including none ("deep fake" finds "deepfake" and "Deep-Fake").
public enum TermMatcher {
    public struct Hit: Sendable, Equatable {
        public let term: String
        /// UTF-16 offset of the match.
        public let offset: Int
        /// The match with up to 30 characters on each side, whitespace collapsed.
        public let excerpt: String
    }

    /// The term's words: trimmed, split on runs of spaces and hyphens. Empty pieces at either end stay.
    static func parts(_ term: String) -> [String] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        var pieces: [String] = []
        var current = ""
        var inSeparator = false
        for character in trimmed {
            if character.isWhitespace || character == "-" {
                if !inSeparator { pieces.append(current); current = "" }
                inSeparator = true
            } else {
                current.append(character)
                inSeparator = false
            }
        }
        pieces.append(current)
        return pieces
    }

    static func pattern(_ term: String) -> NSRegularExpression? {
        let body = parts(term).map(NSRegularExpression.escapedPattern(for:)).joined(separator: "[\\s-]*")
        return try? NSRegularExpression(pattern: "(?<![A-Za-z0-9])\(body)(?![A-Za-z0-9])", options: [.caseInsensitive])
    }

    /// Every hit of every term, in text order.
    public static func find(_ text: String, terms: [String]) -> [Hit] {
        guard !terms.isEmpty, !text.isEmpty else { return [] }
        let ns = text as NSString
        var hits: [Hit] = []
        for term in terms where Rulebook.hasWord(term) {
            guard let regex = pattern(term) else { continue }
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let start = max(0, match.range.location - 30)
                let end = min(ns.length, match.range.location + match.range.length + 30)
                let raw = ns.substring(with: NSRange(location: start, length: end - start))
                let excerpt = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                hits.append(Hit(term: term, offset: match.range.location, excerpt: excerpt))
            }
        }
        return hits.sorted { $0.offset < $1.offset }
    }

    /// The key two spellings of one term share ("Open AI" and "OpenAI"): lower case, no spaces or hyphens.
    static func key(_ term: String) -> String {
        String(term.lowercased().filter { !$0.isWhitespace && $0 != "-" })
    }
}
