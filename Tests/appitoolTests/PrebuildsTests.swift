import Foundation
import Testing
@testable import appitool

/// A made-up React Native project in a temporary folder.
final class SampleProject {
    static let libraries = ["firebase", "gestures", "reanimated", "screens", "worklets", "zip"]
    static let pods = [
        "firebase": "RNFB", "gestures": "RNGestures", "reanimated": "RNReanimated", "screens": "RNScreens",
        "worklets": "RNWorklets", "zip": "RNZip",
    ]
    static let prebuilt = "gestures reanimated screens worklets zip"

    let root: URL
    var xcode = "27.2"
    var java = "17"
    var librariesInConfig = SampleProject.libraries

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PrebuildsTests-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try write("package.json", #"{"name":"app","version":"1.0.0","dependencies":{"screens":"1.0.0"}}"#)
        try write("ios/Podfile", "platform :ios, 17.6")
        try writePods()
        try writeXcodeProject()
        try write("android/settings.gradle", "include ':app'")
        try write("android/build.gradle", "ndk")
        try write("android/gradle.properties", "newArchEnabled=true\nVERSION_CODE=1\n")
        try write("android/app/build.gradle", "apply plugin: 'com.android.application'\nversionCode 1")
        try write("rnrepo.config.json", #"{"denyList":{"android":["firebase"],"ios":["firebase"]}}"#)
        try package("react-native", version: "0.88.1")
        for name in Self.libraries {
            try write("node_modules/\(name)/\(Self.pods[name]!).podspec", "s.name = '\(name)'")
            try write("node_modules/\(name)/ios/code.m", "// \(name)")
        }
        try package("worklets")
        try package("reanimated", needs: ["worklets", "react-native"], as: "peerDependencies")
        try package("gestures")
        try package("screens", needs: ["warn-once", "binaries"])
        try package("zip")
        try package("firebase")
        // Only its build file names the other one. What comments and links name doesn't count.
        try write("node_modules/gestures/android/build.gradle", """
        // like screens
        url "https://github.com/x/zip"
        find { it.name == "worklets" }
        """)
        try package("binaries")
        try write("node_modules/binaries/libs/skia.a", "")
        try package("warn-once")
        try write("node_modules/warn-once/index.js", "")
        try package("react", version: "19.0.0")
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ path: String, _ text: String) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func package(_ name: String, version: String = "1.0.0", needs: [String] = [], as key: String = "dependencies") throws {
        let list = needs.map { "\"\($0)\":\"*\"" }.joined(separator: ",")
        try write("node_modules/\(name)/package.json", #"{"name":"\#(name)","version":"\#(version)","\#(key)":{\#(list)}}"#)
    }

    func writePods(archive: String = "2.5.5") throws {
        try write("ios/Podfile.lock", """
        PODS:
          - RNReanimated (1.0.0):
            - RNReanimated/common (= 1.0.0)
            - RNWorklets
          - RNReanimated/common (1.0.0):
            - RNWorklets
          - "RNZip (1.0.0)":
            - SSZipArchive (~> 2.5.5)
          - SSZipArchive (\(archive))

        DEPENDENCIES:
          - RNZip (from `../node_modules/zip`)

        SPEC REPOS:
          trunk:
            - SSZipArchive

        SPEC CHECKSUMS:
          RNZip: aaa
          SSZipArchive: b\(archive)

        COCOAPODS: 1.17.0
        """)
    }

    func writeXcodeProject(version: String = "1.0", team: String = "A", minimum: String = "17.6", file: String = "a.swift",
                           debugMinimum: String = "17.6", flags: String = #"OTHER_LDFLAGS = "$(inherited)  -lc++ ";"#) throws {
        try write("ios/App.xcodeproj/project.pbxproj", """
        // !$*UTF8*$!
        {
        archiveVersion = 1;
        classes = {};
        objectVersion = 56;
        objects = {
        000000000000000000000001 = {isa = PBXProject; buildConfigurationList = 000000000000000000000002; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en); mainGroup = 000000000000000000000003; projectDirPath = ""; projectRoot = ""; targets = ();};
        000000000000000000000002 = {isa = XCConfigurationList; buildConfigurations = (000000000000000000000005, 000000000000000000000006); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;};
        000000000000000000000003 = {isa = PBXGroup; children = (000000000000000000000004); sourceTree = "<group>";};
        000000000000000000000004 = {isa = PBXFileReference; path = "\(file)"; sourceTree = "<group>";};
        000000000000000000000005 = {isa = XCBuildConfiguration; buildSettings = {MARKETING_VERSION = "\(version)"; CURRENT_PROJECT_VERSION = "\(version)"; PRODUCT_BUNDLE_IDENTIFIER = "com.example.\(team)"; DEVELOPMENT_TEAM = "\(team)"; "CODE_SIGN_IDENTITY[sdk=iphoneos*]" = "\(team)"; IPHONEOS_DEPLOYMENT_TARGET = "\(minimum)"; \(flags)}; name = Release;};
        000000000000000000000006 = {isa = XCBuildConfiguration; buildSettings = {IPHONEOS_DEPLOYMENT_TARGET = "\(debugMinimum)";}; name = Debug;};
        };
        rootObject = 000000000000000000000001;
        }
        """)
    }

    func units(
        _ platform: PrebuildPlatform, configuration: String = "Release", flavor: String? = nil, exclude: Set<String> = []
    ) async throws -> [PrebuildUnit] {
        var project = try #require(ReactNativePrebuilds(root: root))
        project.userHome = root.appendingPathComponent("home")
        let toolchain = PrebuildToolchain(inputs: [
            platform == .ios ? .init(label: "Xcode", digest: xcode) : .init(label: "Java", digest: java),
        ])
        let found = librariesInConfig.map {
            ReactNativePrebuilds.Library(
                name: $0, folder: root.appendingPathComponent("node_modules/\($0)"), pod: Self.pods[$0], isAndroid: true
            )
        }
        return try await project.units(
            platform, libraries: found, toolchain: toolchain, variant: PrebuildVariant(configuration: configuration, flavor: flavor),
            exclude: exclude
        )
    }

    func files(_ platform: PrebuildPlatform) async throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try await units(platform).filter { $0.skipReason == nil }.map { ($0.name, $0.fileName) })
    }

