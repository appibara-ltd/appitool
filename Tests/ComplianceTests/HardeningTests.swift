import Foundation
import Testing
@testable import Compliance

/// A one-line Info.plist (the parser must not depend on one key or value per line).
private func plist(_ body: String) -> String {
    #"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>"# + body + "</dict></plist>"
}

/// Writes the files into a fresh project and runs one rule over it.
private func evaluate(_ rule: some PrecheckRule, _ files: [String: String], config: PrecheckConfig = PrecheckConfig()) throws -> [Finding] {
    let project = try TemporaryProject()
    for (path, text) in files { try project.write(path, text) }
    return rule.evaluate(project.context(config: config))
}

/// A target with Debug and Release configurations whose build settings are given.
private func pbxproj(target: String, debug: String, release: String = "") -> String {
    PBXFixture.target("AAA", name: target, configurationList: "LIST1") + """
            LIST1 /* Build configuration list */ = {
                isa = XCConfigurationList;
                buildConfigurations = (
                    CFG1 /* Debug */,
                    CFG2 /* Release */,
                );
            };
            CFG1 /* Debug */ = {
                isa = XCBuildConfiguration;
                buildSettings = {
    \(debug)
                };
                name = Debug;
            };
            CFG2 /* Release */ = {
                isa = XCBuildConfiguration;
                buildSettings = {
    \(release)
                };
                name = Release;
            };

    """
}

@Suite("INFOPLIST_KEY build settings")
struct InfoPlistBuildSettingTests {
    static let settings = pbxproj(
        target: "MyApp",
        debug: """
                        GENERATE_INFOPLIST_FILE = YES;
                        INFOPLIST_KEY_NSCameraUsageDescription = "Scan receipts with the \\"camera\\"";
                        INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO;
                        "INFOPLIST_KEY_UISupportedInterfaceOrientations[sdk=iphoneos*]" = UIInterfaceOrientationPortrait;
        """,
        release: """
                        INFOPLIST_KEY_NSCameraUsageDescription = "Release value loses to Debug";
                        INFOPLIST_KEY_NSUserTrackingUsageDescription = "Lets us show ads that match your interests";
        """
    )

    @Test("settings are read across the target's configurations, unquoted and unescaped")
    func parsing() {
        #expect(ProjectModel.infoPlistBuildSettings(in: Self.settings, target: "MyApp") == [
            "NSCameraUsageDescription": "Scan receipts with the \"camera\"",
            "ITSAppUsesNonExemptEncryption": "NO",
            "UISupportedInterfaceOrientations": "UIInterfaceOrientationPortrait",
            "NSUserTrackingUsageDescription": "Lets us show ads that match your interests",
        ])
        #expect(ProjectModel.infoPlistBuildSettings(in: Self.settings, target: "Other").isEmpty)
    }

    @Test("a generated-plist app gets no purpose-string, ATT or export-compliance false positive")
    func generatedPlistApp() throws {
        let project = try TemporaryProject()
        try project.write("MyApp.xcodeproj/project.pbxproj", Self.settings)
        try project.write("MyApp/MyApp.swift", "@main struct MyApp {}\n")
        try project.write("MyApp/Camera.swift", "import AVFoundation\nlet session = AVCaptureSession()\n")
        try project.write("MyApp/Ads.swift", "import AppTrackingTransparency\nfunc ask() { ATTrackingManager.requestTrackingAuthorization { _ in } }\n")
        let context = project.context()
        #expect(context.layout.iosSourceDirectory == "MyApp")
        #expect(context.layout.infoPlistBuildSettings["NSCameraUsageDescription"] != nil)

        let usage = UsageDescriptionCrosscheck().evaluate(context)
        #expect(!usage.contains { $0.severity == .fail || $0.severity == .skip }, "\(usage.map(\.message))")
        #expect(ATTUsage().evaluate(context).map(\.severity) == [.pass])
        let export = ExportCompliance().evaluate(context)
        #expect(export.map(\.severity) == [.pass])
        #expect(export.first?.message.contains("INFOPLIST_KEY_ITSAppUsesNonExemptEncryption") == true)
    }

    @Test("an Info.plist file wins over a build setting; YES/NO read as Booleans")
    func merging() throws {
        let project = try TemporaryProject()
        try project.write("MyApp/Info.plist", plist("<key>NSCameraUsageDescription</key><string>From the file</string>"))
        try project.write("MyApp/App.swift", "@main struct A {}\n")
        let files = project.index()
        var layout = Layout.detect(files: files, config: PrecheckConfig())
        layout.infoPlistBuildSettings = ["NSCameraUsageDescription": "From settings", "NSSupportsLiveActivities": "YES"]
        let info = EffectiveInfoPlist.load(files: files, layout: layout)
        #expect(info.string("NSCameraUsageDescription") == "From the file")
        #expect(info.bool("NSSupportsLiveActivities") == true)
        #expect(info.buildSettingKeys == ["NSSupportsLiveActivities"])
    }
}

