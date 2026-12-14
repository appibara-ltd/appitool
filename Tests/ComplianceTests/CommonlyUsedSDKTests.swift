import Foundation
import Testing
@testable import Compliance

/// SDKs on Apple's list of commonly used SDKs (the code rules' `commonly-used-sdks.yaml`): a listed
/// SDK without its privacy manifest, or a binary one without its signature, fails; every other SDK
/// keeps its "needs a look" line, and without the list nothing changes.
@Suite("Apple's commonly used SDKs")
struct CommonlyUsedSDKTests {
    static let list = CommonlyUsedSDKs(["FirebaseCore", "GoogleUtilities", "UnityFramework", "OneSignalCore", "SDWebImage", "hermes", "hermes-engine"])
    static let manifest = SyntheticBundle.plistData(["NSPrivacyTracking": false, "NSPrivacyAccessedAPITypes": [Any]()] as [String: Any])

    @Test("names match without regard to case or - and _, and a resource bundle is told by its name")
    func matching() {
        #expect(Self.list.listed("UnityFramework.framework") == "UnityFramework")
        #expect(Self.list.listed("firebasecore") == "FirebaseCore")
        #expect(Self.list.listed("hermes_engine") == "hermes-engine")
        #expect(Self.list.listed("Tracker.framework") == nil)
        #expect(Self.list.owner(ofBundle: "FirebaseCore_Privacy.bundle") == "FirebaseCore")
        #expect(Self.list.owner(ofBundle: "GoogleUtilities-Privacy.bundle") == nil)
        #expect(Self.list.owner(ofBundle: "SDWebImage.bundle") == "SDWebImage")
        #expect(Self.list.owner(ofBundle: "GoogleUtilitiesPrivacy.bundle") == "GoogleUtilities")
        #expect(Self.list.owner(ofBundle: "Firebase_FirebaseCore.bundle") == "FirebaseCore")
        #expect(Self.list.owner(ofBundle: "Assets.bundle") == nil)
    }

    @Test("the code rules read commonly-used-sdks.yaml, which is optional")
    func loading() throws {
        let folder = try TemporaryProject()
        for name in [CodeRules.signalsFile, CodeRules.capabilitiesFile] {
            try folder.write(name, try String(contentsOf: CodeInventoryTests.rulesDirectory.appendingPathComponent(name), encoding: .utf8))
        }
        #expect(try CodeRules.load(directory: folder.url).get().commonlyUsedSDKs.isEmpty)
        try folder.write(CodeRules.commonlyUsedSDKsFile, "source: https://developer.apple.com/support/third-party-SDK-requirements/\nsdks: [Abseil, FirebaseCore]\n")
        #expect(try CodeRules.load(directory: folder.url).get().commonlyUsedSDKs == ["Abseil", "FirebaseCore"])
        try folder.write(CodeRules.commonlyUsedSDKsFile, "sdks: []\n")
        #expect(throws: CodeRules.LoadError.self) { try CodeRules.load(directory: folder.url).get() }
    }

    // MARK: Built app

    /// An app embedding `frameworks` (name → with a manifest of its own) and holding `bundles`
    /// (name → with a manifest).
    static func app(frameworks: [String: Bool], bundles: [String: Bool] = [:]) throws -> URL {
        let project = try TemporaryProject()
        let app = project.url.appendingPathComponent("App.app")
        for (name, withManifest) in frameworks {
            var spec = SyntheticBundle.Spec()
            spec.executable = name
            spec.info = ["CFBundleIdentifier": "com.vendor.\(name.lowercased())"]
            spec.entitlements = nil
            if withManifest { spec.files = ["PrivacyInfo.xcprivacy": manifest] }
            try SyntheticBundle.write(spec, at: app.appendingPathComponent("Frameworks/\(name).framework"))
        }
        var spec = ArtifactTests.cleanSpec()
        for (name, withManifest) in bundles {
            spec.files["\(name).bundle/" + (withManifest ? "PrivacyInfo.xcprivacy" : "Info.plist")] = withManifest ? manifest : SyntheticBundle.plistData([String: Any]())
        }
        try SyntheticBundle.write(spec, at: app)
        return app
    }

    static func embedded(_ app: URL, _ list: CommonlyUsedSDKs) -> ArtifactReview.Record {
        ArtifactReview.outcome(path: app, commonlyUsedSDKs: list).records.first { $0.check == .artifactEmbeddedSDK }!
    }

    @Test("built app without the list: the embedded SDK record is exactly what it was")
    func builtAppUnchangedWithoutList() throws {
        for (frameworks, bundles) in [(["Tracker": false], [String: Bool]()), (["FirebaseCore": false, "Tracker": true], ["SDWebImage": false]), ([:], [:])] {
            let app = try Self.app(frameworks: frameworks, bundles: bundles)
            let before = ArtifactReview.run(path: app)
            #expect(ArtifactReview.outcome(path: app, commonlyUsedSDKs: CommonlyUsedSDKs()).records == before)
            #expect(before.first { $0.check == .artifactEmbeddedSDK }?.status != .finding)
        }
    }

