import Foundation
import Testing
@testable import Compliance

/// The privacy manifest an Expo or React Native app with no ios/ folder ships: what ios.privacyManifests
/// declares, plus React Native's aggregated entries by installed version, against code-rules/privacy-manifest.yaml.
@Suite("Code checker privacy manifest (Expo, React Native)")
struct PrivacyManifestTests {
    static func package(rn: String, expo: String = "50.0.0", extra: String = "") -> String {
        #"{"name": "demo", "dependencies": {"expo": "\#(expo)", "react-native": "\#(rn)"\#(extra)}}"#
    }

    static func appJSON(_ entries: [(String, [String])]) -> String {
        let items = entries.map { category, reasons in
            #"{"NSPrivacyAccessedAPIType": "\#(category)", "NSPrivacyAccessedAPITypeReasons": [\#(reasons.map { "\"\($0)\"" }.joined(separator: ", "))]}"#
        }
        return #"{"expo": {"name": "demo", "ios": {"privacyManifests": {"NSPrivacyAccessedAPITypes": [\#(items.joined(separator: ", "))]}}}}"#
    }

    static func verdict(_ files: [String: String]) throws -> CodeVerdict? {
        try BuildConfigTests.verdict(["App.tsx": "export default function App() { return null }"].merging(files) { $1 }, .privacyManifestParity)
    }

    @Test("React Native 0.73.6 pinned with no manifest: React Native's categories are missing, high confidence")
    func oldReactNative() throws {
        let hit = try #require(try Self.verdict(["package.json": Self.package(rn: "0.73.6"), "app.json": #"{"expo": {"name": "demo"}}"#]))
        #expect(hit.status == .fail)
        #expect(!hit.medium)
        #expect(hit.message.contains("No privacy manifest is declared"))
        #expect(hit.message.contains("NSPrivacyAccessedAPICategoryFileTimestamp (needed by react-native)"))
        #expect(hit.message.contains("predates pod-install aggregation"))
        #expect(hit.fix != nil)
    }

    @Test("React Native 0.76 aggregates its own entries: pass; an ios/ app folder with its own manifest is not this check's")
    func aggregated() throws {
        let pass = try #require(try Self.verdict(["package.json": Self.package(rn: "0.76.0"), "app.json": #"{"expo": {"name": "demo"}}"#]))
        #expect(pass.status == .pass)
        #expect(pass.message.contains("(3) ships"))
        let native = ["package.json": Self.package(rn: "0.73.6"), "ios/Demo/Info.plist": BuildConfigTests.plist(""),
                      "ios/Demo.xcodeproj/project.pbxproj": "// !$*UTF8*$!", "ios/Demo/PrivacyInfo.xcprivacy": "<plist/>"]
        #expect(try Self.verdict(native) == nil)
    }

    @Test("a prebuilt ios/ folder whose app folder has no manifest yet: the build's manifest is worked out")
    func prebuiltWithoutManifest() throws {
        let files = ["package.json": Self.package(rn: "0.76.0"), "app.json": #"{"expo": {"name": "demo"}}"#,
                     "ios/Demo/Info.plist": BuildConfigTests.plist(""), "ios/Demo.xcodeproj/project.pbxproj": "// !$*UTF8*$!",
                     "ios/Unity.framework/PrivacyInfo.xcprivacy": "<plist/>"]
        let pass = try #require(try Self.verdict(files))
        #expect(pass.status == .pass)
        #expect(pass.message.contains("(3) ships"))
    }

