import Foundation
import Testing
@testable import Compliance

@Suite("Custom rules")
struct CustomRulesTests {
    static func parse(_ json: String) throws -> [CustomRule] {
        try CustomRuleFile.parse(Data(json.utf8))
    }

    static func problems(_ json: String) -> [String] {
        do {
            _ = try parse(json)
            return []
        } catch let error as CustomRuleFile.LoadError {
            return error.problems
        } catch {
            return ["\(error)"]
        }
    }

    /// A printed path or location without a leading `./`.
    static func plain(_ text: String?) -> String? {
        guard let text else { return nil }
        return text.hasPrefix("./") ? String(text.dropFirst(2)) : text
    }

    /// Runs only the given custom rules over a project.
    static func run(_ project: TemporaryProject, _ rules: [CustomRule]) -> [Finding] {
        Precheck.run(.init(sourceRoot: project.url, customRules: rules, toolVersion: "t"), rules: []).report.findings
    }

    @Test("a rule file reads with defaults filled in")
    func parsesDefaults() throws {
        let rules = try Self.parse("""
        {"rules": [
          {"id": "beta-wording", "guideline": "2.2", "message": "Beta wording", "pattern": "\\\\bbeta\\\\b", "ignoreCase": true},
          {"id": "eula-link", "guideline": "3.1.2", "message": "No Terms of Use link", "pattern": "apple.com/legal", "in": "store-assets",
           "when": "absent", "severity": "fail", "confidence": "review-risk"}
        ]}
        """)
        #expect(rules.count == 2)
        #expect(rules[0] == CustomRule(id: "beta-wording", guideline: "2.2", message: "Beta wording", pattern: "\\bbeta\\b", ignoreCase: true))
        #expect(rules[0].files == ScanContext.sourceIncludes)
        #expect(rules[0].evidence == .source)
        #expect(rules[1].scope == .storeAssets)
        #expect(rules[1].files == ["*.txt"])
        #expect(rules[1].evidence == .metadata)
        #expect(rules[1].severity == .fail)
        #expect(rules[1].expectation == .absent)
        #expect(rules[1].confidence == .reviewRisk)
    }

    @Test("every problem in the file is reported")
    func problems() {
        let problems = Self.problems("""
        {"rules": [
          {"id": "private-api", "guideline": "2.5.1", "message": "m", "pattern": "x"},
          {"id": "Bad_Id", "guideline": "two", "message": "m", "pattern": "(", "colour": "red"},
          {"id": "dup", "guideline": "2.1", "message": "m", "pattern": "x", "severity": "info", "in": "everywhere"},
          {"id": "dup", "guideline": "2.1", "message": "m", "pattern": "x"},
          {"guideline": "2.1", "pattern": "x"}
        ], "extra": 1}
        """)
        #expect(problems.contains("unknown key \"extra\""))
        #expect(problems.contains("rules[0].id \"private-api\" is a built-in rule id"))
        #expect(problems.contains("rules[1] has an unknown key \"colour\""))
        #expect(problems.contains { $0.hasPrefix("rules[1].id \"Bad_Id\" must be lowercase") })
        #expect(problems.contains { $0.hasPrefix("rules[1].guideline \"two\"") })
        #expect(problems.contains("rules[1].pattern is not a valid regular expression"))
        #expect(problems.contains("rules[2].severity must be \"fail\" or \"warn\""))
        #expect(problems.contains { $0.hasPrefix("rules[2].in must be one of") })
        #expect(problems.contains("rules[3].id \"dup\" is used by an earlier rule"))
        #expect(problems.contains("rules[4].id is required"))
        #expect(problems.contains("rules[4].message is required"))
        #expect(Self.problems("[]") == ["the top level must be an object with a \"rules\" array"])
        #expect(Self.problems("{") == ["not valid JSON"])
        #expect(Self.problems(#"{"rules": []}"#).isEmpty)
    }

    @Test("ids follow the inline marker form")
    func ids() {
        #expect(CustomRuleFile.isValidID("beta-wording"))
        #expect(CustomRuleFile.isValidID("a1-b2"))
        #expect(!CustomRuleFile.isValidID("1abc"))
        #expect(!CustomRuleFile.isValidID("a--b"))
        #expect(!CustomRuleFile.isValidID("a-"))
        #expect(!CustomRuleFile.isValidID("Beta"))
    }

