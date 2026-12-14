import Foundation

/// What the report says about its inputs.
public struct ReportInputs: Sendable {
    /// The directory or URL that was scanned.
    public var source: String
    public var includeRoots: [String]
    public var excludeGlobs: [String]
    /// The config file read, or nil when none was found.
    public var configFile: String?
    public var ignoreFileFound: Bool
    public var baselineFile: String?
    public var layout: Layout
    public var framework: FrameworkDetection
    public var generated: Date

    public init(
        source: String,
        includeRoots: [String] = [],
        excludeGlobs: [String] = [],
        configFile: String? = nil,
        ignoreFileFound: Bool = false,
        baselineFile: String? = nil,
        layout: Layout,
        framework: FrameworkDetection,
        generated: Date = Date()
    ) {
        self.source = source
        self.includeRoots = includeRoots
        self.excludeGlobs = excludeGlobs
        self.configFile = configFile
        self.ignoreFileFound = ignoreFileFound
        self.baselineFile = baselineFile
        self.layout = layout
        self.framework = framework
        self.generated = generated
    }
}

/// The human-readable report written by `-o report.md`.
public enum MarkdownReport {
    public static func render(_ report: Report, inputs: ReportInputs) -> String {
        var out: [String] = []
        let summary = report.summary

        out.append("# App Store compliance report")
        out.append("")
        out.append("**Verdict: \(icon(report.verdict)) \(report.verdict.rawValue)**. \(verdictReason(report))")
        out.append("")
        if let knowledge = report.knowledge, knowledge.wasGiven {
            out.append(knowledge.lines.map(escape).joined(separator: "<br>"))
            out.append("")
        }
        if let history = report.history {
            out.append(escape(HistoryReport.line(history)))
            out.append("")
        }
        if let leftOut = report.leftOutByRulebookOnly, !leftOut.isEmpty {
            out.append("With `--rulebook-only`, \(leftOut.count) check(s) no rulebook rule names were left out: \(leftOut.map(code).joined(separator: ", ")).")
            out.append("")
        }

        // Inputs
        out.append("## Inputs")
        out.append("")
        out.append("| Input | Value |")
        out.append("|:---|:---|")
        out.append("| Source | \(code(inputs.source)) |")
        let layout = inputs.layout
        out.append("| iOS source directory | \(codeOrDash(layout.iosSourceDirectory)) |")
        out.append("| Info.plist | \(codeOrDash(layout.infoPlist)) |")
        out.append("| Store assets | \(codeOrDash(layout.storeAssetsDirectory)) |")
        out.append("| String Catalog | \(codeOrDash(layout.xcstrings)) |")
        out.append("| Privacy manifest | \(codeOrDash(layout.privacyManifest)) |")
        out.append("| Locales | \(layout.locales.isEmpty ? "none" : layout.locales.map(code).joined(separator: ", ")) |")
        out.append("| Framework | \(inputs.framework.framework.rawValue)\(inputs.framework.signals.isEmpty ? "" : " (" + inputs.framework.signals.joined(separator: ", ") + ")") |")
        out.append("| Config | \(inputs.configFile.map(code) ?? "none (auto-detected layout)") |")
        out.append("| Ignore file | \(inputs.ignoreFileFound ? code(IgnoreFile.fileName) : "none") |")
        if let baseline = inputs.baselineFile { out.append("| Baseline | \(code(baseline)) |") }
        if !inputs.excludeGlobs.isEmpty { out.append("| Excluded | \(inputs.excludeGlobs.map(code).joined(separator: ", ")) |") }
        if !inputs.includeRoots.isEmpty { out.append("| Extra scan roots | \(inputs.includeRoots.map(code).joined(separator: ", ")) |") }
        out.append("| Generated | \(timestamp(inputs.generated)) by \(report.tool) \(report.version) |")
        out.append("")

        // Summary
        out.append("## Summary")
        out.append("")
        out.append("| Result | Count |")
        out.append("|:---|---:|")
        out.append("| Failures | \(summary.fail) |")
        out.append("| Warnings | \(summary.warn) |")
        out.append("| Passed | \(summary.pass) |")
        out.append("| Not audited | \(summary.notAudited) |")
        out.append("| Suppressed | \(summary.suppressed) |")
        if summary.baseline > 0 { out.append("| Matched the baseline | \(summary.baseline) |") }
        if summary.waived > 0 { out.append("| Waived | \(summary.waived) |") }
        out.append("| Needs build verification | \(summary.needsBuildVerification) |")
        out.append("")
        out.append("Failures and warnings by confidence: validator-blocking \(summary.validatorBlocking), review-risk \(summary.reviewRisk), judgment-call \(summary.judgmentCall), unclassified \(summary.unclassified).")
        out.append("")

        // Failures
        let failures = report.findings(.fail)
        if !failures.isEmpty {
            out.append("## Failures")
            out.append("")
            for finding in failures { out += block(finding) }
        }

        // High-risk warnings first: the rulebook marks them as ones Apple has rejected apps for.
        let allWarnings = report.findings(.warn)
        let highRisk = allWarnings.filter { $0.rulebook?.highRisk == true }
        if !highRisk.isEmpty {
            out.append("## Warnings, high risk")
            out.append("")
            for finding in highRisk { out += block(finding) }
        }

        // Warnings, grouped by guideline in first-seen order
        let warnings = allWarnings.filter { $0.rulebook?.highRisk != true }
        if !warnings.isEmpty {
            out.append("## Warnings")
            out.append("")
            var order: [String] = []
            var groups: [String: [Finding]] = [:]
            for finding in warnings {
                let key = guidelineKey(finding.guideline)
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(finding)
            }
            for key in order {
                let url = Finding.guidelineURL(for: key)
                out.append("### Guideline \(url.map { "[\(key)](\($0))" } ?? escape(key))")
                out.append("")
                for finding in groups[key] ?? [] { out += block(finding, heading: false) }
            }
        }

        // Not audited
        let skipped = report.findings.filter { $0.severity == .skip }
        if !skipped.isEmpty {
            out.append("## Not audited")
            out.append("")
            out.append("These checks could not run. They never change the verdict, but a clean result does not cover them.")
            out.append("")
            for finding in skipped {
                let rule = finding.ruleID.isEmpty ? "" : " (\(code(finding.ruleID)))"
                let acknowledged = finding.suppressed ? " *Acknowledged in \(IgnoreFile.fileName).*" : ""
                out.append("- \(escape(finding.message))\(rule)\(acknowledged)")
                for line in finding.detail { out.append("  - \(escape(line))") }
            }
            out.append("")
        }

        // Waived: still listed, out of the verdict until the waiver expires.
        let waived = report.findings.filter { $0.waiver != nil && !$0.suppressed && ($0.severity == .fail || $0.severity == .warn) }
        if let waivers = report.waivers, !waived.isEmpty || !waivers.ignored.isEmpty {
            out.append("## Waived")
            out.append("")
            out.append("Waived in \(code(waivers.path)). These leave the verdict until the waiver expires.")
            out.append("")
            for finding in waived {
                guard let waiver = finding.waiver else { continue }
                out.append("- \(finding.severity.rawValue): \(escape(finding.message)) (\(code(finding.ruleID)))")
                out.append("  - \(escape(waiver.reason)), approved by \(escape(waiver.approvedBy)), expires \(waiver.expires)")
            }
            for ignored in waivers.ignored {
                out.append("- Not applied: the waiver for \(code(ignored.entry)), \(escape(ignored.why))")
            }
            out.append("")
        }

        // Suppressed issues
        let suppressedIssues = report.findings.filter { $0.suppressed && ($0.severity == .fail || $0.severity == .warn) }
        if !suppressedIssues.isEmpty {
            out.append("<details><summary>\(suppressedIssues.count) suppressed issue(s)</summary>")
            out.append("")
            for finding in suppressedIssues {
                let reason = finding.suppressionReason == "baseline" ? "baseline" : (finding.suppressionReason ?? "suppressed")
                out.append("- \(finding.severity.rawValue): \(escape(finding.message)) (\(code(finding.ruleID)), \(escape(reason)))")
            }
            out.append("")
            out.append("</details>")
            out.append("")
        }

        // Resolved by built-app checks
        let resolvedIssues = report.findings.filter { $0.severity == .resolved }
        if !resolvedIssues.isEmpty {
            out.append("<details><summary>\(resolvedIssues.count) resolved by built-app check(s)</summary>")
            out.append("")
            for finding in resolvedIssues {
                let by = finding.resolvedBy.map { "resolved by \(code($0))" } ?? "resolved"
                out.append("- \(escape(finding.message)) (\(code(finding.ruleID)), \(by))")
            }
            out.append("")
            out.append("</details>")
            out.append("")
        }

        // Passed
        let passed = report.findings(.pass)
        if !passed.isEmpty {
            out.append("## Passed")
            out.append("")
            out.append("<details><summary>\(passed.count) check(s) passed</summary>")
            out.append("")
            for finding in passed { out.append("- \(escape(finding.message))") }
            out.append("")
            out.append("</details>")
            out.append("")
        }

        // Semantic review
        if let review = report.semanticReview {
            out += semanticReview(review)
        }

        // Coverage
        if let coverage = report.coverageSections {
            out.append("## Guideline coverage")
            out.append("")
            let denominator = coverage["denominator"]?.intValue ?? 0
            let touched = coverage["touched"]?.intValue ?? 0
            let skip = coverage["skip"]?.intValue ?? 0
            let humanOnly = coverage["human_only"]?.intValue ?? 0
            out.append("Static checks raised an issue in \(touched) of \(denominator) guideline sections; \(skip) could not be audited; \(humanOnly) need a human reviewer.")
            out.append("")
        }

        // Footer
        out.append("---")
        out.append("")
        out.append("Generated by `appitool compliance check` \(report.version). Guideline text is not included; each guideline links to Apple's live App Review Guidelines.")
        out.append("")
        return out.joined(separator: "\n")
    }

