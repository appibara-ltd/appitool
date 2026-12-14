import Foundation
import Testing
@testable import Compliance

@Suite("Waivers")
struct WaiverTests {
    /// 2026-12-12, noon UTC.
    static let now = Date(timeIntervalSince1970: 1_797_076_800)

    static func parse(_ text: String, json: Bool = false, approvers: [String]? = nil, maxDays: Int = 30) -> WaiverFile {
        WaiverFile.parse(text, path: ".app-review/waivers.yml", json: json, approvers: approvers, maxDays: maxDays, now: now)
    }

    @Test("valid entries hold through their expiry day, at most 30 days out")
    func expiry() {
        let file = Self.parse("""
        - { rule: eula-link-missing, reason: Fixed Monday, approved_by: lead@example.com, expires: 2026-12-12 }
        - { rule: a, reason: r, approved_by: lead@example.com, expires: 2027-01-11 }
        - { rule: b, reason: r, approved_by: lead@example.com, expires: 2027-01-12 }
        - { rule: c, reason: r, approved_by: lead@example.com, expires: "2026-12-11" }
        """)
        #expect(file.valid.map(\.rule) == ["eula-link-missing", "a"])
        #expect(file.ignored == [
            .init(entry: "b", why: "expires 2027-01-12, more than 30 days out"),
            .init(entry: "c", why: "expired on 2026-12-11"),
        ])
    }

    @Test("approvers, missing fields, bad emails and bad dates are reported, not applied")
    func problems() {
        let file = Self.parse("""
        - { rule: a, reason: r, approved_by: Lead@Example.com, expires: 2026-12-20 }
        - { rule: b, reason: r, approved_by: someone@example.com, expires: 2026-12-20 }
        - { rule: c, approved_by: lead@example.com }
        - { rule: d, reason: r, approved_by: not-an-email, expires: 2026-12-20 }
        - { rule: e, reason: r, approved_by: lead@example.com, expires: 20.12.2026 }
        - just text
        """, approvers: ["lead@example.com"])
        #expect(file.valid.map(\.rule) == ["a"])
        #expect(file.ignored.map(\.entry) == ["b", "c", "d", "e", "(entry 6)"])
        #expect(file.ignored[0].why == "approved_by someone@example.com is not in APPITOOL_WAIVER_APPROVERS")
        #expect(file.ignored[1].why == "missing reason, expires")
        #expect(file.ignored[4].why == "missing rule, reason, approved_by, expires")
    }

    @Test("without an approvers list any email approves; JSON works too")
    func json() {
        let file = Self.parse(#"[{"rule": "a", "reason": "r", "approved_by": "anyone@example.com", "expires": "2026-12-31"}]"#, json: true)
        #expect(file.valid == [Waiver(rule: "a", reason: "r", approvedBy: "anyone@example.com", expires: "2026-12-31")])
    }

    @Test("a file that is not a list is reported")
    func notAList() {
        #expect(Self.parse("just text").ignored.first?.why == "not a list of waivers")
        #expect(Self.parse("[unclosed").ignored.first?.why == "not valid YAML")
        #expect(Self.parse("").ignored.isEmpty)
    }

    @Test("a waiver takes a live finding out of the verdict by rule id or rulebook id; suppressed ones are left alone")
    func apply() {
        let file = Self.parse("""
        - { rule: private-api, reason: r, approved_by: lead@example.com, expires: 2026-12-20 }
        - { rule: custom-rating-prompt, reason: r, approved_by: lead@example.com, expires: 2026-12-20 }
        """)
        var byRulebook = Finding(ruleID: "custom-review-prompt", severity: .warn, message: "5.6.1 prompt")
        byRulebook.rulebook = RulebookEntry(
            rule: Rulebook.Rule(id: "custom-rating-prompt", guideline: "5.6.1", title: "t", severity: .block, checks: [.init(by: .code)], fix: "f"),
            severity: .warn, viaRef: true
        )
        let findings = file.apply(to: [
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 Private API"),
            byRulebook,
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 Other", suppressionReason: "rule:private-api"),
            Finding(ruleID: "att-usage", severity: .fail, message: "5.1.2 ATT"),
        ])
        #expect(findings[0].waiver?.rule == "private-api")
        #expect(findings[1].waiver?.rule == "custom-rating-prompt")
        #expect(findings[2].waiver == nil)
        #expect(findings[3].waiver == nil)

        let report = Report(findings: findings, version: "test")
        #expect(report.summary.waived == 2)
        #expect(report.summary.fail == 1)
        #expect(report.summary.warn == 0)
        #expect(report.verdict == .red)
        #expect(report.findings(.fail).map(\.message) == ["5.1.2 ATT"])
    }

    @Test("a run reads .app-review/waivers.yml and reports what it waived and ignored")
    func run() throws {
        let project = try TemporaryProject()
        try project.write(".app-review/waivers.yml", """
        - { rule: private-api, reason: Removed next release, approved_by: lead@example.com, expires: 2026-12-20 }
        - { rule: att-usage, reason: r, approved_by: lead@example.com, expires: 2027-03-01 }
        """)
        let rule = FixedRule(findings: [
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 Private API"),
        ])
        let result = Precheck.run(Precheck.Options(sourceRoot: project.url, toolVersion: "test", now: Self.now), rules: [rule])
        #expect(result.report.verdict == .green)
        #expect(result.report.summary.waived == 1)
        #expect(result.notices.contains(".app-review/waivers.yml: ignored the waiver for att-usage: expires 2027-03-01, more than 30 days out"))

        let json = try JSONValue.parse(Data(JSONEnvelope.render(result.report).utf8))
        #expect(json["waivers"]?["waived_findings"]?.intValue == 1)
        #expect(json["findings"]?.arrayValue?.first?["waiver"]?["approved_by"]?.stringValue == "lead@example.com")

        let inputs = ReportInputs(source: "x", layout: result.layout, framework: result.framework)
        let markdown = MarkdownReport.render(result.report, inputs: inputs)
        #expect(markdown.contains("## Waived"))
        #expect(markdown.contains("Removed next release, approved by lead@example.com, expires 2026-12-20"))
        #expect(markdown.contains("Not applied: the waiver for `att-usage`"))
        #expect(!SARIFReport.render(result.report).contains("Private API"))
    }

    @Test("waivers.maxDays in the config changes the limit")
    func maxDays() throws {
        let project = try TemporaryProject()
        try project.write(".compliance.json", #"{"waivers": {"maxDays": 90}}"#)
        try project.write(".app-review/waivers.yml", "- { rule: private-api, reason: r, approved_by: lead@example.com, expires: 2027-03-01 }\n")
        let rule = FixedRule(findings: [Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 Private API")])
        let result = Precheck.run(Precheck.Options(sourceRoot: project.url, toolVersion: "test", now: Self.now), rules: [rule])
        #expect(result.report.summary.waived == 1)
    }
}

/// A rule that returns the findings it was given.
struct FixedRule: PrecheckRule {
    static let id = RuleID.privateAPI
    static let scope = RuleScope.source
    var findings: [Finding]
    func evaluate(_ context: ScanContext) -> [Finding] { findings }
}
