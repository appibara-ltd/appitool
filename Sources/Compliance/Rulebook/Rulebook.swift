import Foundation
import Yams

/// A rulebook: one rule per file, with the guideline, a severity, the fix and the App Review
/// rejections behind it. appitool ships none; one is read from the folder given with `--rulebook`,
/// whose `version.json` says which version of the rules it holds.
///
/// A folder is used whole or not at all only for problems that make it unreadable: a file that does
/// not match the schema, a limit exceeded, or a word list with no real word in it. Otherwise it is
/// used rule by rule: a finding whose rule the folder lacks keeps appitool's own severity and text,
/// and the report names the missing rules.
public struct Rulebook: Sendable, Equatable {
    public enum Severity: String, Sendable, Codable, Equatable {
        case block
        case warn
    }

    /// Who checks a rule, as the rule file names it.
    public enum Checker: String, Sendable, Codable, Equatable, CaseIterable {
        case precheck, ipa, asc, claude, sim, code
    }

    /// One App Review rejection the rule records. Only the date is required: the app and the
    /// developer account are notes for the team and are copied to the JSON report when set.
    public struct History: Sendable, Codable, Equatable {
        public var app: String?
        public var account: String?
        /// `YYYY-MM-DD`.
        public var date: String
        public var build: String?
    }

    public struct Check: Sendable, Codable, Equatable {
        public var by: Checker
        public var ref: String?
        public var ask: String?
        public var flowStep: String?
        public var severity: Severity?

        enum CodingKeys: String, CodingKey {
            case by, ref, ask, severity
            case flowStep = "flow_step"
        }
    }

    public struct Rule: Sendable, Codable, Equatable {
        public var id: String
        public var guideline: String
        public var title: String
        public var severity: Severity
        public var history: [History]
        public var sources: [String]?
        public var appleSays: String?
        public var checks: [Check]
        public var fix: String
        /// `high` or nil.
        public var risk: String?
        public var terms: [String]?

        enum CodingKeys: String, CodingKey {
            case id, guideline, title, severity, history, sources, checks, fix, risk, terms
            case appleSays = "apple_says"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            guideline = try container.decode(String.self, forKey: .guideline)
            title = try container.decode(String.self, forKey: .title)
            severity = try container.decode(Severity.self, forKey: .severity)
            history = try container.decodeIfPresent([History].self, forKey: .history) ?? []
            sources = try container.decodeIfPresent([String].self, forKey: .sources)
            appleSays = try container.decodeIfPresent(String.self, forKey: .appleSays)
            checks = try container.decode([Check].self, forKey: .checks)
            fix = try container.decode(String.self, forKey: .fix)
            risk = try container.decodeIfPresent(String.self, forKey: .risk)
            terms = try container.decodeIfPresent([String].self, forKey: .terms)
        }

        public init(
            id: String, guideline: String, title: String, severity: Severity, history: [History] = [],
            checks: [Check], fix: String, risk: String? = nil, terms: [String]? = nil
        ) {
            self.id = id
            self.guideline = guideline
            self.title = title
            self.severity = severity
            self.history = history
            self.checks = checks
            self.fix = fix
            self.risk = risk
            self.terms = terms
        }

        public var isHighRisk: Bool { risk == "high" }
    }

    /// Why a folder was not used. The message names the file and the problem.
    public struct LoadError: Error, Sendable, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    public static let maxFiles = 200
    public static let maxFileCharacters = 20_000
    public static let maxTotalBytes = 2 * 1024 * 1024
    public static let versionFileName = "version.json"
    static let ruleExtensions: Set<String> = ["yaml", "yml", "json"]

    public var rules: [Rule]
    /// From `version.json`; nil when the folder has none or it cannot be read.
    public var version: Int?
    public var snapshotID: String?
    /// The folder, as the report names it.
    public var location: String
    /// Problems that did not stop the folder from being used (an unreadable `version.json`).
    public var notices: [String]

    public init(rules: [Rule], version: Int? = nil, snapshotID: String? = nil, location: String = "", notices: [String] = []) {
        self.rules = rules
        self.version = version
        self.snapshotID = snapshotID
        self.location = location
        self.notices = notices
    }

    public func rule(_ id: String) -> Rule? {
        rules.first { $0.id == id }
    }

    // MARK: Loading

