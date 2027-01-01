import Foundation

/// What a stored Swift package holds. It answers later what the package needs, without downloading it.
struct SwiftPackageContent: Codable, Equatable, Sendable {
    /// Products that are in the file.
    let products: [String]
    /// Products of other packages it needs, by package.
    let needs: [String: [String]]
    /// Packages that must be compiled with the app because of this one.
    let fromSource: [String]
    /// Set when the package itself is compiled with the app. Its file is empty then.
    let skipReason: String?
}

/// Which packages of a project are stored, and which must be compiled.
struct SwiftPackagePlan {
    var units: [PrebuildUnit] = []
    /// Stored files of packages compiled with the app. A build reads them too, so they count as used.
    var notes: [String] = []

    var reused: Set<String> = []
    var missing: Set<String> = []

    /// Products that the app and the stored packages need, by package.
    var needed: [String: Set<String>] = [:]
    /// The stored files that fit, also those of packages compiled with the app.
    var chosen: [String: PrebuildRecord] = [:]

    var reusedUnits: [PrebuildUnit] { units.filter { reused.contains($0.name) } }
}

/// Compiles the Swift packages of an app once, and gives them to later builds as packages with compiled code in them.
struct SwiftPackagePrebuilds {
    /// Raise it when appitool compiles or packs packages in another way.
    static let recipeVersion = 1
    static let productsLabel = "used products"

    let project: SwiftPackageProject
    let configuration: String
    /// Everything all packages are compiled with.
    let shared: [FingerprintInput]
    let folder: PrebuildFolder

    init(project: SwiftPackageProject, configuration: String, toolchain: PrebuildToolchain) {
        self.project = project
        self.configuration = configuration
        shared = toolchain.inputs + [
            FingerprintInput(label: "way of compiling", digest: "swift packages \(Self.recipeVersion)"),
            FingerprintInput(label: FingerprintInput.configuration, digest: configuration),
        ]
        folder = PrebuildFolder(url: AppitoolPaths.prebuildsDirectory(platform: PrebuildPlatform.ios.rawValue))
    }

    // MARK: - Plan

    private static let absent = DigestBuilder.digest("absent")

    static func input(products: Set<String>) -> FingerprintInput {
        FingerprintInput(label: productsLabel, digest: DigestBuilder.digest(products.sorted().joined(separator: "\n")))
    }

