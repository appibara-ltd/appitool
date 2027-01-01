import Foundation
import Testing
@testable import appitool

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("PrebuildsAndroidTests-\(UUID().uuidString)")
        .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func unit(_ name: String, version: String = "1.0.0", skip: String? = nil) -> PrebuildUnit {
    PrebuildUnit(name: name, version: version, inputs: [.init(label: name, digest: version)], skipReason: skip)
}

private func store(_ name: String, in folder: PrebuildFolder, text: String = "zip", createdAt: Date = Date()) throws -> PrebuildUnit {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("prebuild-\(UUID().uuidString)")
    try Data(text.utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let unit = unit(name)
    try folder.store(file, for: unit, createdAt: createdAt)
    return unit
}

private func names(in folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
}

@Suite("Prebuilds: storage")
struct PrebuildsStorageTests {
    @Test("The first complete file stays, and nothing unfinished is left")
    func store() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = PrebuildFolder(url: root.appendingPathComponent("prebuilds"))
        let unit = try appitoolTests.store("@a/b", in: folder, text: "first")
        _ = try appitoolTests.store("@a/b", in: folder, text: "second")
        #expect(names(in: folder.url) == ["\(unit.fileName).json", "\(unit.fileName).zip"])
        #expect(try String(contentsOf: folder.zip(unit.fileName), encoding: .utf8) == "first")
        #expect(folder.records().map(\.fileName) == [unit.fileName])
        #expect(folder.status(of: unit, records: folder.records()) == .reused)
        #expect(folder.verify(unit.fileName))
    }

    @Test("A zip without its record is replaced, a damaged one is removed")
    func damaged() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = PrebuildFolder(url: root)
        try Data("old".utf8).write(to: folder.zip(unit("a").fileName))
        let unit = try appitoolTests.store("a", in: folder)
        #expect(folder.verify(unit.fileName))
        try Data("bad".utf8).write(to: folder.zip(unit.fileName))
        #expect(!folder.verify(unit.fileName))
        #expect(names(in: root).isEmpty)
    }

    @Test("usage.json: apps and dates, without files that are gone, and written by several builds at once")
    func usage() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = PrebuildFolder(url: root)
        let a = try appitoolTests.store("a", in: folder).fileName, b = try appitoolTests.store("b", in: folder).fileName
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<20 { group.addTask { try? PrebuildUsage.add([a], app: "app\(index)", in: root) } }
        }
        #expect(PrebuildUsage.read(in: root).apps(of: a).count == 20)

        let day = Date(timeIntervalSince1970: 1_800_000_000)
        try PrebuildUsage.add([a, b, "gone"], app: "one", date: day, in: root)
        #expect(PrebuildUsage.read(in: root).lastUse(of: b) == day)
        #expect(PrebuildUsage.read(in: root).files.keys.sorted() == [a, b])
        #expect(folder.records().count == 2)

        try PrebuildUsage.remove(app: "one", in: root)
        #expect(PrebuildUsage.read(in: root).files.keys.sorted() == [a])
        folder.remove(a)
        try PrebuildUsage.update(in: root) { _ in }
        #expect(names(in: root) == ["\(b).json", "\(b).zip"])
    }
}

