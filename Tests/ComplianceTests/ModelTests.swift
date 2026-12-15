import Foundation
import Testing
@testable import Compliance

@Suite("Rule catalogue, findings and verdict")
struct ModelTests {
    @Test("the catalogue holds the 127 checks in order")
    func catalogueOrder() {
        #expect(RuleID.catalogue().count == 127)
        #expect(RuleID.atsArbitraryLoads.section == 23)
        #expect(RuleID.screenshotDimensions.section == 42)
        #expect(RuleID.paywallTrialEmphasis.section == 44)
        #expect(RuleID.xcodeSDKRequirement.section == 52)
        #expect(RuleID.subscriptionEULAMetadata.section == 53)
        #expect(RuleID.ipv4Literal.section == 55)
        #expect(RuleID.reviewNotesCompleteness.section == 77)
        #expect(RuleID.artifactDebug.section == 86)
        #expect(RuleID.metaAgeRating.section == 87)
        #expect(RuleID.metaScreenshots.section == 97)
        #expect(RuleID.purposeStringEmpty.section == 98)
        #expect(RuleID.openIssueOnApp.section == 105)
        #expect(RuleID.purchasePromptAfterDecline.section == 113)
        #expect(RuleID.configPushDevelopment.section == 114)
        #expect(RuleID.configBackgroundAudioUnused.section == 122)
        #expect(RuleID.credentialsInHistory.section == 123)
        #expect(RuleID.vendoredSDKPrivacy.section == 124)
        #expect(RuleID.commonlyUsedSDKPrivacy.section == 125)
        #expect(RuleID.appleFontBundled.section == 126)
        #expect(RuleID.artifactAppleFont.section == 127)
        #expect(RuleID.storeListingNotAudited.section == nil)
    }

    @Test("every catalogued rule has an evidence class and a confidence; gap records have neither")
    func classificationIsComplete() {
        for rule in RuleID.catalogue() {
            #expect(rule.evidence != nil, "\(rule.rawValue) has no evidence class")
            #expect(rule.confidence != nil, "\(rule.rawValue) has no confidence")
        }
        #expect(RuleID.frameworkNotAudited.evidence == nil)
        #expect(RuleID.frameworkNotAudited.confidence == nil)
    }

    @Test("spot-check confidence labels")
    func classificationLabels() {
        #expect(RuleID.privateAPI.evidence == .source)
        #expect(RuleID.privateAPI.confidence == .validatorBlocking)
        #expect(RuleID.exportCompliance.evidence == .manifest)
        #expect(RuleID.exportCompliance.confidence == .judgmentCall)
        #expect(RuleID.xcodeSDKRequirement.evidence == .buildSetting)
        #expect(RuleID.metadataEmoji.evidence == .resource)
        #expect(RuleID.metadataEmoji.confidence == .judgmentCall)
        #expect(RuleID.artifactPrivateAPI.confidence == .reviewRisk)
        #expect(RuleID.artifactDebug.evidence == .artifact)
        #expect(RuleID.ipv4Literal.confidence == .reviewRisk)
        #expect(RuleID.rules(withEvidence: .metadata, through: 55).count == 12)
    }

    @Test("gap records and catalogue ids are suppressible; unknown ids are not")
    func suppressibleIds() {
        #expect(RuleID.isSuppressible("store-listing-not-audited"))
        #expect(RuleID.isSuppressible("anything-not-audited"))
        #expect(RuleID.isSuppressible("screenshot-dimensions"))
        #expect(!RuleID.isSuppressible("not-a-real-rule"))
    }

    @Test("guideline is the first token of each message line")
    func guidelineToken() {
        #expect(Finding.guideline(of: "1.6 App Transport Security disabled") == "1.6")
        #expect(Finding.guideline(of: "  5.1.1(v) Account deletion") == "5.1.1(v)")
        #expect(Finding.guideline(of: "a b\nc d") == "a\nc")
        #expect(Finding.guideline(of: "") == "")
    }

    @Test("guideline URLs point at the App Review Guidelines")
    func guidelineURLs() {
        let base = Finding.guidelinesBaseURL
        #expect(Finding.guidelineURL(for: "5.1.1") == base + "#5.1.1")
        #expect(Finding.guidelineURL(for: "5.1.1(v)") == base + "#5.1.1")
        #expect(Finding.guidelineURL(for: "3.1.1(a)") == base + "#3.1.1")
        #expect(Finding.guidelineURL(for: "4.0") == base + "#4")
        #expect(Finding.guidelineURL(for: "layout") == nil)
        #expect(Finding.guidelineURL(for: "6.1") == nil)
        #expect(Finding.guidelineURL(for: "5") == nil)
    }

