import Foundation
import Testing
@testable import Compliance

/// Built-app checks on synthetic bundles: the ZIP, Mach-O and signature readers, the nine checks
/// with their reason strings, and the findings filed for them.
@Suite struct ArtifactTests {
    static var cleanInfo: [String: Any] { [
        "CFBundleIdentifier": "com.example.app",
        "MinimumOSVersion": "17.0",
        "DTSDKName": "iphoneos27.0",
        "LSApplicationQueriesSchemes": ["https", "mailto"],
    ] }

    static var cleanEntitlements: [String: Any] { [
        "application-identifier": "TEAM123.com.example.app",
        "com.apple.developer.team-identifier": "TEAM123",
    ] }

    static func cleanSpec() -> SyntheticBundle.Spec {
        var spec = SyntheticBundle.Spec()
        spec.info = cleanInfo
        spec.entitlements = cleanEntitlements
        spec.files = ["Assets.car": Data("assets".utf8), "en.lproj/Localizable.strings": Data("\"a\" = \"b\";".utf8)]
        return spec
    }

    func record(_ records: [ArtifactReview.Record], _ check: RuleID) -> ArtifactReview.Record {
        records.first { $0.check == check }!
    }

    // MARK: ZIP

    @Test func zipReadsStoredAndDeflatedEntries() throws {
        let zip = SyntheticZip.build([
            .init(name: "a.txt", data: Data("stored".utf8)),
            .init(name: "b.txt", data: SyntheticZip.deflateSample, deflated: SyntheticZip.deflateSampleCompressed),
            .init(name: "dir/"),
        ])
        let archive = try ZipArchive(data: zip)
        #expect(archive.entries.map(\.name) == ["a.txt", "b.txt", "dir/"])
        #expect(try archive.contents(of: archive.entries[0]) == Data("stored".utf8))
        #expect(try archive.contents(of: archive.entries[1]) == SyntheticZip.deflateSample)
        #expect(archive.entries[2].isDirectory)
    }

    @Test func zipRejectsBadCRCEncryptionAndGarbage() throws {
        let zip = SyntheticZip.build([
            .init(name: "bad.txt", data: Data("x".utf8), crcOverride: 1),
            .init(name: "secret.txt", data: Data("y".utf8), flags: 1),
        ])
        let archive = try ZipArchive(data: zip)
        #expect(throws: ZipArchive.ZipError.badCRC("bad.txt")) { try archive.contents(of: archive.entries[0]) }
        #expect(throws: ZipArchive.ZipError.encrypted) { try archive.contents(of: archive.entries[1]) }
        #expect(throws: ZipArchive.ZipError.notAZip) { try ZipArchive(data: Data("not a zip at all, just text".utf8)) }
    }

    // MARK: Mach-O

