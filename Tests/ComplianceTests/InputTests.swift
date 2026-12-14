import Foundation
import Testing
@testable import Compliance

@Suite("Glob matching")
struct GlobTests {
    @Test("fnmatch semantics: * and ? cross slashes, brackets, escapes")
    func matching() {
        #expect(globMatch("*.swift", "App.swift"))
        #expect(!globMatch("*.swift", "App.swift.orig"))
        #expect(globMatch("*/build/*", "./ios/build/x.o"))
        #expect(!globMatch("*/build/*", "./ios/xbuild/x.o"))
        #expect(globMatch("*apple*", "./store/apple/en-US"))
        #expect(globMatch("*[Ss]ubscription*View.swift", "MySubscriptionView.swift"))
        #expect(globMatch("*[Ss]ubscription*View.swift", "subscriptionPlanView.swift"))
        #expect(!globMatch("[!a]*", "abc"))
        #expect(globMatch("a?c", "a/c"))
        #expect(globMatch("[[:digit:]]x", "7x"))
        #expect(globMatch("\\*", "*"))
        #expect(!globMatch("\\*", "a"))
        #expect(globMatch("[ab", "[ab"))
        #expect(globMatch("*.xcodeproj/*", "./ios/App.xcodeproj/project.pbxproj"))
    }
}

@Suite("File index")
struct FileIndexTests {
    @Test("find prints paths like find(1) and skips build folders plus user globs")
    func findView() throws {
        let project = try TemporaryProject()
        try project.write("ios/App/App.swift")
        try project.write("ios/App/build/Generated.swift")
        try project.write("Pods/Lib/Lib.swift")
        try project.write("Legacy/Old.swift")
        let files = project.index(excluding: ["Legacy"])
        #expect(files.find(from: ".", name: "*.swift") == ["./ios/App/App.swift"])
        #expect(files.find(from: ".", pruned: false, name: "*.swift").count == 4)
        #expect(files.find(from: "ios/App", name: "*.swift") == ["ios/App/App.swift"])
        #expect(files.find(from: ".", type: .directory, name: "App") == ["./ios/App"])
    }

    @Test("grep view skips excluded directory names anywhere and symlinks")
    func grepView() throws {
        let project = try TemporaryProject()
        try project.write("ios/App/App.swift")
        try project.write("ios/App/Info.plist")
        try project.write("vendor/x/Lib.swift")
        try project.write("a/Legacy/Old.swift")
        try FileManager.default.createSymbolicLink(
            atPath: project.url.appendingPathComponent("ios/App/Link.swift").path,
            withDestinationPath: project.url.appendingPathComponent("ios/App/App.swift").path
        )
        let files = project.index(excluding: ["b/Legacy"])
        #expect(files.grepFiles(from: ["."], includes: ["*.swift"]) == ["./ios/App/App.swift"])
        #expect(files.grepFiles(from: ["ios/App"]) == ["ios/App/App.swift", "ios/App/Info.plist"])
    }

    @Test("max depth counts from the start directory")
    func maxDepth() throws {
        let project = try TemporaryProject()
        try project.write("App/a/b/c/Deep.swift")
        try project.write("App/a/b/c/d/Deeper.swift")
        let files = project.index()
        #expect(files.find(from: "./App", maxDepth: 4, name: "*.swift") == ["./App/a/b/c/Deep.swift"])
    }

    @Test("text is read once and split into lines")
    func reading() throws {
        let project = try TemporaryProject()
        try project.write("a.txt", "one\ntwo\n")
        let files = project.index()
        #expect(files.lines("./a.txt") == ["one", "two"])
        #expect(files.isFile("a.txt"))
        #expect(!files.isFile("missing.txt"))
        #expect(files.relativePath("./a.txt") == "a.txt")
        #expect(files.relativePath(project.url.standardizedFileURL.path + "/a.txt") == "a.txt")
    }
}

@Suite("Project model")
struct ProjectModelTests {
    @Test("only application targets are listed; quoted names are unquoted")
    func appTargets() {
        let text = PBXFixture.target("AAA", name: "MyApp")
            + PBXFixture.target("CCC", name: "MyAppTests", productType: "com.apple.product-type.bundle.unit-test")
            + PBXFixture.target("DDD", name: "MyWidget", productType: "com.apple.product-type.app-extension")
            + PBXFixture.target("EEE", name: "My Cool App")
        #expect(ProjectModel.appTargets(in: text) == ["MyApp", "My Cool App"])
    }

