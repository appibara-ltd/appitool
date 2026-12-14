import Foundation
import Testing
@testable import Compliance

/// The guideline checks against labelled cases (`static-guideline-cases.json`): each positive
/// case warns, each clean case passes, and each skip case abstains.
@Suite("Static guideline checks")
struct StaticGuidelineTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let ruleID: String
        let kind: String
        let files: [String: String]
        var testDescription: String { "\(ruleID) \(kind)" }
    }

    static var cases: [Case] {
        let url = RegressionTests.fixturesRoot.appendingPathComponent("static-guideline-cases.json")
        guard let data = try? Data(contentsOf: url),
              case .array(let rows)? = try? JSONValue.parse(data) else { return [] }
        var cases: [Case] = []
        for row in rows {
            let rule = row["rule_id"]?.stringValue ?? ""
            for kind in ["positive", "clean", "skip"] {
                guard case .object(let members)? = row[kind] else { continue }
                var files: [String: String] = [:]
                for member in members { files[member.key] = member.value.stringValue ?? "" }
                cases.append(Case(ruleID: rule, kind: kind, files: files))
            }
        }
        return cases
    }

    static func evaluate(_ files: [String: String]) throws -> StaticGuidelineResult {
        let project = try TemporaryProject()
        for (path, text) in files { try project.write(path, text) }
        return StaticGuidelines.evaluate(
            files: project.index(),
            storeAssets: "apple",
            mainPlist: project.url.appendingPathComponent("Info.plist"),
            excludes: []
        )
    }

    @Test func casesArePresent() {
        #expect(Self.cases.count >= 44)
    }

    @Test(arguments: cases)
    func labelledCase(_ testCase: Case) throws {
        let outcome = try #require(try Self.evaluate(testCase.files).outcomes[testCase.ruleID])
        let expected: StaticOutcome.Status = testCase.kind == "positive" ? .warn : testCase.kind == "clean" ? .pass : .skip
        #expect(outcome.status == expected, "\(outcome)")
        #expect(!outcome.reason.isEmpty)
    }

    @Test func malformedManifestAbstainsWithoutLosingMetadata() throws {
        let result = try Self.evaluate(["Info.plist": "<plist><dict>", "apple/en-US/metadata/name.txt": "Daily Journal"])
        #expect(result.outcomes["intent-handler-parity"]?.status == .skip)
        #expect(result.outcomes["metadata-emoji"]?.status == .pass)
    }

    @Test func oversizedSourceIsAnInputGap() throws {
        let filler = String(repeating: "// filler", count: 240_000)
        let result = try Self.evaluate([
            "Info.plist": "<plist><dict><key>INIntentsSupported</key><array><string>SendIntent</string></array></dict></plist>",
            "Handler.swift": filler + "\nclass Handler: INExtension {}",
        ])
        #expect(result.outcomes["intent-handler-parity"]?.status == .skip)
        #expect(result.inputGapPaths == ["Handler.swift"])
    }

    @Test func commentsAreStrippedButStringsKept() {
        let source = "let a = \"// not a comment\" // gone\n/* gone\n too */ let b = 1"
        #expect(StaticInputs.uncomment(source) == "let a = \"// not a comment\" \n\n let b = 1")
    }

    @Test func fileSuffix() {
        #expect(StaticInputs.suffix(of: "ios/App/Info.plist") == ".plist")
        #expect(StaticInputs.suffix(of: ".swift") == "")
        #expect(StaticInputs.suffix(of: "Podfile") == "")
    }
}