    /// Libraries with a new file after the change, for Android and iOS.
    func changes(_ change: () throws -> Void) async throws -> [String] {
        let before = [try await files(.android), try await files(.ios)]
        try change()
        let after = [try await files(.android), try await files(.ios)]
        return zip(before, after).map { old, new in
            new.keys.filter { new[$0] != old[$0] }.sorted().joined(separator: " ")
        }
    }
}

@Suite("Prebuilds: fingerprints")
struct PrebuildFingerprintTests {
    private let all = SampleProject.prebuilt

    @Test("File names hold ID, version, and a stable fingerprint")
    func fileNames() async throws {
        let project = try SampleProject()
        let files = try await project.files(.ios)
        #expect(files.keys.sorted().joined(separator: " ") == all)
        #expect(try #require(files["screens"]).wholeMatch(of: /screens-1\.0\.0-[0-9a-f]{16}/) != nil)
        #expect(PrebuildFingerprint.id(ofPackage: "@scope/name") == "scope_name")
        // Another folder gives the same.
        #expect(try await SampleProject().files(.ios) == files)
    }

    @Test("Nothing compiled changes: no new files")
    func unrelatedChanges() async throws {
        let project = try SampleProject()
        let none = ["", ""]
        #expect(try await project.changes {} == none)
        #expect(try await project.changes { try project.package("react", version: "19.1.0") } == none)
        #expect(try await project.changes { try project.package("warn-once", version: "1.1.0") } == none)
        #expect(try await project.changes { try project.package("firebase", version: "1.1.0") } == none)
        #expect(try await project.changes { try project.write("src/App.tsx", "new") } == none)
        #expect(try await project.changes { try project.write("android/app/build.gradle", "apply plugin: 'com.android.application'\nversionCode 2") } == none)
        #expect(try await project.changes { try project.write("android/gradle.properties", "newArchEnabled=true\nVERSION_CODE=2\n") } == none)
        #expect(try await project.changes { try project.write("android/local.properties", "sdk.dir=/x") } == none)
        #expect(try await project.changes { try project.writeXcodeProject(version: "2.0", team: "B", file: "b.swift") } == none)
        // As `pod install` writes them.
        let same = #"OTHER_LDFLAGS = ("$(inherited)", "-lc++", " "); OTHER_CFLAGS = "$(inherited)"; OTHER_SWIFT_FLAGS = ("$(inherited)", " ");"#
        #expect(try await project.changes { try project.writeXcodeProject(flags: same) } == none)
        #expect(try await project.changes {
            try project.write("package.json", #"{"name":"b","version":"2.0.0","dependencies":{"screens":"^1.0.0"},"scripts":{"a":"b"}}"#)
        } == none)
    }

    @Test("Files written by builds and package managers don't count")
    func afterBuild() async throws {
        let project = try SampleProject()
        try project.write("node_modules/screens/android/src/main/AndroidManifest.xml", #"<manifest package="a.b" xmlns:android="x">"#)
        #expect(try await project.changes {
            for path in ["android/build/a.h", "android/buildOutput_a15d4dee7fc4eda61b91308cbb6a2e72/a.h", "android/.cxx/b.h", ".rnrepo-cache/c.h", "RNScreens.bundle/Info.plist", ".bun-tag-1", ".DS_Store"] {
                try project.write("node_modules/screens/\(path)", "x")
            }
            try project.write("node_modules/screens/android/src/main/AndroidManifest.xml", #"<manifest  xmlns:android="x">"#)
            try project.write("android/build/generated/x.gradle", "x")
        } == ["", ""])
    }

    @Test("A changed library is compiled again, with those compiled with it")
    func libraryChanges() async throws {
        let project = try SampleProject()
        #expect(try await project.changes { try project.package("screens", version: "1.1.0", needs: ["warn-once", "binaries"]) } == ["screens", "screens"])
        // As a patch does.
        #expect(try await project.changes { try project.write("node_modules/screens/ios/code.m", "patched") } == ["screens", "screens"])
        #expect(try await project.changes { try project.package("binaries", version: "2.0.0") } == ["screens", "screens"])
        let users = "gestures reanimated worklets"
        #expect(try await project.changes { try project.package("worklets", version: "1.1.0") } == [users, users])
        #expect(try await project.changes { try project.writePods(archive: "2.5.6") } == ["", "zip"])
    }

    @Test("Toolchains and project settings count for their platform only")
    func sharedChanges() async throws {
        let project = try SampleProject()
        #expect(try await project.changes { project.xcode = "27.3" } == ["", all])
        #expect(try await project.changes { project.java = "21" } == [all, ""])
        #expect(try await project.changes { try project.write("ios/Podfile", "platform :ios, 18.0") } == ["", all])
        #expect(try await project.changes { try project.writeXcodeProject(minimum: "18.0") } == ["", all])
        #expect(try await project.changes { try project.writeXcodeProject(minimum: "18.0", flags: "OTHER_LDFLAGS = -lz;") } == ["", all])
        #expect(try await project.changes { try project.write("android/build.gradle", "ndk 2") } == [all, ""])
        #expect(try await project.changes { try project.write("android/gradle.properties", "newArchEnabled=false") } == [all, ""])
        #expect(try await project.changes { try project.package("react-native", version: "0.88.2") } == [all, all])
        #expect(try await project.changes { try project.write("patches/react-native+0.88.2.patch", "a") } == [all, all])
        #expect(try await project.changes { try project.write("patches/@react-native%2Fcodegen@0.88.2.patch", "a") } == [all, all])
        #expect(try await project.changes { try project.write("patches/react-native-other+1.0.0.patch", "a") } == ["", ""])
        #expect(try await project.changes {
            try project.write("package.json", #"{"name":"app","reanimated":{"staticFeatureFlags":{"A":true}}}"#)
        } == [all, all])
    }

    @Test("Libraries that need each other end, in any order")
    func circles() async throws {
        let project = try SampleProject()
        try project.package("worklets", needs: ["reanimated"])
        let files = try await project.files(.ios)
        project.librariesInConfig.reverse()
        #expect(try await project.files(.ios) == files)
        #expect(try await project.changes { try project.package("reanimated", version: "2.0.0", needs: ["worklets"]) }
            == ["gestures reanimated worklets", "gestures reanimated worklets"])
    }

    @Test("A package's own copy of another one counts, not the shared one")
    func nestedCopies() async throws {
        let project = try SampleProject()
        try project.write("node_modules/screens/node_modules/binaries/package.json", #"{"name":"binaries","version":"3.0.0"}"#)
        try project.write("node_modules/screens/node_modules/binaries/a.a", "")
        #expect(try await project.changes { try project.package("binaries", version: "2.0.0") } == ["", ""])
        #expect(try await project.changes {
            try project.write("node_modules/screens/node_modules/binaries/package.json", #"{"name":"binaries","version":"3.1.0"}"#)
        } == ["screens", "screens"])
    }

    @Test("pnpm's linked packages give the same fingerprints")
    func linkedPackages() async throws {
        let project = try SampleProject()
        let files = try await project.files(.ios)
        let modules = project.root.appendingPathComponent("node_modules")
        for name in ["screens", "binaries"] {
            let store = modules.appendingPathComponent(".pnpm/\(name)@1.0.0/node_modules")
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: modules.appendingPathComponent(name), to: store.appendingPathComponent(name))
        }
        for (link, target) in [
            ("screens", ".pnpm/screens@1.0.0/node_modules/screens"),
            (".pnpm/screens@1.0.0/node_modules/binaries", "../../binaries@1.0.0/node_modules/binaries"),
        ] {
            try FileManager.default.createSymbolicLink(atPath: modules.appendingPathComponent(link).path, withDestinationPath: target)
        }
        #expect(try await project.files(.ios) == files)
    }

    @Test("Joined values can't be mistaken for others")
    func digests() {
        #expect(DigestBuilder.digest("ab", "c") != DigestBuilder.digest("a", "bc"))
        let inputs = [FingerprintInput(label: "a", digest: "1"), FingerprintInput(label: "b", digest: "2")]
        #expect(PrebuildFingerprint.hash(inputs) == PrebuildFingerprint.hash(inputs.reversed() + inputs))
    }
}

