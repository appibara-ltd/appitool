import Foundation

/// `.compliance-ignore`:
///
/// ```text
/// account-no-delete            # a rule id: suppressed everywhere
/// ats-arbitrary-loads ios/Legacy/   # a rule id and a path glob: suppressed under that path
/// vendor/                      # a path glob: excluded from scanning
/// ```
public struct IgnoreFile: Sendable, Equatable {
    public static let fileName = ".compliance-ignore"

    public struct RulePath: Sendable, Equatable {
        public let rule: String
        public let glob: String
    }

    /// Rule ids suppressed everywhere.
    public var rules: Set<String> = []
    /// Rule ids suppressed under a path glob.
    public var rulePaths: [RulePath] = []
    /// Path globs excluded from scanning (trailing `/` stripped).
    public var pathGlobs: [String] = []
    /// Problems to report (unknown rule ids).
    public var notices: [String] = []

    public init() {}

    /// - Parameter customRules: ids from `.compliance-rules.json`, accepted like the built-in ones.
    public static func load(root: URL, customRules: Set<String> = []) -> IgnoreFile {
        let url = root.appendingPathComponent(fileName)
        guard let data = FileManager.default.contents(atPath: url.path) else { return IgnoreFile() }
        return parse(String(decoding: data, as: UTF8.self), customRules: customRules)
    }

    /// Reads the ignore file: one rule id, rule id and path glob, or path glob per line; `#` starts a comment.
    public static func parse(_ text: String, customRules: Set<String> = []) -> IgnoreFile {
        var result = IgnoreFile()
        for rawLine in text.lineSlices() {
            var line = Substring(rawLine)
            if let hash = line.firstIndex(of: "#") { line = line[..<hash] }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }).map(String.init)
            guard let first = fields.first else { continue }
            let second = fields.count > 1 ? fields[1] : ""
            if RuleID.isSuppressible(first) || customRules.contains(first) {
                if second.isEmpty {
                    result.rules.insert(first)
                } else {
                    result.rulePaths.append(RulePath(rule: first, glob: stripSlash(second)))
                }
            } else if first.contains("/") || first.contains(".") || first.contains("*") {
                result.pathGlobs.append(stripSlash(first))
            } else {
                result.notices.append("unknown rule-id \(first) in \(fileName) (ignored)")
            }
        }
        return result
    }

    static func stripSlash(_ value: String) -> String {
        value.hasSuffix("/") ? String(value.dropLast()) : value
    }
}

/// A `--save-baseline` file: findings accepted earlier are treated as suppressed.
public struct Baseline: Sendable, Equatable {
    /// `rule \u{1f} file \u{1f} message` (newlines in the message flattened to spaces).
    public var keys: Set<String>

    public init(keys: Set<String> = []) {
        self.keys = keys
    }

    public static func key(rule: String, file: String?, message: String) -> String {
        "\(rule)\u{1f}\(file ?? "")\u{1f}\(message.replacingOccurrences(of: "\n", with: " "))"
    }

    /// A baseline that cannot be read never hides anything: it
    /// returns nil with a notice, and the scan goes on without it.
    public static func load(from url: URL) -> (baseline: Baseline?, notice: String?) {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            return (nil, "baseline file not found: \(url.path) (ignored)")
        }
        guard let json = try? JSONValue.parse(data) else {
            return (nil, "baseline is not a findings JSON file: \(url.path) (ignored)")
        }
        var keys = Set<String>()
        for item in json["findings"]?.arrayValue ?? [] {
            guard let rule = item["rule_id"]?.rawText, let message = item["message"]?.rawText else { continue }
            keys.insert(key(rule: rule, file: item["file"]?.rawText, message: message))
        }
        return (Baseline(keys: keys), nil)
    }

    /// The live FAIL/WARN findings of a run.
    public static func render(findings: [Finding], tool: String, version: String, created: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        let entries: [JSONValue] = findings.filter(\.isLiveIssue).map { finding in
            .object([
                JSONMember("rule_id", .string(finding.ruleID)),
                JSONMember("severity", .string(finding.severity.rawValue)),
                JSONMember("file", .optional(finding.file)),
                JSONMember("message", .string(finding.message)),
            ])
        }
        let document = JSONValue.object([
            JSONMember("tool", .string(tool)),
            JSONMember("version", .string(version)),
            JSONMember("created", .string(formatter.string(from: created))),
            JSONMember("findings", .array(entries)),
        ])
        return document.serialized() + "\n"
    }
}

