import Foundation

/// One line a signal matched.
struct SignalHit: Sendable, Equatable {
    var signal: String
    var path: String
    var line: Int
    var quote: String

    var location: String { "\(path):\(line)" }
}

/// The signal engine: the code rules' signals run over the inventory's files with comments stripped.
/// Each file is read once, and only when some signal applies to its language and path.
enum Signals {
    static let quoteMax = 160
    /// At most this many hits per signal over the whole run (one per line per file).
    static let maxHitsPerSignal = 200

    /// Hits per signal id, one per line, in inventory order; a signal with no hit has no entry. No
    /// file is read once `deadline` has passed: the hits so far are returned with `timedOut` set.
    static func find(
        _ inventory: CodeInventory, signals: [CodeRules.Signal], deadline: Date, now: () -> Date = Date.init
    ) -> (hits: [String: [SignalHit]], timedOut: Bool) {
        var byLanguage: [CodeLanguage: [CodeRules.Signal]] = [:]
        for signal in signals {
            for language in signal.languages { byLanguage[language, default: []].append(signal) }
        }
        var out: [String: [SignalHit]] = [:]
        var timedOut = false
        func add(_ hit: SignalHit) -> Bool {
            var list = out[hit.signal] ?? []
            if list.count >= maxHitsPerSignal { return false }
            if let last = list.last, last.path == hit.path, last.line == hit.line { return true }
            list.append(hit)
            out[hit.signal] = list
            return true
        }
        for file in inventory.files {
            guard let candidates = byLanguage[file.language] else { continue }
            let apply = candidates.filter { $0.applies(to: file.path) }
            if apply.isEmpty { continue }
            if now() > deadline {
                timedOut = true
                break
            }
            guard let raw = inventory.read(file.path) else { continue }
            let text = SourceText.stripComments(normalizeNewlines(raw), language: file.language)
            let lines = text.components(separatedBy: "\n")
            var redacted: [Int: String] = [:]
            func redactedLine(_ index: Int) -> String {
                if let cached = redacted[index] { return cached }
                let value = Redact.redact(lines[index].trimmingCharacters(in: .whitespaces))
                redacted[index] = value
                return value
            }
            var starts: [Int]?
            for signal in apply {
                if signal.multiline {
                    let lineStarts = starts ?? SourceText.lineStarts(text)
                    starts = lineStarts
                    let ns = text as NSString
                    for match in signal.regex.matches(in: text) {
                        let line = SourceText.line(of: match.location, in: lineStarts)
                        let column = match.location - lineStarts[line - 1]
                        let quote = quoteOf(lines[line - 1], redacted: redactedLine(line - 1), column: column, match: ns.substring(with: match))
                        if !add(SignalHit(signal: signal.id, path: file.path, line: line, quote: quote)) { break }
                    }
                } else {
                    for (index, line) in lines.enumerated() {
                        let ns = line as NSString
                        guard let match = signal.regex.firstMatch(in: line) else { continue }
                        let quote = quoteOf(line, redacted: redactedLine(index), column: match.location, match: ns.substring(with: match))
                        if !add(SignalHit(signal: signal.id, path: file.path, line: index + 1, quote: quote)) { break }
                    }
                }
            }
        }
        return (out, timedOut)
    }

    static func normalizeNewlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// The quote for a hit: the trimmed line, redacted as a whole, then up to 160 characters starting 40
    /// before the match (found again in the redacted line by its own text, nearest its place).
    static func quoteOf(_ line: String, redacted: String, column: Int, match: String) -> String {
        let units = Array(redacted.utf16)
        if units.count <= quoteMax { return redacted }
        let lead = line.utf16.count - line.drop(while: { $0 == " " || $0 == "\t" }).utf16.count
        let near = max(0, column - lead)
        let first = match.components(separatedBy: "\n").first ?? ""
        let ns = redacted as NSString
        var index = -1
        if !first.isEmpty {
            let limit = min(ns.length, near + 64 + (first as NSString).length)
            let found = ns.range(of: first, options: .backwards, range: NSRange(location: 0, length: limit))
            if found.location != NSNotFound { index = found.location }
            if index < 0 {
                let anywhere = ns.range(of: first)
                if anywhere.location != NSNotFound { index = anywhere.location }
            }
        }
        if index < 0 { index = min(near, ns.length) }
        let start = max(0, index - 40)
        let length = min(quoteMax, ns.length - start)
        return ns.substring(with: NSRange(location: start, length: length)).trimmingCharacters(in: .whitespaces)
    }
}
