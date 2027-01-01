import Foundation
import Testing
@testable import appitool

/// A native project whose app uses `Shop` and `Tools`. `Shop` needs `Base`; nothing needs `Unused`.
private final class PackageProject {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftPackages-\(UUID().uuidString)").resolvingSymlinksInPath()
    var versions = ["shop": "1.0.0", "base": "2.0.0", "tools": "3.0.0", "unused": "4.0.0"]
    var shopProducts = ["Shop"]
    var extra = ""
    var requirement = ""
    var sdk = "iphoneos"
    var xcode = "27.2"

    var container: URL { root.appendingPathComponent("App.xcodeproj") }

    init() throws { try write() }
    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ path: String, _ text: String) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func write() throws {
        let pins = versions.sorted { $0.key < $1.key }.map { name, version in
            #"{"identity":"\#(name)","kind":"remoteSourceControl","location":"https://example.com/\#(name.capitalized).git","state":{"revision":"r\#(version)","version":"\#(version)"}}"#
        }
        try write("App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", #"{"pins":[\#(pins.joined(separator: ","))],"version":3}"#)
        let products = shopProducts.enumerated().map { ("D\($0.offset)", "S1", $0.element) } + [("D9", "S2", "Tools")]
        func reference(_ id: String, _ name: String) -> String {
            """
            \(id) = {isa = XCRemoteSwiftPackageReference; repositoryURL = "https://example.com/\(name).git"; requirement = {kind = exactVersion; version = 1.0.0;};
            \(requirement)};
            """
        }
        try write("App.xcodeproj/project.pbxproj", """
        // !$*UTF8*$!
        {archiveVersion = 1; classes = {}; objectVersion = 77; rootObject = P; objects = {
        P = {isa = PBXProject; buildConfigurationList = L; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0;
        knownRegions = (en); mainGroup = G; packageReferences = (S1, S2); projectDirPath = ""; projectRoot = ""; targets = (T, U);};
        G = {isa = PBXGroup; children = (); sourceTree = "<group>";};
        L = {isa = XCConfigurationList; buildConfigurations = (C); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;};
        C = {isa = XCBuildConfiguration; buildSettings = {SDKROOT = \(sdk);}; name = Release;};
        T = {isa = PBXNativeTarget; buildConfigurationList = L; buildPhases = (\(extra.isEmpty ? "" : "B")); buildRules = (); dependencies = (); name = App;
        packageProductDependencies = (\(products.map(\.0).joined(separator: ", "))); productName = App; productType = "com.apple.product-type.application";};
        U = {isa = PBXNativeTarget; buildConfigurationList = L; buildPhases = (); buildRules = (); dependencies = (); name = Tests;
        packageProductDependencies = (DT); productName = Tests; productType = "com.apple.product-type.bundle.unit-test";};
        DT = {isa = XCSwiftPackageProductDependency; package = S1; productName = OnlyForTests;};
        \(products.map { "\($0.0) = {isa = XCSwiftPackageProductDependency; package = \($0.1); productName = \($0.2);};" }.joined(separator: "\n"))
        \(extra)
        \(reference("S1", "Shop"))
        \(reference("S2", "Tools"))
        };}
        """)
    }

    func prebuilds(_ configuration: String = "Release") async throws -> SwiftPackagePrebuilds {
        let project = try #require(try await SwiftPackageProject.load(container))
        return SwiftPackagePrebuilds(project: project, configuration: configuration, toolchain: PrebuildToolchain(inputs: [.init(label: "Xcode", digest: xcode)]))
    }

    /// Stores a package as `compile` does.
    func store(
        _ name: String, products: [String], needs: [String: [String]] = [:], closure: [String] = [], fromSource: [String] = [], skip: String? = nil,
        manifest: String = "", configuration: String = "Release"
    ) async throws {
        let prebuilds = try await prebuilds(configuration)
        func input(_ name: String) -> FingerprintInput {
            prebuilds.project.pins.first { $0.identity == name }?.input ?? .init(label: "package \(name)", digest: DigestBuilder.digest("absent"))
        }
        let unit = PrebuildUnit(
            name: name, version: versions[name] ?? "", inputs: prebuilds.shared + [input(name), SwiftPackagePrebuilds.input(products: Set(products))] + closure.map(input),
            skipReason: nil
        )
        try write("made/Package.swift", manifest)
        let zip = root.appendingPathComponent("\(name).zip")
        let made = try await ProcessRunner.run(
            "zip", arguments: ["-q", "-r", zip.path, "."], workingDirectory: root.appendingPathComponent("made").path
        )
        try #require(made.isSuccess)
        try prebuilds.folder.store(zip, for: unit, swiftPackage: .init(products: products, needs: needs, fromSource: fromSource, skipReason: skip))
    }

    func storeAll() async throws {
        try await store("shop", products: ["Shop"], needs: ["base": ["Base"]], closure: ["base", "optional"])
        try await store("base", products: ["Base", "More"])
        try await store("tools", products: ["Tools"])
    }

    func inside<T>(_ body: () async throws -> T) async throws -> T {
        try await AppitoolPaths.$testRoot.withValue(root.appendingPathComponent("appitool"), operation: body)
    }

    /// What must be compiled, with the reason.
    func missing(_ configuration: String = "Release") async throws -> [String: String] {
        let prebuilds = try await prebuilds(configuration), plan = prebuilds.plan(), records = prebuilds.folder.records()
        return Dictionary(uniqueKeysWithValues: plan.units.filter { plan.missing.contains($0.name) }.map { unit in
            if case let .missing(reason) = prebuilds.folder.status(of: unit, records: records) { return (unit.name, reason) }
            return (unit.name, "stored")
        })
    }
}

