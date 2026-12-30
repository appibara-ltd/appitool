import Foundation
import Testing
@testable import appitool

private func exists(_ path: String, in root: URL) -> Bool {
    FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
}

@Suite("Prebuilds: iOS")
struct PrebuildsIOSTests {
    @Test("The way of compiling changes only together with the recipe version")
    func recipe() {
        let folder = URL(fileURLWithPath: "/w")
        let arguments = [IOSPrebuilds.Linkage.static, .dynamic].map {
            IOSPrebuilds.compileArguments(pods: ["A", "B"], configuration: "Release", sdk: "iphoneos", linkage: $0, products: folder, clone: folder)
        }
        // Raise ReactNativePrebuilds.recipeVersion if the compiled libraries change, then update both values.
        #expect("\(ReactNativePrebuilds.recipeVersion) \(DigestBuilder.digest(arguments.joined().joined(separator: " ")).prefix(16))" == "1 653be72fde6151ad")
        #expect(arguments[0].contains("MACH_O_TYPE=staticlib") && !arguments[1].contains("MACH_O_TYPE=staticlib"))
        #expect(PrebuildRules.isDynamicOnIOS("react-native-nitro-modules") && !PrebuildRules.isDynamicOnIOS("react-native-svg"))
    }

    @Test("The clone to compile in has no pods, history or secrets; the one to build in has them. The project stays as it is")
    func clones() throws {
        let sample = try SampleProject()
        for path in [".git/HEAD", ".env", ".env.local", "ios/Podfile", "ios/Pods/a", "ios/build/b", "ios/.xcode.env", "src/deep/c.js"] {
            try sample.write(path, path)
        }
        let work = sample.root.deletingLastPathComponent().appendingPathComponent("clone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let prebuilds = IOSPrebuilds(project: try #require(ReactNativePrebuilds(root: sample.root)))

        let compile = try prebuilds.cloneToCompile(in: work.appendingPathComponent("compile"))
        for path in ["ios/Podfile", "ios/.xcode.env", "src/deep/c.js", "node_modules/react-native/package.json"] {
            #expect(exists(path, in: compile.folder), "\(path)")
        }
        for path in [".git", ".env", ".env.local", "ios/Pods", "ios/build"] { #expect(!exists(path, in: compile.folder), "\(path)") }

        let build = try prebuilds.cloneToBuild(in: work.appendingPathComponent("build"))
        for path in [".git/HEAD", ".env", "ios/Pods/a"] { #expect(exists(path, in: build.folder), "\(path)") }
        #expect(!exists("ios/build", in: build.folder))

        try Data("new".utf8).write(to: build.folder.appendingPathComponent("ios/Podfile"))
        #expect(try String(contentsOf: sample.root.appendingPathComponent("ios/Podfile"), encoding: .utf8) == "ios/Podfile")
        #expect(build.url(of: sample.root.appendingPathComponent("ios/a.xcworkspace"))?.path == build.folder.path + "/ios/a.xcworkspace")
        #expect(build.url(of: sample.root) == build.folder)
        #expect(build.url(of: work) == nil)
    }

    @Test("In a workspace, the folder with the packages is cloned")
    func workspace() throws {
        let sample = try SampleProject()
        try sample.write("apps/mobile/package.json", #"{"name":"mobile"}"#)
        let app = sample.root.appendingPathComponent("apps/mobile")
        #expect(try IOSPrebuilds(project: try #require(ReactNativePrebuilds(root: app))).cloneRoot().path == sample.root.path)
        #expect(try IOSPrebuilds(project: try #require(ReactNativePrebuilds(root: sample.root))).cloneRoot().path == sample.root.path)
    }

    @Test("rnrepo's setup is checked")
    func setup() throws {
        let sample = try SampleProject()
        func missing() throws -> String? { IOSPrebuilds(project: try #require(ReactNativePrebuilds(root: sample.root))).missingSetup }
        #expect(try missing()?.contains("isn't installed") == true)
        try sample.package("@rnrepo/build-tools")
        try sample.write("ios/Podfile", "# @rnrepo/build-tools/cocoapods-plugin rnrepo_post_install")
        #expect(try missing()?.contains("ios/Podfile") == true)
        try sample.write("ios/Podfile", "require '@rnrepo/build-tools/cocoapods-plugin/lib/plugin.rb'\nrnrepo_post_install(installer)")
        #expect(try missing() == nil)
    }

    #if os(macOS) // It runs node, which the Linux image doesn't have.
    @Test("Libraries are left out of the pods, and the project's own settings still count", arguments: [nil, "js", "cjs"])
    func nativeConfig(own: String?) async throws {
        let sample = try SampleProject()
        if let own {
            try sample.write("react-native.config.\(own)", "module.exports = { assets: ['x'], dependencies: { a: { root: 'r', platforms: { android: null } } } };")
        }
        let config = try NativeConfig(root: sample.root)
        try config.write(without: ["b"])
        try config.write(without: ["@s/c", "a"])
        let output = try await ProcessRunner.run(
            "node", arguments: ["-p", "JSON.stringify(require('./react-native.config.cjs'))"], workingDirectory: sample.root.path
        )
        try #require(output.isSuccess, "\(output.stderr)")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? NSDictionary)
        let c: NSDictionary = ["platforms": ["ios": NSNull()]]
        #expect(json == (own == nil
            ? ["dependencies": ["a": c, "@s/c": c]]
            : ["assets": ["x"], "dependencies": ["a": ["root": "r", "platforms": ["android": NSNull(), "ios": NSNull()]], "@s/c": c]]))
    }
    #endif

    @Test("Stored files go where rnrepo looks for them, old ones go away, and the others stay with the app unless the server may have them")
    func place() async throws {
        let sample = try SampleProject()
        for name in ["zip", "screens", "worklets"] { try sample.write("node_modules/\(name)/.rnrepo-cache/Release/Old.xcframework/a", "") }
        try sample.write("made/New.xcframework/a", "new")
        try sample.write("made/resources/Fonts.bundle/f", "font")
        let packed = try await ProcessRunner.run(
            "zip", arguments: ["-q", "-r", "../a.zip", "."], workingDirectory: sample.root.appendingPathComponent("made").path
        )
        try #require(packed.isSuccess)
        let work = sample.root.deletingLastPathComponent().appendingPathComponent("place-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }

        let project = try #require(ReactNativePrebuilds(root: sample.root))
        let prebuilds = AppitoolPaths.$testRoot.withValue(sample.root.appendingPathComponent("appitool")) { IOSPrebuilds(project: project) }
        let unit = PrebuildUnit(name: "zip", version: "1.0.0", inputs: [], skipReason: nil)
        try prebuilds.folder.store(sample.root.appendingPathComponent("a.zip"), for: unit)
        let libraries = ["zip", "screens", "worklets"].map {
            ReactNativePrebuilds.Library(name: $0, folder: sample.root.appendingPathComponent("node_modules/\($0)"), pod: $0, isAndroid: true)
        }
        let clone = try ProjectClone(of: sample.root, to: work)
        try await prebuilds.place([unit], server: ["worklets"], libraries: libraries, clone: clone)

        for path in ["Release", "Debug"].map({ ".rnrepo-cache/\($0)/New.xcframework/a" }) + ["Fonts.bundle/f"] {
            #expect(exists("node_modules/zip/\(path)", in: clone.folder), "\(path)")
        }
        for path in ["zip/.rnrepo-cache/Release/Old.xcframework", "zip/.rnrepo-cache/Debug/resources", "screens/.rnrepo-cache", "worklets/.rnrepo-cache"] {
            #expect(!exists("node_modules/\(path)", in: clone.folder), "\(path)")
        }
        #expect(try RnrepoConfig(root: clone.folder).list(.deny, .ios) == ["firebase", "screens"])
        #expect(exists("node_modules/screens/.rnrepo-cache/Release/Old.xcframework/a", in: sample.root))
    }

    @Test("Commands: options, and a project that can't use prebuilds is built without them")
    func commands() async throws {
        let build = try #require(try appitool.parseAsRoot(["build", "ios", "--prebuilds", "--skip-build-archive"]) as? BuildIOSCommand)
        #expect(build.prebuilds)
        await #expect(throws: CommandError.self) { try await build.execute() }
        let sample = try SampleProject()
        let restorer = TemporaryFileRestorer(enableSignalHandlers: false)
        for path in ["ios/App.xcworkspace", "App.xcworkspace"] {
            let container = sample.root.appendingPathComponent(path)
            #expect(await IOSPrebuildsUse.prepare(container: container, key: "k", configuration: "Release", restorer: restorer) == nil)
        }
        #expect(!restorer.hasPendingBackups)
    }

    @Test("Errors of the compilers are shown once")
    func failure() {
        let output = "note: x\na.m:1:1: error: bad\nwarning: y"
        #expect(PrebuildsBuildCommand.xcodeFailure(in: [output, output]) == "a.m:1:1: error: bad")
        #expect(PrebuildsBuildCommand.xcodeFailure(in: ["strange"]) == "strange")
        #expect(PrebuildsBuildCommand.xcodeFailure(in: []) == "")
    }
}
