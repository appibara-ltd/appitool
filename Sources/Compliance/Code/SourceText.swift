import Foundation

/// Source text helpers for the code checker: comments out (strings and line breaks kept, so a line
/// number in the stripped text is the line number in the file), line offsets, repo-relative globs,
/// and regular expressions written in JavaScript syntax (the code rules' patterns).
enum SourceText {
    /// Replaces comments with spaces: `//` and `/* */` for TypeScript, JavaScript, Dart, Swift and
    /// Objective-C, `<!-- -->` for property lists; JSON and YAML are returned as they are. Strings are
    /// kept (', ", ` in TS/JS; ', ", ''', """ and r'' in Dart; " and """ in Swift; ' and " in
    /// Objective-C). Same length in UTF-16 and the same line breaks as the input.
    static func stripComments(_ source: String, language: CodeLanguage) -> String {
        let space: UInt16 = 0x20, newline: UInt16 = 0x0A
        var units = Array(source.utf16)
        func blank(_ range: Range<Int>) {
            for index in range where units[index] != newline { units[index] = space }
        }
        switch language {
        case .json, .yaml:
            return source
        case .plist:
            let open = Array("<!--".utf16), close = Array("-->".utf16)
            var index = 0
            while index < units.count {
                if units[index...].starts(with: open) {
                    var end = index + open.count
                    while end < units.count, !units[end...].starts(with: close) { end += 1 }
                    end = min(units.count, end + close.count)
                    blank(index..<end)
                    index = end
                } else {
                    index += 1
                }
            }
            return String(decoding: units, as: UTF16.self)
        default:
            break
        }
        let slash: UInt16 = 0x2F, star: UInt16 = 0x2A, backslash: UInt16 = 0x5C
        let quotes: Set<UInt16> = switch language {
        case .swift: [0x22]
        case .dart, .objc: [0x22, 0x27]
        default: [0x22, 0x27, 0x60]
        }
        let triple = language == .dart || language == .swift
        let count = units.count
        var index = 0
        while index < count {
            let unit = units[index]
            let next: UInt16? = index + 1 < count ? units[index + 1] : nil
            if unit == slash, next == slash {
                var end = index
                while end < count, units[end] != newline { end += 1 }
                blank(index..<end)
                index = end
            } else if unit == slash, next == star {
                var end = index + 2
                while end + 1 < count, !(units[end] == star && units[end + 1] == slash) { end += 1 }
                end = end + 1 < count ? end + 2 : count
                blank(index..<end)
                index = end
            } else if unit == backslash {
                index += 2
            } else if quotes.contains(unit) {
                let previous: UInt16? = index > 0 ? units[index - 1] : nil
                let beforePrevious: UInt16? = index > 1 ? units[index - 2] : nil
                let raw = language == .dart && previous == 0x72 && !(beforePrevious.map(isWordUnit) ?? false)
                index = skipString(units, start: index, quote: unit, triple: triple, raw: raw)
            } else {
                index += 1
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func isWordUnit(_ unit: UInt16) -> Bool {
        (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) || unit == 0x5F
    }

    /// The index just past the string that opens at `start`.
    static func skipString(_ units: [UInt16], start: Int, quote: UInt16, triple: Bool, raw: Bool) -> Int {
        let count = units.count
        let backslash: UInt16 = 0x5C, newline: UInt16 = 0x0A
        if triple, start + 2 < count, units[start + 1] == quote, units[start + 2] == quote {
            var index = start + 3
            while index < count {
                if units[index] == backslash, !raw { index += 2; continue }
                if index + 2 < count, units[index] == quote, units[index + 1] == quote, units[index + 2] == quote { return index + 3 }
                index += 1
            }
            return count
        }
        var index = start + 1
        while index < count {
            let unit = units[index]
            if unit == backslash, !raw { index += 2; continue }
            if unit == quote { return index + 1 }
            if unit == newline, quote != 0x60 { return index }
            index += 1
        }
        return count
    }

    /// UTF-16 offsets where each line starts (line 1 starts at 0).
    static func lineStarts(_ text: String) -> [Int] {
        var starts = [0]
        for (offset, unit) in text.utf16.enumerated() where unit == 0x0A { starts.append(offset + 1) }
        return starts
    }

    /// The 1-based line of a UTF-16 offset.
    static func line(of offset: Int, in starts: [Int]) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low + 1
    }

    /// A glob over repo-relative paths: `**/` any folders (or none), a trailing `/**` anything below
    /// (or nothing), `*` within a segment, `?` one character, `[...]` a character class.
    static func globRegex(_ glob: String) -> NSRegularExpression? {
        var pattern = "^"
        let characters = Array(glob)
        var index = 0
        func at(_ text: String) -> Bool {
            let needle = Array(text)
            return index + needle.count <= characters.count && Array(characters[index..<index + needle.count]) == needle
        }
        while index < characters.count {
            if at("**/") { pattern += "(?:.*/)?"; index += 3; continue }
            if at("/**"), index + 3 == characters.count { pattern += "(?:/.*)?"; index += 3; continue }
            if at("**") { pattern += ".*"; index += 2; continue }
            let character = characters[index]
            switch character {
            case "*": pattern += "[^/]*"
            case "?": pattern += "[^/]"
            case "[":
                if let end = characters[(index + 1)...].firstIndex(of: "]") {
                    let body = String(characters[(index + 1)..<end]).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[")
                    pattern += "[" + body + "]"
                    index = end
                } else {
                    pattern += "\\["
                }
            default:
                pattern += NSRegularExpression.escapedPattern(for: String(character))
            }
            index += 1
        }
        return try? NSRegularExpression(pattern: pattern + "$")
    }

    /// The longest run an unbounded quantifier inside a lookbehind stands for: JavaScript allows any
    /// length there, ICU only a bounded one.
    static let lookbehindBound = 255

    /// A JavaScript regular expression as ICU reads it: `[` inside a character class is escaped (ICU
    /// would open a nested set), `[^]` becomes "any character", `\u{…}` becomes `\x{…}`, and `*` and
    /// `+` inside a lookbehind become `{0,255}` and `{1,255}`.
    static func icuPattern(_ javascript: String) -> String {
        var out = ""
        var inClass = false
        var classStart = false
        // For each open group, whether it is a lookbehind or sits inside one.
        var groups: [Bool] = []
        let characters = Array(javascript)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count {
                let next = characters[index + 1]
                if next == "u", index + 2 < characters.count, characters[index + 2] == "{" {
                    out += "\\x"
                    index += 2
                    continue
                }
                out.append(character)
                out.append(next)
                index += 2
                classStart = false
                continue
            }
            if inClass {
                if character == "]", !classStart {
                    inClass = false
                    out.append(character)
                } else if character == "[" {
                    out += "\\["
                } else if character == "&" || character == "~" {
                    out += "\\" + String(character)
                } else if character == "]" {
                    // `[]` or `[^]` in JavaScript.
                    out += "\\]"
                } else {
                    out.append(character)
                }
                classStart = classStart && character == "^"
                index += 1
                continue
            }
            if character == "[" {
                if index + 2 < characters.count, characters[index + 1] == "^", characters[index + 2] == "]" {
                    out += "[\\s\\S]"
                    index += 3
                    continue
                }
                inClass = true
                classStart = true
                out.append(character)
                if index + 1 < characters.count, characters[index + 1] == "^" {
                    out.append("^")
                    index += 2
                    continue
                }
                index += 1
                continue
            }
            let inLookbehind = groups.last ?? false
            switch character {
            case "(":
                let lookbehind = index + 3 < characters.count && characters[index + 1] == "?" && characters[index + 2] == "<"
                    && (characters[index + 3] == "=" || characters[index + 3] == "!")
                groups.append(inLookbehind || lookbehind)
                out.append(character)
            case ")":
                if !groups.isEmpty { groups.removeLast() }
                out.append(character)
            case "*" where inLookbehind:
                out += "{0,\(lookbehindBound)}"
            case "+" where inLookbehind:
                out += "{1,\(lookbehindBound)}"
            default:
                out.append(character)
            }
            index += 1
        }
        return out
    }

    /// Compiles a JavaScript pattern with its `i`, `m`, `s` and `u` flags.
    static func compile(_ javascript: String, flags: String = "") throws -> NSRegularExpression {
        var options: NSRegularExpression.Options = []
        if flags.contains("i") { options.insert(.caseInsensitive) }
        if flags.contains("m") { options.insert(.anchorsMatchLines) }
        if flags.contains("s") { options.insert(.dotMatchesLineSeparators) }
        return try NSRegularExpression(pattern: icuPattern(javascript), options: options)
    }

    /// Replaces every match, last first, with what `transform` returns for its groups (group 0 first;
    /// nil for a group that did not take part).
    static func replace(_ regex: NSRegularExpression, in text: String, _ transform: ([String?]) -> String) -> String {
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            let groups = (0..<match.numberOfRanges).map { index -> String? in
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : ns.substring(with: range)
            }
            result.replaceCharacters(in: match.range, with: transform(groups))
        }
        return result as String
    }

    /// Whether the regex matches anywhere in the text.
    static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// A regex written in Swift source; a bad pattern is a programming error caught by the tests.
    static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: options)
    }
}
