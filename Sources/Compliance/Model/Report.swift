import Foundation

/// Run totals.
public struct Summary: Sendable, Equatable {
    /// Live (not suppressed) counts.
    public var fail = 0
    public var warn = 0
    public var pass = 0
    /// Every suppressed record, baseline matches included.
    public var suppressed = 0
    /// Records suppressed because they matched `--baseline`.
    public var baseline = 0
    /// Live FAIL + WARN by confidence.
    public var validatorBlocking = 0
    public var reviewRisk = 0
    public var judgmentCall = 0
    public var unclassified = 0
    /// Live FAIL + WARN that still need the built product to confirm them.
    public var needsBuildVerification = 0
    /// Every SKIP, suppressed ones included: acknowledging a gap signs it, it does not close it.
    public var notAudited = 0
    /// FAIL + WARN taken out of the verdict by a waiver; not counted in `fail` or `warn`.
    public var waived = 0

    public init() {}

    public init(findings: [Finding]) {
        for finding in findings {
            if finding.suppressed {
                suppressed += 1
                if finding.suppressionReason == "baseline" { baseline += 1 }
            } else if finding.waiver != nil, finding.severity == .fail || finding.severity == .warn {
                waived += 1
            } else {
                switch finding.severity {
                case .fail: fail += 1
                case .warn: warn += 1
                case .pass: pass += 1
                case .skip, .resolved: break
                }
                if finding.severity == .fail || finding.severity == .warn {
                    switch finding.confidence {
                    case .validatorBlocking: validatorBlocking += 1
                    case .reviewRisk: reviewRisk += 1
                    case .judgmentCall: judgmentCall += 1
                    case nil: unclassified += 1
                    }
                    if finding.needsBuildVerification { needsBuildVerification += 1 }
                }
            }
            if finding.severity == .skip { notAudited += 1 }
        }
    }
}

/// The result of one run: findings in scan order, the totals and the verdict.
public struct Report: Sendable {
    public static let toolName = "appitool-compliance"

    public var tool: String
    public var version: String
    public var verdict: Verdict
    public var summary: Summary
    public var findings: [Finding]
    /// Guideline coverage per section, added when the coverage pass runs.
    public var coverageSections: JSONValue?
    /// The imported semantic review: advisory, so it counts toward nothing above.
    public var semanticReview: SemanticReview.Review?
    /// Which rulebook the run used; nil when the caller did not say.
    public var knowledge: Knowledge?
    /// The project's waivers file, when it has one.
    public var waivers: WaiverFile?
    /// With `--rulebook-only`, the rule ids left out because no rulebook rule names them; nil otherwise.
    public var leftOutByRulebookOnly: [String]?
    /// What the `--gitleaks-report` file held; nil when none was given.
    public var history: HistoryReport.Read?

    public init(findings: [Finding], version: String, tool: String = Report.toolName, coverageSections: JSONValue? = nil) {
        let summary = Summary(findings: findings)
        self.tool = tool
        self.version = version
        self.findings = findings
        self.summary = summary
        self.verdict = Verdict(liveFailures: summary.fail, liveWarnings: summary.warn)
        self.coverageSections = coverageSections
    }

    public func findings(_ severity: Severity, live: Bool = true) -> [Finding] {
        findings.filter { $0.severity == severity && (!live || (!$0.suppressed && $0.waiver == nil)) }
    }
}
