import Foundation
import Testing
@testable import Compliance

@Suite("Suppression and baselines")
struct SuppressionTests {
    @Test("ignore file: rule ids, rule ids under a path, path globs and unknown ids")
    func ignoreFile() {
        let ignore = IgnoreFile.parse("""
        account-no-delete            # suppress this rule everywhere
        ats-arbitrary-loads  ios/Legacy/
        vendor/
        screenshot-dimensions
        store-listing-not-audited
        not-a-real-rule
        """)
        #expect(ignore.rules == ["account-no-delete", "screenshot-dimensions", "store-listing-not-audited"])
        #expect(ignore.rulePaths == [.init(rule: "ats-arbitrary-loads", glob: "ios/Legacy")])
        #expect(ignore.pathGlobs == ["vendor"])
        #expect(ignore.notices == ["unknown rule-id not-a-real-rule in .compliance-ignore (ignored)"])
    }

    @Test("rule and rule-path suppression")
    func ruleSuppression() throws {
        let project = try TemporaryProject()
        let ignore = IgnoreFile.parse("account-no-delete\nats-arbitrary-loads ios/Legacy/\n")
        let suppressor = Suppressor(ignore: ignore, baseline: nil, files: project.index())
        #expect(suppressor.reason(rule: "account-no-delete", file: nil, line: nil, message: nil) == "rule:account-no-delete")
        #expect(suppressor.reason(rule: "private-api", file: nil, line: nil, message: nil) == nil)
        #expect(suppressor.reason(rule: "ats-arbitrary-loads", file: "ios/Legacy/Info.plist", line: nil, message: nil) == "rule-path:ats-arbitrary-loads:ios/Legacy")
        #expect(suppressor.reason(rule: "ats-arbitrary-loads", file: "ios/App/Info.plist", line: nil, message: nil) == nil)
    }

    @Test("inline markers: scoped on the line, bare on the line above, prose is not a directive")
    func inlineMarkers() throws {
        let project = try TemporaryProject()
        try project.write("Sample.swift", """
        let a = 1 // compliance:ignore private-api
        // compliance:ignore
        let b = 2
        let c = UIWebView()   // just mentions compliance:ignore in prose after code

        """)
        try project.write("Info.plist", """
        <!-- compliance:ignore -->
        <key>NSAllowsArbitraryLoads</key>
        <!-- compliance:ignore ats-arbitrary-loads -->

        """)
        let suppressor = Suppressor(ignore: IgnoreFile(), baseline: nil, files: project.index())
        #expect(suppressor.reason(rule: "private-api", file: "Sample.swift", line: 1, message: nil) == "inline")
        #expect(suppressor.reason(rule: "anything", file: "Sample.swift", line: 3, message: nil) == "inline-above")
        #expect(suppressor.reason(rule: "kids-wording", file: "Sample.swift", line: 1, message: nil) == nil)
        #expect(suppressor.reason(rule: "private-api", file: "Sample.swift", line: 4, message: nil) == nil)
        #expect(suppressor.reason(rule: "private-api", file: "Info.plist", line: 1, message: nil) == "inline")
        #expect(suppressor.reason(rule: "ats-arbitrary-loads", file: "Info.plist", line: 1, message: nil) == "inline")
        #expect(suppressor.reason(rule: "ats-arbitrary-loads", file: "Info.plist", line: 3, message: nil) == "inline")
        #expect(suppressor.reason(rule: "private-api", file: "Info.plist", line: 3, message: nil) == nil)
    }

    @Test("marker parsing takes the last named rule")
    func markerParsing() {
        #expect(Suppressor.markerSuppresses("x # compliance:ignore", rule: "any"))
        #expect(Suppressor.markerSuppresses("x //compliance:ignoreprivate-api", rule: "private-api"))
        #expect(!Suppressor.markerSuppresses("compliance:ignore private-api", rule: "private-api"))
        #expect(Suppressor.markerRule("// compliance:ignore a-b // compliance:ignore c1") == "c1")
        #expect(Suppressor.markerRule("<!-- compliance:ignore -->") == nil)
    }

    @Test("baseline matches rule + file + message, newlines flattened, only for FAIL/WARN")
    func baselineMatching() throws {
        let project = try TemporaryProject()
        let findings = [
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 Private API\nused", file: "./a.swift"),
            Finding(ruleID: "kids-wording", severity: .warn, message: "2.3.8 kids"),
            Finding(ruleID: "mdm", severity: .pass, message: "5.4 fine"),
            Finding(ruleID: "x-not-audited", severity: .skip, message: "gap"),
        ]
        let text = Baseline.render(findings: findings, tool: "t", version: "v", created: Date(timeIntervalSince1970: 0))
        #expect(text.contains("\"created\": \"1970-01-01T00:00:00Z\""))
        let url = try project.write("base.json", text)
        let loaded = Baseline.load(from: url)
        #expect(loaded.notice == nil)
        let baseline = try #require(loaded.baseline)
        #expect(baseline.keys.count == 2)

        let suppressor = Suppressor(ignore: IgnoreFile(), baseline: baseline, files: project.index())
        #expect(suppressor.reason(rule: "private-api", file: "./a.swift", line: nil, message: "2.5.1 Private API\nused") == "baseline")
        #expect(suppressor.reason(rule: "private-api", file: "./b.swift", line: nil, message: "2.5.1 Private API\nused") == nil)
        #expect(suppressor.reason(rule: "kids-wording", file: nil, line: nil, message: "2.3.8 kids") == "baseline")
        #expect(suppressor.reason(rule: "kids-wording", file: nil, line: nil, message: nil) == nil)
    }

    @Test("a missing or malformed baseline is reported, never fatal")
    func baselineProblems() throws {
        let project = try TemporaryProject()
        let missing = Baseline.load(from: project.url.appendingPathComponent("missing.json"))
        #expect(missing.baseline == nil)
        #expect(missing.notice?.contains("baseline file not found") == true)
        let badURL = try project.write("bad.json", "not json")
        let bad = Baseline.load(from: badURL)
        #expect(bad.baseline == nil)
        #expect(bad.notice?.contains("not a findings JSON file") == true)
    }

    @Test("a baseline file from another version is accepted as-is")
    func olderBaseline() throws {
        let project = try TemporaryProject()
        let url = try project.write("older.json", """
        {"tool":"appitool","version":"0.9.0","created":"2026-01-01T00:00:00Z",
         "findings":[{"rule_id":"private-api","severity":"FAIL","file":null,"message":"2.5.1 x"}]}
        """)
        #expect(Baseline.load(from: url).baseline?.keys == [Baseline.key(rule: "private-api", file: nil, message: "2.5.1 x")])
    }
}