    @Test("every matching line is a finding with its guideline, classification and evidence line")
    func presentMatches() throws {
        let project = try TemporaryProject()
        try project.write("ios/App/Info.plist")
        try project.write("ios/App/App.swift", "let title = \"Beta build\"\nlet other = 1\nlet x = \"BETA\"\n")
        try project.write("ios/App/Tests/AppTests.swift", "// beta\n")
        let rule = CustomRule(id: "beta-wording", guideline: "2.2", message: "Beta wording", pattern: "\\bbeta\\b",
                              ignoreCase: true, exclude: ["*/Tests/*"])
        let findings = Self.run(project, [rule])
        #expect(findings.map { Self.plain($0.location) } == ["ios/App/App.swift:1", "ios/App/App.swift:3"])
        #expect(findings.allSatisfy { $0.ruleID == "beta-wording" && $0.severity == .warn && $0.guideline == "2.2" })
        #expect(findings.first?.evidence == .source)
        #expect(findings.first?.confidence == .judgmentCall)
        #expect(findings.first?.detail.map { Self.plain($0) } == ["ios/App/App.swift:1:let title = \"Beta build\""])
    }

    @Test("no match passes; a missing part of the project skips")
    func passAndSkip() throws {
        let project = try TemporaryProject()
        try project.write("ios/App/Info.plist")
        try project.write("ios/App/App.swift", "let x = 1\n")
        let app = CustomRule(id: "beta-wording", guideline: "2.2", message: "Beta wording", pattern: "beta")
        let store = CustomRule(id: "store-beta", guideline: "2.2", message: "Beta in the listing", pattern: "beta", scope: .storeAssets)
        let findings = Self.run(project, [app, store])
        #expect(findings.map(\.severity) == [.pass, .skip])
        #expect(findings[1].message.contains("no store assets folder"))
    }

    @Test("an absent requirement fails without a location and passes where it is found")
    func absent() throws {
        let project = try TemporaryProject()
        try project.write("apple/en-US/metadata/description.txt", "A great app.\n")
        let rule = CustomRule(id: "eula-link", guideline: "3.1.2", message: "No Terms of Use link", pattern: "apple\\.com/legal",
                              scope: .storeAssets, severity: .fail, expectation: .absent)
        let missing = Self.run(project, [rule])
        #expect(missing.map(\.severity) == [.fail])
        #expect(missing.first?.file == nil)
        #expect(missing.first?.evidence == .metadata)

        try project.write("apple/de-DE/metadata/description.txt", "Terms: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/\n")
        let found = Self.run(project, [rule])
        #expect(found.map(\.severity) == [.pass])
        #expect(Self.plain(found.first?.location) == "apple/de-DE/metadata/description.txt:1")
    }

    @Test("custom findings are suppressed like built-in ones: ignore file, inline marker and baseline")
    func suppression() throws {
        let project = try TemporaryProject()
        try project.write("ios/App/Info.plist")
        try project.write("ios/App/App.swift", "let a = \"beta\" // compliance:ignore beta-wording\nlet gap = 0\nlet b = \"beta\"\n")
        try project.write("ios/App/Legacy.swift", "let c = \"beta\"\n")
        try project.write(IgnoreFile.fileName, "beta-wording ios/App/Legacy.swift\n")
        let rule = CustomRule(id: "beta-wording", guideline: "2.2", message: "Beta wording", pattern: "beta")
        let result = Precheck.run(.init(sourceRoot: project.url, customRules: [rule], toolVersion: "t"), rules: [])
        let byLocation = Dictionary(uniqueKeysWithValues: result.report.findings.map { (Self.plain($0.location) ?? "", $0.suppressionReason) })
        #expect(byLocation["ios/App/App.swift:1"] == .some("inline"))
        #expect(byLocation["ios/App/App.swift:3"] == .some(nil))
        #expect(byLocation["ios/App/Legacy.swift:1"] == .some("rule-path:beta-wording:ios/App/Legacy.swift"))
        #expect(!result.notices.contains { $0.contains("unknown rule-id") })
        #expect(result.report.verdict == .green)
    }

    @Test("custom rules run after the built-in rules and only with a source root")
    func order() throws {
        let project = try TemporaryProject()
        try project.write("ios/App/Info.plist")
        try project.write("ios/App/App.swift", "let a = \"beta\"\n")
        let rule = CustomRule(id: "beta-wording", guideline: "2.2", message: "Beta wording", pattern: "beta", severity: .fail)
        let result = Precheck.run(.init(sourceRoot: project.url, customRules: [rule], toolVersion: "t"))
        #expect(result.report.findings.last?.ruleID == "beta-wording")
        #expect(result.report.verdict == .red)
        let artifactOnly = Precheck.run(.init(sourceRoot: nil, customRules: [rule], toolVersion: "t"), rules: [])
        #expect(artifactOnly.report.findings.isEmpty)
    }

    @Test("the ignore file accepts custom rule ids only when they are defined")
    func ignoreIds() {
        #expect(IgnoreFile.parse("beta-wording\n").notices == ["unknown rule-id beta-wording in .compliance-ignore (ignored)"])
        #expect(IgnoreFile.parse("beta-wording\n", customRules: ["beta-wording"]).rules == ["beta-wording"])
    }
}
