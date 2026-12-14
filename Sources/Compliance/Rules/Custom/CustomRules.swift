import Foundation

/// A project's own check from `.compliance-rules.json`: a regex searched line by line in one
/// part of the project, reported under an App Review Guideline like the built-in checks.
///
/// ```json
/// {
///   "rules": [
///     {
///       "id": "beta-wording",
///       "guideline": "2.2",
///       "message": "Beta or test build wording in the app",
///       "pattern": "\\b(beta|testflight)\\b",
///       "ignoreCase": true
///     }
///   ]
/// }
/// ```
///
/// With `"when": "present"` (the default) every matching line is a finding. With
/// `"when": "absent"` the rule fails when no line matches, for text the app must carry.
public struct CustomRule: Sendable, Equatable {
    /// Where a rule searches.
    public enum Scope: String, Sendable, CaseIterable {
        /// The iOS source directory and the `--include` folders.
        case app
        /// The whole repository and the `--include` folders.
        case repo
        /// The store assets folder.
        case storeAssets = "store-assets"
    }

    /// Whether a match is the problem or the requirement.
    public enum Expectation: String, Sendable, CaseIterable {
        case present
        case absent
    }

    public var id: String
    public var guideline: String
    public var message: String
    public var pattern: String
    public var ignoreCase: Bool
    public var scope: Scope
    /// File name globs (`*.swift`); empty means every file.
    public var files: [String]
    /// Path globs left out (`*/Tests/*`).
    public var exclude: [String]
    /// `.fail` or `.warn`.
    public var severity: Severity
    public var expectation: Expectation
    public var evidence: EvidenceClass
    public var confidence: Confidence

    public init(
        id: String,
        guideline: String,
        message: String,
        pattern: String,
        ignoreCase: Bool = false,
        scope: Scope = .app,
        files: [String]? = nil,
        exclude: [String] = [],
        severity: Severity = .warn,
        expectation: Expectation = .present,
        evidence: EvidenceClass? = nil,
        confidence: Confidence = .judgmentCall
    ) {
        self.id = id
        self.guideline = guideline
        self.message = message
        self.pattern = pattern
        self.ignoreCase = ignoreCase
        self.scope = scope
        self.files = files ?? (scope == .storeAssets ? ["*.txt"] : ScanContext.sourceIncludes)
        self.exclude = exclude
        self.severity = severity
        self.expectation = expectation
        self.evidence = evidence ?? (scope == .storeAssets ? .metadata : .source)
        self.confidence = confidence
    }

    /// At most this many findings per rule; the last one notes how many matches were left out.
    public static let findingLimit = 50
}

/// Reads `.compliance-rules.json`. Every problem in the file is an error, so a typo never
/// turns a rule off without notice.
public enum CustomRuleFile {
    public static let fileName = ".compliance-rules.json"

    public struct LoadError: Error, Sendable, Equatable, CustomStringConvertible {
        public let file: String
        public let problems: [String]

        public var description: String {
            "\(file) has \(problems.count == 1 ? "a problem" : "\(problems.count) problems"):\n" + problems.map { "  - " + $0 }.joined(separator: "\n")
        }
    }

    static let keys: Set<String> = [
        "id", "guideline", "message", "pattern", "ignoreCase", "in", "files", "exclude",
        "severity", "when", "evidence", "confidence",
    ]

    /// Reads a rules file. A missing file has no rules.
    public static func load(from url: URL) throws -> [CustomRule] {
        guard let data = FileManager.default.contents(atPath: url.path) else { return [] }
        return try parse(data, file: url.path)
    }