    @Test("built app with the list: a listed framework or static SDK without a manifest is a finding; others need a look")
    func builtAppWithList() throws {
        let failing = Self.embedded(try Self.app(frameworks: ["FirebaseCore": false, "Tracker": false]), Self.list)
        #expect(failing.status == .finding)
        #expect(failing.evidence == ["FirebaseCore.framework: on Apple's list of commonly used SDKs and ships no privacy manifest",
                                     "Tracker.framework: no readable PrivacyInfo.xcprivacy"])

        // A listed framework with its manifest, or a static one whose resource bundle holds it, passes.
        let fine = Self.embedded(try Self.app(frameworks: ["UnityFramework": true], bundles: ["GoogleUtilities_Privacy": true]), Self.list)
        #expect(fine.status == .pass)
        let onlyOthers = Self.embedded(try Self.app(frameworks: ["UnityFramework": true, "Tracker": false]), Self.list)
        #expect(onlyOthers.status == .needsReview)
        #expect(onlyOthers.evidence == ["Tracker.framework: no readable PrivacyInfo.xcprivacy"])

        // A static listed SDK: its manifest may sit in any of its bundles; a bundle without one fails it.
        let staticFine = Self.embedded(try Self.app(frameworks: [:], bundles: ["SDWebImage": false, "SDWebImage_Privacy": true]), Self.list)
        #expect(staticFine.status == .pass)
        let staticMissing = Self.embedded(try Self.app(frameworks: [:], bundles: ["SDWebImage": false]), Self.list)
        #expect(staticMissing.status == .finding)
        #expect(staticMissing.evidence == ["SDWebImage (linked statically): on Apple's list of commonly used SDKs and its resource bundle holds no privacy manifest"])
    }

    @Test("built app: the finding is a FAIL in the report; the code rules are read for a built app alone")
    func builtAppReport() throws {
        let app = try Self.app(frameworks: ["FirebaseCore": false])
        let rules = try TemporaryProject()
        for name in [CodeRules.signalsFile, CodeRules.capabilitiesFile] {
            try rules.write(name, try String(contentsOf: CodeInventoryTests.rulesDirectory.appendingPathComponent(name), encoding: .utf8))
        }
        try rules.write(CodeRules.commonlyUsedSDKsFile, "sdks: [FirebaseCore]\n")
        let result = Precheck.run(.init(sourceRoot: nil, artifact: ArtifactInput(path: app), toolVersion: "t", codeRulesDirectory: rules.url))
        let finding = try #require(result.report.findings.first { $0.ruleID == RuleID.artifactEmbeddedSDK.rawValue })
        #expect(finding.severity == .fail)
        #expect(finding.message.contains("ITMS-91061"))
        let without = Precheck.run(.init(sourceRoot: nil, artifact: ArtifactInput(path: app), toolVersion: "t"))
        #expect(without.report.findings.first { $0.ruleID == RuleID.artifactEmbeddedSDK.rawValue }?.severity == .warn)
    }

    // MARK: Source

    static func context(_ project: TemporaryProject, _ list: CommonlyUsedSDKs = list) -> ScanContext {
        let files = project.index()
        return ScanContext(files: files, config: PrecheckConfig(), layout: Layout.detect(files: files, config: PrecheckConfig()),
                           framework: FrameworkDetection.detect(files: files), suppressor: Suppressor(ignore: IgnoreFile(), baseline: nil, files: files),
                           commonlyUsedSDKs: list)
    }

    static func project() throws -> TemporaryProject {
        let project = try TemporaryProject()
        try project.write("ios/Demo/Info.plist", VendoredSDKPrivacyTests.infoPlist)
        try project.write("ios/Demo/AppDelegate.swift", "import UIKit")
        return project
    }

    @Test("source: committed listed frameworks need a manifest, and a listed xcframework its signature")
    func committedFrameworks() throws {
        let project = try Self.project()
        try VendoredSDKPrivacyTests.framework(project, "ios/UnityFramework.framework", manifest: Self.manifest)
        try VendoredSDKPrivacyTests.framework(project, "Vendor/OneSignalCore.xcframework/ios-arm64/OneSignalCore.framework", manifest: Self.manifest)
        try VendoredSDKPrivacyTests.framework(project, "Vendor/Tracker.framework")
        let unsigned = CommonlyUsedSDKPrivacy().evaluate(Self.context(project))
        #expect(unsigned.map(\.severity) == [.fail])
        #expect(unsigned.first?.detail == ["Vendor/OneSignalCore.xcframework: not signed (no _CodeSignature folder)"])
        // The unlisted framework stays the vendored check's "needs a look"; the listed ones are not repeated there.
        let vendored = VendoredSDKPrivacy().evaluate(Self.context(project))
        #expect(vendored.map(\.severity) == [.warn])
        #expect(vendored.first?.detail == ["Vendor/Tracker.framework: no readable PrivacyInfo.xcprivacy"])

        try project.write("Vendor/OneSignalCore.xcframework/_CodeSignature/CodeResources", "<plist/>")
        let signed = CommonlyUsedSDKPrivacy().evaluate(Self.context(project))
        #expect(signed.map(\.severity) == [.pass])
        #expect(signed.first?.message.contains("(OneSignalCore, UnityFramework)") == true)
        // Without the list neither rule changes: no commonly-used finding, and every framework is the vendored check's.
        #expect(CommonlyUsedSDKPrivacy().evaluate(Self.context(project, CommonlyUsedSDKs())).isEmpty)
        #expect(VendoredSDKPrivacy().evaluate(Self.context(project, CommonlyUsedSDKs())).first?.message.contains("of 3 committed framework(s)") == true)
    }

    @Test("source: a static SDK's committed resource bundle carries its manifest")
    func committedBundles() throws {
        let project = try Self.project()
        try VendoredSDKPrivacyTests.framework(project, "Vendor/SDWebImage.framework")
        try project.write("Vendor/SDWebImage.bundle/Info.plist", "<plist/>")
        #expect(CommonlyUsedSDKPrivacy().evaluate(Self.context(project)).map(\.severity) == [.fail])
        try Self.manifest.write(to: project.url.appendingPathComponent("Vendor/SDWebImage.bundle/PrivacyInfo.xcprivacy"))
        #expect(CommonlyUsedSDKPrivacy().evaluate(Self.context(project)).map(\.severity) == [.pass])
        // The vendored check reads a bundle named for a framework too.
        try VendoredSDKPrivacyTests.framework(project, "Vendor/Tracker.framework")
        try project.write("Vendor/Tracker_Privacy.bundle/PrivacyInfo.xcprivacy", String(decoding: Self.manifest, as: UTF8.self))
        #expect(VendoredSDKPrivacy().evaluate(Self.context(project)).map(\.severity) == [.pass])
    }

    static let podfileLock = """
    PODS:
      - FirebaseCore (10.20.0):
        - GoogleUtilities/Environment (~> 7.12)
      - GoogleUtilities/Environment (7.12.0)
      - hermes-engine (0.74.1)
      - OneSignalXCFramework (5.2.0)
      - RNLocal (1.0.0)

    DEPENDENCIES:
      - FirebaseCore

    EXTERNAL SOURCES:
      hermes-engine:
        :podspec: "../node_modules/react-native/sdks/hermes-engine/hermes-engine.podspec"
      RNLocal:
        :path: "../node_modules/rn-local"

    COCOAPODS: 1.15.2
    """

    @Test("source: Podfile.lock pods are read in Pods/ or at their local path; not installed means not checked")
    func pods() throws {
        let parsed = CommonlyUsedSDKPrivacy.parsePodfileLock(Self.podfileLock)
        #expect(parsed.pods.map(\.name) == ["FirebaseCore", "GoogleUtilities", "hermes-engine", "OneSignalXCFramework", "RNLocal"])
        #expect(parsed.pods.first?.version == "10.20.0")
        #expect(parsed.paths == ["RNLocal": "../node_modules/rn-local"])

        let project = try Self.project()
        try project.write("ios/Podfile.lock", Self.podfileLock)
        let unchecked = CommonlyUsedSDKPrivacy().evaluate(Self.context(project))
        #expect(unchecked.map(\.severity) == [.skip])
        #expect(unchecked.first?.message.contains("FirebaseCore 10.20.0, GoogleUtilities 7.12.0, hermes-engine 0.74.1") == true)

        // Installed: FirebaseCore ships its manifest, GoogleUtilities does not, and the OneSignal pod
        // repackages a listed binary that is unsigned.
        try project.write("ios/Pods/FirebaseCore/FirebaseCore/Sources/Resources/PrivacyInfo.xcprivacy", String(decoding: Self.manifest, as: UTF8.self))
        try project.write("ios/Pods/GoogleUtilities/README.md", "")
        try project.write("ios/Pods/hermes-engine/destroot/Library/Frameworks/universal/hermes.xcframework/ios-arm64/hermes.framework/PrivacyInfo.xcprivacy",
                          String(decoding: Self.manifest, as: UTF8.self))
        try project.write("ios/Pods/hermes-engine/destroot/Library/Frameworks/universal/hermes.xcframework/_CodeSignature/CodeResources", "")
        try project.write("ios/Pods/OneSignalXCFramework/iOS_SDK/OneSignalSDK/OneSignalCore/OneSignalCore.xcframework/ios-arm64/OneSignalCore.framework/PrivacyInfo.xcprivacy",
                          String(decoding: Self.manifest, as: UTF8.self))
        let installed = CommonlyUsedSDKPrivacy().evaluate(Self.context(project))
        #expect(installed.map(\.severity) == [.fail])
        #expect(installed.first?.detail == [
            "pod GoogleUtilities 7.12.0: ships no privacy manifest",
            "OneSignalCore.xcframework in pod OneSignalXCFramework 5.2.0: not signed (no _CodeSignature folder)",
        ])
    }
}
