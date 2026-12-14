import Foundation
import Testing
@testable import Compliance

/// The App Store SDK schedule: which SDK App Store Connect requires on a date and from a coming one,
/// read from the built-in steps or `sdkRequirements` in the config, and applied to the source hint
/// and the built app.
@Suite("App Store SDK requirement")
struct SDKRequirementsTests {
    static func date(_ day: String) -> Date {
        let formatter = ISO8601DateFormatter()
        return formatter.date(from: day + "T12:00:00Z")!
    }

    @Test("the step in force and the coming one, by date")
    func schedule() {
        let schedule = SDKRequirements.builtIn
        #expect(schedule.inForce(at: Self.date("2026-01-15")) == nil)
        #expect(schedule.upcoming(at: Self.date("2026-01-15"))?.sdk == 26)
        #expect(schedule.inForce(at: Self.date("2026-12-12"))?.sdk == 26)
        #expect(schedule.upcoming(at: Self.date("2026-12-12"))?.sdk == 27)
        #expect(schedule.inForce(at: Self.date("2027-04-01"))?.sdk == 27)
        #expect(schedule.upcoming(at: Self.date("2027-04-01")) == nil)
        #expect(SDKRequirements.Entry(sdk: 27, from: "2027-04-01").month == "April 2027")
    }

