import Foundation

/// A check that did not run and has no finding of its own.
public struct CoverageGap: Sendable, Equatable {
    public let ruleID: String
    public let guideline: String
    public let reason: String

    public init(ruleID: String, guideline: String, reason: String) {
        self.ruleID = ruleID
        self.guideline = guideline
        self.reason = reason
    }

    var json: JSONValue {
        .object([
            JSONMember("rule_id", .string(ruleID)),
            JSONMember("guideline", .string(guideline)),
            JSONMember("status", .string("SKIP")),
            JSONMember("reason", .string(reason)),
        ])
    }
}

/// Collects coverage gaps while rules run concurrently.
public final class CoverageGaps: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [CoverageGap] = []

    public init() {}

    public func append(_ gaps: [CoverageGap]) {
        lock.lock()
        defer { lock.unlock() }
        storage += gaps
    }

    public var all: [CoverageGap] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// Which App Review Guideline sections the run covered, and how. Only section numbers and short
/// notes are kept here; no guideline text.
public enum Coverage {
    public static let allSections = [
        "1.0", "1.1", "1.1.1", "1.1.2", "1.1.3", "1.1.4", "1.1.5", "1.1.6", "1.1.7", "1.2", "1.2.1", "1.3", "1.4",
        "1.4.1", "1.4.2", "1.4.3", "1.4.4", "1.4.5", "1.5", "1.6", "1.7", "2.0", "2.1", "2.2", "2.3", "2.3.1", "2.3.2",
        "2.3.3", "2.3.4", "2.3.5", "2.3.6", "2.3.7", "2.3.8", "2.3.9", "2.3.10", "2.3.11", "2.3.12", "2.3.13", "2.3.14",
        "2.4", "2.4.1", "2.4.2", "2.4.3", "2.4.4", "2.4.5", "2.5", "2.5.1", "2.5.2", "2.5.3", "2.5.4", "2.5.5", "2.5.6",
        "2.5.7", "2.5.8", "2.5.9", "2.5.10", "2.5.11", "2.5.12", "2.5.13", "2.5.14", "2.5.15", "2.5.16", "2.5.17",
        "2.5.18", "2.5.19", "3.0", "3.1", "3.1.1", "3.1.2", "3.1.3", "3.1.4", "3.1.5", "3.2", "3.2.1", "3.2.2", "4.0",
        "4.1", "4.2", "4.2.1", "4.2.2", "4.2.3", "4.2.4", "4.2.5", "4.2.6", "4.2.7", "4.3", "4.4", "4.4.1", "4.4.2",
        "4.4.3", "4.5", "4.5.1", "4.5.2", "4.5.3", "4.5.4", "4.5.5", "4.5.6", "4.6", "4.7", "4.7.1", "4.7.2", "4.7.3",
        "4.7.4", "4.7.5", "4.8", "4.9", "4.10", "5.0", "5.1", "5.1.1", "5.1.2", "5.1.3", "5.1.4", "5.1.5", "5.2",
        "5.2.1", "5.2.2", "5.2.3", "5.2.4", "5.2.5", "5.3", "5.3.1", "5.3.2", "5.3.3", "5.3.4", "5.4", "5.5", "5.6",
        "5.6.1", "5.6.2", "5.6.3", "5.6.4",
    ]

    /// Sections outside the leaf denominator (category intros, reserved numbers, other platforms).
    public static let notCounted: Set<String> = [
        "1.0", "2.0", "3.0", "5.0", "2.5.7", "2.5.10", "4.2.4", "4.2.5", "4.4.3", "4.6", "2.4.3", "2.4.5",
    ]

    /// Sections only a person can judge, with the reason.
    public static let humanOnly: [(String, String)] = [
        ("1.1.7", "Requires current-event context and a human assessment of harmful exploitation."),
        ("1.7", "Requires evidence of incident reporting processes and developer conduct."),
        ("2.3.9", "Requires proof of rights and consent for supplied assets."),
        ("2.3.11", "Requires the actual preorder listing and release commitments."),
        ("2.3.13", "Requires the submitted in-app event and its external scheduling context."),
        ("2.3.14", "Creative assets (product page header and search result art, the header/ and search/ folders of the store assets) are not read by any check, so content, brand relevance and pricing claims need a human look."),
        ("2.5.3", "Requires malware analysis and external security evidence beyond this scanner."),
        ("4.1", "Requires comparison with other products and ownership evidence."),
        ("5.2.2", "Requires third-party service permissions and applicable agreements."),
        ("5.6.4", "Requires longitudinal product quality and developer conduct evidence."),
    ]

    /// Leaf sections: no other section nests under them, and they count.
    public static let leaves: [String] = allSections.filter { section in
        !allSections.contains { $0.hasPrefix(section + ".") } && !notCounted.contains(section)
    }

    static func stem(_ guideline: String) -> String {
        String(guideline.split(separator: "(", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    }

    static func sortedUnique(_ values: [String]) -> [String] {
        Array(Set(values)).sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
    }

    /// SKIP findings other than the modular-checks summary (`legacy_skip`).
    public static func legacySkipCount(_ findings: [Finding]) -> Int {
        findings.filter { $0.severity == .skip && $0.ruleID != RuleID.modularChecksNotAudited.rawValue }.count
    }

    /// The review routes that did not run: `deep` (the semantic review), `dynamic` (the simulator
    /// run) and `vision` (looking at screenshots, which the scan itself never does).
    static func notRunRoutes(runtimeRan: Bool, semanticRan: Bool) -> [String] {
        (semanticRan ? [] : ["deep"]) + (runtimeRan ? [] : ["dynamic"]) + ["vision"]
    }

    /// The `coverage_sections` object.
    public static func sections(findings: [Finding], gaps: [CoverageGap], runtimeRan: Bool = false, semanticRan: Bool = false) -> JSONValue {
        let leafSet = Set(leaves)
        let touched = sortedUnique(findings
            .filter { $0.severity == .warn || $0.severity == .fail }
            .map { stem($0.guideline) }
            .filter { leafSet.contains($0) })
        let legacy = legacySkipCount(findings)
        let skipped = sortedUnique((gaps.map(\.guideline) + findings.filter { $0.severity == .skip }.map(\.guideline))
            .map(stem)
            .filter { leafSet.contains($0) })
        return .object([
            JSONMember("denominator", .int(leaves.count)),
            JSONMember("touched", .int(touched.count)),
            JSONMember("touched_sections", .array(touched.map(JSONValue.string))),
            JSONMember("skip", .int(skipped.count)),
            JSONMember("skipped_sections", .array(skipped.map(JSONValue.string))),
            JSONMember("legacy_skip", .int(legacy)),
            JSONMember("gaps", .array(gaps.map(\.json))),
            JSONMember("human_only", .int(humanOnly.count)),
            JSONMember("human_only_sections", .object(humanOnly.map { JSONMember($0.0, .string($0.1)) })),
            JSONMember("not_run_routes", .array(notRunRoutes(runtimeRan: runtimeRan, semanticRan: semanticRan).map(JSONValue.string))),
            JSONMember("scope", .string("Static issue sections only (PASS excluded); SKIP counts unique leaf sections. Input-gap records remain separately visible.")),
        ])
    }
}
