import Foundation
import Testing
@testable import Compliance

/// The code checker's reading steps: the project inventory, dependencies, the code rules loader,
/// source text helpers and redaction.
@Suite("Code checker inventory")
struct CodeInventoryTests {
    static let fixtures = RegressionTests.fixturesRoot.appendingPathComponent("code-projects")
    static let rulesDirectory = RegressionTests.fixturesRoot.appendingPathComponent("code-rules")

    static func rules() throws -> CodeRules {
        try CodeRules.load(directory: rulesDirectory).get()
    }

    static func inventory(_ name: String, limits: CodeInventory.Limits = .init()) -> CodeInventory {
        CodeInventory.take(root: fixtures.appendingPathComponent(name), limits: limits, deadline: Date().addingTimeInterval(60))
    }

    // MARK: Inventory

    @Test("bare React Native: the release plist the Xcode project names, below the app folder")
    func reactNative() {
        let inventory = Self.inventory("rn-bare")
        #expect(inventory.stack == .reactNative)
        #expect(inventory.iosAppDir == "ios/ShopApp")
        #expect(inventory.infoPlist == "ios/ShopApp/Environment/Prod/Info.plist")
        #expect(inventory.marketingVersion == Located(value: "2.3.0", path: "ios/ShopApp.xcodeproj/project.pbxproj", line: 31))
        #expect(inventory.buildNumber?.value == "42")
        let paths = inventory.files.map(\.path)
        #expect(paths.contains("src/screens/HomeScreen.tsx"))
        #expect(!paths.contains { $0.hasPrefix("node_modules/") || $0.hasPrefix("__tests__/") })
        #expect(inventory.files.first { $0.path == "src/api/assistant.ts" }?.language == .ts)
        #expect(!inventory.skipped.isGap)
    }

    @Test("Expo without an ios/ folder, Flutter, a Flutter workspace and a native app")
    func stacks() {
        let expo = Self.inventory("expo-app")
        #expect(expo.stack == .expo)
        #expect(expo.iosAppDir == nil)
        let flutter = Self.inventory("flutter-app")
        #expect(flutter.stack == .flutter)
        #expect(flutter.iosAppDir == "ios/Runner")
        #expect(!flutter.files.contains { $0.path.hasPrefix("test/") })
        let workspace = Self.inventory("flutter-workspace")
        #expect(workspace.stack == .flutter)
        #expect(workspace.iosAppDir == "app/ios/Runner")
        let native = Self.inventory("native-app")
        #expect(native.stack == .native)
        #expect(native.iosAppDir == "Notes")
        #expect(native.infoPlist == "Notes/Info.plist")
        #expect(native.buildNumber?.value == "7")
    }

