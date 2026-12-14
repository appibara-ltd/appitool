import Foundation
import Testing
@testable import Compliance

@Suite("Git history report (--gitleaks-report)")
struct HistoryReportTests {
    static let fixture = RegressionTests.fixturesRoot.appendingPathComponent("history/gitleaks-redacted.json")

    static func run(_ project: TemporaryProject, history: URL?, rulebook: URL? = nil) -> Precheck.Result {
        Precheck.run(Precheck.Options(sourceRoot: project.url, toolVersion: "test", rulebookDirectory: rulebook, gitleaksReport: history), rules: [])
    }

    @Test("keeps the rule, file, short commit and variable name of each leak, deduplicated, and leaves nothing out on its own")
    func readsRedactedReport() {
        let read = HistoryReport.read(Self.fixture)
        #expect(read.searched)
        #expect(read.reason == nil)
        #expect(read.leaks == [
            HistoryReport.Leak(rule: "aws-access-token", path: "ios/App/Config.swift", commit: "3f2a9c1", date: "2025-03-14T10:22:31Z"),
            HistoryReport.Leak(rule: "stripe-access-token", path: "src/payments/keys.ts", commit: "a1b2c3d", date: "2025-06-02T08:00:00Z", variable: "STRIPE_SECRET_KEY"),
            HistoryReport.Leak(rule: "generic-api-key", path: ".env.dev", commit: "5e6f7a8", date: "2025-05-10T12:00:00Z", variable: "EXPO_PUBLIC_MIXPANEL_TOKEN"),
            HistoryReport.Leak(rule: "unknown", path: ".env.production", commit: "0badc0f", date: "2025-07-21T17:45:09Z"),
            HistoryReport.Leak(rule: "generic-api-key", path: "ios/Podfile.lock", commit: "1234567", date: "2025-01-05T09:00:00Z"),
            HistoryReport.Leak(rule: "gcp-api-key", path: "ios/App/GoogleService-Info.plist", commit: "7654321", date: "2025-01-05T09:00:00Z"),
        ])
        #expect(read.ignored == 0)
        #expect(read.skipped == 1)
        #expect(read.fileCount == 6)
    }

    @Test("historyIgnore leaves out leaks by variable name, path or rule")
    func ignoreLists() {
        let ignore = HistoryReport.Ignore(variables: ["EXPO_PUBLIC_*"], paths: ["*.lock", "GoogleService-Info.plist"], rules: ["stripe-*"])
        let read = HistoryReport.read(Self.fixture, ignore: ignore)
        #expect(read.leaks.map(\.path) == ["ios/App/Config.swift", ".env.production"])
        #expect(read.ignored == 4)
        #expect(HistoryReport.line(read) == "Git history: searched, 2 credential(s) found in 2 file(s). 4 left out by historyIgnore.")

        let onlyIgnored = HistoryReport.parse(Data(#"[{"RuleID": "generic-api-key", "File": "yarn.lock", "Commit": "abcdef1"}]"#.utf8),
                                              ignore: HistoryReport.Ignore(paths: ["yarn.lock"]))
        #expect(onlyIgnored.searched && onlyIgnored.leaks.isEmpty && onlyIgnored.ignored == 1)
    }

    @Test("the variable name is read from the start of the match only")
    func variableNames() {
        #expect(HistoryReport.variableName("EXPO_PUBLIC_KEY=abc") == "EXPO_PUBLIC_KEY")
        #expect(HistoryReport.variableName("export API_TOKEN = 'x'") == "API_TOKEN")
        #expect(HistoryReport.variableName("  api_key: \"x\"") == "api_key")
        #expect(HistoryReport.variableName(#""apiKey": "x""#) == "apiKey")
        #expect(HistoryReport.variableName("AKIAABCDEFGHIJKLMNOP") == nil)
        #expect(HistoryReport.variableName("-----BEGIN PRIVATE KEY-----") == nil)
        #expect(HistoryReport.variableName(#""unclosed: x"#) == nil)
    }

    @Test("historyIgnore is read from the config, and bad entries get a notice")
    func ignoreFromConfig() throws {
        let project = try TemporaryProject()
        try project.write(".compliance.json", #"{"historyIgnore": {"variables": ["EXPO_PUBLIC_*"], "paths": "*.lock", "rules": [3, "gcp-api-key"]}}"#)
        let result = Self.run(project, history: Self.fixture)
        #expect(result.report.history?.ignored == 2)
        #expect(result.report.history?.leaks.count == 4)
        #expect(result.notices.contains { $0.contains("ignored historyIgnore.paths; expected a list of patterns") })
        #expect(result.notices.contains { $0.contains("ignored an entry of historyIgnore.rules") })
    }

    @Test("a missing, oversized, malformed or non-list report is not searched, with a fixed reason")
    func unusableReports() throws {
        let project = try TemporaryProject()
        #expect(HistoryReport.read(project.url.appendingPathComponent("missing.json")) == .notSearched(HistoryReport.Reason.unreadable))
        #expect(HistoryReport.read(Self.fixture, maxBytes: 100) == .notSearched(HistoryReport.Reason.tooBig))
        try project.write("broken.json", "[{\"RuleID\": \"aws-access-token\", ")
        #expect(HistoryReport.read(project.url.appendingPathComponent("broken.json")) == .notSearched(HistoryReport.Reason.notJSON))
        #expect(HistoryReport.parse(Data(#"{"leaks": []}"#.utf8)) == .notSearched(HistoryReport.Reason.notList))
        #expect(HistoryReport.parse(Data("42".utf8)) == .notSearched(HistoryReport.Reason.notList))
        #expect(HistoryReport.parse(Data(#"[{"RuleID": "x"}, 7]"#.utf8)) == .notSearched(HistoryReport.Reason.nothingReadable))
    }

    @Test("an empty list is a clean history")
    func cleanHistory() {
        let empty = HistoryReport.parse(Data("[]".utf8))
        #expect(empty.searched && empty.leaks.isEmpty)
    }

    @Test("leaks become one WARN listing at most 30 of them, and the history block counts them")
    func warnFinding() throws {
        let project = try TemporaryProject()
        let result = Self.run(project, history: Self.fixture)
        let finding = try #require(result.report.findings.first { $0.ruleID == "credentials-in-history" })
        #expect(finding.severity == .warn)
        #expect(finding.guideline == "1.6")
        #expect(finding.message.contains("6 credentials were found in 6 files of the repository's history"))
        #expect(finding.detail.first == "ios/App/Config.swift @3f2a9c1 (aws-access-token)")
        #expect(finding.detail.last?.hasPrefix("Fix: Rotate each credential") == true)
        #expect(result.report.summary.warn == 1)
        #expect(result.report.history?.leaks.count == 6)

        let many = (0..<35).map { #"{"RuleID": "generic-api-key", "File": "src/k\#($0).ts", "Commit": "abcdef1"}"# }
        try project.write("many.json", "[" + many.joined(separator: ",") + "]")
        let capped = Self.run(project, history: project.url.appendingPathComponent("many.json"))
        let warn = try #require(capped.report.findings.first { $0.ruleID == "credentials-in-history" })
        #expect(warn.message.hasSuffix("The first 30 are listed, and 5 more."))
        #expect(warn.detail.count == 31)
    }

    @Test("no credential value reaches the report, even from an unredacted scan")
    func dropsSecrets() throws {
        let project = try TemporaryProject()
        try project.write("raw.json", #"[{"RuleID": "generic-api-key", "File": "src/api.ts", "Commit": "abcdef1234", "Secret": "plain-text-value-123", "Match": "key = plain-text-value-123"}]"#)
        let result = Self.run(project, history: project.url.appendingPathComponent("raw.json"))
        let json = JSONEnvelope.render(result.report)
        #expect(!json.contains("plain-text-value-123"))
        #expect(json.contains(#""history""#))
    }

    @Test("a clean history passes; an unusable report is a SKIP with a notice; no flag leaves the history out")
    func passSkipAndAbsent() throws {
        let project = try TemporaryProject()
        try project.write("clean.json", "[]")
        let clean = Self.run(project, history: project.url.appendingPathComponent("clean.json"))
        #expect(clean.report.findings.first { $0.ruleID == "credentials-in-history" }?.severity == .pass)

        let missing = Self.run(project, history: project.url.appendingPathComponent("none.json"))
        let skip = try #require(missing.report.findings.first { $0.ruleID == "credentials-in-history" })
        #expect(skip.severity == .skip)
        #expect(skip.message.contains(HistoryReport.Reason.unreadable))
        #expect(missing.notices.contains { $0.contains("The git history was not searched.") })
        #expect(missing.report.history?.searched == false)

        let absent = Self.run(project, history: nil)
        #expect(!absent.report.findings.contains { $0.ruleID == "credentials-in-history" })
        #expect(absent.report.history == nil)
    }

    @Test("a rulebook rule naming it marks it high risk and cannot make it block")
    func rulebookStaysWarn() throws {
        let project = try TemporaryProject()
        try project.write("rules/credentials-in-history.yaml", """
        id: credentials-in-history
        guideline: "1.6"
        title: Credentials in the git history
        severity: block
        risk: high
        checks:
          - { by: precheck }
        fix: Rotate and purge.
        """)
        let result = Self.run(project, history: Self.fixture, rulebook: project.url.appendingPathComponent("rules"))
        let finding = try #require(result.report.findings.first { $0.ruleID == "credentials-in-history" })
        #expect(finding.severity == .warn)
        #expect(finding.rulebook?.highRisk == true)
    }
}