@Suite("Usage-description triggers")
struct UsageTriggerTests {
    static let emptyPlist = plist("<key>CFBundleName</key><string>App</string>")

    static func fails(_ source: String, plist: String = UsageTriggerTests.emptyPlist) throws -> [String] {
        try evaluate(UsageDescriptionCrosscheck(), [
            "MyApp/App.swift": "@main struct A {}\n",
            "MyApp/Feature.swift": source,
            "MyApp/Info.plist": plist,
        ]).filter { $0.severity == .fail }.map(\.message)
    }

    @Test("APIs that need no permission do not fail", arguments: [
        "import ContactsUI\nlet picker = CNContactPickerViewController()\n",
        "import CoreLocation\nlet point = CLLocationCoordinate2D(latitude: 0, longitude: 0)\n",
        "import UIKit\nlet picker = UIImagePickerController()\nfunc f() { picker.sourceType = .photoLibrary }\n",
        "import AVFoundation\nlet engine = AVAudioEngine()\nlet player = AVAudioPlayerNode()\n",
        "import CoreData\nfunc save(_ c: NSPersistentContainer) { c.performBackgroundTask { _ in } }\nstore.performChanges { }\n",
    ])
    func noPermissionNeeded(_ source: String) throws {
        #expect(try Self.fails(source).isEmpty)
    }

    @Test("APIs that ask for access still fail without their key", arguments: [
        ("import Contacts\nlet store = CNContactStore()\n", "NSContactsUsageDescription"),
        ("import CoreLocation\nfunc f(_ m: CLLocationManager) { m.requestWhenInUseAuthorization() }\n", "NSLocationWhenInUseUsageDescription"),
        ("let picker = UIImagePickerController()\nfunc f() { picker.sourceType = .camera }\n", "NSCameraUsageDescription"),
        ("let engine = AVAudioEngine()\nfunc f() { engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { _, _ in } }\n", "NSMicrophoneUsageDescription"),
        ("import Photos\nfunc f() { PHPhotoLibrary.shared().performChanges({}) }\n", "NSPhotoLibraryAddUsageDescription"),
    ])
    func permissionNeeded(_ source: String, _ key: String) throws {
        let failures = try Self.fails(source)
        #expect(failures.count == 1)
        #expect(failures.first?.contains(key) == true, "\(failures)")
    }

    @Test("an empty purpose string in a one-line plist fails")
    func emptyPurposeString() throws {
        let failures = try Self.fails("", plist: plist("<key>NSCameraUsageDescription</key><string>  </string><key>NSMicrophoneUsageDescription</key><string>Record voice notes for your entries</string>"))
        #expect(failures == ["5.1.1 Purpose String — EMPTY:NSCameraUsageDescription (empty usage description is rejected by App Review)"])
    }
}

@Suite("Property list rules read parsed plists")
struct ParsedPlistRuleTests {
    @Test("background modes and generic purpose strings in a one-line plist")
    func oneLinePlist() throws {
        let files = [
            "MyApp/App.swift": "@main struct A {}\n",
            "MyApp/Info.plist": plist("<key>UIBackgroundModes</key><array><string>audio</string><string>location</string></array><key>NSCameraUsageDescription</key><string>This app needs camera access</string>"),
        ]
        let modes = try evaluate(BackgroundModesUnused(), files)
        #expect(modes.map(\.severity) == [.warn])
        #expect(modes.first?.message.contains(" audio location ") == true, "\(modes.map(\.message))")
        let generic = try evaluate(GenericPurposeString(), files)
        #expect(generic.map(\.severity) == [.warn])
        #expect(generic.first?.message.contains("NSCameraUsageDescription") == true)
    }

    @Test("NSAllowsArbitraryLoads is read inside NSAppTransportSecurity")
    func atsArbitraryLoads() throws {
        let on = try evaluate(ATSArbitraryLoads(), [
            "MyApp/App.swift": "@main struct A {}\n",
            "MyApp/Info.plist": plist("<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>"),
        ])
        #expect(on.map(\.severity) == [.warn])
        let off = try evaluate(ATSArbitraryLoads(), [
            "MyApp/App.swift": "@main struct A {}\n",
            "MyApp/Info.plist": plist("<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><false/></dict>"),
        ])
        #expect(off.isEmpty)
    }

