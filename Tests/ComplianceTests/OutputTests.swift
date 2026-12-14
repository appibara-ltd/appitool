import Foundation
import Testing
@testable import Compliance

/// A stand-in rule that emits a fixed sequence, to exercise the engine without real checks.
private struct ScriptedRule: PrecheckRule {
    static let id = RuleID.atsArbitraryLoads
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        out.warn("1.6 App Transport Security disabled", file: "ios/App/Info.plist", line: 12)
        out.detail("NSAllowsArbitraryLoads = true\n")
        out.confidenceOverride = .judgmentCall
        out.warn("1.6 second")
        out.setRule(RuleID.privateAPI.rawValue)
        out.fail("2.5.1 Private API used")
        out.pass("2.5.1 nothing else")
        out.skip("2.5.1 could not run")
        return out.findings
    }
}

private struct SecondRule: PrecheckRule {
    static let id = RuleID.mdm
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        out.warn("5.4 MDM")
        return out.findings
    }
}

@Suite("Rule engine and report writers")
struct OutputTests {
    @Test("rule output applies catalogue labels, overrides, set_rule and detail")
    func ruleOutput() throws {
        let project = try TemporaryProject()
        let findings = ScriptedRule().evaluate(project.context())
        #expect(findings.map(\.severity) == [.warn, .warn, .fail, .pass, .skip])
        #expect(findings[0].ruleID == "ats-arbitrary-loads")
        #expect(findings[0].evidence == .manifest)
        #expect(findings[0].confidence == .reviewRisk)
        #expect(findings[0].detail == ["NSAllowsArbitraryLoads = true"])
        #expect(findings[1].confidence == .judgmentCall)
        #expect(findings[2].ruleID == "private-api")
        #expect(findings[2].confidence == .validatorBlocking)
        #expect(findings[2].needsBuildVerification)
        #expect(findings[4].evidence == nil)
    }

    @Test("suppression is applied when a rule emits")
    func ruleSuppression() throws {
        let project = try TemporaryProject()
        let findings = ScriptedRule().evaluate(project.context(ignore: IgnoreFile.parse("private-api\n")))
        #expect(findings.filter(\.suppressed).map(\.severity) == [.fail, .pass, .skip])
        let report = Report(findings: findings, version: "test")
        #expect(report.verdict == .green)
        #expect(report.summary.suppressed == 3)
        #expect(report.summary.notAudited == 1)
    }

    @Test("rules run concurrently but report in registry order")
    func registryOrder() throws {
        let project = try TemporaryProject()
        let rules: [any PrecheckRule] = [SecondRule(), ScriptedRule(), SecondRule()]
        let findings = RuleRegistry.evaluate(rules, context: project.context())
        #expect(findings.map(\.ruleID) == ["mdm", "ats-arbitrary-loads", "ats-arbitrary-loads", "private-api", "private-api", "private-api", "mdm"])
    }