    /// A package fits when it was compiled from the same version, with the same versions of what it needs. The file says
    /// what that is, so nothing has to be downloaded to find out.
    func plan(exclude: Set<String> = []) -> SwiftPackagePlan {
        let pins = Dictionary(project.pins.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
        var current = Dictionary(shared.map { ($0.label, $0.digest) }, uniquingKeysWith: { first, _ in first })
        for pin in project.pins { current[pin.input.label] = pin.input.digest }
        let records = folder.records().filter { $0.swiftPackage != nil && $0.inputs.contains { $0.digest == configuration } }
        let fitting = Dictionary(grouping: records.filter { record in
            guard let pin = pins[record.name] else { return false }
            return record.inputs.contains(pin.input) && Set(shared).isSubset(of: record.inputs) && record.inputs.allSatisfy {
                $0.label == Self.productsLabel || $0.digest == current[$0.label] ?? Self.absent
            }
        }, by: \.name).mapValues { $0.sorted { $0.createdAt > $1.createdAt } }

        var needed = project.products.filter { pins[$0.key] != nil }
        var fromSource = project.fromSource
        var chosen: [String: PrebuildRecord] = [:]
        while true {
            let before = needed
            for (identity, products) in before {
                chosen[identity] = fitting[identity]?.first { products.isSubset(of: $0.swiftPackage?.products ?? []) }
                guard let content = chosen[identity]?.swiftPackage else { continue }
                for (package, products) in content.needs where pins[package] != nil { needed[package, default: []].formUnion(products) }
                for package in content.fromSource where fromSource[package] == nil { fromSource[package] = "\(identity) needs its source" }
            }
            if needed == before { break }
        }
        let isComplete = needed.keys.allSatisfy { chosen[$0] != nil || fromSource[$0] != nil }

        var plan = SwiftPackagePlan(needed: needed, chosen: chosen)
        for pin in project.pins {
            let id = pin.identity
            func unit(_ inputs: [FingerprintInput], skip: String? = nil) -> PrebuildUnit {
                PrebuildUnit(name: id, version: pin.shownVersion, inputs: inputs, skipReason: skip)
            }
            let record = needed[id] == nil ? fitting[id]?.first : chosen[id]
            let reason = exclude.contains(id) ? "excluded with --exclude"
                : fromSource[id] ?? record?.swiftPackage?.skipReason
                ?? (needed[id] == nil && isComplete ? "the app doesn't use it" : nil)
            if let reason {
                plan.units.append(unit([pin.input], skip: reason))
                if let record { plan.notes.append(record.fileName) }
            } else if let record {
                plan.units.append(unit(record.inputs))
                plan.reused.insert(id)
            } else {
                // What it needs is known only from an older file. That is enough to tell what changed.
                let older = records.filter { $0.name == id }.max { $0.createdAt < $1.createdAt }
                let packages = (older?.inputs ?? []).filter { $0.version != nil || $0.digest == Self.absent }.map(\.label)
                let others = project.pins.filter { packages.contains($0.input.label) && $0.identity != id }.map(\.input)
                let absent = packages.filter { current[$0] == nil }.map { FingerprintInput(label: $0, digest: Self.absent) }
                let products = needed[id].map { Self.input(products: $0) } ?? older?.inputs.first { $0.label == Self.productsLabel }
                plan.units.append(unit(shared + [pin.input, products ?? Self.input(products: [])] + others + absent))
                plan.missing.insert(id)
            }
        }
        return plan
    }

    /// A plan with files that are intact. Without a damaged one, others may need more from the rest, so the plan is made again.
    func usablePlan(exclude: Set<String> = []) -> SwiftPackagePlan {
        var plan = plan(exclude: exclude)
        for _ in project.pins {
            if folder.usable(plan.reusedUnits).count == plan.reused.count { break }
            plan = self.plan(exclude: exclude)
        }
        return plan
    }

    // MARK: - Compile

    struct Compiled {
        let unit: PrebuildUnit
        let content: SwiftPackageContent
        let file: URL
    }

    /// Compiles and packs the packages that `plan` has no file for. The stored ones take the place of their source, as in app builds.
    /// - Parameter sourcePackages: where Xcode keeps the packages it downloads.
    func compile(_ plan: SwiftPackagePlan, sourcePackages: URL, work: URL, silent: Bool) async throws -> [Compiled] {
        let fm = FileManager.default
        let package = work.appendingPathComponent(Self.compiledProduct), derived = work.appendingPathComponent("derived")
        let workspace = work.appendingPathComponent("\(Self.compiledProduct).xcworkspace")
        try fm.createDirectory(at: package.appendingPathComponent("Sources/\(Self.compiledProduct)"), withIntermediateDirectories: true)
        try "".write(to: package.appendingPathComponent("Sources/\(Self.compiledProduct)/Empty.swift"), atomically: true, encoding: .utf8)
        let sdk = try await ProcessRunner.run("xcrun", arguments: ["--sdk", "iphoneos", "--show-sdk-version"])
        func write(_ products: [String: Set<String>]) throws {
            try manifestToCompile(products, sdkVersion: sdk.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
                .write(to: package.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        }
        func xcodebuild(_ arguments: [String]) async throws {
            let output = try await ProcessRunner.stream(
                "xcodebuild", arguments: ["-workspace", workspace.path] + arguments, style: silent ? .silent : .rawStdout
            )
            guard output.isSuccess else {
                throw CommandError("The Swift packages could not be compiled:\n\(PrebuildsBuildCommand.xcodeFailure(in: [output.stdout + output.stderr]))")
            }
        }

        // Only the source of a missing package says what it needs. A stored one that lacks some of that is compiled again.
        try write(project.products)
        let checkouts = sourcePackages.appendingPathComponent("checkouts")
        var stored = plan.reusedUnits, graph: SwiftPackageGraph
        while true {
            let folders = try await unpack(stored, in: work, simulator: false)
            try SwiftPackageWorkspace.write(workspace, content: [], resolved: project.resolved, packages: [package] + folders.values)
            try await xcodebuild(["-resolvePackageDependencies"] + Self.packageArguments(sourcePackages: sourcePackages))
            let sources = Dictionary(uniqueKeysWithValues: project.pins.compactMap { pin -> (String, URL)? in
                let folder = folders[pin.identity] ?? checkouts.appendingPathComponent(pin.name)
                return fm.fileExists(atPath: folder.path) ? (pin.identity, folder) : nil
            })
            let manifests = try await Self.concurrently(Array(sources)) { try await ($0.key, SwiftPackageManifest.read(package: $0.value, identity: $0.key)) }
            graph = SwiftPackageGraph(
                manifests: Dictionary(uniqueKeysWithValues: manifests),
                closures: Dictionary(uniqueKeysWithValues: stored.map { ($0.name, Self.packages(in: $0.inputs)) })
            )
            for (identity, products) in plan.needed { for product in products { graph.add(product: product, of: identity) } }
            let others = graph.uses.values.reduce(into: Set<String>()) { $0.formUnion($1.fromSource) }
            let count = stored.count
            stored.removeAll { others.contains($0.name) || !Self.holds(plan.chosen[$0.name], graph.uses[$0.name]) }
            if stored.count == count { break }
        }

        let missing = project.pins.filter { pin in
            guard let use = graph.uses[pin.identity] else { return false }
            return plan.missing.contains(pin.identity) || plan.chosen[pin.identity] != nil && !Self.holds(plan.chosen[pin.identity], use)
        }
        guard !missing.isEmpty else { return [] }
        // What the app takes from other packages isn't needed here. A package without a version can't be named twice.
        if missing.allSatisfy({ $0.version != nil }) {
            try write(Dictionary(uniqueKeysWithValues: missing.map { ($0.identity, graph.uses[$0.identity]?.products ?? []) }))
        }
        for simulator in [false, true] {
            if simulator { _ = try await unpack(stored, in: work, simulator: true) }
            try await xcodebuild(Self.compileArguments(
                destination: simulator ? "iOS Simulator" : "iOS", configuration: configuration, derived: derived, sourcePackages: sourcePackages
            ) + (stored.isEmpty ? [] : [Self.moduleSetting(in: work)]))
        }

        let builds = try ["iphoneos", "iphonesimulator"].map { try SwiftPackagePacker.Build(derived: derived, sdk: $0) }
        let fromSource = graph.uses.values.reduce(into: Set(project.fromSource.keys)) { $0.formUnion($1.fromSource) }
            .union(stored.flatMap { plan.chosen[$0.name]?.swiftPackage?.fromSource ?? [] })
        let packer = SwiftPackagePacker(graph: graph, pins: project.pins, builds: builds, checkouts: checkouts, work: work)
        var result: [Compiled] = []
        for pin in missing {
            guard let use = graph.uses[pin.identity], let manifest = graph.manifests[pin.identity] else { continue }
            let target = work.appendingPathComponent("packed/\(pin.name)")
            var reason = use.skipReason
            if reason == nil, !fromSource.contains(pin.identity) { reason = try await packer.pack(pin, use: use, manifest: manifest, to: target) }
            if reason != nil || !fm.fileExists(atPath: target.path) {
                try? fm.removeItem(at: target)
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                try (reason ?? "compiled with the app").write(to: target.appendingPathComponent("reason.txt"), atomically: true, encoding: .utf8)
            }
            let needed = graph.closure(of: pin.identity).subtracting([pin.identity])
            let unit = PrebuildUnit(name: pin.identity, version: pin.shownVersion, inputs: shared + [pin.input, Self.input(products: use.products)]
                + needed.sorted().map { identity in
                    project.pins.first { $0.identity == identity }?.input
                        ?? FingerprintInput(label: SwiftPackagePin.label(identity), digest: Self.absent)
                }, skipReason: nil)
            let zip = work.appendingPathComponent("\(unit.fileName).zip")
            let packed = try await ProcessRunner.run("zip", arguments: ["-q", "-r", "-y", "-X", zip.path, "."], workingDirectory: target.path)
            guard packed.isSuccess else { throw CommandError("\(pin.name) could not be packed: \(packed.stderr.suffix(1000))") }
            try fm.removeItem(at: target)
            result.append(Compiled(unit: unit, content: SwiftPackageContent(
                products: use.products.sorted(), needs: use.needs.mapValues { $0.sorted() }, fromSource: use.fromSource.sorted(), skipReason: reason
            ), file: zip))
        }
        return result
    }

    private static let compiledProduct = "AppitoolPackages"

    /// Whether a stored file has all products that are needed.
    private static func holds(_ record: PrebuildRecord?, _ use: SwiftPackageGraph.Use?) -> Bool {
        (use?.products ?? []).isSubset(of: record?.swiftPackage?.products ?? [])
    }

    /// Identities of the packages in a fingerprint.
    private static func packages(in inputs: [FingerprintInput]) -> Set<String> {
        let start = SwiftPackagePin.label("")
        return Set(inputs.filter { $0.label.hasPrefix(start) }.map { String($0.label.dropFirst(start.count)) })
    }

    /// A package that needs these products, so that Xcode compiles them without the app.
    func manifestToCompile(_ needed: [String: Set<String>], sdkVersion: String) -> String {
        let used = project.pins.filter { needed[$0.identity]?.isEmpty == false }
        let packages = used.map { pin in
            let version = pin.version.map { "exact: \(SwiftPackagePacker.quoted($0))" } ?? "revision: \(SwiftPackagePacker.quoted(pin.revision ?? ""))"
            return "    .package(url: \(SwiftPackagePacker.quoted(pin.location)), \(version)),"
        }
        let products = used.flatMap { pin in
            (needed[pin.identity] ?? []).sorted().map {
                "        .product(name: \(SwiftPackagePacker.quoted($0)), package: \(SwiftPackagePacker.quoted(pin.identity))),"
            }
        }
        let name = SwiftPackagePacker.quoted(Self.compiledProduct)
        return """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(name: \(name), platforms: [.iOS("\(sdkVersion)")], products: [.library(name: \(name), targets: [\(name)])], dependencies: [
        \(packages.joined(separator: "\n"))
        ], targets: [.target(name: \(name), dependencies: [
        \(products.joined(separator: "\n"))
        ])])

        """
    }

    /// Raise `recipeVersion` when a change here changes the result.
    static func compileArguments(destination: String, configuration: String, derived: URL, sourcePackages: URL) -> [String] {
        // The folder differs on each computer, and it would be in the app's texts.
        let clang = "$(inherited) -ffile-prefix-map=\(sourcePackages.path)=."
        return [
            "build", "-configuration", configuration, "-destination", "generic/platform=\(destination)", "-derivedDataPath", derived.path, "-quiet",
            "ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO",
            "OTHER_SWIFT_FLAGS=$(inherited) -file-prefix-map \(sourcePackages.path)=.",
            "OTHER_CFLAGS=\(clang)", "OTHER_CPLUSPLUSFLAGS=\(clang)",
            // As for the libraries of React Native: most of the size, and crash reports still have the names of functions.
            "GCC_GENERATE_DEBUGGING_SYMBOLS=NO",
            "CODE_SIGNING_ALLOWED=NO", "COMPILER_INDEX_STORE_ENABLE=NO",
        ] + packageArguments(sourcePackages: sourcePackages)
    }

    private static func packageArguments(sourcePackages: URL) -> [String] {
        ["-scheme", compiledProduct, "-clonedSourcePackagesDirPath", sourcePackages.path, "-onlyUsePackageVersionsFromResolvedFile"]
    }

    static func concurrently<Item: Sendable, Value: Sendable>(
        _ items: [Item], _ work: @escaping @Sendable (Item) async throws -> Value
    ) async throws -> [Value] {
        try await withThrowingTaskGroup(of: Value.self) { group in
            var open = items.makeIterator(), result: [Value] = []
            for _ in 0..<4 { if let item = open.next() { group.addTask { try await work(item) } } }
            while let value = try await group.next() {
                result.append(value)
                if let item = open.next() { group.addTask { try await work(item) } }
            }
            return result
        }
    }

    // MARK: - Use

    /// Unpacks the packages and makes a workspace with them and the project.
    /// - Parameter simulator: whether the app is built for the simulator.
    func place(_ units: [PrebuildUnit], in work: URL, simulator: Bool) async throws -> URL {
        let folders = try await unpack(units, in: work, simulator: simulator)
        let workspace = work.appendingPathComponent(project.container.deletingPathExtension().lastPathComponent + ".xcworkspace")
        try SwiftPackageWorkspace.write(workspace, for: project, packages: Array(folders.values))
        return workspace
    }

    /// Where Xcode finds the Swift modules of the unpacked packages.
    static func moduleSetting(in work: URL) -> String { "SWIFT_INCLUDE_PATHS=$(inherited) \"\(work.appendingPathComponent("modules").path)\"" }

    /// - Returns: the folders of the packages. Their Swift modules are all in one folder beside them.
    private func unpack(_ units: [PrebuildUnit], in work: URL, simulator: Bool) async throws -> [String: URL] {
        guard !units.isEmpty else { return [:] }
        let fm = FileManager.default
        let compiler = try await ProcessRunner.run("xcrun", arguments: ["--find", "swiftc"])
        guard compiler.isSuccess else { throw CommandError("Xcode's Swift compiler can't be found: \(compiler.stderr.suffix(500))") }
        let sdk = simulator ? "iphonesimulator" : "iphoneos"
        let libraries = URL(fileURLWithPath: compiler.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/\(sdk)").path
        let packages = work.appendingPathComponent("packages"), modules = work.appendingPathComponent("modules")
        try? fm.removeItem(at: packages)
        try? fm.removeItem(at: modules)
        try fm.createDirectory(at: modules, withIntermediateDirectories: true)
        let names = Dictionary(project.pins.map { ($0.identity, $0.name) }, uniquingKeysWith: { first, _ in first })
        let used = Set(units.map(\.name))
        var folders: [String: URL] = [:]
        for unit in units {
            let target = packages.appendingPathComponent(names[unit.name] ?? unit.name)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            let unpacked = try await ProcessRunner.run("unzip", arguments: ["-q", folder.zip(unit.fileName).path, "-d", target.path])
            guard unpacked.isSuccess else { throw CommandError("\(unit.fileName).zip can't be unpacked: \(unpacked.stderr.suffix(500))") }
            let manifest = target.appendingPathComponent("Package.swift")
            try SwiftPackagePacker.linking(
                try String(contentsOf: manifest, encoding: .utf8), to: names.filter { used.contains($0.key) },
                at: .init(folder: target.path, sdk: sdk, swiftLibraries: libraries)
            ).write(to: manifest, atomically: true, encoding: .utf8)
            let made = target.appendingPathComponent("\(SwiftPackagePacker.modules)/\(sdk)")
            for module in (try? fm.contentsOfDirectory(atPath: made.path)) ?? [] {
                try fm.moveItem(at: made.appendingPathComponent(module), to: modules.appendingPathComponent(module))
            }
            folders[unit.name] = target
        }
        return folders
    }
}