    @Test("finding id is the first 16 hex digits of SHA-256 over rule|file|line|message")
    func findingIdentifier() {
        // printf '%s' 'private-api|||2.5.1 Private API used' | shasum -a 256 | cut -c1-16
        let id = Finding.identifier(rule: "private-api", file: nil, line: nil, message: "2.5.1 Private API used")
        #expect(id == "786d92e06f412ae6")
        #expect(Finding.identifier(rule: "ats-arbitrary-loads", file: "ios/App/Info.plist", line: 12, message: "1.6 App Transport Security disabled") == "361f0aaa14447e2c")
        #expect(id != Finding.identifier(rule: "private-api", file: "a.swift", line: 3, message: "2.5.1 Private API used"))
    }

    @Test("needs build verification only for validator-blocking claims from pre-build evidence")
    func needsBuildVerification() {
        #expect(Classification.needsBuildVerification(evidence: .source, confidence: .validatorBlocking))
        #expect(Classification.needsBuildVerification(evidence: .buildSetting, confidence: .validatorBlocking))
        #expect(!Classification.needsBuildVerification(evidence: .manifest, confidence: .validatorBlocking))
        #expect(!Classification.needsBuildVerification(evidence: .source, confidence: .reviewRisk))
        #expect(Classification.needsBuildVerification(evidence: .runtime, confidence: .validatorBlocking, buildConfig: "debug"))
        #expect(!Classification.needsBuildVerification(evidence: .runtime, confidence: .validatorBlocking, buildConfig: "release"))
    }

    @Test("PASS and SKIP never need build verification; SKIP carries no labels")
    func severityBlanking() {
        let pass = Finding(ruleID: "private-api", severity: .pass, message: "2.5.1 ok", evidence: .source, confidence: .validatorBlocking)
        #expect(!pass.needsBuildVerification)
        #expect(pass.evidence == .source)
        let skip = Finding(ruleID: "private-api", severity: .skip, message: "2.5.1 not run", evidence: .source, confidence: .validatorBlocking)
        #expect(skip.evidence == nil)
        #expect(skip.confidence == nil)
        let fail = Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 bad", evidence: .source, confidence: .validatorBlocking)
        #expect(fail.needsBuildVerification)
    }

    @Test("verdict: RED at 1 live FAIL, YELLOW at 5 live WARN, else GREEN")
    func verdictThresholds() {
        #expect(Verdict(liveFailures: 1, liveWarnings: 0) == .red)
        #expect(Verdict(liveFailures: 0, liveWarnings: 5) == .yellow)
        #expect(Verdict(liveFailures: 0, liveWarnings: 4) == .green)
    }

    @Test("summary counts live findings, suppressions, baseline matches and every SKIP")
    func summaryCounts() {
        let findings = [
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 a", evidence: .source, confidence: .validatorBlocking),
            Finding(ruleID: "kids-wording", severity: .warn, message: "2.3.8 b", evidence: .metadata, confidence: .reviewRisk),
            Finding(ruleID: "mdm", severity: .warn, message: "5.4 c", evidence: .source, confidence: .judgmentCall, suppressionReason: "rule:mdm"),
            Finding(ruleID: "demo-account", severity: .warn, message: "2.1 d", suppressionReason: "baseline"),
            Finding(ruleID: "private-api", severity: .pass, message: "2.5.1 e"),
            Finding(ruleID: "store-listing-not-audited", severity: .skip, message: "metadata — f"),
            Finding(ruleID: "framework-not-audited", severity: .skip, message: "framework — g", suppressionReason: "rule:framework-not-audited"),
            Finding(ruleID: "x", severity: .resolved, message: "h"),
        ]
        let report = Report(findings: findings, version: "test")
        #expect(report.summary.fail == 1)
        #expect(report.summary.warn == 1)
        #expect(report.summary.pass == 1)
        #expect(report.summary.suppressed == 3)
        #expect(report.summary.baseline == 1)
        #expect(report.summary.notAudited == 2)
        #expect(report.summary.validatorBlocking == 1)
        #expect(report.summary.reviewRisk == 1)
        #expect(report.summary.needsBuildVerification == 1)
        #expect(report.verdict == .red)
    }
}