    /// Reads a rulebook folder: every `.yaml`, `.yml` or `.json` file but `version.json` is one rule.
    public static func load(directory: URL, location: String? = nil) -> Result<Rulebook, LoadError> {
        let fm = FileManager.default
        let name = location ?? directory.path
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failure(LoadError("\(name) is not a folder"))
        }
        guard let entries = try? fm.contentsOfDirectory(atPath: directory.path) else {
            return .failure(LoadError("\(name) could not be read"))
        }
        let ruleFiles = entries
            .filter { ruleExtensions.contains(($0 as NSString).pathExtension.lowercased()) && $0 != versionFileName }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var files: [(name: String, text: String)] = []
        for file in ruleFiles {
            guard let data = fm.contents(atPath: directory.appendingPathComponent(file).path) else {
                return .failure(LoadError("\(file) could not be read"))
            }
            guard let text = String(data: data, encoding: .utf8) else {
                return .failure(LoadError("\(file) is not UTF-8 text"))
            }
            files.append((file, text))
        }
        let versionData = fm.contents(atPath: directory.appendingPathComponent(versionFileName).path)
        return parse(files: files, versionFile: versionData, location: name)
    }

    /// Builds a rulebook from rule files held in memory (file name → text).
    public static func parse(files: [(name: String, text: String)], versionFile: Data?, location: String) -> Result<Rulebook, LoadError> {
        if files.isEmpty { return .failure(LoadError("\(location) has no rule files (.yaml, .yml or .json)")) }
        if files.count > maxFiles { return .failure(LoadError("\(location) has \(files.count) rule files, more than \(maxFiles)")) }
        let total = files.reduce(0) { $0 + $1.text.utf8.count }
        if total > maxTotalBytes { return .failure(LoadError("\(location) holds \(total) bytes of rules, more than \(maxTotalBytes)")) }

        var rules: [Rule] = []
        var seen: Set<String> = []
        for file in files {
            if file.text.count > maxFileCharacters {
                return .failure(LoadError("\(file.name) has more than \(maxFileCharacters) characters"))
            }
            let rule: Rule
            do {
                rule = try decode(file.text, json: (file.name as NSString).pathExtension.lowercased() == "json")
            } catch {
                return .failure(LoadError("\(file.name) does not match the rule schema (\(describe(error)))"))
            }
            if let problem = validate(rule, fileName: file.name) {
                return .failure(LoadError("\(file.name): \(problem)"))
            }
            if !seen.insert(rule.id).inserted {
                return .failure(LoadError("\(file.name): rule \(rule.id) is defined twice"))
            }
            rules.append(rule)
        }

        var rulebook = Rulebook(rules: rules, location: location)
        if let versionFile {
            if let parsed = parseVersion(versionFile) {
                rulebook.version = parsed.version
                rulebook.snapshotID = parsed.snapshotID
            } else {
                rulebook.notices.append("\(location)/\(versionFileName) is not {\"version\": n, \"snapshotId\": \"s-…\"}; the version is not recorded")
            }
        }
        return .success(rulebook)
    }

    static func decode(_ text: String, json: Bool) throws -> Rule {
        if json {
            return try JSONDecoder().decode(Rule.self, from: Data(text.utf8))
        }
        return try YAMLDecoder().decode(Rule.self, from: text)
    }

    /// The first problem with a decoded rule, or nil.
    static func validate(_ rule: Rule, fileName: String) -> String? {
        if rule.id.isEmpty || !rule.id.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }) {
            return "id must be lower-case letters, digits and hyphens"
        }
        if (fileName as NSString).deletingPathExtension != rule.id {
            return "id \"\(rule.id)\" must match the file name"
        }
        for (field, value) in [("guideline", rule.guideline), ("title", rule.title), ("fix", rule.fix)] where value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(field) is empty"
        }
        if rule.checks.isEmpty { return "checks is empty" }
        if let risk = rule.risk, risk != "high" { return "risk must be \"high\" when set" }
        for entry in rule.history where !isDate(entry.date) {
            return "history date \"\(entry.date)\" is not YYYY-MM-DD"
        }
        if let terms = rule.terms {
            if terms.isEmpty { return "terms is an empty word list" }
            if let bad = terms.first(where: { !hasWord($0) }) {
                return "term \"\(bad)\" has no letter or digit"
            }
        }
        return nil
    }

    static func isDate(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2 else { return false }
        return parts.allSatisfy { $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    /// Whether a term has a word in it: a piece (split on spaces and hyphens) with a letter or digit.
    /// A term of marks only would match wherever the mark stands in ordinary text.
    static func hasWord(_ term: String) -> Bool {
        term.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
            .contains { $0.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) } }
    }

    static func parseVersion(_ data: Data) -> (version: Int, snapshotID: String)? {
        guard let value = try? JSONValue.parse(data) else { return nil }
        guard let version = value["version"]?.intValue, (1...1_000_000).contains(version),
              let snapshot = value["snapshotId"]?.stringValue, isSnapshotID(snapshot)
        else { return nil }
        return (version, snapshot)
    }

    static func isSnapshotID(_ value: String) -> Bool {
        guard value.hasPrefix("s-") else { return false }
        let hex = value.dropFirst(2)
        return (8...64).contains(hex.count) && hex.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _):
            return "missing \(key.stringValue)"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            return "wrong type at \(path(context.codingPath))"
        case DecodingError.dataCorrupted(let context):
            return context.codingPath.isEmpty ? "not valid YAML or JSON" : "bad value at \(path(context.codingPath))"
        default:
            return "not valid YAML or JSON"
        }
    }

    static func path(_ keys: [any CodingKey]) -> String {
        keys.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
    }

    // MARK: Applying to findings

    /// appitool's rule ids whose findings a rulebook judges: a rule answers to one of them by having
    /// the same id, or by naming it as the `ref` of one of its checks. appitool knows no rulebook ids of
    /// its own; this list only says which of its checks a rulebook is expected to cover.
    public static let expectedRules: [String] = [
        RuleID.purposeStringEmpty, .bannedContentTerms, .otaUpdatesEnabled, .remoteFeatureSwitch, .debugMenuInProd,
        .eulaLinkMissing, .thirdPartyAIBrandInMetadata, .openIssueOnApp,
        .redeemCodeOutsideIAP, .paywallCloseDelayed, .purchaseWithoutDeliberateTap, .ratingPageWithoutAction,
        .ratingPromptFirstSession, .credentialsToThirdParties, .paywallPriceProminence, .purchasePromptAfterDecline,
        .reviewMode, .customReviewPrompt, .ratingSentimentFilter, .paywallTrialEmphasis, .subscriptionLinksRestore,
        .subscriptionEULAMetadata, .supportPrivacyURL, .demoAccount, .executableCodeDownload, .aiProviderConsent,
        .permissionPrimingCTA, .usageDescriptionCrosscheck, .artifactExecutableLoading, .metaDemoAccount,
    ].map(\.rawValue).sorted()

    /// Rules matched by their own id whose findings still stay a WARN whatever the rule says. Telling
    /// the review build apart is found from code shapes, so it is a reason to look, not proof; a
    /// credential in the git history does not change the build App Review sees.
    public static let warnOnlyRules: Set<String> = [RuleID.reviewMode.rawValue, RuleID.credentialsInHistory.rawValue]

    /// The rules whose `terms` word lists the built-app and listing checks read.
    public static let bannedTermsRule = RuleID.bannedContentTerms.rawValue
    public static let aiBrandTermsRule = RuleID.thirdPartyAIBrandInMetadata.rawValue

    /// The expected appitool rule ids no rule of this rulebook answers to, sorted.
    public var missingRules: [String] {
        Self.expectedRules.filter { !covers(ruleID: $0) }
    }

    /// The rule that names `ruleID` as the `ref` of one of its checks.
    func referencing(_ ruleID: String) -> Rule? {
        rules.first { $0.checks.contains { $0.ref == ruleID } }
    }

    /// The rule a finding answers to, or nil: a rule whose check names the finding's id as its `ref`
    /// (`{ by: precheck, ref: custom-review-prompt }`), else the rule with the finding's own id.
    ///
    /// A finding matched through `ref` keeps appitool's own severity, whatever the rule file says: the
    /// rule covers it, but under another id. `support-privacy-url` reports both the support URL and the
    /// privacy policy URL; only its privacy policy finding answers through `ref`.
    /// A match by id takes the severity of the rule's check of `checker` (`{ by: ipa, severity: warn }`)
    /// when there is one, else the rule's.
    public func entry(forRuleID ruleID: String, message: String, checker: Checker? = nil) -> RulebookEntry? {
        guard !ruleID.isEmpty else { return nil }
        let privacyOnly = ruleID == RuleID.supportPrivacyURL.rawValue && message.range(of: "privacy", options: .caseInsensitive) == nil
        if !privacyOnly, let matched = referencing(ruleID) {
            return RulebookEntry(rule: matched, severity: .warn, viaRef: true)
        }
        if let matched = rule(ruleID) {
            let checkSeverity = checker.flatMap { checker in matched.checks.first { $0.by == checker }?.severity }
            return RulebookEntry(rule: matched, severity: checkSeverity ?? matched.severity, viaRef: false)
        }
        return nil
    }

    /// Attaches the rule to each FAIL and WARN it answers to. A finding of the rule's own id takes the
    /// rule's severity: `block` makes it a FAIL, `warn` a WARN. A finding matched through `ref` keeps appitool's.
    public func annotate(_ findings: [Finding]) -> [Finding] {
        findings.map { finding in
            guard finding.severity == .fail || finding.severity == .warn else { return finding }
            var annotated = finding
            annotated.rulebook = entry(forRuleID: finding.ruleID, message: finding.message, checker: finding.checker)
            if finding.checker == .code || Self.warnOnlyRules.contains(finding.ruleID) {
                // Code findings and warn-only rules are pattern heuristics: always a WARN. A switch the shipped defaults
                // do not turn on is not high risk.
                if let armed = finding.armed { annotated.rulebook?.highRisk = armed }
                return annotated
            }
            if var entry = annotated.rulebook, !entry.viaRef {
                if finding.neverBlocks, entry.severity == .block {
                    // Flag it, don't block on it.
                    entry.severity = .warn
                    entry.highRisk = true
                    annotated.rulebook = entry
                }
                annotated.severity = entry.severity == .block ? .fail : .warn
            }
            return annotated
        }
    }

    /// Whether a rule of this rulebook names an appitool rule id: by its own id or a check's `ref`.
    public func covers(ruleID: String) -> Bool {
        guard !ruleID.isEmpty else { return false }
        return rule(ruleID) != nil || referencing(ruleID) != nil
    }

    /// `--rulebook-only`: the findings of rules this rulebook names, plus every SKIP (a gap stays a
    /// gap), and the ids of the rules left out.
    public func restrict(_ findings: [Finding]) -> (kept: [Finding], leftOut: [String]) {
        var leftOut: Set<String> = []
        let kept = findings.filter { finding in
            if finding.severity == .skip || covers(ruleID: finding.ruleID) { return true }
            if !finding.ruleID.isEmpty { leftOut.insert(finding.ruleID) }
            return false
        }
        return (kept, leftOut.sorted())
    }
}

