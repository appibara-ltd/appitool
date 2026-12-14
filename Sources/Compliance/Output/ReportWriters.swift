import Foundation

/// Output formats for `-o` / `--format`.
public enum ReportFormat: String, Sendable, CaseIterable {
    case markdown = "md"
    case json
    case sarif

    /// The format an output path's extension implies (`.md`, `.json`, `.sarif`), or nil.
    public static func forPath(_ path: String) -> ReportFormat? {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "md", "markdown": return .markdown
        case "json": return .json
        case "sarif": return .sarif
        default: return nil
        }
    }
}

/// The JSON report: run totals, verdict and every finding with its `detail` lines.
public enum JSONEnvelope {
    public static func render(_ report: Report) -> String {
        envelope(report).serialized() + "\n"
    }

    public static func envelope(_ report: Report) -> JSONValue {
        let summary = report.summary
        var members: [JSONMember] = [
            JSONMember("tool", .string(report.tool)),
            JSONMember("version", .string(report.version)),
            JSONMember("verdict", .string(report.verdict.rawValue)),
            JSONMember("summary", .object([
                JSONMember("fail", .int(summary.fail)),
                JSONMember("warn", .int(summary.warn)),
                JSONMember("pass", .int(summary.pass)),
                JSONMember("suppressed", .int(summary.suppressed)),
                JSONMember("baseline", .int(summary.baseline)),
                JSONMember("by_confidence", .object([
                    JSONMember("validator-blocking", .int(summary.validatorBlocking)),
                    JSONMember("review-risk", .int(summary.reviewRisk)),
                    JSONMember("judgment-call", .int(summary.judgmentCall)),
                    JSONMember("unclassified", .int(summary.unclassified)),
                ])),
                JSONMember("needs_build_verification", .int(summary.needsBuildVerification)),
                JSONMember("not_audited", .int(summary.notAudited)),
            ])),
            JSONMember("findings", .array(report.findings.map(record))),
        ]
        if let coverage = report.coverageSections {
            members.append(JSONMember("coverage_sections", coverage))
        }
        if let review = report.semanticReview {
            members.append(JSONMember("semantic_review", semanticReview(review)))
        }
        // Only when a rulebook was asked for, so a run without one prints what it always did.
        if let knowledge = report.knowledge, knowledge.wasGiven {
            members.append(JSONMember("knowledge", knowledge.json))
        }
        if let leftOut = report.leftOutByRulebookOnly {
            members.append(JSONMember("rulebook_only", .object([JSONMember("left_out", .array(leftOut.map(JSONValue.string)))])))
        }
        // Only when a history report was given.
        if let history = report.history {
            members.append(JSONMember("history", HistoryReport.json(history)))
        }
        // Only when the project has a waivers file.
        if let waivers = report.waivers {
            members.append(JSONMember("waivers", waivers.json(applied: summary.waived)))
        }
        return .object(members)
    }

    /// The semantic review block: advisory, outside `summary` and the verdict.
    public static func semanticReview(_ review: SemanticReview.Review) -> JSONValue {
        .object([
            JSONMember("advisory", .bool(true)),
            JSONMember("catalog_version", .int(ReviewCatalog.version)),
            JSONMember("reviewer", review.reviewer.map(JSONValue.string) ?? .null),
            JSONMember("counts", .object(SemanticReview.Outcome.allCases.map { JSONMember($0.rawValue, .int(review.count($0))) })),
            JSONMember("results", .array(review.results.map { result in
                .object([
                    JSONMember("check", .string(result.check.key)),
                    JSONMember("number", .int(result.check.number)),
                    JSONMember("guideline", .string(result.check.guideline)),
                    JSONMember("outcome", .string(result.outcome.rawValue)),
                    JSONMember("summary", .string(result.summary)),
                    JSONMember("explanation", .string(result.explanation)),
                    JSONMember("evidence", .array(result.evidence.map(JSONValue.string))),
                    JSONMember("note", result.note.map(JSONValue.string) ?? .null),
                ])
            })),
        ])
    }

    public static func record(_ finding: Finding) -> JSONValue {
        var members: [JSONMember] = [
            JSONMember("id", .string(finding.id)),
            JSONMember("rule_id", .string(finding.ruleID)),
            JSONMember("severity", .string(finding.severity.rawValue)),
            JSONMember("guideline", .string(finding.guideline)),
            JSONMember("message", .string(finding.message)),
            JSONMember("file", .optional(finding.file)),
            JSONMember("line", .optional(finding.line)),
            JSONMember("evidence", .optional(finding.evidence?.rawValue)),
            JSONMember("confidence", .optional(finding.confidence?.rawValue)),
            JSONMember("needs_build_verification", .bool(finding.needsBuildVerification)),
            JSONMember("guideline_url", .optional(finding.guidelineURL)),
            JSONMember("resolved_by", .optional(finding.resolvedBy)),
            JSONMember("runtime_target", .optional(finding.runtimeTarget)),
            JSONMember("build_config", .optional(finding.buildConfig)),
            JSONMember("suppressed", .bool(finding.suppressed)),
            JSONMember("detail", .array(finding.detail.map(JSONValue.string))),
        ]
        if !finding.lists.isEmpty {
            members.append(JSONMember("lists", .object(finding.lists.keys.sorted().map { key in
                JSONMember(key, .array(finding.lists[key]!.map(JSONValue.string)))
            })))
        }
        if let entry = finding.rulebook {
            members.append(JSONMember("rulebook", rulebookEntry(entry)))
        }
        if let waiver = finding.waiver {
            members.append(JSONMember("waiver", waiver.json))
        }
        return .object(members)
    }

