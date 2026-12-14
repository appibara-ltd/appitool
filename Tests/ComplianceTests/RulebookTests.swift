import Foundation
import Testing
@testable import Compliance

@Suite("Rulebook")
struct RulebookTests {
    static let paywallRule = """
    id: paywall-close-delayed
    guideline: "3.1.2"
    title: The paywall's close button is hidden or delayed
    severity: block
    risk: high
    sources: ["research notes"]
    history:
      - { app: Example, account: team, date: 2026-08-14 }
      - { date: 2026-10-02, build: "412" }
    checks:
      - { by: code, severity: warn }
    fix: Show the close button at once.
    """

    static let ratingRule = """
    id: custom-rating-prompt
    guideline: "5.6.1"
    title: A custom rating prompt
    severity: block
    checks:
      - { by: precheck, ref: custom-review-prompt, severity: warn }
      - { by: precheck, ref: rating-sentiment-filter }
    fix: Use SKStoreReviewController.
    """

    static func folder(_ files: [String: String], version: String? = nil) throws -> TemporaryProject {
        let project = try TemporaryProject()
        for (name, text) in files { try project.write("rules/\(name)", text) }
        if let version { try project.write("rules/version.json", version) }
        return project
    }

    static func load(_ project: TemporaryProject) -> Result<Rulebook, Rulebook.LoadError> {
        Rulebook.load(directory: project.url.appendingPathComponent("rules"), location: "rules")
    }

    @Test("reads YAML and JSON rule files and version.json")
    func readsFolder() throws {
        let json = """
        {"id": "eula-link-missing", "guideline": "3.1.2", "title": "No Terms of Use link", "severity": "block",
         "checks": [{"by": "asc"}, {"by": "precheck", "ref": "subscription-eula-metadata", "severity": "warn"}],
         "fix": "Link the Terms of Use."}
        """
        let project = try Self.folder(
            ["paywall-close-delayed.yaml": Self.paywallRule, "custom-rating-prompt.yml": Self.ratingRule, "eula-link-missing.json": json],
            version: #"{ "version": 8, "snapshotId": "s-86077aafd415" }"#
        )
        let rulebook = try Self.load(project).get()
        #expect(rulebook.rules.map(\.id) == ["custom-rating-prompt", "eula-link-missing", "paywall-close-delayed"])
        #expect(rulebook.version == 8)
        #expect(rulebook.snapshotID == "s-86077aafd415")
        let paywall = try #require(rulebook.rule("paywall-close-delayed"))
        #expect(paywall.isHighRisk)
        #expect(paywall.history.map(\.date) == ["2026-08-14", "2026-10-02"])
        #expect(paywall.history.last?.build == "412")
        // app and account are optional, and the JSON report leaves out the ones not set.
        #expect(paywall.history.first?.account == "team")
        #expect(paywall.history.last?.app == nil)
        let entry = RulebookEntry(rule: paywall, severity: .block, viaRef: false)
        let entryJSON = JSONEnvelope.rulebookEntry(entry).serialized(pretty: false)
        #expect(entryJSON.contains(#"{"app":"Example","account":"team","date":"2026-08-14"}"#))
        #expect(entryJSON.contains(#"{"date":"2026-10-02","build":"412"}"#))
        #expect(paywall.checks == [Rulebook.Check(by: .code, severity: .warn)])
        #expect(rulebook.notices.isEmpty)
    }

