import Foundation

/// A signal's pattern as it runs here. Most patterns compile to one ICU regex. A JavaScript pattern ICU
/// rejects as a whole is split at its top-level `|`: each alternative that compiles runs on its own,
/// and an alternative that ends in a lookbehind ICU cannot run (one with a backreference, or longer
/// than ICU allows) runs in two steps: its forward part as a regex, then the lookbehind checked
/// against the text before the end of each match, with the backreference replaced by what the
/// forward part captured. Matches follow JavaScript's order: the leftmost match wins, and at the same
/// place the earlier alternative.
struct SignalPattern: @unchecked Sendable {
    /// A lookbehind at the end of an alternative, checked by hand.
    struct Lookbehind {
        /// The lookbehind's body, in JavaScript syntax.
        var body: String
        var flags: String
        var negative: Bool
        /// Group names the body refers back to with `\k<name>`.
        var names: [String]
    }

    struct Part {
        var regex: NSRegularExpression
        var lookbehind: Lookbehind?
    }

    var parts: [Part]
    /// Top-level alternatives that neither ICU nor the lookbehind step can run.
    var skipped: Int

    /// Nil when no part of the pattern can run.
    static func compile(_ javascript: String, flags: String) -> SignalPattern? {
        if let regex = try? SourceText.compile(javascript, flags: flags) {
            return SignalPattern(parts: [Part(regex: regex)], skipped: 0)
        }
        var parts: [Part] = []
        var skipped = 0
        for alternative in alternatives(javascript) {
            if let regex = try? SourceText.compile(alternative, flags: flags) {
                parts.append(Part(regex: regex))
            } else if let part = trailingLookbehind(alternative, flags: flags) {
                parts.append(part)
            } else {
                skipped += 1
            }
        }
        return parts.isEmpty ? nil : SignalPattern(parts: parts, skipped: skipped)
    }

    // MARK: - Reading the pattern