    /// A finding's rulebook rule: severity, risk, fix and the rejections behind it.
    public static func rulebookEntry(_ entry: RulebookEntry) -> JSONValue {
        .object([
            JSONMember("id", .string(entry.id)),
            JSONMember("title", .string(entry.title)),
            JSONMember("guideline", .string(entry.guideline)),
            JSONMember("severity", .string(entry.severity.rawValue)),
            JSONMember("risk", entry.highRisk ? .string("high") : .null),
            JSONMember("fix", .string(entry.fix)),
            JSONMember("via_ref", .bool(entry.viaRef)),
            JSONMember("history", .array(entry.history.map { item in
                var history: [JSONMember] = []
                if let app = item.app { history.append(JSONMember("app", .string(app))) }
                if let account = item.account { history.append(JSONMember("account", .string(account))) }
                history.append(JSONMember("date", .string(item.date)))
                if let build = item.build { history.append(JSONMember("build", .string(build))) }
                return .object(history)
            })),
        ])
    }
}

/// SARIF 2.1.0: live FAIL → error, live WARN → warning.
public enum SARIFReport {
    public static let informationURI = "https://github.com/appibara-ltd/appitool"
    public static let helpURI = "https://github.com/appibara-ltd/appitool/blob/main/docs/commands/compliance.md"

    public static func render(_ report: Report) -> String {
        let issues = report.findings.filter(\.isLiveIssue)

        // One rule per distinct id, sorted by id, described by its first finding's guideline.
        var firstGuideline: [String: String] = [:]
        for issue in issues where !issue.ruleID.isEmpty && firstGuideline[issue.ruleID] == nil {
            firstGuideline[issue.ruleID] = issue.guideline
        }
        let rules: [JSONValue] = firstGuideline.keys
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            .map { id in
                .object([
                    JSONMember("id", .string(id)),
                    JSONMember("name", .string(id)),
                    JSONMember("shortDescription", .object([JSONMember("text", .string(firstGuideline[id] ?? ""))])),
                    JSONMember("helpUri", .string(helpURI)),
                ])
            }

        let results: [JSONValue] = issues.map { issue in
            var members: [JSONMember] = []
            if !issue.ruleID.isEmpty { members.append(JSONMember("ruleId", .string(issue.ruleID))) }
            members.append(JSONMember("level", .string(issue.severity == .fail ? "error" : "warning")))
            members.append(JSONMember("message", .object([JSONMember("text", .string(issue.message))])))
            var properties: [JSONMember] = []
            if let confidence = issue.confidence {
                properties.append(JSONMember("confidence", .string(confidence.rawValue)))
                properties.append(JSONMember("needsBuildVerification", .bool(issue.needsBuildVerification)))
                if let evidence = issue.evidence { properties.append(JSONMember("evidence", .string(evidence.rawValue))) }
                if let url = issue.guidelineURL { properties.append(JSONMember("guidelineUrl", .string(url))) }
            }
            if let entry = issue.rulebook {
                properties.append(JSONMember("rulebookRule", .string(entry.id)))
                properties.append(JSONMember("rulebookSeverity", .string(entry.severity.rawValue)))
                if entry.highRisk { properties.append(JSONMember("risk", .string("high"))) }
                properties.append(JSONMember("fix", .string(entry.fix)))
            }
            if !properties.isEmpty {
                members.append(JSONMember("properties", .object(properties)))
            }
            var locations: [JSONValue] = []
            if let file = issue.file {
                var physical = [JSONMember("artifactLocation", .object([JSONMember("uri", .string(file))]))]
                if let line = issue.line {
                    physical.append(JSONMember("region", .object([JSONMember("startLine", .int(line))])))
                }
                locations.append(.object([JSONMember("physicalLocation", .object(physical))]))
            }
            members.append(JSONMember("locations", .array(locations)))
            return .object(members)
        }

        let document = JSONValue.object([
            JSONMember("$schema", .string("https://json.schemastore.org/sarif-2.1.0.json")),
            JSONMember("version", .string("2.1.0")),
            JSONMember("runs", .array([
                .object([
                    JSONMember("tool", .object([
                        JSONMember("driver", .object([
                            JSONMember("name", .string(report.tool)),
                            JSONMember("version", .string(report.version)),
                            JSONMember("informationUri", .string(informationURI)),
                            JSONMember("rules", .array(rules)),
                        ])),
                    ])),
                    JSONMember("results", .array(results)),
                ]),
            ])),
        ])
        return document.serialized() + "\n"
    }
}