@Suite("Prebuilds: libraries compiled with the app")
struct PrebuildRulesTests {
    @Test("Rules, denyList, --exclude, and libraries that read app.json give a reason")
    func reasons() async throws {
        let project = try SampleProject()
        try project.write("node_modules/zip/android/build.gradle", "def json = file('app.json')")
        try project.write("node_modules/worklets/android/build.gradle", "// see app.json")
        func reasons(_ platform: PrebuildPlatform) async throws -> [String: String] {
            Dictionary(uniqueKeysWithValues: try await project.units(platform, exclude: ["screens"]).compactMap { unit in
                unit.skipReason.map { (unit.name, $0) }
            })
        }
        #expect(try await reasons(.android) == [
            "firebase": "on the denyList of rnrepo.config.json",
            "screens": "excluded with --exclude",
            "zip": "android/build.gradle reads the app's app.json",
        ])
        #expect(try await reasons(.ios).keys.sorted() == ["firebase", "screens"])
        #expect(PrebuildRules.skipReason(package: "react-native-google-mobile-ads", platform: .android, variant: PrebuildVariant(configuration: "Release")) != nil)
        #expect(PrebuildRules.skipReason(package: "react-native-google-mobile-ads", platform: .ios, variant: PrebuildVariant(configuration: "Release")) == nil)
        #expect(PrebuildRules.skipReason(package: "@react-native-firebase/auth", platform: .ios, variant: PrebuildVariant(configuration: "Release")) != nil)
    }

    @Test("A library without code for iOS has nothing to prebuild there")
    func nothingToCompile() async throws {
        let project = try SampleProject()
        try FileManager.default.removeItem(at: project.root.appendingPathComponent("node_modules/zip/ios/code.m"))
        try project.write("node_modules/zip/ios/Zip.h", "")
        try project.write("node_modules/zip/android/cpp/zip.cpp", "")
        func reason(_ platform: PrebuildPlatform) async throws -> String? {
            try await project.units(platform).first { $0.name == "zip" }?.skipReason
        }
        #expect(try await reason(.ios) == "it has nothing to compile on iOS")
        #expect(try await reason(.android) == nil)
        try project.write("node_modules/zip/cpp/zip.cpp", "")
        #expect(try await reason(.ios) == nil)
    }

    @Test("A package the app uses several pods of is compiled with the app on iOS", arguments: [
        "../node_modules/zip", "../node_modules/zip/ZipCore.podspec",
    ])
    func severalPods(path: String) async throws {
        let project = try SampleProject()
        let lock = try String(contentsOf: project.root.appendingPathComponent("ios/Podfile.lock"), encoding: .utf8)
        func reason(_ sources: String, _ platform: PrebuildPlatform = .ios) async throws -> String? {
            try project.write("ios/Podfile.lock", lock + "\nEXTERNAL SOURCES:\n" + sources)
            return try await project.units(platform).first { $0.name == "zip" }?.skipReason
        }
        let one = "  RNZip:\n    :path: \"../node_modules/zip\"\n  RNWorklets:\n    :path: \"../node_modules/worklets\"\n"
        let two = one + "  ZipCore:\n    :path: \"\(path)\"\n"
        #expect(try await reason(one) == nil)
        #expect(try await reason(two) == "the app uses several pods of it: RNZip, ZipCore")
        #expect(try await reason(two, .android) == nil)
    }

    @Test("Files that Metro writes into a package change nothing")
    func filesOfMetro() async throws {
        let project = try SampleProject()
        let before = try await project.files(.ios)
        try project.write("node_modules/worklets/.worklets/1234.js", "x")
        #expect(try await project.files(.ios) == before)
    }

    @Test("With an allowList, all others are compiled with the app")
    func allowList() async throws {
        let project = try SampleProject()
        try project.write("rnrepo.config.json", #"{"allowlist":["zip","screens"]}"#)
        let reasons = try await project.units(.android).filter { $0.skipReason?.contains("allowList") == true }.map(\.name)
        #expect(reasons == ["firebase", "gestures", "reanimated", "worklets"])
    }

    @Test("Settings of the user's own Gradle file count for Android, its passwords don't")
    func userGradleSettings() async throws {
        let project = try SampleProject()
        let ignored = try await project.changes { try project.write("home/.gradle/gradle.properties", "password=a\norg.gradle.jvmargs=-Xmx4g") }
        #expect(ignored == ["", ""])
        let changed = try await project.changes { try project.write("home/.gradle/gradle.properties", "reactNativeArchitectures=x86_64") }
        #expect(changed == [SampleProject.prebuilt, ""])
    }

    @Test("An unknown name in --exclude is an error")
    func unknownExclude() async throws {
        let project = try SampleProject()
        await #expect(throws: CommandError.self) { _ = try await project.units(.android, exclude: ["screnes"]) }
    }

    @Test("Skipping a library recompiles those that need it")
    func skippedNeed() async throws {
        let project = try SampleProject()
        let before = try await project.units(.ios).first { $0.name == "reanimated" }?.fileName
        let after = try await project.units(.ios, exclude: ["worklets"]).first { $0.name == "reanimated" }?.fileName
        #expect(before != after)
    }

    @Test("Missing Podfile.lock is an error on iOS only")
    func noPodfileLock() async throws {
        let project = try SampleProject()
        try FileManager.default.removeItem(at: project.root.appendingPathComponent("ios/Podfile.lock"))
        await #expect(throws: CommandError.self) { _ = try await project.units(.ios) }
        #expect(try await project.units(.android).count == 6)
    }
}