    @Test("limits: files past the count, code over the size limit, and JSON data left out without a gap")
    func limits() throws {
        let project = try TemporaryProject()
        try project.write("package.json", #"{ "dependencies": { "react-native": "0.80.0" } }"#)
        try project.write("src/a.ts", "export const a = 1;")
        try project.write("src/b.ts", String(repeating: "x", count: 2048))
        try project.write("assets/animation.json", "[" + String(repeating: "1,", count: 1024) + "1]")
        var limits = CodeInventory.Limits()
        limits.maxBytes = 1024
        var inventory = CodeInventory.take(root: project.url, limits: limits, deadline: Date().addingTimeInterval(60))
        #expect(inventory.skipped.tooLarge == 1)
        #expect(inventory.skipped.dataJSON == 1)
        limits.maxFiles = 1
        inventory = CodeInventory.take(root: project.url, limits: limits, deadline: Date().addingTimeInterval(60))
        #expect(inventory.skipped.overBudget == 3)
        #expect(inventory.skipped.isGap)
        inventory = CodeInventory.take(root: project.url, deadline: Date().addingTimeInterval(-1))
        #expect(inventory.skipped.timedOut)
    }

    @Test("environment words: release and prod first, dev, debug and staging last")
    func environment() {
        #expect(CodeInventory.words("Release-ProdStaging") == ["Release", "Prod", "Staging"])
        #expect(CodeInventory.environmentRank("ios/App/Environment/Prod/Info.plist") == 0)
        #expect(CodeInventory.environmentRank("ios/App/Environment/Dev/Info.plist") == 2)
        #expect(CodeInventory.environmentRank("ios/App/Info.plist") == 1)
        #expect(CodeInventory.normalize("ios/./App/../App/Info.plist") == "ios/App/Info.plist")
        #expect(CodeInventory.normalize("../x") == "../x")
    }

    // MARK: Dependencies

    @Test("dependencies: npm, CocoaPods, pub with local packages left out, Expo plugins and texts")
    func dependencies() throws {
        let rules = try Self.rules()
        let rn = CodeDeps.read(Self.inventory("rn-bare"), rules: rules)
        #expect(rn.npm.contains("react-native-purchases"))
        #expect(rn.pods == ["RNGoogleMobileAds", "Google-Mobile-Ads-SDK", "RevenueCat"])
        #expect(rn.plist["NSCameraUsageDescription"] == .init(value: "TODO", path: "ios/ShopApp/Environment/Prod/Info.plist", line: 9))
        #expect(rn.appBuild?.value == "42")
        #expect(rn.appVersion?.value == "2.3.0")
        #expect(rn.capabilities(rules)["ads"] == ["Google-Mobile-Ads-SDK", "react-native-google-mobile-ads"])

        let expo = CodeDeps.read(Self.inventory("expo-app"), rules: rules)
        #expect(expo.expoPlugins == ["expo-router", "expo-camera"])
        #expect(expo.plist["NSCameraUsageDescription"]?.value == "Scan receipts to add them to your expense list")
        #expect(expo.plist["NSMicrophoneUsageDescription"]?.line == 8)
        #expect(expo.appVersion == Located(value: "1.4.0", path: "app.json", line: 4))
        #expect(expo.appBuild?.value == "7")

        let workspace = CodeDeps.read(Self.inventory("flutter-workspace"), rules: rules)
        #expect(workspace.pub == ["purchases_flutter", "http"])
        #expect(workspace.appBuild == Located(value: "301", path: "app/pubspec.yaml", line: 2))
    }

    @Test("Expo config read as text: joined literals, expressions to check by hand, switched-off options")
    func expoText() throws {
        let project = try TemporaryProject()
        try project.write("app.config.ts", """
        export default {
          version: '2.0.1',
          ios: { infoPlist: {
            NSCameraUsageDescription: 'Scan ' + "receipts",
            NSLocationWhenInUseUsageDescription: process.env.LOCATION_TEXT,
          } },
          plugins: [['expo-camera', { microphonePermission: false }]],
        };
        """)
        let rules = try Self.rules()
        let inventory = CodeInventory.take(root: project.url, deadline: Date().addingTimeInterval(60))
        let deps = CodeDeps.read(inventory, rules: rules)
        #expect(deps.plist["NSCameraUsageDescription"]?.value == "Scan receipts")
        #expect(deps.plist["NSLocationWhenInUseUsageDescription"]?.dynamic == true)
        #expect(deps.plistOff == ["expo-camera|NSMicrophoneUsageDescription"])
        #expect(deps.appVersion == Located(value: "2.0.1", path: "app.config.ts", line: 2))
    }

    // MARK: Code rules

    @Test("the code rules folder loads and every pattern compiles")
    func loads() throws {
        let rules = try Self.rules()
        #expect(rules.signals.count == 37)
        #expect(rules.strength(of: "rm-build-compare") == .strong)
        #expect(rules.capabilities["camera"]?.npm == ["react-native-vision-camera", "expo-camera"])
        #expect(rules.expoPluginOptions["expo-camera"]?["cameraPermission"] == "NSCameraUsageDescription")
    }

    @Test("a bad code rules folder is rejected with every problem named")
    func rejects() throws {
        let project = try TemporaryProject()
        try project.write("capabilities.yaml", "capabilities: {}\n")
        func load(_ signals: String) throws -> String {
            try project.write("signals.yaml", signals)
            guard case .failure(let error) = CodeRules.load(directory: project.url) else { return "" }
            return error.message
        }
        var message = try load("""
        signals:
          - { id: Bad-Id, note: abc, langs: [ts], pattern: x, strength: strong }
          - { id: call-a, note: abc, langs: [kotlin], pattern: x, strength: strong }
          - { id: call-b, note: abc, langs: [ts], pattern: '(', strength: strong }
          - { id: call-c, note: abc, langs: [ts], pattern: x, flags: g, strength: strong }
          - { id: call-d, note: abc, langs: [ts], pattern: x, strength: loud }
          - { id: call-e, note: abc, langs: [ts], pattern: x, strength: weak, extra: 1 }
          - { id: call-e, note: abc, langs: [ts], pattern: x, strength: weak }
        """)
        #expect(message.hasPrefix("signals.yaml does not pass: "))
        #expect(!message.contains("call-b"))
        for part in ["Bad-Id: id must look like", "call-a: langs may only hold",
                     "call-c: flags: only i, m, s, u", "call-d: strength must be", "call-e: unknown key extra", "call-e: duplicate id call-e"] {
            #expect(message.contains(part), "\(part) in \(message)")
        }
        message = try load("signals: []\n")
        #expect(message.contains("non-empty list"))
        message = try load("signals:\n  - { id: call-a, note: abc, langs: [ts], pattern: '(', strength: weak }\n")
        #expect(message == "signals.yaml does not pass: no signal pattern compiles")
        try project.write("signals.yaml", """
        signals:
          - { id: call-a, note: abc, langs: [ts], pattern: x, strength: weak }
          - { id: call-b, note: abc, langs: [ts], pattern: '(?<=\\k<h>)(?<h>a)', strength: weak }
        """)
        let partial = try CodeRules.load(directory: project.url).get()
        #expect(partial.signals.map(\.id) == ["call-a"])
        #expect(partial.leftOut == ["call-b"])
        try project.write("signals.yaml", "signals:\n  - { id: call-a, note: abc, langs: [ts], pattern: x, strength: weak }\n")
        try project.write("capabilities.yaml", "capabilities:\n  teleport: { npm: [x] }\n  camera: { plistKeys: [CameraKey] }\n")
        guard case .failure(let error) = CodeRules.load(directory: project.url) else {
            Issue.record("expected a failure")
            return
        }
        #expect(error.message.contains("capabilities.teleport: unknown capability"))
        #expect(error.message.contains("CameraKey is not an NS…UsageDescription key"))
        guard case .failure(let missing) = CodeRules.load(directory: project.url.appendingPathComponent("none")) else { return }
        #expect(missing.message == "signals.yaml was not found")
    }

    // MARK: Source text and redaction

    @Test("comments become spaces, strings and line numbers stay")
    func comments() {
        let source = "let a = \"// not a comment\" // gone\n/* two\nlines */ let b = 'x'\n"
        let stripped = SourceText.stripComments(source, language: .ts)
        #expect(stripped.utf16.count == source.utf16.count)
        #expect(stripped.contains("\"// not a comment\""))
        #expect(!stripped.contains("gone"))
        #expect(stripped.components(separatedBy: "\n").count == 4)
        #expect(SourceText.stripComments("a <!-- b --> c", language: .plist) == "a            c")
        #expect(SourceText.stripComments("r'\\d' // x", language: .dart) == "r'\\d'     ")
    }

    @Test("JavaScript patterns read by ICU: [^], a bracket inside a class, \\u{…}")
    func patterns() throws {
        #expect(SourceText.icuPattern("a[^]{0,3}b") == "a[\\s\\S]{0,3}b")
        #expect(SourceText.icuPattern("[[(]x") == "[\\[(]x")
        #expect(SourceText.icuPattern("\\u{1F600}") == "\\x{1F600}")
        let regex = try SourceText.compile("[[(]x", flags: "i")
        #expect(SourceText.matches(regex, "(X"))
        #expect(SourceText.globRegex("**/constants/*.ts").map { SourceText.matches($0, "src/constants/index.ts") } == true)
        #expect(SourceText.globRegex("**/constants/*.ts").map { SourceText.matches($0, "constants/a/b.ts") } == false)
    }

    @Test("credentials in quotes are hidden; UI text and ordinary names are not")
    func redaction() {
        #expect(Redact.redact("Authorization: 'Bearer sk-proj-AbCdEfGhIjKlMnOpQrStUvWx0123456789'") == "Authorization: 'Bearer [credential]'")
        #expect(Redact.redact(#"const password = "hunter22""#) == #"const password = "[credential]""#)
        #expect(Redact.redact(#"passwordHint = "use your pet's name""#) == #"passwordHint = "use your pet's name""#)
        #expect(Redact.redact(#"label: "Forgot password?""#) == #"label: "Forgot password?""#)
        #expect(Redact.redact("apiKey: 'appl_aBcDeFgHiJkLmNoPqRsT12'") == "apiKey: '[credential]'")
        #expect(Redact.redact("logEvent('goog_ads_banner_2_shown')") == "logEvent('goog_ads_banner_2_shown')")
        #expect(Redact.quote(String(repeating: "a", count: 200)).count == 160)
    }

    @Test("signals: one hit per line, comments ignored, a multiline match reported at its first line")
    func signals() throws {
        let rules = try Self.rules()
        let inventory = Self.inventory("rn-bare")
        let (hits, timedOut) = Signals.find(inventory, signals: rules.signals, deadline: Date().addingTimeInterval(60))
        #expect(!timedOut)
        #expect(hits["call-social-login"]?.map(\.location) == ["src/screens/HomeScreen.tsx:7"])
        #expect(hits["rm-build-compare"]?.map(\.location) == ["src/review/useReviewMode.ts:5"])
        let ai = try #require(hits["call-ai-host"]?.first)
        #expect(ai.quote.contains("Bearer [credential]"))
        #expect(hits["call-eval"] == nil)
    }
}