@Suite("Prebuilds: Swift packages")
struct PrebuildsSwiftPackagesTests {
    // MARK: - Project

    @Test("What the app uses is read from the project, without the products of its tests")
    func project() async throws {
        let sample = try PackageProject()
        let project = try #require(try await SwiftPackageProject.load(sample.container))
        #expect(project.products == ["shop": ["Shop"], "tools": ["Tools"]])
        #expect(project.pins.map(\.name) == ["Base", "Shop", "Tools", "Unused"])
        #expect(project.pins[0].shownVersion == "2.0.0")
        #expect(project.fromSource.isEmpty)
        try FileManager.default.removeItem(at: SwiftPackageProject.resolvedFile(of: sample.container))
        #expect(try await SwiftPackageProject.load(sample.container) == nil)
        try sample.write("App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", #"{"object":{"pins":[]},"version":1}"#)
        await #expect(throws: CommandError.self) { try await SwiftPackageProject.load(sample.container) }
    }

    @Test("A package whose files a build script uses keeps its source")
    func script() async throws {
        let sample = try PackageProject()
        sample.extra = #"B = {isa = PBXShellScriptBuildPhase; buildActionMask = 1; files = (); shellPath = /bin/sh; shellScript = "$X/SourcePackages/checkouts/Shop/run";};"#
        try sample.write()
        try await sample.inside {
            try await sample.storeAll()
            let plan = try await sample.prebuilds().plan()
            #expect(plan.reused == ["base", "tools"] && plan.missing.isEmpty)
            #expect(plan.units.first { $0.name == "shop" }?.skipReason?.contains("build script") == true)
        }
    }

    @Test("Projects with chosen traits, or with packages in an app for another platform, aren't supported")
    func unsupported() async throws {
        let sample = try PackageProject()
        sample.requirement = "traits = (Fast);"
        try sample.write()
        await #expect(throws: CommandError.self) { try await SwiftPackageProject.load(sample.container) }
        sample.requirement = ""
        sample.sdk = "watchos"
        try sample.write()
        await #expect(throws: CommandError.self) { try await SwiftPackageProject.load(sample.container) }
    }

    // MARK: - Plan

    @Test("With nothing stored, all packages are missing, under the same names each time")
    func empty() async throws {
        let sample = try PackageProject()
        try await sample.inside {
            let first = try await sample.prebuilds().plan(), second = try await sample.prebuilds().plan()
            #expect(first.missing == ["base", "shop", "tools", "unused"])
            #expect(first.units == second.units)
            sample.versions["base"] = "2.0.1"
            try sample.write()
            let changed = try await sample.prebuilds().plan()
            #expect(zip(first.units, changed.units).filter { $0.fileName != $1.fileName }.map(\.0.name) == ["base"])
        }
    }

    @Test("Stored packages are found, and those the app doesn't use need nothing")
    func reuse() async throws {
        let sample = try PackageProject()
        try await sample.inside {
            try await sample.storeAll()
            let plan = try await sample.prebuilds().plan()
            #expect(plan.reused == ["shop", "base", "tools"] && plan.missing.isEmpty)
            #expect(plan.units.first { $0.name == "unused" }?.skipReason == "the app doesn't use it")
            let excluded = try await sample.prebuilds().plan(exclude: ["tools"])
            #expect(excluded.reused == ["shop", "base"] && excluded.missing.isEmpty)
        }
    }

    @Test("A new version changes the package and those that need it, not the others")
    func versions() async throws {
        let sample = try PackageProject()
        try await sample.inside {
            try await sample.storeAll()
            sample.versions["unused"] = "9.0.0"
            try sample.write()
            #expect(try await sample.missing().isEmpty)
            sample.versions["base"] = "2.1.0"
            try sample.write()
            let missing = try await sample.missing()
            #expect(missing["shop"] == "package base changed: 2.0.0 → 2.1.0")
            #expect(missing["base"] == "its version changed: 2.0.0 → 2.1.0")
            #expect(missing["tools"] == nil)
        }
    }

    @Test("Xcode, the configuration, more products and a new optional package need new files")
    func inputs() async throws {
        let sample = try PackageProject()
        try await sample.inside {
            try await sample.storeAll()
            #expect(try await sample.missing("Debug")["tools"] == "not compiled for this configuration yet")
            sample.shopProducts = ["Shop", "ShopKit"]
            try sample.write()
            #expect(try await sample.missing()["shop"] == "used products changed")
            sample.shopProducts = ["Shop"]
            sample.versions["optional"] = "1.0.0"
            try sample.write()
            #expect(try await Set(sample.missing().keys) == ["shop", "optional", "unused"])
            sample.versions["optional"] = nil
            sample.xcode = "28"
            try sample.write()
            #expect(try await sample.missing()["tools"] == "Xcode changed")
        }
    }

    @Test("A file must hold all products that other packages need")
    func neededProducts() async throws {
        let sample = try PackageProject()
        try await sample.inside {
            try await sample.store("shop", products: ["Shop"], needs: ["base": ["Base", "Deep"]], closure: ["base"])
            try await sample.store("base", products: ["Base"])
            try await sample.store("tools", products: ["Tools"])
            #expect(try await sample.prebuilds().plan().missing.contains("base"))
            try await sample.store("base", products: ["Base", "Deep"])
            #expect(try await sample.prebuilds().plan().missing.isEmpty)
        }
    }

    @Test("What can't be prebuilt is remembered, and keeps the source of what its macros need")
    func skipped() async throws {
        let sample = try PackageProject()
        try await sample.inside {
            try await sample.store("shop", products: ["Shop"], fromSource: ["base"], skip: "it has macros")
            try await sample.store("tools", products: ["Tools"])
            let plan = try await sample.prebuilds().plan()
            #expect(plan.missing.isEmpty && plan.reused == ["tools"] && plan.notes.count == 1)
            #expect(plan.units.first { $0.name == "shop" }?.skipReason == "it has macros")
            #expect(plan.units.first { $0.name == "base" }?.skipReason == "shop needs its source")
        }
    }

    // MARK: - Graph

    private func manifest(_ json: String) throws -> SwiftPackageManifest {
        try JSONDecoder().decode(SwiftPackageManifest.self, from: Data(json.utf8))
    }

    private func dependency(_ name: String, traits: String = #"[{"name":"default"}]"#) -> String {
        #"{"sourceControl":[{"identity":"\#(name)","location":{"remote":[{"urlString":"https://example.com/\#(name).git"}]},"requirement":{"range":[{"lowerBound":"1.0.0","upperBound":"2.0.0"}]},"traits":\#(traits)}]}"#
    }

    @Test("Only what the app uses on iOS is followed, with macros and conditions")
    func graph() throws {
        let a = try manifest(#"""
        {"name":"A","products":[{"name":"A","targets":["A"],"type":{"library":["automatic"]}},{"name":"Other","targets":["Other"],"type":{"library":["automatic"]}},
        {"name":"Dynamic","targets":["C"],"type":{"library":["dynamic"]}},{"name":"tool","targets":["T"],"type":{"executable":null}}],
        "dependencies":[\#(dependency("b")),\#(dependency("syntax")),\#(dependency("linux")),\#(dependency("fast"))],
        "traits":[{"name":"default","enabledTraits":["On"]},{"name":"On","enabledTraits":[]},{"name":"Off","enabledTraits":[]}],
        "targets":[
        {"name":"A","type":"regular","dependencies":[{"byName":["C",null]},{"product":["B","b",null,null]},
         {"product":["L","linux",null,{"platformNames":["linux"]}]},{"product":["F","fast",null,{"platformNames":[],"traits":["Off"]}]}],
         "settings":[{"tool":"linker","kind":{"linkedFramework":{"_0":"UIKit"}},"condition":{"platformNames":["ios"]}},{"tool":"linker","kind":{"unsafeFlags":{"_0":["-x"]}}}]},
        {"name":"C","type":"regular","dependencies":[],"resources":[{"path":"r","rule":{"process":{"localization":"base"}}},{"path":"s","rule":{"copy":{}}}]},
        {"name":"Other","type":"regular","dependencies":[{"target":["M",null]}]},
        {"name":"M","type":"macro","dependencies":[{"product":["Syntax","syntax",null,null]}]},{"name":"T","type":"executable","dependencies":[]}]}
        """#)
        #expect(a.targets[0].settings?.map(\.value) == ["UIKit", nil])
        #expect(a.targets[1].resources == [.init(path: "r", rule: "process", localization: "base"), .init(path: "s", rule: "copy")])
        #expect(a.dependencies[0].url == "https://example.com/b.git" && !a.dependencies[0].hasOwnTraits)

        var graph = SwiftPackageGraph(manifests: ["a": a])
        graph.add(product: "A", of: "a")
        #expect(graph.uses["a"] == .init(products: ["A"], targets: ["A", "C"], needs: ["b": ["B"]]))
        #expect(graph.uses["b"]?.products == ["B"] && graph.uses.count == 2)
        graph.add(product: "Other", of: "a")
        #expect(graph.uses["a"]?.skipReason == "it has macros" && graph.uses["a"]?.fromSource == ["syntax"])
        #expect(graph.closure(of: "a") == ["a", "b", "syntax", "linux", "fast"])

        var dynamic = SwiftPackageGraph(manifests: ["a": a])
        dynamic.add(product: "Dynamic", of: "a")
        #expect(dynamic.uses["a"]?.skipReason == "it is a dynamic library")
        dynamic.add(product: "Nothing", of: "a")
        #expect(dynamic.unknown == ["Nothing"])
    }

    @Test("Plugins, renamed modules and chosen traits keep the source")
    func special() throws {
        let a = try manifest(#"""
        {"name":"A","products":[{"name":"A","targets":["A"],"type":{"library":["automatic"]}},{"name":"R","targets":["R"],"type":{"library":["automatic"]}}],
        "dependencies":[\#(dependency("lint")),\#(dependency("b", traits: "[]"))],
        "targets":[{"name":"A","type":"regular","dependencies":[{"product":["B","b",null,null]}],"pluginUsages":[{"plugin":["Lint","lint"]}]},
        {"name":"R","type":"regular","dependencies":[{"product":["B","b",{"X":"Y"},null]}]}]}
        """#)
        var graph = SwiftPackageGraph(manifests: ["a": a])
        graph.add(product: "A", of: "a")
        #expect(graph.uses["a"]?.skipReason == "it is compiled with a plugin" && graph.uses["a"]?.fromSource == ["lint", "b"])
        var renamed = SwiftPackageGraph(manifests: ["a": a])
        renamed.add(product: "R", of: "a")
        #expect(renamed.uses["a"]?.skipReason == "it renames modules of B")
    }

    // MARK: - Compile and use

    @Test("The way of compiling changes only together with the recipe version")
    func recipe() async throws {
        let folder = URL(fileURLWithPath: "/w")
        let arguments = SwiftPackagePrebuilds.compileArguments(destination: "iOS", configuration: "Release", derived: folder, sourcePackages: folder)
        // Raise SwiftPackagePrebuilds.recipeVersion if the compiled packages change, then update the value.
        #expect("\(SwiftPackagePrebuilds.recipeVersion) \(DigestBuilder.digest(arguments.joined(separator: " ")).prefix(16))" == "1 c7c56b6b4ae46227")
        let sample = try PackageProject()
        let prebuilds = try await sample.prebuilds()
        let manifest = prebuilds.manifestToCompile(prebuilds.project.products, sdkVersion: "27.2")
        #expect(manifest.contains(#".package(url: "https://example.com/Shop.git", exact: "1.0.0"),"#) && manifest.contains(#".product(name: "Tools", package: "tools"),"#))
        #expect(!manifest.contains("Base") && !manifest.contains("Unused"))
    }

    @Test("A damaged file is compiled again, and what needs it isn't")
    func damaged() async throws {
        let sample = try PackageProject()
        try await sample.inside {
            try await sample.storeAll()
            let prebuilds = try await sample.prebuilds(), before = prebuilds.usablePlan()
            #expect(before.missing.isEmpty && before.reused == ["shop", "base", "tools"])
            #expect(before.needed == ["shop": ["Shop"], "base": ["Base"], "tools": ["Tools"]])
            let file = try #require(before.units.first { $0.name == "base" }?.fileName)
            try Data("x".utf8).write(to: prebuilds.folder.zip(file))
            let after = prebuilds.usablePlan()
            // `unused` too: only the file of `base` says whether something needs it.
            #expect(after.missing == ["base", "unused"] && after.reused == ["shop", "tools"])
            #expect(after.reusedUnits.map(\.name).sorted() == ["shop", "tools"])
        }
    }

    @Test("What stored packages depend on comes from their files")
    func storedClosure() {
        let graph = SwiftPackageGraph(manifests: [:], closures: ["shop": ["base", "optional"]])
        #expect(graph.closure(of: "shop") == ["shop", "base", "optional"])
    }

    @Test("The settings file for all Xcode builds counts, with those it includes")
    func settings() throws {
        let sample = try PackageProject(), file = sample.root.appendingPathComponent("Size.xcconfig")
        try sample.write("Size.xcconfig", "#include \"Base.xcconfig\"\nA = 1\n")
        try sample.write("Base.xcconfig", "#include? \"Size.xcconfig\"\nB = 1\n")
        let before = PrebuildToolchain.settings(file)
        #expect(before == PrebuildToolchain.settings(file))
        try sample.write("Base.xcconfig", "B = 2\n")
        #expect(before != PrebuildToolchain.settings(file))
    }

    @Test("The project's own workspace keeps its content, schemes and packages")
    func workspace() async throws {
        let sample = try PackageProject()
        try sample.write("App.xcworkspace/contents.xcworkspacedata", """
        <?xml version="1.0" encoding="UTF-8"?><Workspace version="1.0"><FileRef location="group:App.xcodeproj"></FileRef>
        <Group location="container:libs" name="Libs"><FileRef location="group:Kit/Kit.xcodeproj"></FileRef></Group></Workspace>
        """)
        try sample.write("App.xcworkspace/xcshareddata/xcschemes/App.xcscheme", "scheme")
        try FileManager.default.copyItem(
            at: SwiftPackageProject.resolvedFile(of: sample.container).deletingLastPathComponent(),
            to: sample.root.appendingPathComponent("App.xcworkspace/xcshareddata/swiftpm")
        )
        let project = try #require(try await SwiftPackageProject.load(sample.root.appendingPathComponent("App.xcworkspace")))
        #expect(project.products.keys.sorted() == ["shop", "tools"])
        let copy = sample.root.appendingPathComponent("work/App.xcworkspace")
        try SwiftPackageWorkspace.write(copy, for: project, packages: [URL(fileURLWithPath: "/p/Shop")])
        #expect(try SwiftPackageWorkspace.files(of: copy).map(\.path) == [
            sample.container.path, sample.root.path + "/libs/Kit/Kit.xcodeproj", "/p/Shop",
        ])
        #expect(try String(contentsOf: copy.appendingPathComponent("xcshareddata/xcschemes/App.xcscheme"), encoding: .utf8) == "scheme")
    }

    #if os(macOS) // They run Xcode's tools.
    @Test("A workspace holds the project and the prebuilt packages, which find each other. The project doesn't change")
    func place() async throws {
        let sample = try PackageProject()
        try await sample.inside {
            let line = #"    .package(url: "https://example.com/Base.git", "1.0.0"..<"3.0.0"), // base"#
            try await sample.store("shop", products: ["Shop"], needs: ["base": ["Base"]], closure: ["base"], manifest: line)
            try await sample.store("base", products: ["Base"], manifest: "base")
            let prebuilds = try await sample.prebuilds(), plan = prebuilds.plan()
            let before = try FileManager.default.subpathsOfDirectory(atPath: sample.container.path)
            func place(_ names: Set<String>) async throws -> (workspace: URL, shop: String) {
                let work = sample.root.appendingPathComponent("work")
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let workspace = try await prebuilds.place(plan.units.filter { names.contains($0.name) }, in: work, simulator: true)
                return (workspace, try String(contentsOf: work.appendingPathComponent("packages/Shop/Package.swift"), encoding: .utf8))
            }
            let both = try await place(["shop", "base"])
            #expect(both.shop == #"    .package(path: "../Base"),"#)
            #expect(try SwiftPackageWorkspace.files(of: both.workspace).map(\.lastPathComponent) == ["App.xcodeproj", "Base", "Shop"])
            #expect(try Data(contentsOf: SwiftPackageProject.resolvedFile(of: both.workspace)) == prebuilds.project.resolved)
            #expect(try await place(["shop"]).shop == line)
            let flags = #"cSettings: [.unsafeFlags(["-Bappitool-package-folder/appitool/Shop-1/appitool-sdk"])], linkerSettings: [.unsafeFlags(["-Lappitool-swift-libraries"])]"#
            let placed = SwiftPackagePacker.linking(flags, to: [:], at: .init(folder: "/A b/shop", sdk: "iphoneos", swiftLibraries: "/X y/swift"))
            #expect(placed == #"cSettings: [.unsafeFlags(["-B/A b/shop/appitool/Shop-1/iphoneos"])], linkerSettings: [.unsafeFlags(["-L/X y/swift"])]"#)
            #expect(try FileManager.default.subpathsOfDirectory(atPath: sample.container.path) == before)
        }
    }

    @Test("Packages in the project are part of the app, and what they use counts")
    func localPackage() async throws {
        let sample = try PackageProject()
        try sample.write("Core/Package.swift", """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(name: "Core", products: [.library(name: "Core", targets: ["Core"])],
            dependencies: [.package(url: "https://example.com/Base.git", from: "2.0.0")],
            targets: [.target(name: "Core", dependencies: [.product(name: "Base", package: "Base")])])
        """)
        sample.shopProducts = ["Shop"]
        sample.extra = """
        B = {isa = PBXFrameworksBuildPhase; buildActionMask = 1; files = ();};
        S3 = {isa = XCLocalSwiftPackageReference; relativePath = Core;};
        DC = {isa = XCSwiftPackageProductDependency; package = S3; productName = Core;};
        """
        try sample.write()
        let file = sample.container.appendingPathComponent("project.pbxproj")
        try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "(S1, S2)", with: "(S1, S2, S3)")
            .replacingOccurrences(of: "(D0, D9)", with: "(D0, D9, DC)").write(to: file, atomically: true, encoding: .utf8)
        let project = try #require(try await SwiftPackageProject.load(sample.container))
        #expect(project.products == ["shop": ["Shop"], "tools": ["Tools"], "base": ["Base"]])
    }

    @Test("An app build gets the workspace and its own checkouts. A dry run and a project without files change nothing")
    func use() async throws {
        let sample = try PackageProject()
        let restorer = TemporaryFileRestorer(enableSignalHandlers: false)
        let key = "swift-packages-\(UUID().uuidString)"
        func prepare(dryRun: Bool = false) async -> IOSPrebuildsUse? {
            await IOSPrebuildsUse.prepare(container: sample.container, key: key, configuration: "Release", restorer: restorer, dryRun: dryRun)
        }
        try await sample.inside {
            #expect(await prepare() == nil)
            let project = try #require(try await SwiftPackageProject.load(sample.container))
            let prebuilds = SwiftPackagePrebuilds(project: project, configuration: "Release", toolchain: try await .ios())
            let tools = try #require(project.pins.first { $0.identity == "tools" })
            let unit = PrebuildUnit(name: "tools", version: "3.0.0", inputs: prebuilds.shared + [tools.input], skipReason: nil)
            try sample.write("made/Package.swift", "")
            let zip = sample.root.appendingPathComponent("a.zip")
            let made = try await ProcessRunner.run("zip", arguments: ["-q", "-r", zip.path, "."], workingDirectory: sample.root.appendingPathComponent("made").path)
            try #require(made.isSuccess)
            try prebuilds.folder.store(zip, for: unit, swiftPackage: .init(products: ["Tools"], needs: [:], fromSource: [], skipReason: nil))

            #expect(await prepare(dryRun: true) == nil)
            #expect(!restorer.hasPendingBackups)
            let use = try #require(await prepare())
            #expect(use.files == [unit.fileName] && use.dependencies.map(\.name) == ["\(unit.fileName).zip"] && use.clone == nil)
            let containers = use.containers(workspace: nil, project: sample.container.path)
            #expect(containers.workspace?.hasSuffix("/App.xcworkspace") == true && containers.project == sample.container.path)
            #expect(use.sourcePackages("/usual", key: "k").hasSuffix("ios/k/SourcePackages-prebuilds"))
            let work = try #require(use.workspace).deletingLastPathComponent().path
            #expect(use.arguments == ["-onlyUsePackageVersionsFromResolvedFile", "SWIFT_INCLUDE_PATHS=$(inherited) \"\(work)/modules\""])
            use.recordUse(app: "app")
            #expect(PrebuildUsage.read(in: prebuilds.folder.url).apps(of: unit.fileName) == ["app"])
        }
        restorer.restoreAll()
        #expect(!FileManager.default.fileExists(atPath: FileManager.default.temporaryDirectory.appendingPathComponent("appitool-ios-\(key)").path))
    }
    #endif
}
