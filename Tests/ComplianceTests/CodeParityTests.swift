import Foundation
import Testing
@testable import Compliance

/// The code checker end to end: parity verdicts on React Native, Expo and Flutter, the review-mode
/// check on every stack, how its findings fold into the source findings, and its gap records.
@Suite("Code checker parity")
struct CodeParityTests {
    static func scan(_ name: String, codeRules: URL? = CodeInventoryTests.rulesDirectory, rulebook: URL? = nil) -> Precheck.Result {
        Precheck.run(.init(
            sourceRoot: CodeInventoryTests.fixtures.appendingPathComponent(name),
            configFile: URL(fileURLWithPath: "/nonexistent"),
            toolVersion: "test",
            rulebookDirectory: rulebook,
            codeRulesDirectory: codeRules
        ))
    }

    static func code(_ result: Precheck.Result, _ rule: RuleID) -> [Finding] {
        result.report.findings.filter { $0.ruleID == rule.rawValue && $0.checker == .code }
    }

    static func verdicts(_ name: String) throws -> [CodeVerdict] {
        CodeChecker.run(root: CodeInventoryTests.fixtures.appendingPathComponent(name), rules: try CodeInventoryTests.rules()).verdicts
    }

    static func verdict(_ verdicts: [CodeVerdict], _ rule: RuleID) throws -> CodeVerdict {
        try #require(verdicts.first { $0.rule == rule })
    }

