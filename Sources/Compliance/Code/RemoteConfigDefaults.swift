import Foundation

/// Remote Config defaults shipped in the repository (prodDefaultConfig.json/.ts,
/// remote_config_defaults.dart, RemoteConfigDefaults.plist, a `REMOTE_CONFIG_DEFAULTS` object in a
/// constants file): every key flattened to a dotted path with its value as text and where it is. Read
/// as text with a small tolerant scanner: no code is evaluated, a file that does not parse is skipped.
enum RemoteConfigDefaults {
    struct Value: Sendable, Equatable {
        var key: String
        var value: String
        var path: String
        var line: Int
        /// From a dev / staging / test defaults file (only when the repository has no prod one).
        var fromNonProd = false
        /// Every item, when the value is a list of plain values (ids, names); read before `value`
        /// is clipped, so it holds the whole list.
        var items: [String]? = nil
    }

    /// The most list items read from one value.
    static let maxItems = 10_000

    /// The items of a list value such as `["a","b"]` or `[1, 2]`; nil for anything else.
    static func items(_ value: String) -> [String]? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("["), let data = text.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        var out: [String] = []
        for item in list.prefix(maxItems) {
            switch item {
            case let text as String: out.append(text)
            case let number as NSNumber: out.append(number.stringValue)
            default: return nil
            }
        }
        return out
    }

    static let valueMax = 500

    static let files: [NSRegularExpression] = [
        "**/*[Dd]efault*[Cc]onfig*.json", "**/*[Dd]efault*[Cc]onfig*.ts", "**/remote_config_defaults*.dart",
        "**/*remote_config_defaults*.dart", "**/RemoteConfigDefaults.plist",
    ].compactMap(SourceText.globRegex)

    /// Constants and config files that may hold the defaults as one named object among others.
    static let constantFiles: [NSRegularExpression] = [
        "**/constants/*.ts", "**/constants/*.js", "**/constants.ts", "**/constants.js",
        "**/config/*.ts", "**/config/*.js", "**/*[Rr]emote[Cc]onfig*.ts", "**/*[Rr]emote[Cc]onfig*.js",
    ].compactMap(SourceText.globRegex)
    static let defaultsName = SourceText.regex(#"^(?:remote_?config_?defaults?|defaults?_?remote_?configs?)$"#, .caseInsensitive)
    static let prod = SourceText.regex(#"(?:^|[/_.-])[Pp]rod(?:uction)?(?=[A-Z/_.-]|$)"#)
    static let notProd = SourceText.regex(#"(?:^|[/_.-])(?:[Dd]ev(?:elopment)?|[Ss]tag(?:e|ing)|[Tt]est|[Dd]ebug|[Qq]a)(?=[A-Z/_.-]|$)"#)

    static func isDefaultsFile(_ path: String) -> Bool { files.contains { SourceText.matches($0, path) } }

    static func isConstantFile(_ file: CodeInventory.SourceFile) -> Bool {
        (file.language == .ts || file.language == .js) && !isDefaultsFile(file.path)
            && constantFiles.contains { SourceText.matches($0, file.path) }
    }

    /// 0 for a prod file, 2 for a dev / staging / test one, 1 otherwise.
    static func rank(_ path: String) -> Int {
        SourceText.matches(prod, path) ? 0 : SourceText.matches(notProd, path) ? 2 : 1
    }

    /// A dev / staging / test defaults file: what it holds is not what ships.
    static func isNonProdDefaultsFile(_ path: String) -> Bool { isDefaultsFile(path) && rank(path) == 2 }

    /// Every key of the defaults files. A prod file wins over an unmarked one; with any prod file in
    /// the repository the dev / staging / test files are not read, and without one their values are
    /// kept marked `fromNonProd`. Within a file the last value of a key wins.
    static func read(_ inventory: CodeInventory) -> [String: Value] {
        let all = inventory.files.filter { isDefaultsFile($0.path) || isConstantFile($0) }
        let hasProd = all.contains { rank($0.path) == 0 }
        let ordered = all.filter { !(hasProd && rank($0.path) == 2) }
            .sorted { (rank($0.path), $0.path) < (rank($1.path), $1.path) }
        var out: [String: Value] = [:]
        for file in ordered {
            guard let raw = inventory.read(file.path) else { continue }
            let text = Signals.normalizeNewlines(raw)
            let nonProd = rank(file.path) == 2
            var found: [Value] = []
            let put: Put = { key, value, line in
                guard !key.isEmpty else { return }
                let clipped = value.count > valueMax ? String(value.prefix(valueMax)) + "…" : value
                found.append(Value(key: key, value: clipped, path: file.path, line: line, fromNonProd: nonProd, items: items(value)))
            }
            if file.language == .plist {
                guard scanPlist(SourceText.stripComments(text, language: .plist), put) else { continue }
            } else if isConstantFile(file) {
                scanNamedDefaults(SourceText.stripComments(text, language: file.language), put)
            } else {
                scanObjectLiteral(SourceText.stripComments(text, language: file.language), dart: file.language == .dart, put)
            }
            var mine: [String: Value] = [:]
            var order: [String] = []
            for value in found {
                if mine[value.key] == nil { order.append(value.key) }
                mine[value.key] = value
            }
            for key in order where out[key] == nil { out[key] = mine[key] }
        }
        return out
    }

    typealias Put = (_ key: String, _ value: String, _ line: Int) -> Void

    static func flatten(_ value: JSONValue, key: String, line: Int, _ put: Put) {
        switch value {
        case .object(let members):
            for member in members { flatten(member.value, key: key + "." + member.key, line: line, put) }
        case .array, .null:
            put(key, value.serialized(pretty: false), line)
        case .string(let string):
            put(key, string, line)
        default:
            put(key, value.serialized(pretty: false), line)
        }
    }

    /// A string value, and when it holds a JSON object, its keys under the same key too.
    static func putString(_ key: String, _ string: String, _ line: Int, _ put: Put) {
        put(key, string, line)
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let json = try? JSONValue.parse(Data(trimmed.utf8)), case .object = json else { return }
        flatten(json, key: key, line: line, put)
    }

    // MARK: - Tokens

    enum Kind { case string, number, identifier, punctuation }

    struct Token {
        var kind: Kind
        var text: String
        /// UTF-16 offset in the scanned text.
        var at: Int
    }

    static func tokenize(_ source: String, dart: Bool) -> [Token] {
        let units = Array(source.utf16)
        let count = units.count
        var tokens: [Token] = []
        var index = 0
        func isDigit(_ unit: UInt16) -> Bool { (0x30...0x39).contains(unit) }
        func isIdentifierStart(_ unit: UInt16) -> Bool {
            (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) || unit == 0x5F || unit == 0x24
        }
        func isIdentifierPart(_ unit: UInt16) -> Bool { isIdentifierStart(unit) || isDigit(unit) }
        while index < count {
            let unit = units[index]
            if unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D {
                index += 1
                continue
            }
            if unit == 0x22 || unit == 0x27 || unit == 0x60 {
                let at = index
                let triple = dart && index + 2 < count && units[index + 1] == unit && units[index + 2] == unit
                let width = triple ? 3 : 1
                func closes(_ position: Int) -> Bool {
                    guard position + width <= count else { return false }
                    return (0..<width).allSatisfy { units[position + $0] == unit }
                }
                index += width
                var value: [UInt16] = []
                while index < count, !closes(index) {
                    if units[index] == 0x5C, index + 1 < count {
                        let escaped = units[index + 1]
                        value.append(escaped == 0x6E ? 0x0A : escaped == 0x74 ? 0x09 : escaped)
                        index += 2
                    } else {
                        value.append(units[index])
                        index += 1
                    }
                }
                index += width
                tokens.append(Token(kind: .string, text: String(decoding: value, as: UTF16.self), at: at))
                continue
            }
            let negative = unit == 0x2D && index + 1 < count && isDigit(units[index + 1]) && tokens.last?.text == ":"
            if isDigit(unit) || negative {
                var end = index + (negative ? 1 : 0)
                while end < count, isDigit(units[end]) { end += 1 }
                if end + 1 < count, units[end] == 0x2E, isDigit(units[end + 1]) {
                    end += 1
                    while end < count, isDigit(units[end]) { end += 1 }
                }
                if end < count, units[end] == 0x65 || units[end] == 0x45 {
                    var exponent = end + 1
                    if exponent < count, units[exponent] == 0x2B || units[exponent] == 0x2D { exponent += 1 }
                    if exponent < count, isDigit(units[exponent]) {
                        end = exponent
                        while end < count, isDigit(units[end]) { end += 1 }
                    }
                }
                tokens.append(Token(kind: .number, text: String(decoding: units[index..<end], as: UTF16.self), at: index))
                index = end
                continue
            }
            if isIdentifierStart(unit) {
                var end = index + 1
                while end < count, isIdentifierPart(units[end]) { end += 1 }
                tokens.append(Token(kind: .identifier, text: String(decoding: units[index..<end], as: UTF16.self), at: index))
                index = end
                continue
            }
            // A surrogate pair stays one punctuation token.
            let width = UTF16.isLeadSurrogate(unit) && index + 1 < count ? 2 : 1
            tokens.append(Token(kind: .punctuation, text: String(decoding: units[index..<index + width], as: UTF16.self), at: index))
            index += width
        }
        return tokens
    }

    static func isKey(_ token: Token?) -> Bool {
        guard let token else { return false }
        return token.kind == .string || token.kind == .identifier
    }

    static func token(_ tokens: [Token], _ index: Int) -> Token? {
        index >= 0 && index < tokens.count ? tokens[index] : nil
    }

    /// The index of the token closing the bracket opened at `open` (or the last token).
    static func matching(_ tokens: [Token], _ open: Int) -> Int {
        let pairs = ["[": "]", "{": "}", "(": ")", "<": ">"]
        let opening = tokens[open].text
        guard let closing = pairs[opening] else { return open }
        var depth = 0
        for index in open..<tokens.count where tokens[index].kind == .punctuation {
            if tokens[index].text == opening {
                depth += 1
            } else if tokens[index].text == closing {
                depth -= 1
                if depth == 0 { return index }
            }
        }
        return tokens.count - 1
    }

    static func compactArray(_ tokens: [Token], _ from: Int, _ to: Int) -> String {
        var parts: [String] = []
        for index in from...to {
            let item = tokens[index]
            if item.kind == .string {
                parts.append(JSONValue.string(item.text).serialized(pretty: false))
            } else if item.text == ",", token(tokens, index + 1)?.text == "]" {
                continue
            } else {
                parts.append(item.text)
            }
        }
        return parts.joined()
    }

    struct Entry {
        var key: String
        var value: String
        var line: Int
    }

    /// Walks an object literal leniently: `key: value` pairs inside braces become dotted keys; braces
    /// that do not follow a key (a function body, `export default {`) add no level.
    static func scanObjectLiteral(_ text: String, dart: Bool, _ put: Put, references: [String: [Entry]]? = nil) {
        let tokens = tokenize(text, dart: dart)
        let starts = SourceText.lineStarts(text)
        func line(_ token: Token) -> Int { SourceText.line(of: token.at, in: starts) }
        var stack = [""]
        var pending: String?
        var index = 0
        while index < tokens.count {
            defer { index += 1 }
            let current = tokens[index]
            let prefix = stack[stack.count - 1]
            if let references, current.text == ".", token(tokens, index + 1)?.text == ".", token(tokens, index + 2)?.text == ".",
               let name = token(tokens, index + 3), name.kind == .identifier, let entries = references[name.text], stack.count > 1 {
                for entry in entries { put(prefix + entry.key, entry.value, entry.line) }
                index += 3
                continue
            }
            if current.kind == .punctuation {
                switch current.text {
                case "{":
                    stack.append(pending.map { $0 + "." } ?? prefix)
                    pending = nil
                case "}":
                    if stack.count > 1 { stack.removeLast() }
                    pending = nil
                case ",", "=", ";":
                    pending = nil
                case "<" where pending != nil:
                    index = matching(tokens, index)
                default:
                    break
                }
                continue
            }
            guard isKey(current), token(tokens, index + 1)?.text == ":" else { continue }
            if stack.count == 1, current.kind == .identifier, token(tokens, index - 1)?.text != "{" { continue }
            let key = prefix + current.text
            guard let value = token(tokens, index + 2) else { break }
            if value.kind == .string {
                putString(key, value.text, line(current), put)
                index += 2
            } else if value.kind == .number {
                put(key, value.text, line(current))
                index += 2
            } else if value.kind == .identifier, ["true", "false", "null"].contains(value.text), token(tokens, index + 3)?.text != "." {
                put(key, value.text, line(current))
                index += 2
            } else if value.text == "[" {
                let end = matching(tokens, index + 2)
                put(key, compactArray(tokens, index + 2, end), line(current))
                index = end
            } else if let references, value.kind == .identifier, let entries = references[value.text],
                      [",", "}"].contains(token(tokens, index + 3)?.text ?? "") {
                for entry in entries { put(key + "." + entry.key, entry.value, entry.line) }
                index += 2
            } else {
                pending = key
                index += 1
            }
        }
    }

    /// Top-level `const NAME(: Type)? = {…}` objects: name and the token range of the object.
    static func constantObjects(_ tokens: [Token]) -> [(name: String, open: Int, close: Int)] {
        var out: [(String, Int, Int)] = []
        var depth = 0
        var index = 0
        while index < tokens.count {
            defer { index += 1 }
            let current = tokens[index]
            if current.kind == .punctuation, "{([".contains(current.text) { depth += 1; continue }
            if current.kind == .punctuation, "})]".contains(current.text) { depth -= 1; continue }
            guard depth == 0, current.kind == .identifier, ["const", "let", "var"].contains(current.text),
                  let name = token(tokens, index + 1), name.kind == .identifier
            else { continue }
            var cursor = index + 2
            if token(tokens, cursor)?.text == ":" {
                var nested = 0
                cursor += 1
                while cursor < tokens.count {
                    let text = tokens[cursor].kind == .punctuation ? tokens[cursor].text : ""
                    if ["{", "(", "<", "["].contains(text) {
                        nested += 1
                    } else if ["}", ")", ">", "]"].contains(text) {
                        nested -= 1
                    } else if text == "=", nested == 0 {
                        break
                    }
                    cursor += 1
                }
            }
            guard token(tokens, cursor)?.text == "=", token(tokens, cursor + 1)?.text == "{" else { continue }
            let close = matching(tokens, cursor + 1)
            out.append((name.text, cursor + 1, close))
            index = close
        }
        return out
    }

    /// The text with everything outside `from..<to` (UTF-16) blanked, line breaks kept.
    static func only(_ text: String, _ from: Int, _ to: Int) -> String {
        var units = Array(text.utf16)
        for index in units.indices where (index < from || index >= to) && units[index] != 0x0A { units[index] = 0x20 }
        return String(decoding: units, as: UTF16.self)
    }

    /// Reads only the object named like a defaults object, with the file's other object constants it
    /// names (`key: PLAN`) or spreads (`...PLAN`) read in their place, at their own lines.
    static func scanNamedDefaults(_ text: String, _ put: Put) {
        let tokens = tokenize(text, dart: false)
        let objects = constantObjects(tokens)
        guard let target = objects.first(where: { SourceText.matches(defaultsName, $0.name) }) else { return }
        func range(_ object: (name: String, open: Int, close: Int)) -> (Int, Int) {
            (tokens[object.open].at, tokens[object.close].at + 1)
        }
        var references: [String: [Entry]] = [:]
        for object in objects where object.name != target.name || object.open != target.open {
            var entries: [Entry] = []
            let (from, to) = range(object)
            scanObjectLiteral(only(text, from, to), dart: false) { key, value, line in entries.append(Entry(key: key, value: value, line: line)) }
            references[object.name] = entries
        }
        let (from, to) = range(target)
        scanObjectLiteral(only(text, from, to), dart: false, put, references: references)
    }

    // MARK: - Property list

    static let tag = SourceText.regex(#"<(/?)(dict|array|key|string|integer|real|true|false|date|data)\b[^>]*?(/?)>"#)
    static let arrayItem = SourceText.regex(#"<(string|integer|real)>([\s\S]*?)</\1>|<(true|false)\s*/>"#)

    static func unescapeXML(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// False when the plist is broken (an element left open).
    @discardableResult
    static func scanPlist(_ text: String, _ put: Put) -> Bool {
        let ns = text as NSString
        let starts = SourceText.lineStarts(text)
        var stack: [String] = []
        var key: (name: String, line: Int)?
        var position = 0
        func body(_ name: String, from: Int) -> (value: String, end: Int)? {
            let close = ns.range(of: "</\(name)>", range: NSRange(location: from, length: ns.length - from))
            guard close.location != NSNotFound else { return nil }
            return (unescapeXML(ns.substring(with: NSRange(location: from, length: close.location - from))), close.location + close.length)
        }
        while position < ns.length, let match = tag.firstMatch(in: text, range: NSRange(location: position, length: ns.length - position)) {
            let closing = ns.substring(with: match.range(at: 1)) == "/"
            let name = ns.substring(with: match.range(at: 2))
            let selfClosing = ns.substring(with: match.range(at: 3)) == "/"
            let after = match.range.location + match.range.length
            position = after
            if closing {
                if name == "dict", !stack.isEmpty { stack.removeLast() }
                continue
            }
            if name == "key" {
                guard let value = body("key", from: after) else { return false }
                key = (value.value.trimmingCharacters(in: .whitespacesAndNewlines), SourceText.line(of: match.range.location, in: starts))
                position = value.end
                continue
            }
            let prefix = stack.last ?? ""
            if selfClosing, name == "dict" || name == "array" {
                if let key { put(prefix + key.name, name == "dict" ? "{}" : "[]", key.line) }
                key = nil
                continue
            }
            if name == "dict" {
                stack.append(key.map { prefix + $0.name + "." } ?? prefix)
                key = nil
                continue
            }
            guard let current = key else { continue }
            let full = prefix + current.name
            if name == "array" {
                let end = ns.range(of: "</array>", range: NSRange(location: after, length: ns.length - after))
                guard end.location != NSNotFound else { return false }
                let inner = ns.substring(with: NSRange(location: after, length: end.location - after))
                let innerNS = inner as NSString
                var items: [JSONValue] = []
                for item in arrayItem.matches(in: inner, range: NSRange(location: 0, length: innerNS.length)) {
                    if item.range(at: 3).location != NSNotFound {
                        items.append(.string(innerNS.substring(with: item.range(at: 3))))
                    } else {
                        items.append(.string(unescapeXML(innerNS.substring(with: item.range(at: 2)))))
                    }
                }
                put(full, JSONValue.array(items).serialized(pretty: false), current.line)
                position = end.location + end.length
            } else if name == "true" || name == "false" {
                put(full, name, current.line)
            } else if !selfClosing {
                guard let value = body(name, from: after) else { return false }
                if name == "string" {
                    putString(full, value.value, current.line, put)
                } else {
                    put(full, value.value.trimmingCharacters(in: .whitespacesAndNewlines), current.line)
                }
                position = value.end
            } else {
                put(full, "", current.line)
            }
            key = nil
        }
        return true
    }
}
