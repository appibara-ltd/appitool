import Foundation
import Testing
@testable import Compliance

/// The code checker's build-configuration checks, one small project per rule, each with a near miss.
@Suite("Code checker build configuration")
struct BuildConfigTests {
    static let expoPackage = #"{"name": "demo", "dependencies": {"expo": "54.0.0", "react-native": "0.81.0"}}"#
    static let rnPackage = #"{"name": "demo", "dependencies": {"react-native": "0.81.0"}}"#

    static func project(_ files: [String: String]) throws -> TemporaryProject {
        let project = try TemporaryProject()
        for (path, text) in files { try project.write(path, text) }
        return project
    }

    static func verdicts(_ files: [String: String], version: String? = nil) throws -> [CodeVerdict] {
        let project = try project(files)
        return CodeChecker.run(root: project.url, rules: try CodeInventoryTests.rules(), version: version).verdicts
    }

    static func verdict(_ files: [String: String], _ rule: RuleID, version: String? = nil) throws -> CodeVerdict? {
        try verdicts(files, version: version).first { $0.rule == rule }
    }

    static func plist(_ body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \(body)
        </dict>
        </plist>
        """
    }

    @Test("push: the app's single entitlements file says development; a config that also sets production does not")
    func pushDevelopment() throws {
        let entitlements = Self.plist("<key>aps-environment</key>\n<string>development</string>")
        let hit = try #require(try Self.verdict([
            "package.json": Self.rnPackage, "ios/Shop/Info.plist": Self.plist(""),
            "ios/Shop/Shop.entitlements": entitlements, "ios/Shop/ShopDev.entitlements": entitlements,
        ], .configPushDevelopment))
        #expect(hit.evidence.map(\.text) == ["ios/Shop/Shop.entitlements:5: aps-environment = development"])
        #expect(hit.fix?.hasPrefix("Check the signed build's aps-environment") == true)

        let split = """
        export default { ios: { entitlements: process.env.DEV ? { "aps-environment": "development" } : { "aps-environment": "production" } } };
        """
        #expect(try Self.verdict(["package.json": Self.expoPackage, "app.config.ts": split], .configPushDevelopment) == nil)
    }

    @Test("version: only a project below the version asked about, and a build number of 0")
    func versionMismatch() throws {
        let app = #"{"expo": {"name": "Demo", "version": "1.3.0", "ios": {"buildNumber": "0"}}}"#
        let files = ["package.json": Self.expoPackage, "app.json": app]
        let behind = try #require(try Self.verdict(files, .configVersionMismatch, version: "1.4.0"))
        #expect(behind.message.hasPrefix("The project's version is 1.3.0, not 1.4.0. The project's build number is 0."))
        let ahead = try #require(try Self.verdict(files, .configVersionMismatch, version: "1.2.0"))
        #expect(ahead.message.hasPrefix("The project's build number is 0."))
        // No version asked about: the check does not run.
        #expect(try Self.verdict(files, .configVersionMismatch) == nil)
        // EAS numbers the builds itself.
        let remote = files.merging(["eas.json": #"{"cli": {"appVersionSource": "remote"}}"#]) { $1 }
        #expect(try Self.verdict(remote, .configVersionMismatch, version: "1.2.0") == nil)
    }

    @Test("Expo default texts: a package without its plugin option, unless the option is set or switched off")
    func expoDefaultTexts() throws {
        let package = #"{"dependencies": {"expo": "54.0.0", "react-native": "0.81.0", "expo-camera": "17.0.0"}}"#
        let bare = #"{"expo": {"name": "Demo", "plugins": ["expo-camera"]}}"#
        let hit = try #require(try Self.verdict(["package.json": package, "app.json": bare], .configExpoDefaultPermissionText))
        #expect(hit.message.hasPrefix("expo-camera may add Expo's default purpose text for NSCameraUsageDescription (and 1 more place)."))
        let set = #"{"expo": {"name": "Demo", "plugins": [["expo-camera", {"cameraPermission": "Scan receipts to file them", "microphonePermission": false}]]}}"#
        #expect(try Self.verdict(["package.json": package, "app.json": set], .configExpoDefaultPermissionText) == nil)
    }

    @Test("ATS: an exception domain the code never names; one the code names through its parent is used")
    func atsUnused() throws {
        let info = Self.plist("""
        <key>NSAppTransportSecurity</key>
        <dict>
          <key>NSExceptionDomains</key>
          <dict>
            <key>legacy.example.com</key>
            <dict/>
            <key>api.example.org</key>
            <dict/>
            <key>localhost</key>
            <dict/>
          </dict>
        </dict>
        """)
        let hit = try #require(try Self.verdict([
            "package.json": Self.rnPackage, "ios/Shop/Info.plist": info,
            "src/api.ts": "export const base = 'https://cdn.example.org/v1';",
        ], .configATSUnusedException))
        #expect(hit.message.hasPrefix("Insecure loads are allowed for legacy.example.com, which the code never names."))
        #expect(hit.evidence.map(\.text) == ["ios/Shop/Info.plist:9: NSExceptionDomains legacy.example.com"])
        #expect(CodeChecker.registrable("shop.example.co.uk") == "example.co.uk")
    }

    @Test("generic purpose text: one that only asks for access, under generic-purpose-string, replacing the source warning")
    func genericPurpose() throws {
        let app = #"{"expo": {"name": "Receipt Box", "ios": {"infoPlist": {"NSCameraUsageDescription": "Receipt Box needs access to your camera", "NSPhotoLibraryUsageDescription": "Pick receipt photos to file them by month"}}}}"#
        let hit = try #require(try Self.verdict(["package.json": Self.expoPackage, "app.json": app], .genericPurposeString))
        #expect(hit.message.hasPrefix("The purpose text for NSCameraUsageDescription only restates the permission."))
        #expect(hit.message.hasSuffix("(also: config-generic-purpose-string)"))
        #expect(CodeChecker.isGenericPurpose("This app would like to use your location"))
        #expect(!CodeChecker.isGenericPurpose("We use your location to show nearby stores"))
        // In the tracking text, delivering personalized ads is the purpose; elsewhere those words are filler.
        let ads = "This identifier will be used to deliver personalized ads to you."
        #expect(!CodeChecker.isGenericPurpose(ads, key: "NSUserTrackingUsageDescription"))
        #expect(CodeChecker.isGenericPurpose(ads, key: "NSCameraUsageDescription"))
        #expect(CodeChecker.isGenericPurpose("Allow this app to track your activity across other companies' apps and websites", key: "NSUserTrackingUsageDescription"))

        // A native app keeps the source check's own finding: the code checker does not judge it there.
        let native = try CodeParityTests.verdicts("native-app")
        #expect(!native.contains { $0.rule == .genericPurposeString })
    }

    @Test("Remote Config keys: a switch-like key nothing reads; a key read under another spelling is read")
    func remoteKeys() throws {
        let defaults = #"{"hardRateWall": true, "trialToggleEnabled": false, "themeColor": "blue"}"#
        let hit = try #require(try Self.verdict([
            "package.json": Self.expoPackage, "src/config/prodDefaultConfig.json": defaults,
            "src/paywall/Paywall.tsx": "const on = remoteConfig.getValue('trial_toggle_enabled');",
        ], .configRemoteKeysUnread))
        #expect(hit.message.contains("The keys are hardRateWall."))
        #expect(CodeChecker.isRiskyKey("hardRateWall"))
        #expect(!CodeChecker.isRiskyKey("wallpaperId"))
        #expect(CodeChecker.spellings("hardRateWall") == ["hardRateWall", "hard_rate_wall", "hard-rate-wall"])
    }

    @Test("ad attribution: the on-device conversion flag in the Podfile; a commented-out one is not")
    func adAttribution() throws {
        let hit = try #require(try Self.verdict([
            "package.json": Self.rnPackage, "ios/Podfile": "platform :ios, '15.1'\n$RNFirebaseAnalyticsGoogleAppMeasurementOnDeviceConversion = true\n",
        ], .configAdAttribution))
        #expect(hit.evidence.map(\.text) == ["ios/Podfile:2: RNFirebaseAnalyticsGoogleAppMeasurementOnDeviceConversion = true"])
        #expect(try Self.verdict([
            "package.json": Self.rnPackage, "ios/Podfile": "# $RNFirebaseAnalyticsGoogleAppMeasurementOnDeviceConversion = true\n",
        ], .configAdAttribution) == nil)
    }

    @Test("iPad: an Expo app with tablets and paywalls, an iPhone-only one, and none without a paywall")
    func ipad() throws {
        let paywall = ["src/paywall/Paywall.tsx": "export function Paywall() { return null; }"]
        let tablet = #"{"expo": {"name": "Demo", "ios": {"supportsTablet": true}}}"#
        let native = try #require(try Self.verdict(paywall.merging(["package.json": Self.expoPackage, "app.json": tablet]) { $1 }, .configIPadNative))
        #expect(native.message.hasPrefix("The app runs natively on iPad"))
        let phone = try #require(try Self.verdict(paywall.merging(["package.json": Self.expoPackage, "app.json": #"{"expo": {"name": "Demo"}}"#]) { $1 }, .configIPadNative))
        #expect(phone.message.hasPrefix("The app is iPhone-only"))
        #expect(phone.evidence.first?.quote == "ios.supportsTablet is not set")
        #expect(try Self.verdict(["package.json": Self.expoPackage, "app.json": tablet], .configIPadNative) == nil)
    }

    @Test("permission priming: an \"Allow\" button beside a permission request, under permission-priming-cta")
    func priming() throws {
        let screen = """
        export function CameraIntro() {
          const ask = () => Camera.requestCameraPermissionsAsync();
          return <Button title="Allow Camera Access" onPress={ask} />;
        }
        """
        let hit = try #require(try Self.verdict(["package.json": Self.expoPackage, "src/onboarding/CameraIntro.tsx": screen], .permissionPrimingCTA))
        #expect(hit.message.hasPrefix(#"A screen before the system permission alert labels its button "Allow Camera Access"."#))
        let neutral = screen.replacingOccurrences(of: "Allow Camera Access", with: "Continue")
        #expect(try Self.verdict(["package.json": Self.expoPackage, "src/onboarding/CameraIntro.tsx": neutral], .permissionPrimingCTA) == nil)
    }

    @Test("Apple branding: \"Secured with Apple\" on a paywall; Apple Pay is not branding")
    func appleBranding() throws {
        let hit = try #require(try Self.verdict([
            "package.json": Self.expoPackage, "src/paywall/Paywall.tsx": "<Text>Secured with Apple</Text>",
        ], .configAppleBrandingPurchase))
        #expect(hit.message.hasPrefix(#"The app shows "Secured with Apple" with purchases."#))
        #expect(try Self.verdict([
            "package.json": Self.expoPackage, "src/paywall/Paywall.tsx": "<Text>Pay with Apple Pay</Text>",
        ], .configAppleBrandingPurchase) == nil)
    }

    @Test("background audio: declared by expo-audio's plugin and never played; played code clears it; version 55 cannot tell")
    func backgroundAudio() throws {
        let package = #"{"dependencies": {"expo": "54.0.0", "react-native": "0.81.0", "expo-audio": "~1.0.0"}}"#
        let on = #"{"expo": {"name": "Demo", "plugins": [["expo-audio", {"enableBackgroundPlayback": true}]]}}"#
        let hit = try #require(try Self.verdict(["package.json": package, "app.json": on], .configBackgroundAudioUnused))
        #expect(hit.status == .fail)
        #expect(hit.message.contains("heard. expo-audio's plugin is told to add it, and no source file"))
        #expect(try Self.verdict([
            "package.json": package, "app.json": on, "src/player.ts": "await setAudioModeAsync({ shouldPlayInBackground: true });",
        ], .configBackgroundAudioUnused) == nil)

        let fiftyFive = #"{"dependencies": {"expo": "54.0.0", "react-native": "0.81.0", "expo-audio": "~55.0.4"}}"#
        let bare = #"{"expo": {"name": "Demo", "plugins": ["expo-audio"]}}"#
        let unsure = try #require(try Self.verdict(["package.json": fiftyFive, "app.json": bare], .configBackgroundAudioUnused))
        #expect(unsure.status == .notChecked)
        #expect(unsure.message.contains("expo-audio's version 55 may or may not turn background playback on by default"))
    }

    @Test("every config check is silent on a project with nothing to say")
    func quiet() throws {
        let configRules: Set<RuleID> = [
            .configPushDevelopment, .configVersionMismatch, .configExpoDefaultPermissionText, .configATSUnusedException,
            .configRemoteKeysUnread, .configAdAttribution, .configIPadNative, .configAppleBrandingPurchase, .configBackgroundAudioUnused,
        ]
        for name in ["flutter-app", "native-app"] {
            let verdicts = try CodeParityTests.verdicts(name)
            #expect(verdicts.filter { configRules.contains($0.rule) }.isEmpty, "\(name): \(verdicts.filter { configRules.contains($0.rule) }.map { "\($0.rule.rawValue) \($0.message)" })")
        }
        // rn-bare reads a "paywall" remote key nothing in its code reads; nothing else speaks.
        let bare = try CodeParityTests.verdicts("rn-bare").filter { configRules.contains($0.rule) }
        #expect(bare.map(\.rule) == [.configRemoteKeysUnread])
        // own-clean (clean for the own checks) ships an unread key and is iPhone-only with a paywall.
        let clean = try CodeParityTests.verdicts("own-clean").filter { configRules.contains($0.rule) }
        #expect(Set(clean.map(\.rule)) == [.configRemoteKeysUnread, .configIPadNative])
    }
}
