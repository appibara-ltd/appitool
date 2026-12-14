import Foundation
import Testing
@testable import Compliance

/// Reading the hand-driven runtime checks from a transcript.
@Suite struct RuntimeTranscriptTests {
    @Test("a column-0 DYNAMIC line becomes a record; anything else is not one")
    func parseLine() throws {
        let pass = try #require(RuntimeReview.parseTranscriptLine("DYNAMIC-PASS: 3.1.2 [dyn-restore-tap] — Restore opened the purchase sheet\r"))
        #expect(pass.status == .pass)
        #expect(pass.guideline == "3.1.2")
        #expect(pass.check == "dyn-restore-tap")
        #expect(pass.message == "Restore opened the purchase sheet")

        let keyed = try #require(RuntimeReview.parseTranscriptLine("DYNAMIC-FINDING:  5.1.1(ii)  [dyn-permission-prompt:NSCameraUsageDescription] - no prompt before the camera opened"))
        #expect(keyed.status == .finding)
        #expect(keyed.guideline == "5.1.1(ii)")
        #expect(keyed.key == "NSCameraUsageDescription")
        #expect(keyed.message == "no prompt before the camera opened")

        let bare = try #require(RuntimeReview.parseTranscriptLine("DYNAMIC-SKIP: 2.1"))
        #expect(bare.status == .skip)
        #expect(bare.check == "")
        #expect(bare.message == "")

        #expect(RuntimeReview.parseTranscriptLine("  DYNAMIC-PASS: 2.1 [dyn-demo-login] — indented") == nil)
        #expect(RuntimeReview.parseTranscriptLine("Signed in fine, DYNAMIC-PASS") == nil)
        #expect(RuntimeReview.parseTranscriptLine("DYNAMIC-MAYBE: 2.1 [dyn-demo-login] — x") == nil)
    }

    @Test("only the hand-driven checks are imported")
    func importTranscript() {
        let text = """
        Notes from the session
        DYNAMIC-PASS: 3.1.2 [dyn-paywall-visible] — paywall shown after onboarding
        DYNAMIC-PASS: 2.1 [dyn-launch] — quorum 3/3 passed
        DYNAMIC-FINDING: 5.1.1(ii) [dyn-permission-prompt:NSPhotoLibraryUsageDescription] — picker opened without a prompt
        DYNAMIC-PASS: 2.1 — no id

        DYNAMIC-SKIP: 2.3.3 [dyn-screenshot-parity] — no store screenshots to compare
        """
        let imported = RuntimeReview.importTranscript(text)
        #expect(imported.records.map(\.check) == ["dyn-paywall-visible", "dyn-permission-prompt:NSPhotoLibraryUsageDescription", "dyn-screenshot-parity"])
        #expect(imported.ignored == ["dyn-launch", "a line without a check id"])
    }

    @Test("an imported FINDING is a runtime warning in the report")
    func importedFinding() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("compliance-transcript-\(UUID().uuidString)/Release-iphonesimulator")
        let app = folder.appendingPathComponent("App.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder.deletingLastPathComponent()) }
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.app", "CFBundleExecutable": "App"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))

        let records = RuntimeReview.importTranscript("DYNAMIC-FINDING: 3.1.2 [dyn-restore-tap] — Restore did nothing").records
        let result = Precheck.run(.init(
            sourceRoot: nil,
            toolVersion: "test",
            runtime: RuntimeReview.Input(app: app, records: records, buildConfig: RuntimeReview.buildConfig(app: app))
        ))
        let restore = try #require(result.report.findings.first { $0.ruleID == "dyn-restore-tap" })
        #expect(restore.severity == .warn)
        #expect(restore.evidence == .runtime)
    }
}