    @Test("INFOPLIST_FILE values are unquoted, deduplicated and sorted")
    func infoPlistFiles() {
        let text = """
                        INFOPLIST_FILE = MyWidget/Info.plist;
                        INFOPLIST_FILE = "MyApp/Info.plist";
                        INFOPLIST_FILE = MyWidget/Info.plist;
        """
        #expect(ProjectModel.infoPlistFiles(in: text) == ["MyApp/Info.plist", "MyWidget/Info.plist"])
    }

    @Test("a GENERATE_INFOPLIST_FILE app resolves to its directory, not the extension's plist")
    func generatedPlist() throws {
        let project = try TemporaryProject()
        try project.write("App.xcodeproj/project.pbxproj",
                          PBXFixture.target("AAA", name: "MyApp")
                              + PBXFixture.target("DDD", name: "MyWidget", productType: "com.apple.product-type.app-extension")
                              + "INFOPLIST_FILE = MyWidget/Info.plist;\n")
        try project.write("MyApp/App.swift")
        try project.write("MyApp/ContentView.swift")
        try project.write("MyWidget/Widget.swift")
        try project.write("MyWidget/Info.plist")
        #expect(ProjectModel.resolve(files: project.index()) == ProjectModel.Resolution(sourceDirectory: "MyApp", infoPlist: ""))
    }

    @Test("a nested project yields root-relative paths")
    func nestedProject() throws {
        let project = try TemporaryProject()
        try project.write("ios/App.xcodeproj/project.pbxproj", PBXFixture.target("AAA", name: "MyApp") + "INFOPLIST_FILE = MyApp/Info.plist;\n")
        try project.write("ios/MyApp/App.swift")
        try project.write("ios/MyApp/Info.plist")
        #expect(ProjectModel.resolve(files: project.index()) == ProjectModel.Resolution(sourceDirectory: "ios/MyApp", infoPlist: "ios/MyApp/Info.plist"))
    }

    @Test("the app with more Swift files wins; a tie keeps the first target")
    func multipleApps() throws {
        let project = try TemporaryProject()
        try project.write("App.xcodeproj/project.pbxproj",
                          PBXFixture.target("AAA", name: "AppOne") + PBXFixture.target("BBB", name: "AppTwo")
                              + "INFOPLIST_FILE = AppOne/Info.plist;\nINFOPLIST_FILE = AppTwo/Info.plist;\n")
        try project.write("AppOne/App.swift")
        try project.write("AppTwo/App.swift")
        #expect(ProjectModel.resolve(files: project.index())?.sourceDirectory == "AppOne")
        try project.write("AppTwo/More.swift")
        #expect(ProjectModel.resolve(files: project.index())?.sourceDirectory == "AppTwo")
    }

    @Test("a target's own plist is found through the build configuration graph")
    func configurationGraph() {
        let text = PBXFixture.target("AAA", name: "Client", configurationList: "BCLIST1") + """
                BCLIST1 /* Build configuration list for PBXNativeTarget "Client" */ = {
                    isa = XCConfigurationList;
                    buildConfigurations = (
                        CFG1 /* Debug */,
                        CFG2 /* Release */,
                    );
                };
                CFG1 /* Debug */ = {
                    isa = XCBuildConfiguration;
                    buildSettings = {
                        INFOPLIST_FILE = "iOS/Supporting Files/Info.plist";
                    };
                    name = Debug;
                };
        """
        #expect(ProjectModel.targetInfoPlist(in: text, target: "Client") == "iOS/Supporting Files/Info.plist")
    }

    @Test("an unexpanded build variable is never used as a path")
    func buildVariable() throws {
        let project = try TemporaryProject()
        let text = PBXFixture.target("AAA", name: "Foo", configurationList: "BCLIST1") + """
                BCLIST1 /* list */ = {
                    buildConfigurations = (
                        CFG1 /* Debug */,
                    );
                };
                CFG1 /* Debug */ = {
                    buildSettings = {
                        INFOPLIST_FILE = "$(SRCROOT)/Foo/Info.plist";
                    };
                };
        """
        try project.write("ios/Foo.xcodeproj/project.pbxproj", text)
        #expect(ProjectModel.targetInfoPlist(in: text, target: "Foo") == "$(SRCROOT)/Foo/Info.plist")
        #expect(ProjectModel.resolve(files: project.index()) == nil)
    }