    @Test("an iOS 26.2 build: accepted now with a warning, refused from April 2027")
    func verdicts() {
        let schedule = SDKRequirements.builtIn
        let now = Self.date("2026-12-12")
        #expect(schedule.judge(sdk: 25, at: now) == .refused(.init(sdk: 26, from: "2026-04-01")))
        #expect(schedule.judge(sdk: 26, at: now) == .upcoming(.init(sdk: 27, from: "2027-04-01")))
        #expect(schedule.judge(sdk: 27, at: now) == .meets)
        #expect(schedule.judge(sdk: 26, at: Self.date("2027-04-02")) == .refused(.init(sdk: 27, from: "2027-04-01")))
        #expect(SDKRequirements.sentence(schedule.judge(sdk: 26, at: now), built: "iOS 26.2 SDK")
            == "built with the iOS 26.2 SDK; starting April 2027, uploads must be built with the iOS 27 SDK (Xcode 27) or later")
    }

    @Test("sdkRequirements in the config replaces the built-in schedule; a bad one is ignored with a notice")
    func config() throws {
        let custom = PrecheckConfig(raw: try JSONValue.parse(Data(#"{"sdkRequirements": [{"sdk": 28, "from": "2028-04-01"}, {"sdk": 27, "from": "2027-04-01"}]}"#.utf8)))
        let (read, notice) = SDKRequirements.from(custom)
        #expect(notice == nil)
        #expect(read.entries.map(\.sdk) == [27, 28])
        #expect(SDKRequirements.from(PrecheckConfig()).requirements == .builtIn)
        for bad in [#"{"sdkRequirements": []}"#, #"{"sdkRequirements": [{"sdk": 27}]}"#, #"{"sdkRequirements": [{"sdk": 27, "from": "April 2027"}]}"#,
                    #"{"sdkRequirements": [{"sdk": 27, "from": "2027-13-01"}]}"#, #"{"sdkRequirements": "27"}"#] {
            let (fallback, problem) = SDKRequirements.from(PrecheckConfig(raw: try JSONValue.parse(Data(bad.utf8))))
            #expect(fallback == .builtIn, "\(bad)")
            #expect(problem?.contains("ignored sdkRequirements") == true, "\(bad)")
        }
    }

    static func sourceFinding(_ lastUpgrade: Int?, now: String, config: String? = nil, files: [String: String] = [:]) throws -> Finding? {
        let project = try TemporaryProject()
        try project.write("App/App.swift", "@main struct App {}\n")
        if let lastUpgrade { try project.write("App.xcodeproj/project.pbxproj", "objectVersion = 54;\ncompatibilityVersion = \"Xcode 3.2\";\nLastUpgradeCheck = \(lastUpgrade);\n") }
        if let config { try project.write(".compliance.json", config) }
        for (path, text) in files { try project.write(path, text) }
        let result = Precheck.run(.init(sourceRoot: project.url, toolVersion: "t", now: date(now)))
        return result.report.findings.first { $0.ruleID == RuleID.xcodeSDKRequirement.rawValue }
    }

    @Test("source: never a warning or failure; not checked, with the minimum and a hint to pass the built app")
    func source() throws {
        for value in [1520, 2620, 2700] {
            let finding = try #require(try Self.sourceFinding(value, now: "2026-12-12"))
            #expect(finding.severity == .skip, "\(value)")
            #expect(finding.message.contains("not checked: the SDK an app is built with is known only from the built app (DTSDKName, DTXcode); pass it with --path"))
            #expect(finding.message.contains("App Store Connect requires the iOS 26 SDK (Xcode 26) since April 2026, and the iOS 27 SDK (Xcode 27) from April 2027."))
        }
        // An old LastUpgradeCheck says nothing about the build, so it is not shown; one at the announced Xcode is.
        #expect(try Self.sourceFinding(1520, now: "2026-12-12")?.detail == [])
        #expect(try Self.sourceFinding(2620, now: "2026-12-12")?.detail == [])
        #expect(try Self.sourceFinding(2700, now: "2026-12-12")?.detail == ["the project was last upgraded in Xcode 27 (LastUpgradeCheck 2700 in App.xcodeproj/project.pbxproj)"])
        #expect(try Self.sourceFinding(2640, now: "2026-12-12", config: #"{"sdkRequirements": [{"sdk": 26, "from": "2026-04-01"}]}"#)?.detail
                == ["the project was last upgraded in Xcode 26.4 (LastUpgradeCheck 2640 in App.xcodeproj/project.pbxproj)"])
        let later = try #require(try Self.sourceFinding(2620, now: "2027-05-01"))
        #expect(later.message.contains("App Store Connect requires the iOS 27 SDK (Xcode 27) since April 2027."))
        #expect(try Self.sourceFinding(nil, now: "2026-12-12") == nil)
    }

    @Test("source: the Xcode the repository pins is shown as information")
    func pins() throws {
        let files = [
            ".xcode-version": "26.2\n",
            "eas.json": "{\"build\": {\"production\": {\"ios\": {\"image\": \"macos-sequoia-15.5-xcode-26.2\"}}, // the store build\n \"preview\": {\"ios\": {\"simulator\": true},},}}",
            ".github/workflows/ios.yml": "jobs:\n  build:\n    steps:\n      # xcode-version: 15.0\n      - uses: maxim-lobanov/setup-xcode@v1\n        with:\n          xcode-version: '26.2'\n      - run: sudo xcode-select -s /Applications/Xcode_26.2.app\n",
            "bitrise.yml": "stack: osx-xcode-26.1.x\n",
            "codemagic.yaml": "workflows:\n  ios:\n    environment:\n      xcode: latest\n",
            "fastlane/Fastfile": "xcodes(version: \"26.0\")\n",
        ]
        let finding = try #require(try Self.sourceFinding(nil, now: "2026-12-12", files: files))
        #expect(finding.severity == .skip)
        #expect(finding.detail == [
            ".xcode-version pins Xcode 26.2",
            "eas.json build profile production uses the image macos-sequoia-15.5-xcode-26.2",
            "bitrise.yml selects Xcode 26.1.x",
            "codemagic.yaml selects Xcode latest",
            "fastlane/Fastfile selects Xcode 26.0",
            ".github/workflows/ios.yml selects Xcode 26.2",
        ])
    }

    @Test("source and built app: the built app's SDK settles the not-checked source record")
    func settledByBuiltApp() throws {
        let project = try TemporaryProject()
        try project.write("App/App.swift", "@main struct App {}\n")
        try project.write("App.xcodeproj/project.pbxproj", "LastUpgradeCheck = 1520;\n")
        // The built app is reconciled only when its bundle identifier is one the project declares.
        try project.write("App/Info.plist", #"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.app</string></dict></plist>"#)
        var spec = ArtifactTests.cleanSpec()
        spec.info["DTSDKName"] = "iphoneos26.2"
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("out/App.app"))
        let result = Precheck.run(.init(sourceRoot: project.url, artifact: ArtifactInput(path: app), toolVersion: "t", now: Self.date("2026-12-12")))
        let source = try #require(result.report.findings.first { $0.ruleID == RuleID.xcodeSDKRequirement.rawValue })
        #expect(source.severity == Severity.resolved)
        #expect(source.resolvedBy == RuleID.artifactSDK.rawValue)
        #expect(result.report.findings.first { $0.ruleID == RuleID.artifactSDK.rawValue }?.severity == .warn)
    }

    static func builtApp(sdk: String, now: String) throws -> Precheck.Result {
        let project = try TemporaryProject()
        var spec = ArtifactTests.cleanSpec()
        spec.info["DTSDKName"] = sdk
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("App.app"))
        return Precheck.run(.init(sourceRoot: nil, artifact: ArtifactInput(path: app), toolVersion: "t", now: date(now)))
    }

    @Test("built app: below the step in force is a FAIL, below a coming one a WARN, otherwise a PASS")
    func builtApp() throws {
        func sdkFinding(_ result: Precheck.Result) throws -> Finding {
            try #require(result.report.findings.first { $0.ruleID == RuleID.artifactSDK.rawValue })
        }
        let warned = try sdkFinding(try Self.builtApp(sdk: "iphoneos26.2", now: "2026-12-12"))
        #expect(warned.severity == .warn)
        #expect(warned.message.contains("built with the iOS 26.2 SDK; starting April 2027, uploads must be built with the iOS 27 SDK (Xcode 27) or later"))
        let refused = try sdkFinding(try Self.builtApp(sdk: "iphoneos26.2", now: "2027-04-02"))
        #expect(refused.severity == .fail)
        #expect(refused.message.contains("refused uploads below the iOS 27 SDK (Xcode 27) since April 2027 (ITMS-90725)"))
        let passed = try sdkFinding(try Self.builtApp(sdk: "iphoneos27.0", now: "2027-04-02"))
        #expect(passed.severity == .pass)
    }
}