/// What a finding carries from its rulebook rule.
public struct RulebookEntry: Sendable, Equatable {
    public var id: String
    public var title: String
    public var guideline: String
    /// The rule's severity for this finding: always `warn` when matched through `ref`.
    public var severity: Rulebook.Severity
    public var highRisk: Bool
    public var fix: String
    public var history: [Rulebook.History]
    /// Matched through a check's `ref` rather than the rule's own id.
    public var viaRef: Bool

    public init(rule: Rulebook.Rule, severity: Rulebook.Severity, viaRef: Bool) {
        id = rule.id
        title = rule.title
        guideline = rule.guideline
        self.severity = severity
        highRisk = rule.isHighRisk
        fix = rule.fix
        history = rule.history
        self.viaRef = viaRef
    }

    /// The newest rejection date, or nil.
    public var latestRejection: String? {
        history.map(\.date).max()
    }
}

/// Which rulebook a run used, for the report and the console.
public struct Knowledge: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// No `--rulebook` (or config `rulebook`) was given.
        case none
        /// The folder was read and used.
        case folder(String)
        /// The folder was given but not used, with the reason.
        case rejected(String, reason: String)
    }

    public var source: Source
    public var version: Int?
    public var snapshotID: String?
    /// Rules appitool's checks answer to that the folder lacks.
    public var missing: [String]

    public init(source: Source, version: Int? = nil, snapshotID: String? = nil, missing: [String] = []) {
        self.source = source
        self.version = version
        self.snapshotID = snapshotID
        self.missing = missing
    }

    public init(rulebook: Rulebook) {
        self.init(source: .folder(rulebook.location), version: rulebook.version, snapshotID: rulebook.snapshotID, missing: rulebook.missingRules)
    }

    /// True when a rulebook was asked for, used or not.
    public var wasGiven: Bool { source != .none }

    /// One or two lines: which rulebook, and the rules it lacks.
    public var lines: [String] {
        switch source {
        case .none:
            return ["Knowledge: none, no --rulebook given."]
        case .rejected(let location, let reason):
            return ["Knowledge: none, the rulebook \(location) was not used: \(reason)."]
        case .folder(let location):
            let version = version.map { v in "version \(v)" + (snapshotID.map { " (\($0))" } ?? "") } ?? "version not recorded"
            var lines = ["Knowledge: \(version), from \(location)."]
            if !missing.isEmpty { lines.append("Not in the rulebook: \(missing.joined(separator: ", ")).") }
            return lines
        }
    }

    public var json: JSONValue {
        var members: [JSONMember] = []
        switch source {
        case .none:
            members.append(JSONMember("source", .string("none")))
        case .folder(let location):
            members.append(JSONMember("source", .string("folder")))
            members.append(JSONMember("location", .string(location)))
        case .rejected(let location, let reason):
            members.append(JSONMember("source", .string("rejected")))
            members.append(JSONMember("location", .string(location)))
            members.append(JSONMember("reason", .string(reason)))
        }
        members.append(JSONMember("version", .optional(version)))
        members.append(JSONMember("snapshot_id", .optional(snapshotID)))
        members.append(JSONMember("missing", .array(missing.map(JSONValue.string))))
        return .object(members)
    }
}