    @Test func machOReadsDylibsAndUndefinedSymbols() throws {
        let data = SyntheticMachO.build(
            dylibs: ["/usr/lib/libSystem.B.dylib", "/System/Library/PrivateFrameworks/Secret.framework/Secret"],
            weakDylibs: ["/System/Library/Frameworks/HealthKit.framework/HealthKit"],
            undefined: ["_stat", "_OBJC_CLASS_$_NSUserDefaults"]
        )
        let macho = try #require(MachO(data: data))
        #expect(macho.otoolLines == [
            "/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.2.3)",
            "/System/Library/PrivateFrameworks/Secret.framework/Secret (compatibility version 1.0.0, current version 1.2.3)",
            "/System/Library/Frameworks/HealthKit.framework/HealthKit (compatibility version 1.0.0, current version 1.2.3, weak)",
        ])
        #expect(macho.nmUndefined == "_stat\n_OBJC_CLASS_$_NSUserDefaults")
        #expect(MachO(data: Data("text".utf8)) == nil)
    }

    @Test func machOPrefersTheARM64SliceOfAFatFile() throws {
        let intel = SyntheticMachO.build(cpu: 0x0100_0007, undefined: ["_intel_only"])
        let arm = SyntheticMachO.build(undefined: ["_arm_only"])
        let macho = try #require(MachO(data: SyntheticMachO.fat([(0x0100_0007, intel), (0x0100_000C, arm)])))
        #expect(macho.slices.count == 2)
        #expect(macho.preferred?.cpuType == MachO.cpuARM64)
        #expect(macho.nmUndefined == "_arm_only")
    }

    // MARK: Signature

    @Test func signedBundleVerifiesAndExposesEntitlements() throws {
        let project = try TemporaryProject()
        let app = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("App.app"))
        let result = CodeSignatureVerifier.verify(bundle: app)
        #expect(result.status == .verified, "\(result.problems)")
        let entitlements = try #require(result.signature?.entitlements)
        #expect(entitlements["application-identifier"] as? String == "TEAM123.com.example.app")
        #expect(result.signature?.codeDirectories.first?.identifier == "com.example.app")
    }

    @Test func tamperingInvalidatesTheSignature() throws {
        let project = try TemporaryProject()
        let fm = FileManager.default

        let modified = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("Modified.app"))
        try Data("changed".utf8).write(to: modified.appendingPathComponent("Assets.car"))
        let modifiedResult = CodeSignatureVerifier.verify(bundle: modified)
        #expect(modifiedResult.status == .invalid)
        #expect(modifiedResult.problems.contains { $0.hasPrefix("file modified: ") && $0.hasSuffix("Assets.car") })

        let added = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("Added.app"))
        try Data("new".utf8).write(to: added.appendingPathComponent("extra.json"))
        #expect(CodeSignatureVerifier.verify(bundle: added).problems.contains { $0.hasPrefix("file added: ") })

        let missing = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("Missing.app"))
        try fm.removeItem(at: missing.appendingPathComponent("Assets.car"))
        #expect(CodeSignatureVerifier.verify(bundle: missing).problems.contains { $0.hasPrefix("file missing: ") })

        let plist = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("Plist.app"))
        var info = Self.cleanInfo
        info["CFBundleExecutable"] = "App"
        info["CFBundleIdentifier"] = "com.example.other"
        try SyntheticBundle.plistData(info).write(to: plist.appendingPathComponent("Info.plist"))
        #expect(CodeSignatureVerifier.verify(bundle: plist).problems.contains("invalid Info.plist (plist or signature have been modified)"))

        let code = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("Code.app"))
        var binary = try Data(contentsOf: code.appendingPathComponent("App"))
        binary[40] ^= 0xFF
        try binary.write(to: code.appendingPathComponent("App"))
        #expect(CodeSignatureVerifier.verify(bundle: code).problems.contains("invalid signature (code or signature have been modified)"))
    }

    @Test func unsignedBundleIsUnsigned() throws {
        let project = try TemporaryProject()
        var spec = Self.cleanSpec()
        spec.signed = false
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("App.app"))
        #expect(CodeSignatureVerifier.verify(bundle: app).status == .unsigned)
    }

    // MARK: Selection

    @Test func selectionMessages() throws {
        let project = try TemporaryProject()
        let scratch = project.url.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        #expect(ArtifactBundle.select(nil, scratch: scratch).gap == "No built artifact was supplied")
        #expect(ArtifactBundle.select(project.url.appendingPathComponent("nope.ipa"), scratch: scratch).gap == "No built artifact was supplied")
        let text = try project.write("notes.txt", "x")
        #expect(ArtifactBundle.select(text, scratch: scratch).gap == "Expected .app, .ipa, or .xcarchive")

        try project.directory("Empty.xcarchive/Products/Applications")
        let archive = ArtifactBundle.select(project.url.appendingPathComponent("Empty.xcarchive"), scratch: scratch)
        #expect(archive.kind == "xcarchive")
        #expect(archive.gap == "Archive must contain exactly one .app")

        func ipa(_ name: String, _ entries: [SyntheticZip.Entry]) throws -> URL {
            let url = project.url.appendingPathComponent(name)
            try SyntheticZip.build(entries).write(to: url)
            return url
        }
        let two = try ipa("Two.ipa", [.init(name: "Payload/A.app/Info.plist"), .init(name: "Payload/B.app/Info.plist")])
        #expect(ArtifactBundle.select(two, scratch: scratch).gap == "IPA must contain exactly one Payload .app")
        let none = try ipa("None.ipa", [.init(name: "Payload/readme.txt")])
        #expect(ArtifactBundle.select(none, scratch: scratch).gap == "IPA must contain exactly one Payload .app")
        let slip = try ipa("Slip.ipa", [.init(name: "Payload/A.app/Info.plist"), .init(name: "Payload/A.app/../../evil.txt", data: Data("x".utf8))])
        #expect(ArtifactBundle.select(slip, scratch: scratch).gap == "Unsafe or oversized IPA member")
        #expect(!FileManager.default.fileExists(atPath: project.url.appendingPathComponent("evil.txt").path))
        let many = try ipa("Many.ipa", (0...10_000).map { SyntheticZip.Entry(name: "Payload/A.app/f\($0)") })
        #expect(ArtifactBundle.select(many, scratch: scratch).gap == "IPA has too many or too-large members")
        let broken = try ipa("Broken.ipa", [])
        try Data("garbage".utf8).write(to: broken)
        #expect(ArtifactBundle.select(broken, scratch: scratch).gap == "Unreadable IPA")
        let crc = try ipa("CRC.ipa", [.init(name: "Payload/A.app/Info.plist", data: Data("x".utf8), crcOverride: 7)])
        #expect(ArtifactBundle.select(crc, scratch: scratch).gap == "Unreadable IPA")
    }

    @Test func ipaIsExtractedAndInspected() throws {
        let project = try TemporaryProject()
        let built = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("build/App.app"))
        let entries = SyntheticZip.entries(of: built, prefix: "Payload/App.app/")
        let ipa = project.url.appendingPathComponent("App.ipa")
        try SyntheticZip.build([.init(name: "Payload/")] + entries).write(to: ipa)

        let scratch = project.url.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let selection = ArtifactBundle.select(ipa, scratch: scratch)
        #expect(selection.kind == "ipa")
        let app = try #require(selection.app)
        #expect(app.lastPathComponent == "App.app")
        #expect(CodeSignatureVerifier.verify(bundle: app).status == .verified)

        let records = ArtifactReview.run(path: ipa)
        #expect(record(records, .artifactEntitlements).status == .pass)
        #expect(record(records, .artifactDebug).status == .pass)
    }

    // MARK: Checks

    @Test func cleanAppPassesEveryCheck() throws {
        let project = try TemporaryProject()
        let app = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("App.app"))
        let records = ArtifactReview.run(path: app)
        #expect(records.map(\.check) == ArtifactReview.checks)
        let statuses = Dictionary(uniqueKeysWithValues: records.map { ($0.check, $0.status) })
        #expect(statuses[.artifactEntitlements] == .pass)
        #expect(statuses[.artifactReasonAPI] == .pass)
        #expect(statuses[.artifactPrivateAPI] == .pass)
        #expect(statuses[.artifactURLSchemes] == .pass)
        #expect(statuses[.artifactATS] == .pass)
        #expect(statuses[.artifactSDK] == .needsReview)
        #expect(statuses[.artifactEmbeddedSDK] == .pass)
        #expect(statuses[.artifactExecutableLoading] == .pass)
        #expect(statuses[.artifactDebug] == .pass)
        #expect(record(records, .artifactSDK).reason == "Versions are internally consistent")
        #expect(record(records, .artifactSDK).evidence == ["minimum=17.0", "sdk=iphoneos27.0"])
    }

    @Test func riskyAppTripsEveryCheck() throws {
        let project = try TemporaryProject()
        let app = project.url.appendingPathComponent("Risky.app")

        var framework = SyntheticBundle.Spec()
        framework.executable = "Tracker"
        framework.info = ["CFBundleIdentifier": "com.vendor.tracker"]
        framework.entitlements = nil
        try SyntheticBundle.write(framework, at: app.appendingPathComponent("Frameworks/Tracker.framework"))

        var spec = Self.cleanSpec()
        spec.info["MinimumOSVersion"] = "27.0"
        spec.info["DTSDKName"] = "iphoneos26.0"
        spec.info["LSApplicationQueriesSchemes"] = ["cydia", "bad scheme"]
        spec.info["NSAppTransportSecurity"] = [
            "NSAllowsArbitraryLoads": true,
            "NSExceptionDomains": ["b.example": [String: Any](), "a.example": [String: Any]()],
        ] as [String: Any]
        spec.info["UIBackgroundModes"] = ["remote-notification"]
        spec.dylibs = ["/usr/lib/libSystem.B.dylib", "/System/Library/PrivateFrameworks/Secret.framework/Secret"]
        spec.undefined = ["_stat", "_task_for_pid"]
        spec.strings = ["download", "executable", "HKHealthStore"]
        spec.entitlements = Self.cleanEntitlements.merging(["get-task-allow": true]) { $1 }
        spec.files[".DS_Store"] = Data([0])
        spec.files["debug.log"] = Data("log".utf8)
        try SyntheticBundle.write(spec, at: app)

        let records = ArtifactReview.run(path: app)
        let entitlements = record(records, .artifactEntitlements)
        #expect(entitlements.status == .needsReview)
        #expect(entitlements.reason == "App/extension entitlement or profile mismatch requires review")
        #expect(entitlements.evidence == [
            ".: remote-notification background mode without aps-environment entitlement",
            ".: HealthKit symbol without HealthKit entitlement",
        ])

        let reasons = record(records, .artifactReasonAPI)
        #expect(reasons.status == .needsReview)
        #expect(reasons.evidence.contains(".:NSPrivacyAccessedAPICategoryFileTimestamp: no valid reason in this code bundle manifest"))

        let privateAPI = record(records, .artifactPrivateAPI)
        #expect(privateAPI.status == .finding)
        #expect(privateAPI.reason == "App executable directly links a private Apple framework")
        #expect(privateAPI.evidence == ["App:/System/Library/PrivateFrameworks/Secret.framework/Secret (compatibility version 1.0.0, current version 1.2.3)"])

        #expect(record(records, .artifactURLSchemes).evidence == ["cydia", "bad scheme"])
        #expect(record(records, .artifactATS).evidence == ["NSAllowsArbitraryLoads", "NSExceptionDomains:a.example", "NSExceptionDomains:b.example"])

        let sdk = record(records, .artifactSDK)
        #expect(sdk.status == .finding)
        #expect(sdk.evidence == ["minimum=27.0", "sdk=iphoneos26.0"])

        let embedded = record(records, .artifactEmbeddedSDK)
        #expect(embedded.status == .needsReview)
        #expect(embedded.evidence == ["Tracker.framework: no readable PrivacyInfo.xcprivacy"])

        let loading = record(records, .artifactExecutableLoading)
        #expect(loading.status == .needsReview)
        #expect(loading.evidence == ["download", "executable"])

        let debug = record(records, .artifactDebug)
        #expect(debug.status == .needsReview)
        #expect(debug.evidence == [".DS_Store", "debug.log", "get-task-allow=true"])
    }

    @Test func taskForPidAloneNeedsReview() throws {
        let project = try TemporaryProject()
        var spec = Self.cleanSpec()
        spec.undefined = ["_task_for_pid"]
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("App.app"))
        let privateAPI = record(ArtifactReview.run(path: app), .artifactPrivateAPI)
        #expect(privateAPI.status == .needsReview)
        #expect(privateAPI.evidence == ["App:task_for_pid"])
    }

    @Test func declaredReasonClearsTheSymbol() throws {
        let project = try TemporaryProject()
        var spec = Self.cleanSpec()
        spec.undefined = ["_stat"]
        spec.files["PrivacyInfo.xcprivacy"] = SyntheticBundle.plistData([
            "NSPrivacyAccessedAPITypes": [[
                "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
                "NSPrivacyAccessedAPITypeReasons": ["C617.1"],
            ] as [String: Any]],
        ] as [String: Any])
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("App.app"))
        #expect(record(ArtifactReview.run(path: app), .artifactReasonAPI).status == .pass)

        spec.files["PrivacyInfo.xcprivacy"] = SyntheticBundle.plistData([
            "NSPrivacyAccessedAPITypes": [[
                "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
                "NSPrivacyAccessedAPITypeReasons": ["XXXX.1"],
            ] as [String: Any]],
        ] as [String: Any])
        let bad = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("Bad.app"))
        let reasons = record(ArtifactReview.run(path: bad), .artifactReasonAPI)
        #expect(reasons.evidence == [
            ".:NSPrivacyAccessedAPICategoryFileTimestamp: empty, malformed or unrecognized reason identifier",
            ".:NSPrivacyAccessedAPICategoryFileTimestamp: no valid reason in this code bundle manifest",
        ])
    }

    @Test func profileMismatchAndExpiryNeedReview() throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        var spec = Self.cleanSpec()
        spec.entitlements = Self.cleanEntitlements.merging(["aps-environment": "production"]) { $1 }
        spec.profile = [
            "ExpirationDate": Date(timeIntervalSince1970: 1_700_000_000),
            "Entitlements": ["application-identifier": "TEAM123.*", "com.apple.developer.team-identifier": "TEAM123"],
        ] as [String: Any]
        spec.profileCMS = { pki.signEncapsulated($0) }
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("App.app"))
        let entitlements = record(ArtifactReview.run(path: app, now: Date(timeIntervalSince1970: 1_800_000_000), anchors: pki.anchors), .artifactEntitlements)
        #expect(entitlements.status == .needsReview)
        #expect(entitlements.evidence == [
            ".: Entitlement not authorized by decoded profile: aps-environment",
            ".: Decoded provisioning profile has expired",
        ])

        let current = record(ArtifactReview.run(path: app, now: Date(timeIntervalSince1970: 1_600_000_000), anchors: pki.anchors), .artifactEntitlements)
        #expect(current.evidence == [".: Entitlement not authorized by decoded profile: aps-environment"])
    }

    @Test func invalidSignatureMakesEntitlementsIncomplete() throws {
        let project = try TemporaryProject()
        let app = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("App.app"))
        try Data("changed".utf8).write(to: app.appendingPathComponent("Assets.car"))
        let records = ArtifactReview.run(path: app)
        let entitlements = record(records, .artifactEntitlements)
        #expect(entitlements.status == .skip)
        #expect(entitlements.reason == "App/extension signed entitlement inspection incomplete")
        #expect(entitlements.evidence == ["Signature unavailable or invalid; entitlement inspection cannot establish signed consistency"])
        let debug = record(records, .artifactDebug)
        #expect(debug.status == .skip)
        #expect(debug.reason == "No mapped debug files found, but entitlements could not be read")
    }

    @Test func missingInfoPlistSkipsEverything() throws {
        let project = try TemporaryProject()
        try project.directory("Bare.app")
        let records = ArtifactReview.run(path: project.url.appendingPathComponent("Bare.app"))
        #expect(records.count == 9)
        #expect(records.allSatisfy { $0.status == .skip && $0.reason == "App Info.plist is absent or unreadable" })
    }

    /// One case per check: pass, needs review and skip.
    @Test func checkUnitCases() throws {
        let project = try TemporaryProject()
        let binary = try project.write("binary", "dlopen HTTP")
        #expect(ArtifactReview.reviewLoading(binary).status == .pass)
        try Data("download executable".utf8).write(to: binary)
        #expect(ArtifactReview.reviewLoading(binary).status == .needsReview)
        #expect(ArtifactReview.reviewLoading(nil).status == .skip)

        #expect(ArtifactReview.reviewEntitlements(info: [:], entitlements: ["com.apple.developer.healthkit": true], error: "", binary: nil).status == .needsReview)
        #expect(ArtifactReview.reviewEntitlements(info: [:], entitlements: [:], error: "", binary: nil).status == .pass)
        #expect(ArtifactReview.reviewEntitlements(info: [:], entitlements: nil, error: "unavailable", binary: nil).status == .skip)
        #expect(ArtifactReview.reviewATS(["NSAppTransportSecurity": ["NSAllowsArbitraryLoads": true]]).status == .needsReview)
        #expect(ArtifactReview.reviewATS([:]).status == .pass)
        #expect(ArtifactReview.reviewSDK(["MinimumOSVersion": "27.0", "DTSDKName": "iphoneos26.0"]).status == .finding)
        #expect(ArtifactReview.reviewSchemes(["LSApplicationQueriesSchemes": ["https"]]).status == .pass)
        #expect(ArtifactReview.reviewSchemes(["LSApplicationQueriesSchemes": ["cydia"]]).status == .needsReview)

        #expect(ArtifactBundle.select(nil, scratch: project.url).app == nil)
        #expect(ArtifactReview.reviewPrivate(project.url, binary: binary).status == .skip)
    }

    @Test func sdkMalformedValues() {
        let record = ArtifactReview.reviewSDK(["MinimumOSVersion": 17])
        #expect(record.status == .needsReview)
        #expect(record.evidence == ["MinimumOSVersion=17", "DTSDKName=None"])
        #expect(ArtifactReview.greater([26, 1], [26]))
        #expect(!ArtifactReview.greater([26], [26, 0]))
    }

    // MARK: Profile matching and paths

    @Test func permittedMatchesWildcardsAndTypes() {
        #expect(ArtifactBundle.permitted("TEAM.com.example.app", "TEAM.*"))
        #expect(!ArtifactBundle.permitted("OTHER.com.example.app", "TEAM.*"))
        #expect(ArtifactBundle.permitted("a?c", "a[?]c"))
        #expect(ArtifactBundle.permitted(["applinks:a.example", "webcredentials:a.example"], ["applinks:*", "webcredentials:*"]))
        #expect(!ArtifactBundle.permitted(["applinks:a.example", "other"], ["applinks:*"]))
        #expect(ArtifactBundle.permitted(true, true))
        #expect(!ArtifactBundle.permitted(true, 1))
        #expect(!ArtifactBundle.permitted("production", ["production"]))
    }

    @Test func bundlePathHelpers() {
        #expect(BundlePath.suffix("Foo.framework") == ".framework")
        #expect(BundlePath.suffix(".DS_Store") == "")
        #expect(BundlePath.suffix("a.b.app") == ".app")
        #expect(BundlePath.suffix("trailing.") == "")
        #expect(["PlugIns/B.appex", "Frameworks/A.framework", "Frameworks-x/C.framework", "Frameworks/A.framework/Frameworks/D.framework"]
            .sorted(by: BundlePath.precedes) == ["Frameworks/A.framework", "Frameworks/A.framework/Frameworks/D.framework", "Frameworks-x/C.framework", "PlugIns/B.appex"])
    }

    // MARK: Findings

    @Test func findingsFollowScanArtifact() throws {
        let project = try TemporaryProject()
        var spec = Self.cleanSpec()
        spec.dylibs = ["/usr/lib/libSystem.B.dylib"] + (1...7).map { "/System/Library/PrivateFrameworks/P\($0).framework/P\($0)" }
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("Risky.app"))
        let result = Precheck.run(.init(sourceRoot: nil, artifact: ArtifactInput(path: app), toolVersion: "t"))
        let findings = result.report.findings
        #expect(findings.map(\.ruleID) == (ArtifactReview.checks + BundleTextReview.checks).map(\.rawValue))

        let privateAPI = try #require(findings.first { $0.ruleID == "artifact-private-api" })
        #expect(privateAPI.severity == .warn)
        #expect(privateAPI.message == "2.5.1 artifact-private-api — App executable directly links a private Apple framework (read from Risky.app, not executed)")
        #expect(privateAPI.file == app.path)
        #expect(privateAPI.evidence == .artifact)
        #expect(privateAPI.detail.count == 5)

        let ats = try #require(findings.first { $0.ruleID == "artifact-ats" })
        #expect(ats.severity == .pass)
        #expect(ats.message == "1.6 artifact-ats — No Info.plist ATS exception observed")
        // The private framework only: an iOS 27 SDK build meets every announced SDK requirement.
        #expect(result.report.summary.warn == 1)
    }

    @Test func missingArtifactSkipsAllNine() {
        let result = Precheck.run(.init(sourceRoot: nil, artifact: ArtifactInput(path: URL(fileURLWithPath: "/nonexistent/App.ipa")), toolVersion: "t"))
        let findings = result.report.findings
        #expect(findings.count == 15)
        #expect(findings.allSatisfy { $0.severity == .skip && $0.message.hasSuffix(" — No built artifact was supplied") })
        #expect(findings.first?.message == "2.1 artifact-entitlements — No built artifact was supplied")
        #expect(result.report.verdict == .green)
    }

    @Test func artifactRunsAfterSourceRules() throws {
        let project = try TemporaryProject()
        try project.write("README.md", "hello")
        let app = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("out/App.app"))
        let result = Precheck.run(.init(sourceRoot: project.url, artifact: ArtifactInput(path: app), toolVersion: "t"))
        let ids = result.report.findings.map(\.ruleID)
        let firstArtifact = try #require(ids.firstIndex(of: "artifact-entitlements"))
        let artifactIDs = Set((ArtifactReview.checks + BundleTextReview.checks).map(\.rawValue))
        #expect(ids[firstArtifact...].allSatisfy { artifactIDs.contains($0) })
        #expect(firstArtifact > 0)
        #expect(!ids[..<firstArtifact].contains { $0.hasPrefix("artifact-") })
    }

    @Test func machOParsesTextSections() throws {
        let data = SyntheticMachO.build(
            cStrings: ["https://example.com/api", "plain string"],
            objcMethodNames: ["activeInputModes", "setSelectionIndicatorImage:"],
            objcClassNames: ["UITextInputMode", "LSApplicationWorkspace"]
        )
        let macho = try #require(MachO(data: data))
        let slice = try #require(macho.preferred)
        #expect(slice.hasTextSections)
        #expect(slice.cStrings == ["https://example.com/api", "plain string"])
        #expect(slice.objcMethodNames == ["activeInputModes", "setSelectionIndicatorImage:"])
        #expect(slice.objcClassNames == ["UITextInputMode", "LSApplicationWorkspace"])
    }

    @Test func standaloneDylibsAreInspectedForPrivateAndReasonAPIs() throws {
        let project = try TemporaryProject()
        let app = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("App.app"))
        let dylib = SyntheticMachO.build(
            dylibs: ["/System/Library/PrivateFrameworks/Hidden.framework/Hidden"],
            undefined: ["_stat"]
        )
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Frameworks"), withIntermediateDirectories: true)
        try dylib.write(to: app.appendingPathComponent("Frameworks/libHelper.dylib"))

        let records = ArtifactReview.run(path: app)
        let privateAPI = record(records, .artifactPrivateAPI)
        #expect(privateAPI.status == .finding)
        #expect(privateAPI.evidence.contains { $0.hasPrefix("libHelper.dylib:/System/Library/PrivateFrameworks/Hidden.framework/Hidden") })

        let reasons = record(records, .artifactReasonAPI)
        #expect(reasons.status == .needsReview)
        #expect(reasons.evidence.contains("Frameworks/libHelper.dylib:NSPrivacyAccessedAPICategoryFileTimestamp: no valid reason in this code bundle manifest"))
    }

    @Test func activeKeyboardsAndPrivateObjCSectionsAreDetected() throws {
        let project = try TemporaryProject()
        var spec = Self.cleanSpec()
        spec.objcMethodNames = ["activeInputModes", "setSelectionIndicatorImage:"]
        spec.objcClassNames = ["UITextInputMode", "LSApplicationWorkspace"]
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("App.app"))

        let records = ArtifactReview.run(path: app)
        let reasons = record(records, .artifactReasonAPI)
        #expect(reasons.status == .needsReview)
        #expect(reasons.evidence.contains(".:NSPrivacyAccessedAPICategoryActiveKeyboards: no valid reason in this code bundle manifest"))

        let privateAPI = record(records, .artifactPrivateAPI)
        #expect(privateAPI.status == .needsReview)
        #expect(privateAPI.evidence.contains("App:objc:LSApplicationWorkspace"))
        // Public UIKit API (UITabBar/UIToolbar), not reported.
        #expect(!privateAPI.evidence.contains("App:objc:setSelectionIndicatorImage:"))

        spec.files["PrivacyInfo.xcprivacy"] = SyntheticBundle.plistData([
            "NSPrivacyAccessedAPITypes": [[
                "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryActiveKeyboards",
                "NSPrivacyAccessedAPITypeReasons": ["3EC4.1"],
            ] as [String: Any]],
        ] as [String: Any])
        let declaredApp = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("Declared.app"))
        #expect(record(ArtifactReview.run(path: declaredApp), .artifactReasonAPI).status == .pass)
    }

    @Test func executableLoadingRequiresLoaderSymbolWithRemoteOrDownloadSignal() throws {
        let project = try TemporaryProject()
        var benignSpec = Self.cleanSpec()
        benignSpec.cStrings = ["Tap to download", "Not executable on this device"]
        let benign = try SyntheticBundle.write(benignSpec, at: project.url.appendingPathComponent("Benign.app"))
        #expect(record(ArtifactReview.run(path: benign), .artifactExecutableLoading).status == .pass)

        var riskySpec = Self.cleanSpec()
        riskySpec.undefined = ["_dlopen"]
        riskySpec.cStrings = ["https://example.com/plugin.dylib"]
        let risky = try SyntheticBundle.write(riskySpec, at: project.url.appendingPathComponent("RiskyLoader.app"))
        let loading = record(ArtifactReview.run(path: risky), .artifactExecutableLoading)
        #expect(loading.status == .needsReview)
        #expect(loading.evidence == ["_dlopen", "https://example.com/plugin.dylib"])
    }

    @Test func artifactReconcilesSourceFindingsWhenBothRun() throws {
        let project = try TemporaryProject()
        try project.write("App/App.swift", "@main struct App { let u = UIWebView() }\n")
        try project.write("App/Info.plist", """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>com.example.app</string>
          <key>ITSAppUsesNonExemptEncryption</key><false/>
          <key>NSAppTransportSecurity</key><dict>
            <key>NSAllowsArbitraryLoads</key>
            <true/>
          </dict>
        </dict></plist>
        """)
        try project.write("App/PrivacyInfo.xcprivacy", "<plist version=\"1.0\"><dict/></plist>\n")
        try project.write("App.xcodeproj/project.pbxproj", "LastUpgradeCheck = 1600;\n")

        let app = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("out/App.app"))
        let result = Precheck.run(.init(sourceRoot: project.url, artifact: ArtifactInput(path: app), toolVersion: "t"))

        let privateAPI = try #require(result.report.findings.first { $0.ruleID == "private-api" })
        #expect(privateAPI.severity == .resolved)
        #expect(privateAPI.resolvedBy == "artifact-private-api")
        #expect(!privateAPI.needsBuildVerification)

        let ats = try #require(result.report.findings.first { $0.ruleID == "ats-arbitrary-loads" })
        #expect(ats.severity == .resolved)
        #expect(ats.resolvedBy == "artifact-ats")

        let sdk = try #require(result.report.findings.first { $0.ruleID == "xcode-sdk-requirement" })
        #expect(sdk.severity == .resolved)
        #expect(sdk.resolvedBy == "artifact-sdk")

        #expect(result.report.summary.fail == 0)
    }

    @Test func referencedUIWebViewIsAFindingAndKeepsTheSourceFinding() throws {
        let project = try TemporaryProject()
        try project.write("App/App.swift", "@main struct App { let u = UIWebView() }\n")
        try project.write("App/Info.plist", """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>com.example.app</string>
        </dict></plist>
        """)
        try project.write("App.xcodeproj/project.pbxproj", "LastUpgradeCheck = 1600;\n")

        var spec = Self.cleanSpec()
        spec.undefined = ["_OBJC_CLASS_$_UIWebView", "_OBJC_CLASS_$_UIAlertView"]
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("out/App.app"))
        let privateRecord = record(ArtifactReview.run(path: app), .artifactPrivateAPI)
        #expect(privateRecord.status == .finding)
        #expect(privateRecord.evidence == ["App:class:UIWebView"])

        let result = Precheck.run(.init(sourceRoot: project.url, artifact: ArtifactInput(path: app), toolVersion: "t"))
        let privateAPI = try #require(result.report.findings.first { $0.ruleID == "private-api" })
        #expect(privateAPI.severity != .resolved)
        #expect(privateAPI.resolvedBy == nil)

        var legacySpec = Self.cleanSpec()
        legacySpec.undefined = ["_OBJC_CLASS_$_UIAlertView"]
        let legacy = try SyntheticBundle.write(legacySpec, at: project.url.appendingPathComponent("out/Legacy.app"))
        let legacyRecord = record(ArtifactReview.run(path: legacy), .artifactPrivateAPI)
        #expect(legacyRecord.status == .needsReview)
        #expect(legacyRecord.evidence == ["App:class:UIAlertView"])
    }

    @Test func findingsAreNotReconciledWithAnAppOfAnotherBundleID() throws {
        let project = try TemporaryProject()
        try project.write("App/App.swift", "@main struct App { let u = UIWebView() }\n")
        try project.write("App/Info.plist", """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
        </dict></plist>
        """)
        try project.write("App.xcodeproj/project.pbxproj", "PRODUCT_BUNDLE_IDENTIFIER = com.example.other;\n")

        let app = try SyntheticBundle.write(Self.cleanSpec(), at: project.url.appendingPathComponent("out/App.app"))
        let result = Precheck.run(.init(sourceRoot: project.url, artifact: ArtifactInput(path: app), toolVersion: "t"))
        let privateAPI = try #require(result.report.findings.first { $0.ruleID == "private-api" })
        #expect(privateAPI.severity != .resolved)
        #expect(result.notices.contains { $0.contains("not reconciled") && $0.contains("com.example.app") })

        #expect(ProjectModel.bundleIdentifiers(files: project.index(), infoPlist: "App/Info.plist") == ["com.example.other"])
    }

    @Test func executableLoadingIgnoresLoadersNextToOrdinaryNetworking() throws {
        let project = try TemporaryProject()
        var spec = Self.cleanSpec()
        spec.undefined = ["_dlsym", "_dlopen", "_OBJC_CLASS_$_NSURLSession"]
        spec.cStrings = ["https://api.example.com/v1/items", "download"]
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("Networking.app"))
        #expect(record(ArtifactReview.run(path: app), .artifactExecutableLoading).status == .pass)

        var memorySpec = Self.cleanSpec()
        memorySpec.undefined = ["_NSCreateObjectFileImageFromMemory"]
        memorySpec.cStrings = ["Welcome"]
        let memory = try SyntheticBundle.write(memorySpec, at: project.url.appendingPathComponent("Memory.app"))
        let loading = record(ArtifactReview.run(path: memory), .artifactExecutableLoading)
        #expect(loading.status == .needsReview)
        #expect(loading.evidence == ["_NSCreateObjectFileImageFromMemory"])
    }
}