    @Test("an unbundled library's category must be declared by the app, even when React Native aggregates")
    func unbundledLibrary() throws {
        let files = ["package.json": Self.package(rn: "0.76.0", extra: #", "disk-meter": "2.0.0""#), "app.json": #"{"expo": {"name": "demo"}}"#]
        let hit = try #require(try Self.verdict(files))
        #expect(hit.status == .fail)
        #expect(hit.medium)
        #expect(hit.message.contains("NSPrivacyAccessedAPICategoryDiskSpace (needed by disk-meter)"))
        let declared = try #require(try Self.verdict(files.merging(["app.json": Self.appJSON([("NSPrivacyAccessedAPICategoryDiskSpace", ["E174.1"])])]) { $1 }))
        #expect(declared.status == .pass)
        #expect(declared.message.contains("the 1 entry in app.json is valid"))
    }

    @Test("a reason Apple does not list, or one only an SDK may declare, is a problem")
    func badReasons() throws {
        let app = Self.appJSON([("NSPrivacyAccessedAPICategoryUserDefaults", ["C56D.1"]), ("NSPrivacyAccessedAPICategoryDiskSpace", ["ZZZZ.1"])])
        let hit = try #require(try Self.verdict(["package.json": Self.package(rn: "0.76.0"), "app.json": app]))
        #expect(hit.status == .fail)
        #expect(hit.medium)
        #expect(hit.message.contains("UserDefaults declares C56D.1, which only a third-party SDK may declare"))
        #expect(hit.message.contains("DiskSpace declares ZZZZ.1, which Apple does not list"))
        #expect(hit.evidence.contains { $0.path == "app.json" })
    }

    @Test("expo-build-properties turning aggregation off brings React Native's categories back")
    func aggregationFlagOff() throws {
        let config = """
        export default {
          name: "demo",
          plugins: [["expo-build-properties", { ios: { privacyManifestAggregationEnabled: false } }]],
        };
        """
        let hit = try #require(try Self.verdict(["package.json": Self.package(rn: "0.76.0"), "app.config.js": config]))
        #expect(hit.status == .fail)
        #expect(hit.message.contains("privacyManifestAggregationEnabled: false (app.config.js)"))
        #expect(hit.evidence.contains { $0.path == "app.config.js" && $0.quote.contains("privacyManifestAggregationEnabled: false") })
    }

    @Test("a declared React Native category with a reason React Native does not use is a problem when nothing aggregates")
    func coreReason() throws {
        let app = Self.appJSON([("NSPrivacyAccessedAPICategoryFileTimestamp", ["DDA9.1"]), ("NSPrivacyAccessedAPICategoryUserDefaults", ["CA92.1"]),
                                ("NSPrivacyAccessedAPICategorySystemBootTime", ["35F9.1"])])
        let hit = try #require(try Self.verdict(["package.json": Self.package(rn: "0.73.6"), "app.json": app]))
        #expect(hit.status == .fail)
        #expect(hit.message.contains("FileTimestamp is declared with DDA9.1, but react-native uses it for C617.1: add that reason"))
        let fixed = Self.appJSON([("NSPrivacyAccessedAPICategoryFileTimestamp", ["C617.1"]), ("NSPrivacyAccessedAPICategoryUserDefaults", ["CA92.1"]),
                                  ("NSPrivacyAccessedAPICategorySystemBootTime", ["35F9.1"])])
        #expect(try Self.verdict(["package.json": Self.package(rn: "0.73.6"), "app.json": fixed])?.status == .pass)
    }

    @Test("no privacy-manifest.yaml in the code rules: not checked")
    func noCatalog() throws {
        let project = try BuildConfigTests.project(["package.json": Self.package(rn: "0.73.6"), "App.tsx": "export {}"])
        var rules = try CodeInventoryTests.rules()
        rules.privacy = nil
        let verdict = CodeChecker.run(root: project.url, rules: rules).verdicts.first { $0.rule == .privacyManifestParity }
        #expect(verdict?.status == .notChecked)
    }

    @Test("aggregation starts at 0.73.9 and 0.74.1", arguments: [
        ("0.73.8", false), ("0.73.9", true), ("0.74.0", false), ("0.74.1", true), ("0.75.0", true), ("0.72.17", false), ("1.0.0", true),
    ])
    func versions(_ text: String, _ expected: Bool) throws {
        #expect(PrivacyManifest.aggregates(try #require(PrivacyManifest.parse(text))) == expected)
    }

    @Test("a package.json range aggregates only when every version it allows does", arguments: [
        ("^0.75.0", "on"), ("~0.72.4", "off"), ("^0.74.0", "unknown"), ("0.73.x", "unknown"), (">=0.70", "unknown"),
        ("0.71.x", "off"), ("^0.76.3", "on"), ("0.70.0 || 0.76.0", "unknown"),
    ])
    func ranges(_ spec: String, _ expected: String) {
        let answer: String = switch PrivacyManifest.rangeAggregates(spec) {
        case .on: "on"
        case .off: "off"
        case .unknown: "unknown"
        }
        #expect(answer == expected, "\(spec)")
    }

    @Test("a range with no lockfile is unknown: medium confidence", arguments: ["^0.74.0"])
    func unpinnedRange(_ spec: String) throws {
        let hit = try #require(try Self.verdict(["package.json": Self.package(rn: spec), "app.json": #"{"expo": {"name": "demo"}}"#]))
        #expect(hit.status == .fail)
        #expect(hit.medium)
        #expect(hit.message.contains("is a range and no lockfile pins it"))
    }

    @Test("the lockfile's installed version wins over package.json's range", arguments: [
        ("package-lock.json", #"{"lockfileVersion": 3, "packages": {"node_modules/react-native": {"version": "0.76.2"}}}"#),
        ("yarn.lock", "# yarn lockfile v1\n\n\"react-native@^0.72.0\":\n  version \"0.76.2\"\n  resolved \"https://registry.yarnpkg.com/x\"\n"),
        ("pnpm-lock.yaml", "lockfileVersion: '9.0'\nimporters:\n  .:\n    dependencies:\n      react-native:\n        specifier: ^0.72.0\n        version: 0.76.2(@babel/core@7.26.0)\n"),
        ("bun.lock", "{\n  \"lockfileVersion\": 1,\n  \"packages\": {\n    \"react-native\": [\"react-native@0.76.2\", \"\", {}, \"sha512-x\"],\n  }\n}\n"),
    ])
    func lockfiles(_ path: String, _ text: String) throws {
        let files = ["package.json": Self.package(rn: "^0.72.0"), "app.json": #"{"expo": {"name": "demo"}}"#]
        let unlocked = try #require(try Self.verdict(files))
        #expect(unlocked.status == .fail)
        #expect(unlocked.message.contains("^0.72.0 (package.json) predates"))
        let locked = try #require(try Self.verdict(files.merging([path: text]) { $1 }))
        #expect(locked.status == .pass, "\(path)")
        #expect(locked.message.contains("React Native 0.76.2 (0.76.2, \(path))"), "\(path)")
    }

    @Test("the Expo SDK decides when React Native's version cannot be read")
    func expoFallback() throws {
        let package = #"{"name": "demo", "dependencies": {"expo": "~52.0.0", "react-native": "github:facebook/react-native"}}"#
        let hit = try #require(try Self.verdict(["package.json": package, "app.json": #"{"expo": {"name": "demo"}}"#]))
        #expect(hit.status == .pass)
        #expect(hit.message.contains("Expo SDK 52"))
    }
}
