import Foundation
import Testing
@testable import Compliance

/// Every fixture project under `Tests/ComplianceFixtures/projects` is scanned and its JSON
/// report compared with `goldens/<project>.json`. A missing golden is written from the current
/// output and the test fails once, so a new or re-recorded golden is always reviewed in the diff.
///
/// To re-record after an intended change: delete the goldens, run the suite twice, review `git diff`.
@Suite("Fixture regression")
struct RegressionTests {
    static let fixturesRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("ComplianceFixtures")

    static var projectsRoot: URL { fixturesRoot.appendingPathComponent("projects") }
    static var goldensRoot: URL { fixturesRoot.appendingPathComponent("goldens") }

    static var projectNames: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: projectsRoot.path)) ?? []
        return names.filter { name in
            var isDirectory: ObjCBool = false
            let path = projectsRoot.appendingPathComponent(name).path
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        .sorted()
    }

    /// The scan every golden is made with: no config file and a fixed version.
    static func scan(_ name: String) -> Report {
        Precheck.run(.init(
            sourceRoot: projectsRoot.appendingPathComponent(name),
            configFile: URL(fileURLWithPath: "/nonexistent"),
            toolVersion: "golden"
        )).report
    }

    @Test func projectsArePresent() {
        #expect(!Self.projectNames.isEmpty)
    }

    @Test(arguments: projectNames)
    func matchesGolden(_ name: String) throws {
        let rendered = JSONEnvelope.render(Self.scan(name))
        let goldenURL = Self.goldensRoot.appendingPathComponent("\(name).json")
        guard let golden = try? String(contentsOf: goldenURL, encoding: .utf8) else {
            try FileManager.default.createDirectory(at: Self.goldensRoot, withIntermediateDirectories: true)
            try rendered.write(to: goldenURL, atomically: true, encoding: .utf8)
            Issue.record("\(name): no golden, so one was recorded at goldens/\(name).json. Review it and run the tests again.")
            return
        }
        guard golden != rendered else { return }

        // Name the first differences, finding by finding, instead of dumping two whole reports.
        let expected = try JSONValue.parse(Data(golden.utf8))
        let actual = try JSONValue.parse(Data(rendered.utf8))
        for key in ["verdict", "summary", "coverage_sections"] where expected[key] != actual[key] {
            Issue.record("\(name) \(key): golden \(expected[key]?.serialized(pretty: false) ?? "absent") ≠ now \(actual[key]?.serialized(pretty: false) ?? "absent")")
        }
        guard case .array(let before)? = expected["findings"], case .array(let after)? = actual["findings"] else {
            Issue.record("\(name): report has no findings array")
            return
        }
        var reported = 0
        for index in 0..<max(before.count, after.count) where reported < 10 {
            let old = index < before.count ? before[index] : nil
            let new = index < after.count ? after[index] : nil
            guard old != new else { continue }
            reported += 1
            Issue.record("\(name) finding #\(index):\ngolden \(old?.serialized(pretty: false) ?? "absent")\nnow    \(new?.serialized(pretty: false) ?? "absent")")
        }
        if reported == 0 {
            Issue.record("\(name): the report text differs from the golden (formatting only)")
        }
    }
}