    @Test("vendored projects lose to a primary app; Demo/ is not vendored")
    func samplePaths() throws {
        let project = try TemporaryProject()
        try project.write("Demo/App.xcodeproj/project.pbxproj", PBXFixture.target("AAA", name: "DemoApp"))
        try project.write("Demo/DemoApp/One.swift")
        try project.write("Demo/DemoApp/Two.swift")
        try project.write("ThirdParty/Lib/Lib.xcodeproj/project.pbxproj", PBXFixture.target("BBB", name: "LibApp"))
        try project.write("ThirdParty/Lib/LibApp/A.swift")
        try project.write("ThirdParty/Lib/LibApp/B.swift")
        try project.write("ThirdParty/Lib/LibApp/C.swift")
        #expect(ProjectModel.resolve(files: project.index())?.sourceDirectory == "Demo/DemoApp")
    }

    @Test("projects under pruned directories are ignored, look-alikes are not")
    func prunedProjects() throws {
        let project = try TemporaryProject()
        try project.write("Pods/P.xcodeproj/project.pbxproj", PBXFixture.target("AAA", name: "PodApp"))
        try project.write("Pods/PodApp/A.swift")
        try project.write("xbuild/X.xcodeproj/project.pbxproj", PBXFixture.target("BBB", name: "MyApp"))
        try project.write("xbuild/MyApp/A.swift")
        #expect(ProjectModel.resolve(files: project.index())?.sourceDirectory == "xbuild/MyApp")
    }

    @Test("dirname follows POSIX")
    func dirname() {
        #expect(ProjectModel.parentDirectory("a/b/c") == "a/b")
        #expect(ProjectModel.parentDirectory("a") == ".")
        #expect(ProjectModel.parentDirectory("/a") == "/")
        #expect(ProjectModel.parentDirectory("./Info.plist") == ".")
    }
}

@Suite("Layout and config")
struct LayoutTests {
    @Test("detects an Xcode project and an in-repo store assets folder with ./-prefixed find paths")
    func autoDetect() throws {
        let project = try TemporaryProject()
        try project.write("ios/App.xcodeproj/project.pbxproj", PBXFixture.target("AAA", name: "MyApp") + "INFOPLIST_FILE = MyApp/Info.plist;\n")
        try project.write("ios/MyApp/App.swift", "@main struct App {}")
        try project.write("ios/MyApp/Info.plist")
        try project.write("ios/MyApp/PrivacyInfo.xcprivacy")
        try project.write("ios/MyApp/Localizable.xcstrings", "{}")
        try project.write("ios/MyApp/Paywall/PaywallView.swift")
        try project.write("ios/MyApp/Paywall/PaywallViewModel.swift")
        try project.write("store/apple/en-US/metadata/name.txt", "App")
        try project.write("store/apple/de-DE/metadata/name.txt", "App")
        try project.write("store/apple/metadata/review_notes.txt")
        try project.directory("store/apple/en-US/iphone-67")
        try project.directory("ios/MyApp/apple/Assets")
        let files = project.index()
        let layout = Layout.detect(files: files, config: PrecheckConfig())
        #expect(layout.iosSourceDirectory == "ios/MyApp")
        #expect(layout.infoPlist == "ios/MyApp/Info.plist")
        #expect(layout.storeAssetsDirectory == "./store/apple")
        #expect(layout.localeMetadataDirectory("en-US") == "./store/apple/en-US/metadata")
        #expect(layout.xcstrings == "./ios/MyApp/Localizable.xcstrings")
        #expect(layout.privacyManifest == "./ios/MyApp/PrivacyInfo.xcprivacy")
        #expect(layout.locales == ["de-DE", "en-US"])
        #expect(layout.subscriptionView == "ios/MyApp/Paywall/PaywallView.swift")
        #expect(layout.paywallFiles.allSatisfy { !$0.contains("ViewModel") })
        #expect(layout.summary == "layout — ios='ios/MyApp' store='./store/apple' xcstrings='./ios/MyApp/Localizable.xcstrings' locales=2")
    }