@Suite("Prebuilds: clean")
struct PrebuildsCleanTests {
    @Test("Selects all, those unused for some days, or those of one app only")
    func selection() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = PrebuildFolder(url: root)
        let now = Date(), old = now.addingTimeInterval(-40 * 86400)
        let files = try ["fresh", "mine", "old", "shared"].map { name in
            try store(name, in: folder, createdAt: name == "fresh" ? now : old).fileName
        }
        try PrebuildUsage.add([files[1], files[3]], app: "me", date: now, in: root)
        try PrebuildUsage.add([files[3]], app: "other", date: old, in: root)
        func clean(days: Int? = nil, app: String? = nil) -> [String] {
            CleanCommand.prebuildsToClean(folder.records(), usage: .read(in: root), unusedFor: days, app: app, now: now).map(\.name)
        }
        #expect(clean() == ["fresh", "mine", "old", "shared"])
        #expect(clean(days: 30) == ["old"])
        #expect(clean(app: "me") == ["mine"])
        #expect(clean(app: "nobody") == [])
    }

    private func write(_ paths: [String], in root: URL) throws {
        for path in paths {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
    }

    private func clean(_ arguments: [String], root: URL) async throws {
        let command = try CleanCommand.parse(arguments)
        try await AppitoolPaths.$testRoot.withValue(root) { try await command.run() }
    }

    @Test("Without --prebuilds they stay; with it they go, by platform")
    func command() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let ios = PrebuildFolder(url: root.appendingPathComponent("ios/prebuilds"))
        let android = PrebuildFolder(url: root.appendingPathComponent("android/prebuilds"))
        let file = try store("a", in: ios).fileName
        _ = try store("a", in: android)
        try PrebuildUsage.add([file], app: "me", in: android.url)
        try await clean([], root: root)
        try await clean(["--prebuilds", "--dry-run"], root: root)
        #expect(ios.records().count == 1 && android.records().count == 1)
        try await clean(["--prebuilds", "-p", "android"], root: root)
        #expect(ios.records().count == 1)
        #expect(names(in: android.url).isEmpty)
    }

    @Test("--bundle-id removes everything of one app and keeps its keystore, other apps, and shared libraries")
    func oneApp() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let mine = ["ios/com.me/build/1_1/a.ipa", "ios/com.me/derivedData/a", "ios/com.me/compilationCache/a", "ios/com.me/SourcePackages/a", "ios/com.me/SourcePackages-prebuilds/a",
                    "android/com.me/build/1_1/a.aab", "assets/com.me/apple/a.png"]
        let others = ["ios/com.me.other/build/1_1/a.ipa", "ios/com.me.other/derivedData/a", "android/com.other/build/1_1/a.aab",
                      "assets/com.other/google/a.png", "android/keystores/com.me.keystore"]
        try write(mine + others, in: root)
        let folder = PrebuildFolder(url: root.appendingPathComponent("android/prebuilds"))
        let own = try store("own", in: folder).fileName, shared = try store("shared", in: folder).fileName
        try PrebuildUsage.add([own, shared], app: "com.me", in: folder.url)
        try PrebuildUsage.add([shared], app: "com.other", in: folder.url)

        try await clean(["-b", "com.me", "--dry-run"], root: root)
        for path in mine + others { #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)) }
        try await clean(["-b", "com.me"], root: root)
        for path in mine { #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path), "\(path)") }
        for path in others { #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path), "\(path)") }
        #expect(folder.records().map(\.name) == ["shared"])
        #expect(PrebuildUsage.read(in: folder.url).apps(of: shared) == ["com.other"])
    }

    @Test("Options that contradict each other are refused", arguments: [
        ["--unused-for", "30"], ["--prebuilds", "--unused-for", "0"], ["-b", " "], ["-b", "a", "--ddo"],
        ["-b", "a", "--prebuilds", "--unused-for", "3"], ["--ddo", "--prebuilds"],
    ])
    func contradictions(arguments: [String]) {
        #expect(throws: (any Error).self) { _ = try CleanCommand.parse(arguments) }
    }
}

@Suite("Prebuilds: rnrepo.config.json")
struct RnrepoConfigTests {
    private func result(_ text: String?) throws -> [String: Any] {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        if let text { try Data(text.utf8).write(to: root.appendingPathComponent(RnrepoConfig.fileName)) }
        let data = try RnrepoConfig(root: root).leaving(["b"], toAppOn: .android)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("The names are added to the denyList, or taken from the allowList; the rest stays")
    func lists() throws {
        #expect(try result(nil) as NSDictionary == ["denyList": ["android": ["b"]]])
        #expect(try result(#"{"x":1,"denyList":{"android":["c"],"ios":["d"]}}"#) as NSDictionary
            == ["x": 1, "denyList": ["android": ["b", "c"], "ios": ["d"]]])
        #expect(try result(#"{"denyList":["a"]}"#) as NSDictionary == ["denyList": ["android": ["a", "b"], "ios": ["a"]]])
        #expect(try result(#"{"allowlist":["a","b"]}"#) as NSDictionary == ["allowlist": ["android": ["a"], "ios": ["a", "b"]]])
        #expect(try result(#"{"allowList":{"ios":["a"]}}"#) as NSDictionary
            == ["allowList": ["ios": ["a"]], "denyList": ["android": ["b"]]])
    }
}

