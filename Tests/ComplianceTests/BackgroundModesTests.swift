import Foundation
import Testing
@testable import Compliance

/// Background modes of a React Native, Expo or Flutter app with an iOS folder: a mode used through a
/// package the code rules list, a signal, or native code is used; the code checker's answer replaces
/// the source check's Swift-only search.
@Suite("Code checker background modes")
struct BackgroundModesTests {
    static let section = """

    backgroundModes:
      remote-notification:
        npm: [react-native-onesignal, "@react-native-firebase/messaging"]
        pods: [OneSignalXCFramework]
      audio:
        npm: [react-native-track-player]
      location:
        npm: [react-native-background-geolocation]
        signals: [call-camera-use]
    """

    /// The fixture code rules plus `extra` appended to capabilities.yaml, in a folder of their own.
    static func rulesFolder(_ extra: String = section) throws -> URL {
        let folder = try TemporaryProject()
        for name in [CodeRules.signalsFile, CodeRules.capabilitiesFile, CodeRules.privacyFile] {
            var text = try String(contentsOf: CodeInventoryTests.rulesDirectory.appendingPathComponent(name), encoding: .utf8)
            if name == CodeRules.capabilitiesFile { text += extra }
            try folder.write(name, text)
        }
        return folder.url
    }

    static func rules() throws -> CodeRules {
        try CodeRules.load(directory: rulesFolder()).get()
    }

    static func plist(_ modes: [String]) -> String {
        BuildConfigTests.plist("<key>CFBundleIdentifier</key><string>com.example.demo</string><key>UIBackgroundModes</key><array>"
            + modes.map { "<string>\($0)</string>" }.joined() + "</array>")
    }

    /// A React Native app with a prebuilt ios/ folder declaring `modes`.
    static func app(_ modes: [String], packages: [String] = [], extra: [String: String] = [:]) throws -> TemporaryProject {
        let deps = (["react-native"] + packages).map { "\"\($0)\": \"1.0.0\"" }.joined(separator: ", ")
        return try BuildConfigTests.project([
            "package.json": #"{"name": "demo", "dependencies": {\#(deps)}}"#,
            "App.tsx": "export default function App() { return null }",
            "ios/Demo/Info.plist": plist(modes),
            "ios/Demo.xcodeproj/project.pbxproj": "// !$*UTF8*$!",
        ].merging(extra) { $1 })
    }

    static func verdict(_ project: TemporaryProject, rules: CodeRules? = nil) throws -> CodeVerdict? {
        CodeChecker.run(root: project.url, rules: try rules ?? Self.rules()).verdicts.first { $0.rule == .backgroundModesUnused }
    }

    @Test("the backgroundModes section loads; a signal it names must exist")
    func loading() throws {
        let rules = try Self.rules()
        #expect(rules.backgroundModes["remote-notification"]?.pods == ["OneSignalXCFramework"])
        #expect(rules.backgroundModes["location"]?.signals == ["call-camera-use"])
        let bad = CodeRules.load(directory: try Self.rulesFolder("\nbackgroundModes:\n  audio:\n    signals: [call-nothing]\n"))
        #expect(throws: CodeRules.LoadError.self) { try bad.get() }
        let unknownKey = CodeRules.load(directory: try Self.rulesFolder("\nbackgroundModes:\n  audio:\n    gems: [x]\n"))
        #expect(throws: CodeRules.LoadError.self) { try unknownKey.get() }
        #expect(try CodeInventoryTests.rules().backgroundModes.isEmpty)
    }

    @Test("a mode used through a listed package passes and names it")
    func usedByPackage() throws {
        let hit = try #require(try Self.verdict(try Self.app(["remote-notification"], packages: ["react-native-onesignal"])))
        #expect(hit.status == .pass)
        #expect(hit.message.contains("remote-notification (react-native-onesignal)"))
        #expect(hit.evidence.contains { $0.text.contains("react-native-onesignal in package.json") })
    }

    @Test("a mode with no package, signal or native use fails with the plist as evidence")
    func unused() throws {
        let hit = try #require(try Self.verdict(try Self.app(["remote-notification", "location"], packages: ["react-native-onesignal"])))
        #expect(hit.status == .fail)
        #expect(hit.message.contains("declares location, and no package, pod or code that uses it was found"))
        #expect(hit.evidence.first?.path == "ios/Demo/Info.plist")
        #expect(hit.fix != nil)
    }

    @Test("a signal hit or native code calling the mode's API counts as use")
    func signalAndNative() throws {
        let signal = try #require(try Self.verdict(try Self.app(["location"], extra: ["Scan.tsx": "export const s = <CameraView />"])))
        #expect(signal.status == .pass)
        #expect(signal.message.contains("location (code in Scan.tsx)"))
        // audio has no package here; the app's own Swift plays it. voip is not in the code rules: judged by native code alone.
        let native = try #require(try Self.verdict(try Self.app(["audio", "voip"], extra: [
            "ios/Demo/Player.swift": "import AVFoundation\nlet session = AVAudioSession.sharedInstance()",
            "ios/Demo/Calls.swift": "// CallKit is not used\nlet x = 1",
        ])))
        #expect(native.status == .fail)
        #expect(native.message.contains("declares voip,"))
        #expect(!native.message.contains("audio,"))
    }

    @Test("no backgroundModes section, no iOS folder, or a native app: the code checker says nothing")
    func silent() throws {
        #expect(try Self.verdict(try Self.app(["location"]), rules: try CodeInventoryTests.rules()) == nil)
        let cng = try BuildConfigTests.project(["package.json": #"{"dependencies": {"react-native": "1.0.0"}}"#, "App.tsx": "export {}"])
        #expect(try Self.verdict(cng) == nil)
        let native = try BuildConfigTests.project(["Demo/Info.plist": Self.plist(["location"]), "Demo.xcodeproj/project.pbxproj": "// !$*UTF8*$!",
                                                   "Demo/App.swift": "import SwiftUI"])
        #expect(try Self.verdict(native) == nil)
    }

    @Test("in a full check the code checker's pass resolves the source warning, and its warning replaces it")
    func merged() throws {
        let folder = try Self.rulesFolder()
        func findings(_ project: TemporaryProject) -> [Finding] {
            Precheck.run(.init(sourceRoot: project.url, toolVersion: "t", codeRulesDirectory: folder))
                .report.findings.filter { $0.ruleID == RuleID.backgroundModesUnused.rawValue }
        }
        let used = findings(try Self.app(["remote-notification"], packages: ["react-native-onesignal"]))
        #expect(used.map(\.severity) == [.resolved, .pass])
        #expect(used.first?.resolvedBy == "code-checker")

        let unused = findings(try Self.app(["location"]))
        #expect(unused.map(\.severity) == [.warn])
        #expect(unused.first?.message.contains("code: UIBackgroundModes declares location") == true)
    }
}