    @Test("bare React Native: every parity rule judged, problems as WARN with redacted evidence")
    func reactNative() throws {
        let verdicts = try Self.verdicts("rn-bare")
        let failed = Set(verdicts.filter { $0.status == .fail }.map(\.rule))
        #expect(failed == [.usageDescriptionCrosscheck, .trackingSDKNoATT, .subscriptionLinksRestore, .customReviewPrompt,
                           .aiProviderConsent, .siwaParity, .accountNoDelete, .reviewMode, .ratingPromptFirstSession,
                           .genericPurposeString, .configRemoteKeysUnread])
        // Every parity rule is judged; the build config checks speak only on a finding.
        let rules = Set(verdicts.map(\.rule))
        #expect(rules.isSubset(of: Set(CodeFindings.titles.keys)))
        #expect(Set(CodeFindings.titles.keys).subtracting(rules).allSatisfy { $0.rawValue.hasPrefix("config-") || $0 == .permissionPrimingCTA || $0 == .privacyManifestParity || $0 == .backgroundModesUnused })

        let purpose = try Self.verdict(verdicts, .usageDescriptionCrosscheck)
        #expect(purpose.message.contains("NSCameraUsageDescription is a placeholder"))
        #expect(purpose.evidence.first?.text == #"ios/ShopApp/Environment/Prod/Info.plist:9: NSCameraUsageDescription = "TODO""#)
        #expect(try Self.verdict(verdicts, .subscriptionLinksRestore).message.contains("src/paywall, lacks: privacy"))
        #expect(try Self.verdict(verdicts, .customReviewPrompt).evidence.map(\.path) == ["src/screens/OnboardingScreen.tsx"])
        #expect(try Self.verdict(verdicts, .aiProviderConsent).evidence.first?.quote.contains("Bearer [credential]") == true)
        #expect(try Self.verdict(verdicts, .webviewWrapper).status == .pass)

        let result = Self.scan("rn-bare")
        let warn = try #require(Self.code(result, .trackingSDKNoATT).first)
        #expect(warn.severity == .warn)
        #expect(warn.message.hasPrefix("5.1.2 Tracking SDK — code: An ads or attribution SDK is in the app"))
        #expect(warn.evidence == .source)
        #expect(result.report.findings.filter { $0.ruleID == RuleID.trackingSDKNoATT.rawValue && $0.severity == .pass }.isEmpty)
        #expect(!result.report.findings.contains { $0.ruleID == RuleID.frameworkNotAudited.rawValue })
        #expect(!result.report.findings.contains { $0.ruleID == RuleID.codeChecksNotAudited.rawValue })
        #expect(result.report.findings.filter { $0.checker == .code }.allSatisfy { $0.severity != .fail })
    }

    @Test("review mode: a shipped build default below the app's build arms it")
    func reviewModeArmed() throws {
        let rn = try Self.verdict(Self.verdicts("rn-bare"), .reviewMode)
        #expect(rn.armed == true)
        #expect(rn.message.contains("appBuildNumber = 10 turns it on for builds above it, and the app's build is 42 (ios/ShopApp.xcodeproj/project.pbxproj)"))
        #expect(!rn.message.contains("appBuildNumber = 1,"))
        let flutter = try Self.verdict(Self.verdicts("flutter-app"), .reviewMode)
        #expect(flutter.armed == true)
        #expect(flutter.message.contains("app_build_number = 11"))
        #expect(flutter.message.contains("12 (pubspec.yaml)"))
    }

    @Test("review mode: a 999999 placeholder or no reader only needs a look; native apps get the check too")
    func reviewModeOff() throws {
        let expo = try Self.verdict(Self.verdicts("expo-app"), .reviewMode)
        #expect(expo.status == .fail)
        #expect(expo.armed == false)
        #expect(expo.message.hasPrefix("needs a look: review-mode code was found (rm-rc-build-key)"))
        let native = try Self.verdicts("native-app")
        #expect(native.map(\.rule) == [.reviewMode] + CodeChecker.ownRules)
        #expect(native[0].armed == false)
        #expect(native[0].message.contains("No shipped default was found"))
        #expect(CodeChecker.isPlaceholderBuild("999999"))
        #expect(CodeChecker.isPlaceholderBuild("99999.9"))
        #expect(!CodeChecker.isPlaceholderBuild("2026102401"))
        #expect(CodeChecker.compareVersions("1.10", "1.9") == 1)
        #expect(CodeChecker.compareVersions("1.0", "1") == 0)
    }

    @Test("Expo: texts from the config, over-the-air updates, Expo Router screens")
    func expo() throws {
        let verdicts = try Self.verdicts("expo-app")
        let purpose = verdicts.filter { $0.rule == .usageDescriptionCrosscheck }
        #expect(purpose.map(\.status) == [.pass, .fail])
        #expect(purpose[1].message.contains("NSMicrophoneUsageDescription (no microphone package or call found)"))
        let ota = try Self.verdict(verdicts, .otaUpdatesEnabled)
        #expect(ota.status == .fail)
        #expect(ota.message == "over-the-air updates are in the build and the app fetches them at runtime")
        #expect(try Self.verdict(verdicts, .minFunctionalityNav).message == "the app has 3 screens of its own")
        #expect(try Self.verdict(verdicts, .executableCodeDownload).status == .pass)
    }

    @Test("Flutter: Google sign-in without Sign in with Apple; a workspace paywall with all three links")
    func flutter() throws {
        let verdicts = try Self.verdicts("flutter-app")
        #expect(try Self.verdict(verdicts, .siwaParity).status == .fail)
        #expect(try Self.verdict(verdicts, .siwaParity).evidence.map(\.path) == ["lib/screens/login_screen.dart"])
        #expect(try Self.verdict(verdicts, .usageDescriptionCrosscheck).status == .pass)
        let workspace = try Self.verdicts("flutter-workspace")
        let paywall = try Self.verdict(workspace, .subscriptionLinksRestore)
        #expect(paywall.status == .pass)
        #expect(paywall.message == "paywall app/lib/paywall has Restore, Terms and Privacy")
    }

    @Test("without code rules a React Native or Flutter app gets a gap record; a native app none")
    func noRules() throws {
        let result = Self.scan("rn-bare", codeRules: nil)
        let gap = try #require(result.report.findings.first { $0.ruleID == RuleID.codeChecksNotAudited.rawValue })
        #expect(gap.severity == .skip)
        #expect(gap.message.contains("no code rules were given"))
        let frameworkGap = try #require(result.report.findings.firstIndex { $0.ruleID == RuleID.frameworkNotAudited.rawValue })
        #expect(result.report.findings[frameworkGap + 1].ruleID == RuleID.codeChecksNotAudited.rawValue)
        #expect(!result.report.findings.contains { $0.checker == .code })
        #expect(!Self.scan("native-app", codeRules: nil).report.findings.contains { $0.ruleID == RuleID.codeChecksNotAudited.rawValue })
    }

    @Test("a rejected code rules folder is named in a notice and in the gap record")
    func rejected() throws {
        let project = try TemporaryProject()
        try project.write("signals.yaml", "signals: nope\n")
        try project.write("capabilities.yaml", "capabilities: {}\n")
        let result = Self.scan("flutter-app", codeRules: project.url)
        #expect(result.notices.contains { $0.hasPrefix("Code rules \(project.url.path) were not used: signals.yaml does not pass") })
        let gap = try #require(result.report.findings.first { $0.ruleID == RuleID.codeChecksNotAudited.rawValue })
        #expect(gap.message.contains("were not used"))
    }

    @Test("files left unread: a budget gap, and no code check passes")
    func budget() throws {
        var limits = CodeInventory.Limits()
        limits.maxFiles = 3
        let result = CodeChecker.run(root: CodeInventoryTests.fixtures.appendingPathComponent("flutter-app"), rules: try CodeInventoryTests.rules(), limits: limits)
        #expect(result.skipped.overBudget > 0)
        #expect(!result.verdicts.contains { $0.status == .pass })
        #expect(result.verdicts.contains { $0.status == .notChecked && $0.message == CodeChecker.partialRead })
        let project = try TemporaryProject()
        let gap = try #require(CodeFindings.budgetGap(result.skipped, limits: limits, context: project.context()))
        #expect(gap.ruleID == "code-budget-not-audited")
        #expect(gap.message.contains("past the 3-file limit"))
    }

    @Test("merging: a code pass resolves the source warnings of the rules it decides, and leaves others standing")
    func merge() throws {
        let project = try TemporaryProject()
        let context = project.context()
        let sourceWarn = { (rule: RuleID) in Finding(ruleID: rule.rawValue, severity: .warn, message: "4.2 source warning") }
        let findings = [sourceWarn(.siwaParity), sourceWarn(.webviewWrapper), Finding(ruleID: RuleID.attUsage.rawValue, severity: .pass, message: "5.1.2 ok")]
        let verdicts = [
            CodeVerdict(rule: .siwaParity, status: .pass, message: "social sign-in comes with Sign in with Apple"),
            CodeVerdict(rule: .webviewWrapper, status: .pass, message: "no WebView found"),
            CodeVerdict(rule: .attUsage, status: .fail, message: "the app asks for tracking permission but it is missing", evidence: [.init(path: "a.ts", line: 3, quote: "x")]),
            CodeVerdict(rule: .accountNoDelete, status: .notChecked, message: "not read"),
        ]
        let merged = CodeFindings.merge(verdicts, into: findings, context: context, decides: CodeFindings.codeDecides)
        #expect(merged.map(\.ruleID) == ["siwa-parity", "siwa-parity", "webview-wrapper", "att-usage", "account-no-delete"])
        #expect(merged[0].severity == .resolved)
        #expect(merged[0].resolvedBy == "code-checker")
        #expect(merged[1].severity == .pass && merged[1].checker == .code)
        #expect(merged[2].severity == .warn && merged[2].checker == nil)
        #expect(merged[3].severity == .warn && merged[3].location == "a.ts:3" && merged[3].detail == ["a.ts:3: x"])
        #expect(merged[4].severity == .skip)
    }

    @Test("a rulebook never makes a code finding a FAIL; an unarmed switch is not high risk")
    func rulebook() throws {
        let project = try TemporaryProject()
        try project.write("version.json", #"{ "version": "1" }"#)
        for (id, guideline) in [("review-mode", "2.5.19"), ("tracking-sdk-no-att", "5.1.2")] {
            try project.write("\(id).yaml", """
            id: \(id)
            guideline: "\(guideline)"
            title: \(id)
            severity: block
            risk: high
            fix: Fix it.
            checks:
              - by: code
            """)
        }
        let result = Self.scan("native-app", rulebook: project.url)
        let review = try #require(Self.code(result, .reviewMode).first)
        #expect(review.severity == .warn)
        #expect(review.rulebook?.id == "review-mode")
        #expect(review.rulebook?.highRisk == false)
        let armed = try #require(Self.code(Self.scan("rn-bare", rulebook: project.url), .reviewMode).first)
        #expect(armed.rulebook?.highRisk == true)
        #expect(armed.severity == .warn)
    }
}