    @Test("an empty run is GREEN with the JSON envelope shape")
    func emptyEnvelope() {
        let json = JSONEnvelope.render(Report(findings: [], version: "9.9.9"))
        #expect(json == """
        {
          "tool": "appitool-compliance",
          "version": "9.9.9",
          "verdict": "GREEN",
          "summary": {
            "fail": 0,
            "warn": 0,
            "pass": 0,
            "suppressed": 0,
            "baseline": 0,
            "by_confidence": {
              "validator-blocking": 0,
              "review-risk": 0,
              "judgment-call": 0,
              "unclassified": 0
            },
            "needs_build_verification": 0,
            "not_audited": 0
          },
          "findings": []
        }

        """)
    }

    @Test("records keep their field order and add detail")
    func recordShape() throws {
        let finding = Finding(ruleID: "ats-arbitrary-loads", severity: .warn, message: "1.6 App Transport Security disabled",
                              file: "ios/App/Info.plist", line: 12, evidence: .manifest, confidence: .reviewRisk, detail: ["a\tb"])
        let json = JSONEnvelope.record(finding).serialized(pretty: false)
        #expect(json == #"{"id":"361f0aaa14447e2c","rule_id":"ats-arbitrary-loads","severity":"WARN","guideline":"1.6","message":"1.6 App Transport Security disabled","file":"ios/App/Info.plist","line":12,"evidence":"manifest","confidence":"review-risk","needs_build_verification":false,"guideline_url":"https://developer.apple.com/app-store/review/guidelines/#1.6","resolved_by":null,"runtime_target":null,"build_config":null,"suppressed":false,"detail":["a\tb"]}"#)
    }

    @Test("five warnings make a YELLOW envelope")
    func yellowEnvelope() throws {
        let findings = ["1.6 a", "2.3.8 b", "1.2 c", "2.1 d", "5.4 e"].map {
            Finding(ruleID: "kids-wording", severity: .warn, message: $0)
        }
        let json = try JSONValue.parse(Data(JSONEnvelope.render(Report(findings: findings, version: "v")).utf8))
        #expect(json["verdict"] == .string("YELLOW"))
        #expect(json["summary"]?["warn"] == .int(5))
        #expect(json["findings"]?.arrayValue?.count == 5)
    }

    @Test("SARIF lists live FAIL/WARN only, rules sorted by id")
    func sarif() throws {
        let findings = [
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 bad", file: "a.swift", line: 3, evidence: .source, confidence: .validatorBlocking),
            Finding(ruleID: "kids-wording", severity: .warn, message: "2.3.8 kids"),
            Finding(ruleID: "mdm", severity: .warn, message: "5.4 hidden", suppressionReason: "rule:mdm"),
            Finding(ruleID: "x", severity: .pass, message: "ok"),
        ]
        let sarif = try JSONValue.parse(Data(SARIFReport.render(Report(findings: findings, version: "v")).utf8))
        let run = try #require(sarif["runs"]?.arrayValue?.first)
        let rules = run["tool"]?["driver"]?["rules"]?.arrayValue ?? []
        #expect(rules.compactMap { $0["id"]?.stringValue } == ["kids-wording", "private-api"])
        let results = run["results"]?.arrayValue ?? []
        #expect(results.count == 2)
        #expect(results[0]["level"] == .string("error"))
        #expect(results[0]["properties"]?["needsBuildVerification"] == .bool(true))
        #expect(results[0]["locations"]?.arrayValue?.first?["physicalLocation"]?["region"]?["startLine"] == .int(3))
        #expect(results[1]["properties"] == nil)
        #expect(results[1]["locations"] == .array([]))
    }

    @Test("Markdown report lists failures, grouped warnings, gaps and passes")
    func markdown() throws {
        let project = try TemporaryProject()
        let context = project.context()
        let findings = ScriptedRule().evaluate(context) + SecondRule().evaluate(context)
        let report = Report(findings: findings, version: "1.0")
        let text = MarkdownReport.render(report, inputs: ReportInputs(source: "/tmp/app", layout: context.layout, framework: context.framework))
        #expect(text.contains("**Verdict: 🔴 RED**"))
        #expect(text.contains("## Failures"))
        #expect(text.contains("### 2.5.1 Private API used"))
        #expect(text.contains("### Guideline [1.6](https://developer.apple.com/app-store/review/guidelines/#1.6)"))
        #expect(text.contains("### Guideline [5.4]"))
        #expect(text.contains("## Not audited"))
        #expect(text.contains("<details><summary>1 check(s) passed</summary>"))
        #expect(text.contains("Generated by `appitool compliance check` 1.0."))

        let resolvedReport = Report(findings: [
            Finding(ruleID: "private-api", severity: .resolved, message: "2.5.1 Private/Deprecated API", resolvedBy: "artifact-private-api"),
        ], version: "1.0")
        let resolvedMarkdown = MarkdownReport.render(resolvedReport, inputs: ReportInputs(source: "/tmp/app", layout: context.layout, framework: context.framework))
        #expect(resolvedMarkdown.contains("<details><summary>1 resolved by built-app check(s)</summary>"))
        #expect(resolvedMarkdown.contains("resolved by `artifact-private-api`"))
    }

    @Test("the report format follows the output extension")
    func formatFromPath() {
        #expect(ReportFormat.forPath("report.md") == .markdown)
        #expect(ReportFormat.forPath("out/report.JSON") == .json)
        #expect(ReportFormat.forPath("r.sarif") == .sarif)
        #expect(ReportFormat.forPath("report.txt") == nil)
    }

    @Test("an empty project scans and reports GREEN")
    func emptyRun() throws {
        let project = try TemporaryProject()
        try project.write(".compliance-ignore", "bogus-id\n")
        try project.write(".compliance.json", #"{ "storeAssetsDir": "store/apple" }"#)
        let result = Precheck.run(.init(sourceRoot: project.url, excludeGlobs: ["a,b", " c "], toolVersion: "t"))
        #expect(result.report.verdict == .green)
        #expect(result.layout.storeAssetsDirectory == "store/apple")
        #expect(result.notices == ["unknown rule-id bogus-id in .compliance-ignore (ignored)"])
        #expect(Precheck.splitGlobs(["a,b", " c "]) == ["a", "b", "c"])
    }
}