    /// Parses rules from JSON; `file` names the source in errors.
    public static func parse(_ data: Data, file: String = fileName) throws -> [CustomRule] {
        let root: JSONValue
        do {
            root = try JSONValue.parse(data)
        } catch {
            throw LoadError(file: file, problems: ["not valid JSON"])
        }
        guard case .object(let members) = root else {
            throw LoadError(file: file, problems: ["the top level must be an object with a \"rules\" array"])
        }
        var problems: [String] = []
        for member in members where member.key != "rules" {
            problems.append("unknown key \"\(member.key)\"")
        }
        guard let items = root["rules"]?.arrayValue else {
            throw LoadError(file: file, problems: problems + ["\"rules\" must be an array"])
        }

        var rules: [CustomRule] = []
        var seen: Set<String> = []
        for (index, item) in items.enumerated() {
            let at = "rules[\(index)]"
            guard case .object(let fields) = item else {
                problems.append("\(at) must be an object")
                continue
            }
            for field in fields where !keys.contains(field.key) {
                problems.append("\(at) has an unknown key \"\(field.key)\"")
            }
            var itemProblems: [String] = []
            func text(_ key: String, required: Bool) -> String? {
                guard let value = item[key], !value.isNull else {
                    if required { itemProblems.append("\(at).\(key) is required") }
                    return nil
                }
                guard let string = value.stringValue, !string.trimmingCharacters(in: .whitespaces).isEmpty else {
                    itemProblems.append("\(at).\(key) must be a non-empty string")
                    return nil
                }
                return string
            }
            func strings(_ key: String) -> [String]? {
                guard let value = item[key], !value.isNull else { return nil }
                let values = value.arrayValue?.compactMap(\.stringValue)
                guard let values, values.count == value.arrayValue?.count else {
                    itemProblems.append("\(at).\(key) must be an array of strings")
                    return nil
                }
                return values
            }
            func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ type: T.Type) -> T? where T.RawValue == String {
                guard let raw = text(key, required: false) else { return nil }
                guard let value = T(rawValue: raw) else {
                    itemProblems.append("\(at).\(key) must be one of \(T.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))")
                    return nil
                }
                return value
            }

            let id = text("id", required: true)
            if let id {
                if !isValidID(id) {
                    itemProblems.append("\(at).id \"\(id)\" must be lowercase letters, digits and single dashes, starting with a letter")
                } else if RuleID(rawValue: id) != nil || RuleID.isGapRecord(id) {
                    itemProblems.append("\(at).id \"\(id)\" is a built-in rule id")
                } else if !seen.insert(id).inserted {
                    itemProblems.append("\(at).id \"\(id)\" is used by an earlier rule")
                }
            }
            let guideline = text("guideline", required: true)
            if let guideline, guideline.contains(where: \.isWhitespace) || Finding.guidelineURL(for: guideline) == nil {
                itemProblems.append("\(at).guideline \"\(guideline)\" is not an App Review Guideline number such as 2.1 or 5.1.1(v)")
            }
            let message = text("message", required: true)
            let pattern = text("pattern", required: true)
            if let pattern, (try? Regex<AnyRegexOutput>(pattern)) == nil {
                itemProblems.append("\(at).pattern is not a valid regular expression")
            }
            var ignoreCase = false
            if let value = item["ignoreCase"], !value.isNull {
                if let flag = value.boolValue { ignoreCase = flag } else { itemProblems.append("\(at).ignoreCase must be true or false") }
            }
            let scope = choice("in", CustomRule.Scope.self)
            let files = strings("files")
            let exclude = strings("exclude")
            var severity = Severity.warn
            if let raw = text("severity", required: false) {
                switch raw.lowercased() {
                case "fail": severity = .fail
                case "warn": severity = .warn
                default: itemProblems.append("\(at).severity must be \"fail\" or \"warn\"")
                }
            }
            let expectation = choice("when", CustomRule.Expectation.self)
            let evidence = choice("evidence", EvidenceClass.self)
            let confidence = choice("confidence", Confidence.self)

            problems += itemProblems
            guard itemProblems.isEmpty, let id, let guideline, let message, let pattern else { continue }
            rules.append(CustomRule(
                id: id,
                guideline: guideline,
                message: message,
                pattern: pattern,
                ignoreCase: ignoreCase,
                scope: scope ?? .app,
                files: files,
                exclude: exclude ?? [],
                severity: severity,
                expectation: expectation ?? .present,
                evidence: evidence,
                confidence: confidence ?? .judgmentCall
            ))
        }
        if !problems.isEmpty {
            throw LoadError(file: file, problems: problems)
        }
        return rules
    }

    /// `beta-wording`: a lowercase letter, then lowercase letters and digits in dash-separated parts,
    /// the form an inline `compliance:ignore <id>` marker can name.
    static func isValidID(_ id: String) -> Bool {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = id.unicodeScalars.first, ("a"..."z").contains(first) else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
        }
    }
}