    @Test("an unreadable version.json leaves the version unrecorded and says so")
    func badVersion() throws {
        let project = try Self.folder(["custom-rating-prompt.yaml": Self.ratingRule], version: #"{"version": "eight"}"#)
        let rulebook = try Self.load(project).get()
        #expect(rulebook.version == nil)
        #expect(rulebook.notices.count == 1)
        #expect(Knowledge(rulebook: rulebook).lines.first == "Knowledge: version not recorded, from rules.")
    }

    @Test("a file that breaks the schema rejects the whole folder", arguments: [
        ("custom-rating-prompt.yaml", RulebookTests.ratingRule.replacingOccurrences(of: "severity: block", with: "severity: fatal"), "does not match the rule schema"),
        ("other-name.yaml", RulebookTests.ratingRule, "must match the file name"),
        ("custom-rating-prompt.yaml", RulebookTests.ratingRule + "\nrisk: medium", "risk must be"),
        ("custom-rating-prompt.yaml", RulebookTests.ratingRule.replacingOccurrences(of: "fix: Use SKStoreReviewController.", with: "fix: \"  \""), "fix is empty"),
        ("custom-rating-prompt.yaml", RulebookTests.ratingRule + "\nterms: []", "empty word list"),
        ("custom-rating-prompt.yaml", RulebookTests.ratingRule + "\nterms: [deepfake, \" - \"]", "has no letter or digit"),
        ("custom-rating-prompt.yaml", RulebookTests.ratingRule.replacingOccurrences(of: "checks:\n  - { by: precheck, ref: custom-review-prompt, severity: warn }\n  - { by: precheck, ref: rating-sentiment-filter }", with: "checks: []"), "checks is empty"),
        ("custom-rating-prompt.yaml", RulebookTests.ratingRule + "\nhistory:\n  - { app: A, account: b, date: 14.08.2026 }", "is not YYYY-MM-DD"),
    ])
    func rejects(file: String, text: String, problem: String) throws {
        let project = try Self.folder([file: text, "paywall-close-delayed.yaml": Self.paywallRule])
        guard case .failure(let error) = Self.load(project) else {
            Issue.record("the folder was used")
            return
        }
        #expect(error.message.contains(problem), "\(error.message)")
    }

    @Test("a rule defined twice rejects the folder")
    func duplicate() throws {
        let json = #"{"id": "custom-rating-prompt", "guideline": "5.6.1", "title": "t", "severity": "warn", "checks": [{"by": "code"}], "fix": "f"}"#
        let project = try Self.folder(["custom-rating-prompt.yaml": Self.ratingRule, "custom-rating-prompt.json": json])
        guard case .failure(let error) = Self.load(project) else { Issue.record("the folder was used"); return }
        #expect(error.message.contains("defined twice"))
    }

    @Test("limits: files, characters per file, bytes in all")
    func limits() throws {
        func rule(_ id: String, padding: Int = 0) -> String {
            "id: \(id)\nguideline: \"1.1\"\ntitle: t\nseverity: warn\nchecks: [{ by: code }]\nfix: \"\(String(repeating: "x", count: padding))f\"\n"
        }
        var many: [String: String] = [:]
        for index in 0...Rulebook.maxFiles { many["r\(index).yaml"] = rule("r\(index)") }
        guard case .failure(let tooMany) = Self.load(try Self.folder(many)) else { Issue.record("201 files were used"); return }
        #expect(tooMany.message.contains("more than 200"))

        guard case .failure(let tooLong) = Self.load(try Self.folder(["long.yaml": rule("long", padding: Rulebook.maxFileCharacters)])) else {
            Issue.record("a long file was used"); return
        }
        #expect(tooLong.message.contains("more than 20000 characters"))

        var big: [String: String] = [:]
        for index in 0..<110 { big["b\(index).yaml"] = rule("b\(index)", padding: 19_800) }
        guard case .failure(let tooBig) = Self.load(try Self.folder(big)) else { Issue.record("2 MiB were used"); return }
        #expect(tooBig.message.contains("bytes of rules"))
    }

    @Test("a missing or empty folder is rejected")
    func missingFolder() throws {
        let project = try TemporaryProject()
        guard case .failure(let missing) = Self.load(project) else { Issue.record("used"); return }
        #expect(missing.message == "rules is not a folder")
        try project.directory("rules")
        guard case .failure(let empty) = Self.load(project) else { Issue.record("used"); return }
        #expect(empty.message.contains("has no rule files"))
    }

    @Test("findings answer to rules through a check's ref or their own id, and to nothing else")
    func entries() throws {
        let privacy = Rulebook.Rule(
            id: "privacy-policy-url-missing", guideline: "5.1.1", title: "No privacy policy URL", severity: .block,
            checks: [.init(by: .precheck, ref: "support-privacy-url")], fix: "Set the URL."
        )
        let paywall = try YAMLDecoderShim.rule(Self.paywallRule)
        let rating = try YAMLDecoderShim.rule(Self.ratingRule)
        let rulebook = Rulebook(rules: [rating, privacy, paywall], location: "rules")

        let byRef = try #require(rulebook.entry(forRuleID: "custom-review-prompt", message: "5.6.1 custom prompt"))
        #expect(byRef.id == "custom-rating-prompt")
        #expect(byRef.severity == .warn)
        #expect(byRef.viaRef)

        // A second check's ref sends rating-sentiment-filter to the same rule.
        #expect(rulebook.entry(forRuleID: "rating-sentiment-filter", message: "x")?.id == "custom-rating-prompt")

        // A finding matched through ref never blocks, even when the rule itself does; a support URL
        // finding of support-privacy-url does not answer to the privacy policy rule.
        let support = try #require(rulebook.entry(forRuleID: "support-privacy-url", message: "5.1.1 Privacy policy URL missing"))
        #expect(support.id == "privacy-policy-url-missing")
        #expect(support.severity == .warn)
        #expect(rulebook.entry(forRuleID: "support-privacy-url", message: "1.5 Support URL missing") == nil)

        let direct = try #require(rulebook.entry(forRuleID: "paywall-close-delayed", message: "x"))
        #expect(direct.severity == .block)
        #expect(direct.highRisk)
        #expect(direct.latestRejection == "2026-10-02")
        #expect(!direct.viaRef)

        // No rule names these ids, so nothing answers to them.
        #expect(rulebook.entry(forRuleID: "paywall-trial-emphasis", message: "x") == nil)
        #expect(rulebook.entry(forRuleID: "demo-account", message: "x") == nil)

        #expect(rulebook.entry(forRuleID: "private-api", message: "x") == nil)
        #expect(rulebook.entry(forRuleID: "", message: "x") == nil)
    }

    @Test("only FAIL and WARN findings are annotated")
    func annotate() throws {
        let rulebook = Rulebook(rules: [try YAMLDecoderShim.rule(Self.ratingRule)], location: "rules")
        let findings = rulebook.annotate([
            Finding(ruleID: "custom-review-prompt", severity: .warn, message: "5.6.1 prompt"),
            Finding(ruleID: "custom-review-prompt", severity: .pass, message: "5.6.1 fine"),
        ])
        #expect(findings[0].rulebook?.id == "custom-rating-prompt")
        #expect(findings[1].rulebook == nil)
    }

    @Test("review-mode answers to the rule of the same id, and a blocking rule does not change its severity")
    func reviewModeStaysWarn() throws {
        let rule = try YAMLDecoderShim.rule(Self.paywallRule.replacingOccurrences(of: "paywall-close-delayed", with: "review-mode"))
        let rulebook = Rulebook(rules: [rule], location: "rules")
        let findings = rulebook.annotate([Finding(ruleID: "review-mode", severity: .fail, message: "2.5.19 review build told apart")])
        #expect(findings[0].rulebook?.id == "review-mode")
        #expect(findings[0].severity == .fail)
        #expect(rulebook.covers(ruleID: "review-mode"))
        let warn = rulebook.annotate([Finding(ruleID: "review-mode", severity: .warn, message: "2.5.19 review flag")])
        #expect(warn[0].severity == .warn)
    }

    @Test("a rule matched by its own id sets FAIL or WARN from its severity; a finding matched through ref keeps its own")
    func directSeverity() throws {
        let paywall = try YAMLDecoderShim.rule(Self.paywallRule)
        var warnRule = paywall
        warnRule.id = "private-api"
        warnRule.severity = .warn
        let rulebook = Rulebook(rules: [paywall, warnRule, try YAMLDecoderShim.rule(Self.ratingRule)], location: "rules")
        let findings = rulebook.annotate([
            Finding(ruleID: "paywall-close-delayed", severity: .warn, message: "3.1.2 close delayed"),
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 Private API"),
            Finding(ruleID: "custom-review-prompt", severity: .fail, message: "5.6.1 prompt"),
        ])
        #expect(findings.map(\.severity) == [.fail, .warn, .fail])
    }

    @Test("--rulebook-only keeps the findings of named rules and every SKIP")
    func restrict() throws {
        let rulebook = Rulebook(rules: [try YAMLDecoderShim.rule(Self.ratingRule)], location: "rules")
        #expect(rulebook.covers(ruleID: "custom-review-prompt"))
        #expect(rulebook.covers(ruleID: "rating-sentiment-filter"))
        #expect(rulebook.covers(ruleID: "custom-rating-prompt"))
        #expect(!rulebook.covers(ruleID: "private-api"))
        #expect(!rulebook.covers(ruleID: ""))

        let (kept, leftOut) = rulebook.restrict([
            Finding(ruleID: "custom-review-prompt", severity: .warn, message: "5.6.1 prompt"),
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 Private API"),
            Finding(ruleID: "att-usage", severity: .pass, message: "5.1.2 ATT"),
            Finding(ruleID: "private-api", severity: .warn, message: "2.5.1 again"),
            Finding(ruleID: "export-compliance", severity: .skip, message: "no Info.plist"),
        ])
        #expect(kept.map(\.ruleID) == ["custom-review-prompt", "export-compliance"])
        #expect(leftOut == ["att-usage", "private-api"])
    }

    @Test("a --rulebook-only run reports what it left out; without a rulebook it says the flag did nothing")
    func rulebookOnlyRun() throws {
        let project = try Self.folder(["custom-rating-prompt.yaml": Self.ratingRule])
        let rule = FixedRule(findings: [
            Finding(ruleID: "custom-review-prompt", severity: .warn, message: "5.6.1 prompt"),
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 Private API"),
        ])
        let rules = project.url.appendingPathComponent("rules")
        let only = Precheck.run(Precheck.Options(sourceRoot: project.url, toolVersion: "test", rulebookDirectory: rules, rulebookOnly: true), rules: [rule])
        #expect(only.report.verdict == .green)
        #expect(only.report.leftOutByRulebookOnly == ["private-api"])
        #expect(only.notices.contains("--rulebook-only left out 1 rule(s) the rulebook does not name: private-api"))
        let json = try JSONValue.parse(Data(JSONEnvelope.render(only.report).utf8))
        #expect(json["rulebook_only"]?["left_out"]?.arrayValue?.first?.stringValue == "private-api")
        let inputs = ReportInputs(source: "x", layout: only.layout, framework: only.framework)
        #expect(MarkdownReport.render(only.report, inputs: inputs).contains("private-api"))

        let all = Precheck.run(Precheck.Options(sourceRoot: project.url, toolVersion: "test", rulebookDirectory: rules), rules: [rule])
        #expect(all.report.verdict == .red)
        #expect(all.report.leftOutByRulebookOnly == nil)

        let none = try TemporaryProject()
        let noRulebook = Precheck.run(Precheck.Options(sourceRoot: none.url, toolVersion: "test", rulebookOnly: true), rules: [rule])
        #expect(noRulebook.report.verdict == .red)
        #expect(noRulebook.notices.contains { $0.contains("--rulebook-only had no effect") })
    }

    @Test("missing rules are listed and named in the knowledge line")
    func missing() throws {
        let rulebook = Rulebook(rules: [try YAMLDecoderShim.rule(Self.ratingRule)], version: 8, snapshotID: "s-86077aafd415", location: "rules")
        #expect(!rulebook.missingRules.contains("custom-review-prompt"))
        #expect(!rulebook.missingRules.contains("rating-sentiment-filter"))
        #expect(rulebook.missingRules.contains("purpose-string-empty"))
        let lines = Knowledge(rulebook: rulebook).lines
        #expect(lines[0] == "Knowledge: version 8 (s-86077aafd415), from rules.")
        #expect(lines[1].hasPrefix("Not in the rulebook: ai-provider-consent, artifact-executable-loading, banned-content-terms, credentials-to-third-parties, debug-menu-in-prod, demo-account,"))
    }

    @Test("a run reads the rulebook from --rulebook or the config, and reports a rejected one")
    func run() throws {
        let project = try Self.folder(["custom-rating-prompt.yaml": Self.ratingRule])
        try project.write(".compliance.json", #"{"rulebook": "rules"}"#)

        let fromConfig = Precheck.run(Precheck.Options(sourceRoot: project.url, toolVersion: "test"), rules: [])
        #expect(fromConfig.report.knowledge?.source == .folder("rules"))

        let explicit = project.url.appendingPathComponent("rules")
        let fromFlag = Precheck.run(Precheck.Options(sourceRoot: project.url, toolVersion: "test", rulebookDirectory: explicit), rules: [])
        #expect(fromFlag.report.knowledge?.source == .folder(explicit.path))

        let none = try TemporaryProject()
        let without = Precheck.run(Precheck.Options(sourceRoot: none.url, toolVersion: "test"), rules: [])
        #expect(without.report.knowledge == Knowledge(source: .none))
        #expect(!JSONEnvelope.render(without.report).contains("\"knowledge\""))

        let missing = none.url.appendingPathComponent("nowhere")
        let rejected = Precheck.run(Precheck.Options(sourceRoot: none.url, toolVersion: "test", rulebookDirectory: missing), rules: [])
        #expect(rejected.report.knowledge?.source == .rejected(missing.path, reason: "\(missing.path) is not a folder"))
        #expect(rejected.notices.contains { $0.hasPrefix("Rulebook \(missing.path) was not used") })
    }

    @Test("a config rulebook outside the project is ignored unless the config was named")
    func outsideProject() throws {
        let rules = try Self.folder(["custom-rating-prompt.yaml": Self.ratingRule])
        let project = try TemporaryProject()
        try project.write(".compliance.json", #"{"rulebook": "\#(rules.url.appendingPathComponent("rules").path)"}"#)
        let result = Precheck.run(Precheck.Options(sourceRoot: project.url, toolVersion: "test"), rules: [])
        #expect(result.report.knowledge?.source == Knowledge.Source.none)
        #expect(result.notices.contains { $0.contains("ignored rulebook") })

        let named = Precheck.run(Precheck.Options(sourceRoot: project.url, configFile: project.url.appendingPathComponent(".compliance.json"), toolVersion: "test"), rules: [])
        if case .folder = named.report.knowledge?.source {} else { Issue.record("a named config could not point outside the project") }
    }

    @Test("reports carry the rule: JSON, SARIF and Markdown")
    func output() throws {
        // A warn rule, so its finding stays a high-risk WARN; a block rule would make it a FAIL.
        var paywall = try YAMLDecoderShim.rule(Self.paywallRule)
        paywall.severity = .warn
        let rulebook = Rulebook(rules: [paywall, try YAMLDecoderShim.rule(Self.ratingRule)], version: 8, snapshotID: "s-86077aafd415", location: "rules")
        let findings = rulebook.annotate([
            Finding(ruleID: "paywall-close-delayed", severity: .warn, message: "3.1.2 The close button waits 5 seconds"),
            Finding(ruleID: "custom-review-prompt", severity: .warn, message: "5.6.1 A custom rating prompt"),
        ])
        var report = Report(findings: findings, version: "test")
        report.knowledge = Knowledge(rulebook: rulebook)

        let json = try JSONValue.parse(Data(JSONEnvelope.render(report).utf8))
        let first = try #require(json["findings"]?.arrayValue?.first)
        #expect(first["rulebook"]?["id"]?.stringValue == "paywall-close-delayed")
        #expect(first["rulebook"]?["risk"]?.stringValue == "high")
        #expect(first["rulebook"]?["history"]?.arrayValue?.count == 2)
        #expect(json["knowledge"]?["version"]?.intValue == 8)

        let sarif = SARIFReport.render(report)
        #expect(sarif.contains("\"rulebookSeverity\": \"warn\""))

        let inputs = ReportInputs(source: "x", layout: Layout.detect(files: try TemporaryProject().index(), config: PrecheckConfig(), storeAssets: StoreAssetsLocation()), framework: FrameworkDetection(framework: .native, signals: []))
        let markdown = MarkdownReport.render(report, inputs: inputs)
        #expect(markdown.contains("Knowledge: version 8 (s-86077aafd415), from rules."))
        let highRisk = try #require(markdown.range(of: "## Warnings, high risk"))
        let warnings = try #require(markdown.range(of: "## Warnings\n"))
        #expect(highRisk.lowerBound < warnings.lowerBound)
        #expect(markdown.contains("Fix: Show the close button at once."))
        #expect(markdown.contains("Rejected before: 2 time(s), latest 2026-10-02"))
    }

    @Test("rule text cannot form links in the Markdown report")
    func escaping() {
        #expect(MarkdownReport.escapeRuleText("See [here](https://x) <b>") == "See \\[here\\](https://x) &lt;b&gt;")
    }
}

/// Decodes one YAML rule for tests that build a rulebook in memory.
enum YAMLDecoderShim {
    static func rule(_ text: String) throws -> Rulebook.Rule {
        try Rulebook.decode(text, json: false)
    }
}