@Suite("Prebuilds: Android")
struct PrebuildsAndroidTests {
    @Test("The way of compiling changes only together with the recipe version")
    func recipe() {
        let arguments = AndroidPrebuilds.arguments("appitoolCompilePrebuilds", script: URL(fileURLWithPath: "/s"), maxWorkers: nil).joined(separator: " ")
        let digest = DigestBuilder.digest(AndroidPrebuilds.compileScript, arguments)
        // Raise ReactNativePrebuilds.recipeVersion if the compiled libraries change, then update both values.
        #expect("\(ReactNativePrebuilds.recipeVersion) \(digest.prefix(16))" == "1 33cf1b9bf80c1e1d")
        #expect(AndroidPrebuilds.arguments("appitoolCompilePrebuilds", script: URL(fileURLWithPath: "/s"), maxWorkers: 2).contains("--max-workers=2"))
    }

    @Test("All libraries that can be prebuilt are listed, those to compile are marked")
    func entries() throws {
        let sample = try SampleProject()
        try sample.package("react-native-worklets", version: "0.5.1")
        let prebuilds = try AndroidPrebuilds(project: try #require(ReactNativePrebuilds(root: sample.root)))
        let units = [unit("@a/b"), unit("c", skip: "rule"), unit("react-native-reanimated", version: "4.1.0"), unit("d")]
        let entries = prebuilds.entries(units, build: ["@a/b"])
        #expect(entries.map(\.id) == ["a_b", "react-native-reanimated", "d"])
        #expect(entries.map(\.build) == [true, false, false])
        #expect(entries.map(\.aar) == [
            "a_b-1.0.0-rn0.88.1.aar", "react-native-reanimated-4.1.0-rn0.88.1-worklets0.5.1.aar", "d-1.0.0-rn0.88.1.aar",
        ])
        #expect(entries[0].zip == "\(units[0].fileName).zip")
        #expect(prebuilds.entries([unit("react-native-reanimated", version: "4.3.0")], build: [])[0].aar
            == "react-native-reanimated-4.3.0-rn0.88.1.aar")
    }

    @Test("rnrepo's setup is checked")
    func setup() throws {
        let sample = try SampleProject()
        func missing() throws -> String? {
            try AndroidPrebuilds(project: try #require(ReactNativePrebuilds(root: sample.root))).missingSetup
        }
        #expect(try missing()?.contains("isn't installed") == true)
        try sample.package("@rnrepo/build-tools")
        #expect(try missing()?.contains("android/build.gradle") == true)
        try sample.write("android/build.gradle", "// prebuilds-plugin.jar")
        #expect(try missing() != nil)
        try sample.write("android/build.gradle", "classpath fileTree(include: ['prebuilds-plugin.jar'])")
        #expect(try missing() == nil)
    }

    @Test("A build gets the stored files, only allowed ones come from the server, and everything is undone", arguments: [true, false])
    func overlay(hasConfig: Bool) throws {
        let sample = try SampleProject()
        let config = sample.root.appendingPathComponent(RnrepoConfig.fileName)
        if !hasConfig { try FileManager.default.removeItem(at: config) }
        let before = try? Data(contentsOf: config)
        let root = sample.root.appendingPathComponent("appitool")
        try AppitoolPaths.$testRoot.withValue(root) {
            let prebuilds = try AndroidPrebuilds(project: try #require(ReactNativePrebuilds(root: sample.root)))
            let restorer = TemporaryFileRestorer(enableSignalHandlers: false)
            let work = root.appendingPathComponent("work")
            let units = [unit("a"), unit("b"), unit("c", skip: "rule"), unit("d")]
            let empty = try prebuilds.overlay(units, server: ["a", "d"], work: work, restorer: restorer)
            #expect(empty.files.isEmpty && empty.dependencies.isEmpty)
            #expect(try RnrepoConfig(root: sample.root).list(.deny, .android)?.contains("a") == false)
            restorer.restoreAll()

            let file = try store("a", in: prebuilds.folder).fileName
            let overlay = try prebuilds.overlay(units, server: ["a", "d"], work: work, restorer: restorer)
            #expect(overlay.files == [file])
            #expect(prebuilds.folder.stored(units).map(\.fileName) == [file])
            #expect(overlay.dependencies == [.init(name: "\(file).zip", sha256: try BuildProvenance.sha256(of: prebuilds.folder.zip(file)))])
            #expect(throws: CommandError.self) { try prebuilds.folder.dependencies(["gone"]) }
            #expect(overlay.environment == ["APPITOOL_PREBUILDS": work.path])
            #expect(overlay.flags == ["--init-script", work.appendingPathComponent("use.gradle").path])
            let denied = try RnrepoConfig(root: sample.root).list(.deny, .android)
            #expect(denied == (hasConfig ? ["b", "c", "firebase"] : ["b", "c"]))

            restorer.restoreAll()
            #expect((try? Data(contentsOf: config)) == before)
            #expect(FileManager.default.fileExists(atPath: config.path) == hasConfig)
            #expect(!FileManager.default.fileExists(atPath: work.path))
        }
    }

    @Test("Only the part of Gradle's output that explains a failure")
    func messages() {
        #expect(PrebuildsBuildCommand.failure(in: "> Task :a\ne: a.kt:1 wrong\nFAILURE: Build failed\nreason\n* Try:\n> more")
            == "e: a.kt:1 wrong\nFAILURE: Build failed\nreason")
        #expect(PrebuildsBuildCommand.failure(in: "other") == "other")
    }

    @Test("Commands: options")
    func commands() throws {
        let build = try #require(try appitool.parseAsRoot(["build", "android", "--prebuilds"]) as? BuildAndroidCommand)
        #expect(build.prebuilds)
        let command = try #require(try appitool.parseAsRoot(
            ["prebuilds", "build", "--exclude", "a, b", "--max-workers", "2", "--dry-run"]) as? PrebuildsBuildCommand)
        #expect(command.platform == nil && command.dryRun && command.projectOptions.excluded == ["a", "b"])
        let ios = try #require(try appitool.parseAsRoot(["prebuilds", "build", "-p", "ios"]) as? PrebuildsBuildCommand)
        #expect(ios.platform == .ios)
        let debug = try #require(try appitool.parseAsRoot(
            ["prebuilds", "check", "-c", "Debug", "--flavor", "staging"]) as? PrebuildsCheckCommand)
        #expect(debug.projectOptions.configuration == "Debug" && debug.projectOptions.flavor == "staging")
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["prebuilds", "build", "--max-workers", "0"]) }
    }

    @Test("A project that can't use prebuilds is built without them")
    func notUsed() async throws {
        let empty = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: empty) }
        let restorer = TemporaryFileRestorer(enableSignalHandlers: false)
        #expect(await AndroidPrebuildsUse.prepare(projectDirectory: empty, configuration: "Release", flavor: nil, restorer: restorer) == nil)
        let sample = try SampleProject()
        let android = sample.root.appendingPathComponent("android")
        #expect(await AndroidPrebuildsUse.prepare(projectDirectory: android, configuration: "Release", flavor: nil, restorer: restorer) == nil)
        #expect(!restorer.hasPendingBackups)
    }
}