    @Test("tracking domains on separate lines count as declared")
    func trackingDomains() throws {
        let findings = try evaluate(AnalyticsPrivacyInfoMismatch(), [
            "MyApp/App.swift": "@main struct A {}\nimport Mixpanel\n",
            "MyApp/Info.plist": plist(""),
            "MyApp/PrivacyInfo.xcprivacy": """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0">
            <dict>
                <key>NSPrivacyTrackingDomains</key>
                <array>
                    <string>api.mixpanel.com</string>
                </array>
            </dict>
            </plist>
            """,
        ])
        #expect(findings.map(\.severity) == [.pass])
    }
}

@Suite("Subscription checks")
struct SubscriptionCheckTests {
    static let coinStore = "import StoreKit\nfunc buy() async throws {\n    let products = try await Product.products(for: [\"coins_100\"])\n    _ = try await products.first?.purchase()\n}\n"

    @Test("a consumable-only store does not run the subscription checks")
    func consumablesOnly() throws {
        let findings = try evaluate(SubscriptionChecks(), [
            "MyApp/App.swift": "@main struct A {}\n",
            "MyApp/CoinStore.swift": Self.coinStore,
        ])
        #expect(findings.map(\.severity) == [.pass])
        #expect(findings.first?.message.contains("no auto-renewable subscription signal") == true)
    }

    @Test("a subscription API, a StoreKit subscription group or a paywall view turns them on", arguments: [
        ["MyApp/Sub.swift": "func f(_ p: Product) -> Bool { p.type == .autoRenewable }\n"],
        ["MyApp/Config.storekit": #"{ "products": [], "subscriptionGroups": [ { "id": "1", "subscriptions": [] } ] }"#],
        ["MyApp/PaywallView.swift": "struct PaywallView {}\n"],
    ])
    func subscriptionSignals(_ extra: [String: String]) throws {
        var files = ["MyApp/App.swift": "@main struct A {}\n", "MyApp/CoinStore.swift": Self.coinStore]
        files.merge(extra) { $1 }
        let findings = try evaluate(SubscriptionChecks(), files)
        #expect(findings.contains { $0.ruleID == RuleID.subscriptionLinksRestore.rawValue }, "\(findings.map(\.message))")
    }
}

@Suite("Source folder from a nested Info.plist")
struct NestedPlistTests {
    @Test("a plist in a resources subfolder resolves to the folder with the sources")
    func supportingFiles() throws {
        let project = try TemporaryProject()
        try project.write("MyApp.xcodeproj/project.pbxproj",
                          PBXFixture.target("AAA", name: "MyApp") + "INFOPLIST_FILE = \"MyApp/Supporting Files/Info.plist\";\n")
        try project.write("MyApp/Supporting Files/Info.plist", plist(""))
        try project.write("MyApp/App.swift", "@main struct A {}\n")
        try project.write("MyApp/Features/Feed.swift")
        #expect(ProjectModel.resolve(files: project.index()) == ProjectModel.Resolution(
            sourceDirectory: "MyApp",
            infoPlist: "MyApp/Supporting Files/Info.plist"
        ))
    }

    @Test("a plist beside the sources keeps its own folder")
    func plistBesideSources() throws {
        let project = try TemporaryProject()
        try project.write("App.xcodeproj/project.pbxproj", PBXFixture.target("AAA", name: "MyApp") + "INFOPLIST_FILE = MyApp/Info.plist;\n")
        try project.write("MyApp/Info.plist", plist(""))
        try project.write("MyApp/App.swift", "@main struct A {}\n")
        #expect(ProjectModel.resolve(files: project.index())?.sourceDirectory == "MyApp")
    }
}

@Suite("Config paths stay inside the project")
struct ConfigPathTests {
    @Test("the project's own config cannot point the scan outside it; a named config can")
    func confined() throws {
        let project = try TemporaryProject()
        let outside = try TemporaryProject()
        try outside.write("secret/id_rsa", "PRIVATE KEY\n")
        try FileManager.default.createSymbolicLink(at: project.url.appendingPathComponent("linked"), withDestinationURL: outside.url.appendingPathComponent("secret"))
        let config = #"{ "storeAssetsDir": "\#(outside.url.path)/secret", "xcstringsPath": "../x.xcstrings", "reviewPrepNotes": "linked/id_rsa", "iosSourceDir": "MyApp" }"#
        try project.write(".compliance.json", config)
        try project.write("MyApp/App.swift", "@main struct A {}\n")

        let own = Precheck.run(.init(sourceRoot: project.url, toolVersion: "t"))
        #expect(own.layout.iosSourceDirectory == "MyApp")
        #expect(own.layout.storeAssetsDirectory != "\(outside.url.path)/secret")
        #expect(own.layout.reviewPrepNotes.isEmpty)
        #expect(own.layout.ignoredConfigPaths == [
            "storeAssetsDir=\(outside.url.path)/secret", "xcstringsPath=../x.xcstrings", "reviewPrepNotes=linked/id_rsa",
        ])
        #expect(own.notices.contains { $0.contains("ignored storeAssetsDir=") })

        let named = Precheck.run(.init(sourceRoot: project.url, configFile: project.url.appendingPathComponent(".compliance.json"), toolVersion: "t"))
        #expect(named.layout.storeAssetsDirectory == "\(outside.url.path)/secret")
        #expect(named.layout.ignoredConfigPaths.isEmpty)
    }
}