/// Decides whether a finding is suppressed, checking in this order:
/// baseline (FAIL/WARN only), rule id, rule id under a path, inline marker on the line,
/// inline marker on the line above.
public struct Suppressor: Sendable {
    public static let inlineMarker = "compliance:ignore"

    public let ignore: IgnoreFile
    public let baseline: Baseline?
    let files: FileIndex

    public init(ignore: IgnoreFile, baseline: Baseline?, files: FileIndex) {
        self.ignore = ignore
        self.baseline = baseline
        self.files = files
    }

    /// The suppression reason, or nil when the finding stays live. Pass `message` only for FAIL and WARN.
    public func reason(rule: String, file: String?, line: Int?, message: String?) -> String? {
        if let message, let baseline, !baseline.keys.isEmpty,
           baseline.keys.contains(Baseline.key(rule: rule, file: file, message: message)) {
            return "baseline"
        }
        if !rule.isEmpty, ignore.rules.contains(rule) {
            return "rule:\(rule)"
        }
        if !rule.isEmpty, let file, !file.isEmpty {
            for entry in ignore.rulePaths where entry.rule == rule {
                let g = entry.glob
                if globMatch(g, file) || globMatch("*/" + g, file) || globMatch(g + "/*", file) || globMatch("*/" + g + "/*", file) {
                    return "rule-path:\(rule):\(g)"
                }
            }
        }
        if let file, !file.isEmpty, let line, files.isFile(file), let lines = files.lines(file) {
            if line >= 1, line <= lines.count, Suppressor.markerSuppresses(String(lines[line - 1]), rule: rule) {
                return "inline"
            }
            if line > 1, line - 1 <= lines.count, Suppressor.markerSuppresses(String(lines[line - 2]), rule: rule) {
                return "inline-above"
            }
        }
        return nil
    }

    /// A real comment marker (`//`, `#` or `<!--`, then the marker)
    /// suppresses every rule when bare, or only the rule it names.
    public static func markerSuppresses(_ text: String, rule: String) -> Bool {
        guard hasCommentMarker(text) else { return false }
        guard let spec = markerRule(text) else { return true }
        return spec == rule
    }

    /// `(//|#|<!--)[[:space:]]*compliance:ignore`
    static func hasCommentMarker(_ text: String) -> Bool {
        var searchStart = text.startIndex
        while let range = text.range(of: inlineMarker, range: searchStart..<text.endIndex) {
            var before = text[text.startIndex..<range.lowerBound]
            while let last = before.last, isSpace(last) { before.removeLast() }
            if before.hasSuffix("//") || before.hasSuffix("#") || before.hasSuffix("<!--") { return true }
            searchStart = range.upperBound
        }
        return false
    }

    /// `.*compliance:ignore[[:space:]]*([a-z][a-z0-9-]*).*`: the rule named after the last marker that names one.
    static func markerRule(_ text: String) -> String? {
        var found: String?
        var searchStart = text.startIndex
        while let range = text.range(of: inlineMarker, range: searchStart..<text.endIndex) {
            var index = range.upperBound
            while index < text.endIndex, isSpace(text[index]) { index = text.index(after: index) }
            var name = ""
            if index < text.endIndex, let first = text[index].asciiValue, (97...122).contains(first) {
                while index < text.endIndex, let value = text[index].asciiValue,
                      (97...122).contains(value) || (48...57).contains(value) || value == 45 {
                    name.append(text[index])
                    index = text.index(after: index)
                }
            }
            if !name.isEmpty { found = name }
            searchStart = range.upperBound
        }
        return found
    }

    static func isSpace(_ c: Character) -> Bool {
        c == " " || c == "\t" || c == "\r" || c == "\u{0B}" || c == "\u{0C}"
    }
}