    /// The top-level alternatives of a JavaScript pattern (split at `|` outside groups and classes).
    static func alternatives(_ javascript: String) -> [String] {
        var out: [String] = []
        var current = ""
        var depth = 0
        var inClass = false
        let characters = Array(javascript)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count {
                current.append(character)
                current.append(characters[index + 1])
                index += 2
                continue
            }
            if inClass {
                if character == "]" { inClass = false }
            } else if character == "[" {
                inClass = true
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth = max(0, depth - 1)
            } else if character == "|", depth == 0 {
                out.append(current)
                current = ""
                index += 1
                continue
            }
            current.append(character)
            index += 1
        }
        out.append(current)
        return out
    }

    /// Where the group that closes at the end of `characters` opens, when it is top level.
    static func lastGroupStart(_ characters: [Character]) -> Int? {
        guard characters.last == ")" else { return nil }
        var stack: [Int] = []
        var inClass = false
        var lastClosed: (start: Int, end: Int)?
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\" {
                index += 2
                continue
            }
            if inClass {
                if character == "]" { inClass = false }
            } else if character == "[" {
                inClass = true
            } else if character == "(" {
                stack.append(index)
            } else if character == ")", let start = stack.popLast() {
                if stack.isEmpty { lastClosed = (start, index) }
            }
            index += 1
        }
        guard let lastClosed, lastClosed.end == characters.count - 1 else { return nil }
        return lastClosed.start
    }

    static let backreference = SourceText.regex(#"\\k<([A-Za-z_$][\w$]*)>"#)
    static let namedGroup = SourceText.regex(#"\(\?<([A-Za-z_$][\w$]*)>"#)

    /// An alternative of the form `forward(?<=body)` or `forward(?<!body)`, run in two steps.
    static func trailingLookbehind(_ alternative: String, flags: String) -> Part? {
        let characters = Array(alternative)
        guard let start = lastGroupStart(characters), start > 0, start + 4 < characters.count,
              characters[start + 1] == "?", characters[start + 2] == "<",
              characters[start + 3] == "=" || characters[start + 3] == "!" else { return nil }
        let forward = String(characters[..<start])
        let body = String(characters[(start + 4)..<(characters.count - 1)])
        guard let regex = try? SourceText.compile(forward, flags: flags) else { return nil }
        let names = captures(backreference, in: body)
        // Every name the body refers back to must be a group of the forward part.
        let groups = Set(captures(namedGroup, in: forward))
        guard names.allSatisfy(groups.contains) else { return nil }
        let lookbehind = Lookbehind(body: body, flags: flags, negative: characters[start + 3] == "!", names: names)
        // The body must compile once the names are filled in.
        guard bodyRegex(lookbehind, values: Dictionary(uniqueKeysWithValues: names.map { ($0, "x") })) != nil else { return nil }
        return Part(regex: regex, lookbehind: lookbehind)
    }

    static func captures(_ regex: NSRegularExpression, in text: String) -> [String] {
        let ns = text as NSString
        var seen: Set<String> = []
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)) }
            .filter { seen.insert($0).inserted }
    }

    /// The lookbehind body with each backreference replaced by the text it captured, anchored at the end.
    static func bodyRegex(_ lookbehind: Lookbehind, values: [String: String]) -> NSRegularExpression? {
        let body = SourceText.replace(backreference, in: lookbehind.body) { groups in
            NSRegularExpression.escapedPattern(for: groups[1].flatMap { values[$0] } ?? "")
        }
        return try? SourceText.compile("(?:" + body + ")(?![\\s\\S])", flags: lookbehind.flags)
    }

    // MARK: - Matching

    /// The first match of one part at or after `from`, its lookbehind checked.
    static func firstMatch(_ part: Part, in text: String, from: Int) -> NSRange? {
        let ns = text as NSString
        let range = NSRange(location: from, length: ns.length - from)
        guard let lookbehind = part.lookbehind else {
            return part.regex.firstMatch(in: text, options: [.withTransparentBounds], range: range)?.range
        }
        var found: NSRange?
        part.regex.enumerateMatches(in: text, options: [.withTransparentBounds], range: range) { match, _, stop in
            guard let match else { return }
            var values: [String: String] = [:]
            for name in lookbehind.names {
                let captured = match.range(withName: name)
                if captured.location != NSNotFound { values[name] = ns.substring(with: captured) }
            }
            let end = match.range.location + match.range.length
            let before = ns.substring(to: end)
            let holds = bodyRegex(lookbehind, values: values).map { SourceText.matches($0, before) } ?? false
            if holds != lookbehind.negative {
                found = match.range
                stop.pointee = true
            }
        }
        return found
    }

    /// The first match in the text, or nil.
    func firstMatch(in text: String) -> NSRange? {
        var best: NSRange?
        for part in parts {
            guard let range = Self.firstMatch(part, in: text, from: 0) else { continue }
            if best == nil || range.location < best!.location { best = range }
        }
        return best
    }

    /// Every match, left to right and not overlapping, as a JavaScript global search finds them.
    func matches(in text: String) -> [NSRange] {
        if parts.count == 1, parts[0].lookbehind == nil {
            let ns = text as NSString
            return parts[0].regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        }
        let length = (text as NSString).length
        var out: [NSRange] = []
        // The next match of each part at or after its search start; recomputed once it falls behind.
        var next: [NSRange?] = parts.map { Self.firstMatch($0, in: text, from: 0) }
        var position = 0
        while position <= length {
            for index in parts.indices {
                if let range = next[index], range.location < position {
                    next[index] = Self.firstMatch(parts[index], in: text, from: position)
                }
            }
            var chosen: NSRange?
            for range in next.compactMap({ $0 }) where chosen == nil || range.location < chosen!.location {
                chosen = range
            }
            guard let chosen else { break }
            out.append(chosen)
            position = chosen.location + max(chosen.length, 1)
        }
        return out
    }
}