@Suite("Malformed built apps")
struct MalformedArtifactTests {
    @Test("a profile's wildcard string grants a list of values")
    func wildcardEntitlements() {
        #expect(ArtifactBundle.permitted(["applinks:example.com", "webcredentials:example.com"] as [Any], "*"))
        #expect(ArtifactBundle.permitted(["CloudKit"] as [Any], "*"))
        #expect(ArtifactBundle.permitted(["iCloud.com.example.app"] as [Any], "iCloud.*"))
        #expect(!ArtifactBundle.permitted(["iCloud.com.other"] as [Any], "iCloud.com.example.*"))
        #expect(!ArtifactBundle.permitted([1] as [Any], "*"))
    }

    @Test("a ZIP64 locator pointing past Int.max is truncated, not a crash")
    func zip64Locator() {
        let locator: [UInt8] = [0x50, 0x4B, 0x06, 0x07, 0, 0, 0, 0] + [UInt8](repeating: 0xFF, count: 8) + [1, 0, 0, 0]
        let end: [UInt8] = [0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)
        #expect(throws: ZipArchive.ZipError.truncated) { try ZipArchive(data: Data(locator + end)) }
    }

    @Test("a ZIP64 directory offset near UInt64.max is truncated, not an overflow")
    func zip64Offset() {
        var record = [UInt8](repeating: 0, count: 56)
        record.replaceSubrange(0..<4, with: [0x50, 0x4B, 0x06, 0x06])
        record[40] = 1
        record.replaceSubrange(48..<56, with: [UInt8](repeating: 0xFF, count: 8))
        let locator: [UInt8] = [0x50, 0x4B, 0x06, 0x07, 0, 0, 0, 0] + [UInt8](repeating: 0, count: 8) + [1, 0, 0, 0]
        let end: [UInt8] = [0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)
        #expect(throws: ZipArchive.ZipError.truncated) { try ZipArchive(data: Data(record + locator + end)) }
    }

    @Test("a member of 2 GB or more is refused before its size is narrowed")
    func hugeMember() {
        #expect(throws: ZipArchive.ZipError.inflateFailed("big")) {
            try ZipArchive.inflate(Data([0x03, 0x00]), size: Int(Int32.max) + 1, name: "big")
        }
    }

    @Test("a fat64 slice past Int.max is skipped, not a crash")
    func fat64() {
        var bytes: [UInt8] = [0xCA, 0xFE, 0xBA, 0xBF, 0, 0, 0, 1]
        bytes += [0x01, 0x00, 0x00, 0x0C, 0, 0, 0, 0] // cpu type, subtype
        bytes += [UInt8](repeating: 0xFF, count: 16) // offset, size
        bytes += [UInt8](repeating: 0, count: 8) // align, reserved
        #expect(MachO(data: Data(bytes)) == nil)
    }

    @Test("a CodeDirectory page shift of 64 is an invalid signature, not a division by zero")
    func pageShift() throws {
        let project = try TemporaryProject()
        let app = try SyntheticBundle.write(ArtifactTests.cleanSpec(), at: project.url.appendingPathComponent("App.app"))
        let binary = app.appendingPathComponent("App")
        var data = try Data(contentsOf: binary)
        let directory = try #require(data.range(of: Data([0xFA, 0xDE, 0x0C, 0x02])))
        data[directory.lowerBound + 39] = 64
        try data.write(to: binary)
        #expect(CodeSignatureVerifier.verify(bundle: app).status != .verified)
    }

    @Test("a chain that does not end at a trusted root is never looked up for revocation")
    func selfSignedChain() async throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        // A requirement without `anchor apple generic`, so the signature verifies against the
        // default (Apple) anchors while its chain ends at the self-signed test root.
        let spec = SignatureTrustTests.signedSpec(pki, requirement: .identifier("com.example.app"))
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("App.app"))
        let verification = CodeSignatureVerifier.verify(bundle: app)
        #expect(verification.trust?.anchoredToApple == false)
        let calls = Counter()
        _ = await ArtifactReview.review(path: app) { _ in
            calls.increment()
            return .revoked("should not be asked")
        }
        #expect(calls.value == 0)
    }
}