    // MARK: Pieces

    /// The advisory semantic review: counts, each finding with its explanation, then the rest folded.
    static func semanticReview(_ review: SemanticReview.Review) -> [String] {
        var lines = ["## Semantic review (advisory)", ""]
        let by = review.reviewer.map { " by \(escape($0))" } ?? ""
        let answered = review.results.count - review.count(.notRun)
        lines.append("\(answered) of \(review.results.count) checks answered\(by). These answers don't change the verdict.")
        lines.append("")
        lines.append("| Outcome | Checks |")
        lines.append("| --- | --- |")
        for outcome in SemanticReview.Outcome.allCases where review.count(outcome) > 0 {
            lines.append("| \(outcome.label) | \(review.count(outcome)) |")
        }
        lines.append("")
        for result in review.findings {
            lines.append("### \(result.check.guideline) \(escape(result.summary.isEmpty ? result.check.question : result.summary))")
            lines.append("")
            var facts = ["Check \(code(result.check.key))"]
            if !result.evidence.isEmpty { facts.append("at " + result.evidence.map(code).joined(separator: ", ")) }
            lines.append(facts.joined(separator: " · "))
            if !result.explanation.isEmpty {
                lines.append("")
                lines.append(escape(result.explanation))
            }
            lines.append("")
        }
        let others = review.results.filter { $0.outcome != .finding }
        if !others.isEmpty {
            lines.append("<details><summary>\(others.count) other check(s)</summary>")
            lines.append("")
            for result in others {
                let note = result.note.map { " (\(escape($0)))" } ?? ""
                let summary = result.summary.isEmpty ? "" : ": \(escape(result.summary))"
                lines.append("- \(result.outcome.label) · \(result.check.guideline) \(code(result.check.key))\(summary)\(note)")
            }
            lines.append("")
            lines.append("</details>")
            lines.append("")
        }
        return lines
    }