@Suite("Prebuilds: check")
struct PrebuildsCheckTests {
    private func record(_ unit: PrebuildUnit, in folder: URL, complete: Bool = true) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let record = PrebuildRecord(name: unit.name, version: unit.version, inputs: unit.inputs, createdAt: Date(), sha256: "", size: 0)
        try encoder.encode(record).write(to: folder.appendingPathComponent("\(unit.fileName).json"))
        if complete { try Data().write(to: folder.appendingPathComponent("\(unit.fileName).zip")) }
    }

    @Test("Reused, missing with the first difference, and with the app")
    func report() async throws {
        let project = try SampleProject()
        let url = project.root.appendingPathComponent("store")
        let folder = PrebuildFolder(url: url)
        for unit in try await project.units(.ios) where unit.name != "zip" { try record(unit, in: url) }

        func reasons() async throws -> [String: String?] {
            let report = PrebuildsCheckCommand.report(
                .ios, variant: PrebuildVariant(configuration: "Release"), units: try await project.units(.ios), folder: folder)
            #expect(report.libraries.filter { $0.status == .app }.map(\.name) == ["firebase"])
            return Dictionary(uniqueKeysWithValues: report.libraries.filter { $0.status == .missing }.map { ($0.name, $0.reason) })
        }
        #expect(try await reasons() == ["zip": "not compiled yet"])

        try project.write("node_modules/screens/ios/code.m", "patched")
        try project.package("worklets", version: "1.1.0")
        #expect(try await reasons() == [
            "zip": "not compiled yet",
            "screens": "its files or its patch changed",
            "worklets": "its version changed: 1.0.0 → 1.1.0",
            "gestures": "worklets changed: 1.0.0 → 1.1.0",
            "reanimated": "worklets changed: 1.0.0 → 1.1.0",
        ])
    }

    @Test("A record without its file is missing, and an unreadable one is ignored")
    func incomplete() async throws {
        let project = try SampleProject()
        let url = project.root.appendingPathComponent("store")
        let unit = try #require(try await project.units(.ios).first { $0.name == "zip" })
        try record(unit, in: url, complete: false)
        try Data("{".utf8).write(to: url.appendingPathComponent("broken.json"))
        let folder = PrebuildFolder(url: url)
        #expect(folder.records().count == 1)
        #expect(folder.status(of: unit, records: folder.records()) != .reused)
    }

    @Test("React Native's list is read, also after other output")
    func config() throws {
        let libraries = try ReactNativePrebuilds.parseConfig("""
        warning: something
        {"dependencies":{
          "b":{"root":"/p/b","platforms":{"ios":{"podspecPath":"/p/b/RNB.podspec"},"android":null}},
          "a":{"root":"/p/a","platforms":{"ios":null,"android":{"sourceDir":"/p/a/android"}}}}}
        """)
        #expect(libraries.map(\.name) == ["a", "b"])
        #expect(libraries.map(\.pod) == [nil, "RNB"])
        #expect(libraries.map(\.isAndroid) == [true, false])
        #expect(throws: CommandError.self) { _ = try ReactNativePrebuilds.parseConfig("nothing") }
    }

    @Test("Podfile.lock: subspecs count to their pod, external pods have checksums")
    func podfileLock() throws {
        let project = try SampleProject()
        let lock = PodfileLock(try String(contentsOf: project.root.appendingPathComponent("ios/Podfile.lock"), encoding: .utf8))
        #expect(lock.pods["RNReanimated"] == .init(version: "1.0.0", needs: ["RNWorklets"]))
        #expect(lock.pods["RNZip"]?.needs == ["SSZipArchive"])
        #expect(lock.external == ["SSZipArchive"])
        #expect(lock.checksums["SSZipArchive"] == "b2.5.5")
    }

    @Test("Options, and an error without React Native")
    func command() async throws {
        let command = try #require(try appitool.parseAsRoot(
            ["prebuilds", "check", "-p", "android", "--exclude", "a,b", "--fail-on-missing", "--json"]
        ) as? PrebuildsCheckCommand)
        #expect(command.platform == .android && command.failOnMissing && command.logsToStandardError)
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("PrebuildsTests-none-\(UUID().uuidString)").path
        let failing = try #require(try appitool.parseAsRoot(["prebuilds", "check", "--project-dir", empty]) as? PrebuildsCheckCommand)
        await #expect(throws: CommandError.self) { try await failing.execute() }
    }
}