    @Test("config values override detection; auto means detect")
    func configOverrides() throws {
        let project = try TemporaryProject()
        try project.write(".compliance.json", """
        { "iosSourceDir": "custom/src", "storeAssetsDir": "custom/apple", "xcstringsPath": "auto",
          "locales": ["en-US", "de-DE"], "disclosureKeys": { "subscription": "my_sub_key" },
          "optionalChecks": { "familyControls": true } }
        """)
        try project.write("custom/src/App.swift")
        let loaded = PrecheckConfig.load(from: project.url.appendingPathComponent(".compliance.json"))
        #expect(loaded.notice == nil)
        let layout = Layout.detect(files: project.index(), config: loaded.config)
        #expect(layout.iosSourceDirectory == "custom/src")
        #expect(layout.infoPlist == "custom/src/Info.plist")
        #expect(layout.storeAssetsDirectory == "custom/apple")
        #expect(layout.xcstrings == "")
        #expect(layout.locales == ["en-US", "de-DE"])
        #expect(layout.localesFromConfig)
        #expect(layout.subscriptionDisclosureKey == "my_sub_key")
        #expect(layout.trialDisclosureKey == "subscription_trial_disclosure")
        #expect(layout.checkFamilyControls)
    }

    @Test("store assets: --store-assets, then config, then STORE_ASSETS_PATH, then the repository, then the home default")
    func storeAssetsPrecedence() throws {
        let project = try TemporaryProject()
        try project.write("store/apple/en-US/metadata/name.txt", "App")
        let outside = try TemporaryProject()
        try outside.write("apple/fr-FR/metadata/name.txt", "App")
        let outsideApple = outside.url.appendingPathComponent("apple")
        let files = project.index()
        let config = PrecheckConfig.load(from: try project.write("c.json", #"{ "storeAssetsDir": "custom/apple" }"#)).config

        var layout = Layout.detect(files: files, config: config, storeAssets: StoreAssetsLocation(explicit: outsideApple))
        #expect(layout.storeAssetsDirectory == outsideApple.standardizedFileURL.path)
        #expect(layout.locales == ["fr-FR"])
        layout = Layout.detect(files: files, config: config, storeAssets: StoreAssetsLocation(environment: outsideApple))
        #expect(layout.storeAssetsDirectory == "custom/apple")
        layout = Layout.detect(files: files, config: PrecheckConfig(), storeAssets: StoreAssetsLocation(environment: outsideApple))
        #expect(layout.storeAssetsDirectory == outsideApple.standardizedFileURL.path)
        layout = Layout.detect(files: files, config: PrecheckConfig(), storeAssets: StoreAssetsLocation(fallback: outsideApple))
        #expect(layout.storeAssetsDirectory == "./store/apple")

        let empty = try TemporaryProject()
        layout = Layout.detect(files: empty.index(), config: PrecheckConfig(), storeAssets: StoreAssetsLocation(fallback: outsideApple))
        #expect(layout.storeAssetsDirectory == outsideApple.standardizedFileURL.path)
        layout = Layout.detect(files: empty.index(), config: PrecheckConfig(), storeAssets: StoreAssetsLocation(fallback: empty.url.appendingPathComponent("missing")))
        #expect(layout.storeAssetsDirectory == "")
    }

    @Test("a store assets folder with screenshots but no metadata is found")
    func screenshotsOnlyStoreAssets() throws {
        let project = try TemporaryProject()
        try project.write("apple/en-US/iphone-67/01.png")
        let layout = Layout.detect(files: project.index(), config: PrecheckConfig())
        #expect(layout.storeAssetsDirectory == "./apple")
        #expect(layout.locales == ["en-US"])
    }

    @Test("paths under the home folder print with ~/ and resolve back")
    func homePaths() throws {
        let project = try TemporaryProject()
        let files = project.index()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let printed = files.printedPath(for: home.appendingPathComponent(".appitool/assets/com.example.app/apple"))
        #expect(printed == "~/.appitool/assets/com.example.app/apple")
        #expect(files.url(for: printed).standardizedFileURL.path == home.appendingPathComponent(".appitool/assets/com.example.app/apple").standardizedFileURL.path)
        #expect(files.printedPath(for: project.url.appendingPathComponent("store/apple")) == "./store/apple")
    }

    @Test("without a project file, the heuristic prefers app directories over extensions")
    func heuristic() throws {
        let project = try TemporaryProject()
        try project.write("App/AppDelegate.swift", "class AppDelegate {}")
        try project.write("App/View.swift")
        try project.write("ShareExtension/Info.plist")
        try project.write("ShareExtension/A.swift")
        try project.write("ShareExtension/B.swift")
        try project.write("ShareExtension/C.swift")
        let layout = Layout.detect(files: project.index(), config: PrecheckConfig())
        #expect(layout.iosSourceDirectory == "./App")
        #expect(layout.infoPlist == "./App/Info.plist")
    }

    @Test("an invalid config is reported and ignored")
    func invalidConfig() throws {
        let project = try TemporaryProject()
        let url = try project.write(".compliance.json", "{ not json")
        let loaded = PrecheckConfig.load(from: url)
        #expect(loaded.notice != nil)
        #expect(loaded.config.string("iosSourceDir") == nil)
    }

    @Test("locale folder names are xx or xx-YY")
    func localeNames() {
        #expect(Layout.isLocaleName("en"))
        #expect(Layout.isLocaleName("en-US"))
        #expect(Layout.isLocaleName("zh-Hans"))
        #expect(!Layout.isLocaleName("metadata"))
        #expect(!Layout.isLocaleName("iphone-67"))
        #expect(!Layout.isLocaleName("EN-us"))
        #expect(!Layout.isLocaleName("en-"))
    }
}

@Suite("Framework detection")
struct FrameworkDetectTests {
    @Test("native by default")
    func native() throws {
        let project = try TemporaryProject()
        try project.write("App/App.swift")
        #expect(FrameworkDetection.detect(files: project.index()).framework == .native)
    }

    @Test("React Native only when react-native is a declared dependency")
    func reactNative() throws {
        let project = try TemporaryProject()
        try project.write("package.json", #"{ "description": "not react-native" }"#)
        #expect(FrameworkDetection.detect(files: project.index()).framework == .native)
        try project.write("package.json", #"{ "devDependencies": { "react-native": "0.80.0" } }"#)
        #expect(FrameworkDetection.detect(files: project.index()).framework == .reactNative)
    }

    @Test("Flutter needs pubspec.yaml with ios/Runner.xcodeproj or the Flutter SDK")
    func flutter() throws {
        let project = try TemporaryProject()
        try project.write("pubspec.yaml", "name: app")
        #expect(FrameworkDetection.detect(files: project.index()).framework == .native)
        try project.directory("ios/Runner.xcodeproj")
        #expect(FrameworkDetection.detect(files: project.index()) == .init(framework: .flutter, signals: ["pubspec.yaml", "ios/Runner.xcodeproj"]))
    }

    @Test("Expo, an npm workspace app and a Flutter app in app/ or without Runner.xcodeproj")
    func crossPlatformLayouts() throws {
        let expo = try TemporaryProject()
        try expo.write("package.json", #"{ "dependencies": { "expo": "54.0.0" } }"#)
        #expect(FrameworkDetection.detect(files: expo.index()) == .init(framework: .reactNative, signals: ["package.json (expo dependency)"]))
        let monorepo = try TemporaryProject()
        try monorepo.write("package.json", #"{ "workspaces": ["apps/*", "!apps/ignored"] }"#)
        try monorepo.write("apps/web/package.json", #"{ "dependencies": { "next": "15.0.0" } }"#)
        try monorepo.write("apps/mobile/package.json", #"{ "dependencies": { "react-native": "0.80.0" } }"#)
        #expect(FrameworkDetection.detect(files: monorepo.index()).signals == ["apps/mobile/package.json (react-native dependency)"])
        let flutter = try TemporaryProject()
        try flutter.write("app/pubspec.yaml", "name: app\ndependencies:\n  flutter:\n    sdk: flutter\n")
        #expect(FrameworkDetection.detect(files: flutter.index()) == .init(framework: .flutter, signals: ["app/pubspec.yaml (flutter sdk)"]))
    }

    @Test("Kotlin Multiplatform needs iosApp/ and Gradle or Kotlin sources outside build/")
    func kotlinMultiplatform() throws {
        let project = try TemporaryProject()
        try project.directory("iosApp")
        try project.write("shared/build/generated/X.kt")
        #expect(FrameworkDetection.detect(files: project.index()).framework == .native)
        try project.write("shared/src/Main.kt")
        #expect(FrameworkDetection.detect(files: project.index()) == .init(framework: .kotlinMultiplatform, signals: ["iosApp/", "*.kt sources"]))
        try project.write("build.gradle.kts")
        #expect(FrameworkDetection.detect(files: project.index()).signals == ["iosApp/", "build.gradle.kts"])
    }
}