    static func block(_ finding: Finding, heading: Bool = true) -> [String] {
        var lines: [String] = []
        if heading {
            lines.append("### \(escape(finding.message))")
            lines.append("")
        } else {
            lines.append("- **\(escape(finding.message))**")
        }
        var facts: [String] = []
        if !finding.ruleID.isEmpty { facts.append("Rule \(code(finding.ruleID))") }
        if let label = Classification.label(evidence: finding.evidence, confidence: finding.confidence, buildConfig: finding.buildConfig) {
            facts.append(label)
        }
        if let location = finding.location { facts.append("at \(code(location))") }
        if heading, let url = finding.guidelineURL { facts.append("[guideline \(finding.guideline)](\(url))") }
        if let entry = finding.rulebook {
            facts.append("rulebook \(code(entry.id)): \(entry.severity.rawValue)\(entry.highRisk ? ", high risk" : "")")
        }
        let indent = heading ? "" : "  "
        if !facts.isEmpty { lines.append("\(indent)\(heading ? "" : "- ")\(facts.joined(separator: " · "))") }
        if let entry = finding.rulebook {
            if heading { lines.append("") }
            lines.append("\(indent)\(heading ? "" : "- ")Fix: \(escapeRuleText(entry.fix))")
            if let latest = entry.latestRejection {
                if heading { lines.append("") }
                lines.append("\(indent)\(heading ? "" : "- ")Rejected before: \(entry.history.count) time(s), latest \(latest)")
            }
        }
        if !finding.detail.isEmpty {
            if heading { lines.append("") }
            lines.append("\(indent)```text")
            for line in finding.detail { lines.append(indent + line) }
            lines.append("\(indent)```")
        }
        lines.append("")
        return lines
    }

    static func verdictReason(_ report: Report) -> String {
        let summary = report.summary
        switch report.verdict {
        case .red:
            return "\(summary.fail) failure(s) would likely block the upload or the review."
        case .yellow:
            return "No failures, but \(summary.warn) warnings (\(Verdict.yellowWarnMinimum) or more) need a look before you submit."
        case .green:
            let warn = summary.warn == 0 ? "no warnings" : "\(summary.warn) warning(s)"
            return "No failures and \(warn)." + (summary.notAudited > 0 ? " \(summary.notAudited) check(s) could not be audited." : "")
        }
    }

    static func icon(_ verdict: Verdict) -> String {
        switch verdict {
        case .green: return "🟢"
        case .yellow: return "🟡"
        case .red: return "🔴"
        }
    }

    /// `5.1.1(v)` and `5.1.1` group together.
    static func guidelineKey(_ guideline: String) -> String {
        guard let paren = guideline.firstIndex(of: "(") else { return guideline }
        return String(guideline[..<paren])
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    static func code(_ value: String) -> String {
        "`" + value.replacingOccurrences(of: "`", with: "'") + "`"
    }

    static func codeOrDash(_ value: String) -> String {
        value.isEmpty ? "not found" : code(value)
    }

    /// Rule text from a rulebook: as `escape`, and links in brackets cannot form either. Backticks,
    /// `*` and `_` stay, so a fix can still show code.
    static func escapeRuleText(_ value: String) -> String {
        escape(value)
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }

    /// Keeps message text from turning into HTML or table syntax.
    static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
