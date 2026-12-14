import Crypto
import Foundation

/// One finding: what a check concluded, where, and how it is classified, plus `detail`, the
/// evidence lines printed under it.
public struct Finding: Sendable, Equatable {
    /// First 16 hex digits of SHA-256 over `rule|file|line|message`.
    public var id: String
    /// Rule id; empty for a record emitted outside any rule.
    public var ruleID: String
    public var severity: Severity
    /// First word of each message line: the guideline number.
    public var guideline: String
    public var message: String
    public var file: String?
    public var line: Int?
    public var evidence: EvidenceClass?
    public var confidence: Confidence?
    public var needsBuildVerification: Bool
    public var guidelineURL: String?
    public var resolvedBy: String?
    public var runtimeTarget: String?
    public var buildConfig: String?
    public var suppressed: Bool
    /// Why the finding was suppressed (`baseline`, `rule:<id>`, `rule-path:<id>:<glob>`, `inline`, `inline-above`). Not part of the JSON record.
    public var suppressionReason: String?
    public var detail: [String]
    /// The rulebook rule this finding answers to, when a rulebook was given (`--rulebook`).
    public var rulebook: RulebookEntry? = nil
    /// The waiver that takes this finding out of the verdict (`.app-review/waivers.yml`).
    public var waiver: Waiver? = nil
    /// The kind of check that produced it, in rulebook terms (`ipa` for the built app, `asc` for the
    /// App Store Connect listing): a rule's check of that kind sets the severity. Not part of the JSON record.
    public var checker: Rulebook.Checker? = nil
    /// The rulebook may not make it a FAIL: a `block` rule marks it high risk instead (a listing
    /// read from the live version, which only a new version can change). Not part of the JSON record.
    public var neverBlocks: Bool = false
    /// For a code-checker finding about a switch the shipped defaults may turn on: whether they do.
    /// Nil keeps the rulebook rule's own risk; false drops it, true marks it high risk. Not part of the JSON record.
    public var armed: Bool? = nil
    /// Lists the message shortens to their first items, in full (key → every item). Only the JSON
    /// record carries them, as `lists`.
    public var lists: [String: [String]] = [:]

    public init(
        ruleID: String,
        severity: Severity,
        message: String,
        file: String? = nil,
        line: Int? = nil,
        evidence: EvidenceClass? = nil,
        confidence: Confidence? = nil,
        buildConfig: String? = nil,
        runtimeTarget: String? = nil,
        resolvedBy: String? = nil,
        suppressionReason: String? = nil,
        detail: [String] = []
    ) {
        let blank = severity == .skip
        let guideline = Finding.guideline(of: message)
        self.id = Finding.identifier(rule: ruleID, file: file, line: line, message: message)
        self.ruleID = ruleID
        self.severity = severity
        self.guideline = guideline
        self.message = message
        self.file = file
        self.line = line
        // A SKIP reached no conclusion, so it carries no evidence class, confidence or runtime provenance.
        self.evidence = blank ? nil : evidence
        self.confidence = blank ? nil : confidence
        switch severity {
        case .pass, .skip, .resolved:
            self.needsBuildVerification = false
        case .fail, .warn:
            self.needsBuildVerification = Classification.needsBuildVerification(
                evidence: evidence, confidence: confidence, buildConfig: buildConfig
            )
        }
        self.guidelineURL = Finding.guidelineURL(for: guideline)
        self.resolvedBy = blank ? nil : resolvedBy
        self.runtimeTarget = blank ? nil : runtimeTarget
        self.buildConfig = blank ? nil : buildConfig
        self.suppressed = suppressionReason != nil
        self.suppressionReason = suppressionReason
        self.detail = detail
    }

    /// True for a FAIL or WARN that no one suppressed or waived.
    public var isLiveIssue: Bool {
        !suppressed && waiver == nil && (severity == .fail || severity == .warn)
    }

    /// `file:line`, `file`, or nil.
    public var location: String? {
        guard let file else { return nil }
        if let line { return "\(file):\(line)" }
        return file
    }

    /// A stable id for baselines: the first 16 hex digits of SHA-256 over `rule|file|line|message`.
    public static func identifier(rule: String, file: String?, line: Int?, message: String) -> String {
        let key = "\(rule)|\(file ?? "")|\(line.map(String.init) ?? "")|\(message)"
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { byte -> String in
            let value = String(byte, radix: 16)
            return value.count == 1 ? "0" + value : value
        }.joined()
        return String(hex.prefix(16))
    }

    /// The guideline number a message starts with: the first word of each line, joined by
    /// newlines, without trailing empty lines.
    public static func guideline(of message: String) -> String {
        var lines = message.lineSlices().map { line -> String in
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            return fields.first.map(String.init) ?? ""
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    public static let guidelinesBaseURL = "https://developer.apple.com/app-store/review/guidelines/"

    /// A deep link into the App Review Guidelines for a guideline number, or nil.
    /// `5.1.1(v)` links to `#5.1.1`; a category intro such as `4.0` links to `#4`.
    public static func guidelineURL(for guideline: String) -> String? {
        var stem = guideline
        if let paren = stem.firstIndex(of: "(") { stem = String(stem[..<paren]) }
        let parts = stem.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2,
              let first = parts.first, first.count == 1, let category = first.first, ("1"..."5").contains(category),
              parts.dropFirst().allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else { return nil }
        if parts.count == 2, parts[1] == "0" { stem = String(category) }
        return guidelinesBaseURL + "#" + stem
    }
}