/// Runs the custom rules after the built-in ones. Their findings go through the same
/// suppression (`.compliance-ignore`, inline markers, baseline) and into the same reports.
enum CustomRules {
    static func evaluate(_ rules: [CustomRule], context: ScanContext) -> [Finding] {
        var out: [Finding] = []
        for rule in rules {
            out += evaluate(rule, context: context)
        }
        return out
    }

    static func evaluate(_ rule: CustomRule, context: ScanContext) -> [Finding] {
        var out = RuleOutput(rule: rule.id, context: context)
        out.evidenceOverride = rule.evidence
        out.confidenceOverride = rule.confidence
        let title = "\(rule.guideline) \(rule.message)"

        guard let paths = searchedFiles(rule, context: context) else {
            out.skip("\(rule.guideline) \(rule.id) — nothing to search: \(missingScope(rule.scope))")
            return out.findings
        }
        let pattern = SourceSearch.pattern(rule.pattern)
        let hits = SourceSearch.hits(pattern, in: paths, files: context.files, ignoreCase: rule.ignoreCase, skipBinary: true)

        switch rule.expectation {
        case .present:
            guard !hits.isEmpty else {
                out.pass("\(title): no matches in \(paths.count) file(s)")
                return out.findings
            }
            for hit in hits.prefix(CustomRule.findingLimit) {
                report(rule.severity, title, file: hit.file, line: hit.line, into: &out)
                out.detail(hit.formatted)
            }
            if hits.count > CustomRule.findingLimit {
                out.detail("… \(hits.count - CustomRule.findingLimit) more matching line(s) not listed")
            }
        case .absent:
            if let first = hits.first {
                out.pass("\(title): found", file: first.file, line: first.line)
            } else {
                report(rule.severity, title, file: nil, line: nil, into: &out)
                out.detail("No line matches /\(rule.pattern)/ in \(paths.count) file(s) of \(rule.scope.rawValue)")
            }
        }
        return out.findings
    }

    static func report(_ severity: Severity, _ message: String, file: String?, line: Int?, into out: inout RuleOutput) {
        if severity == .fail {
            out.fail(message, file: file, line: line)
        } else {
            out.warn(message, file: file, line: line)
        }
    }

    /// The files a rule reads, in byte order, or nil when its part of the project is missing.
    static func searchedFiles(_ rule: CustomRule, context: ScanContext) -> [String]? {
        let found: [String]
        switch rule.scope {
        case .app:
            guard context.hasIOSDirectory else { return nil }
            found = context.appSources(includes: rule.files)
        case .repo:
            found = context.repoSources(includes: rule.files)
        case .storeAssets:
            guard context.hasStoreAssets else { return nil }
            found = context.files.grepFiles(from: [context.storeAssetsDirectory], includes: rule.files)
        }
        guard !rule.exclude.isEmpty else { return found }
        return found.filter { path in
            let relative = context.files.relativePath(path) ?? path
            return !rule.exclude.contains { globMatch($0, path) || globMatch($0, relative) }
        }
    }

    static func missingScope(_ scope: CustomRule.Scope) -> String {
        switch scope {
        case .app: return "no iOS source directory was found"
        case .repo: return "the repository has no files"
        case .storeAssets: return "no store assets folder was found"
        }
    }
}
