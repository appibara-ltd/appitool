import ArgumentParser
import Foundation
import Rainbow

struct PrebuildsBuildCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "build",
        abstract: "Compiles the libraries and Swift packages that are missing and stores them in ~/.appitool for later builds."
    )

    @Option(name: .shortAndLong, help: "Platform to compile for: ios or android (defaults to both; ios needs macOS).")
    var platform: PrebuildPlatform?

    @OptionGroup var projectOptions: PrebuildsProjectOptions

    @Option(name: .long, help: BuildAndroidCommand.maxWorkersHelp)
    var maxWorkers: Int?

    @Flag(name: .long, inversion: .prefixedNo, help: "Suppress the output of Gradle and Xcode.")
    var silent: Bool = true

    @Flag(name: .long, help: "Show what would be compiled without doing it.")
    var dryRun: Bool = false

    func validate() throws {
        if let maxWorkers, maxWorkers < 1 {
            throw ValidationError("--max-workers must be at least 1, got \(maxWorkers).")
        }
    }

    func execute() async throws {
        let workers = try BuildAndroidCommand.resolveMaxWorkers(maxWorkers)
        let project = try await projectOptions.project(platform)
        let builds = try projectOptions.variants(PrebuildsCheckCommand.platforms(requested: platform, project: project), root: project.root)
        let excluded = project.excludedLibraries
        var failures: [any Error] = []
        for (platform, variant) in builds {
            // The others don't depend on it.
            do {
                if let reactNative = project.reactNative {
                    switch platform {
                    case .android: try await buildAndroid(reactNative, variant: variant, libraries: project.libraries, excluded: excluded, workers: workers)
                    case .ios: try await buildIOS(reactNative, variant: variant, libraries: project.libraries, excluded: excluded)
                    }
                }
            } catch { failures.append(error) }
            do {
                if platform == .ios, let packages = project.swiftPackages {
                    try await buildSwiftPackages(packages, configuration: variant.configuration, exclude: project.excludedPackages)
                }
            } catch { failures.append(error) }
        }
        for failure in failures.dropLast() where !(failure is ExitCode) { Log("🔴 \(failure.localizedDescription)".red) }
        if let last = failures.last { throw last }
    }

    private func buildAndroid(
        _ project: ReactNativePrebuilds, variant: PrebuildVariant, libraries: [ReactNativePrebuilds.Library], excluded: Set<String>, workers: Int?
    ) async throws {
        let prebuilds = try AndroidPrebuilds(project: project)
        try await build(
            .android, variant: variant, project: project, libraries: libraries, excluded: excluded, toolchain: .android(), folder: prebuilds.folder, app: prebuilds.app,
            setup: prebuilds.missingSetup.map { ($0, AndroidPrebuilds.setupHint) }
        ) { missing, units, work in
            let result = try await prebuilds.compile(missing, of: units, work: work, variant: variant, maxWorkers: workers, silent: silent)
            return (result.files, Self.failure(in: result.output.stdout))
        }
    }

    private func buildIOS(
        _ project: ReactNativePrebuilds, variant: PrebuildVariant, libraries: [ReactNativePrebuilds.Library], excluded: Set<String>
    ) async throws {
        let prebuilds = IOSPrebuilds(project: project)
        try await build(
            .ios, variant: variant, project: project, libraries: libraries, excluded: excluded, toolchain: .ios(), folder: prebuilds.folder, app: Self.iosApp(project.root.appendingPathComponent("ios"), fallback: project.root.lastPathComponent),
            setup: prebuilds.missingSetup.map { ($0, IOSPrebuilds.setupHint) }
        ) { missing, units, work in
            Log("   Clone: \(work.path)".dim)
            let clone = try prebuilds.cloneToCompile(in: work.appendingPathComponent("project"))
            let result = try await prebuilds.compile(
                missing, of: units, libraries: libraries, clone: clone, work: clone.folder.deletingLastPathComponent(),
                configuration: variant.configuration, silent: silent
            )
            return (result.files, Self.xcodeFailure(in: result.failures))
        }
    }

    /// Name of the app in `usage.json`, the same as its folder in `~/.appitool/ios`.
    private static func iosApp(_ folder: URL, fallback: String) async -> String {
        let identifiers = try? await XCodeTasks.getIosIdentifiers(workspaceRoot: folder)
        return AppitoolPaths.projectKey(identifier: identifiers?.bundleId, fallback: fallback)
    }

    /// Xcode compiles the missing packages in one build, with the stored ones in place of their source.
    private func buildSwiftPackages(_ project: SwiftPackageProject, configuration: String, exclude: Set<String>) async throws {
        let prebuilds = SwiftPackagePrebuilds(project: project, configuration: configuration, toolchain: try await .ios())
        let plan = dryRun ? prebuilds.plan(exclude: exclude) : prebuilds.usablePlan(exclude: exclude)
        PrebuildsCheckCommand.log(
            PrebuildsCheckCommand.report(.ios, variant: PrebuildVariant(configuration: configuration, flavor: nil), units: plan.units, folder: prebuilds.folder),
            subject: "Swift packages"
        )
        guard !plan.missing.isEmpty else {
            Log("🟢 Nothing to compile.".green)
            return
        }
        if dryRun {
            Log("🟡 [Dry Run] Would compile \(Self.packages(plan.missing.count)) into \(prebuilds.folder.url.path)".yellow)
            return
        }
        let restorer = TemporaryFileRestorer()
        defer { restorer.restoreAll() }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("appitool-prebuilds-\(UUID().uuidString)")
        restorer.removeOnRestore(work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        Log("\n🔨 Compiling the Swift packages for iOS, \(configuration)...".bold)
        let start = Date()
        let app = await Self.iosApp(project.container.deletingLastPathComponent(), fallback: project.container.deletingPathExtension().lastPathComponent)
        let compiled = try await prebuilds.compile(
            // Builds with stored packages have a folder of their own, because Xcode removes the source they don't need.
            plan, sourcePackages: plan.reused.isEmpty
                ? AppitoolPaths.iosSourcePackagesDirectory(target: app) : AppitoolPaths.iosPrebuildsSourcePackagesDirectory(target: app), work: work, silent: silent
        )
        for package in compiled { try prebuilds.folder.store(package.file, for: package.unit, swiftPackage: package.content) }
        try PrebuildUsage.add(compiled.map(\.unit.fileName), app: app, in: prebuilds.folder.url)

        let withApp = compiled.filter { $0.content.skipReason != nil }
        Log("🟢 Compiled \(Self.packages(compiled.count - withApp.count)) in \(Int(Date().timeIntervalSince(start))) s into \(prebuilds.folder.url.path)".green.bold)
        for package in withApp { Log("   With the app: ".dim + package.unit.name + "  " + (package.content.skipReason ?? "").dim) }
    }

    static func packages(_ number: Int) -> String { "\(number) Swift \(number == 1 ? "package" : "packages")" }

    /// Compiles what is missing with `compile` and stores it.
    private func build(
        _ platform: PrebuildPlatform, variant: PrebuildVariant, project: ReactNativePrebuilds, libraries: [ReactNativePrebuilds.Library],
        excluded: Set<String>, toolchain: PrebuildToolchain, folder: PrebuildFolder, app: String, setup: (missing: String, hint: String)?,
        compile: (_ missing: [PrebuildUnit], _ units: [PrebuildUnit], _ work: URL) async throws -> (files: [String: URL], failure: String)
    ) async throws {
        let units = try await project.units(platform, libraries: libraries, toolchain: toolchain, variant: variant, exclude: excluded)
        let report = PrebuildsCheckCommand.report(platform, variant: variant, units: units, folder: folder)
        PrebuildsCheckCommand.log(report)
        if let setup {
            Log("🟡 Builds can't use the libraries yet: \(setup.missing).".yellow)
            Log("   💡 \(setup.hint)")
        }
        let names = Set(report.libraries.filter { $0.status == .missing }.map(\.name))
        let missing = units.filter { names.contains($0.name) }
        guard !missing.isEmpty else {
            Log("🟢 Nothing to compile.".green)
            return
        }
        if dryRun {
            Log("🟡 [Dry Run] Would compile \(Self.count(missing.count)) into \(folder.url.path)".yellow)
            return
        }

        let restorer = TemporaryFileRestorer()
        defer { restorer.restoreAll() }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("appitool-prebuilds-\(UUID().uuidString)")
        restorer.removeOnRestore(work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        Log("\n🔨 Compiling \(Self.count(missing.count)) for \(platform == .ios ? "iOS" : "Android"), \(variant.gradleName)...".bold)
        let start = Date()
        let result = try await compile(missing, units, work)

        // Something may have changed the project meanwhile. Then nobody knows what a file was compiled from.
        guard let now = ReactNativePrebuilds(root: project.root) else {
            throw CommandError("The installed packages are gone. Nothing was stored.")
        }
        let after = try await now.units(platform, libraries: libraries, toolchain: toolchain, variant: variant, exclude: excluded)
        let current = Set(after.map(\.fileName))
        let changed = missing.filter { result.files[$0.name] != nil && !current.contains($0.fileName) }
        var stored: [PrebuildUnit] = []
        for unit in missing where current.contains(unit.fileName) {
            guard let file = result.files[unit.name] else { continue }
            try folder.store(file, for: unit)
            stored.append(unit)
        }
        try PrebuildUsage.add(stored.map(\.fileName), app: app, in: folder.url)

        let failed = missing.filter { result.files[$0.name] == nil }
        if !stored.isEmpty {
            Log("🟢 Compiled \(Self.count(stored.count)) in \(Int(Date().timeIntervalSince(start))) s into \(folder.url.path)".green.bold)
        }
        if !failed.isEmpty, silent { Log(result.failure) }
        guard failed.isEmpty, changed.isEmpty else {
            if !changed.isEmpty {
                Log("🔴 Not stored, because their files changed while compiling: \(changed.map(\.name).joined(separator: ", "))".red)
            }
            guard !failed.isEmpty else { throw ExitCode.failure }
            throw CommandError(
                "\(Self.count(failed.count)) could not be compiled: \(failed.map(\.name).joined(separator: ", "))",
                hint: "App builds still work and compile them with the app. Run again with --no-silent for the whole output."
            )
        }
    }

    /// The compilers' errors, once each: devices and simulators usually fail in the same way.
    static func xcodeFailure(in outputs: [String]) -> String {
        var seen: Set<Substring> = []
        let errors = outputs.joined(separator: "\n").split(separator: "\n").filter { $0.contains("error: ") && seen.insert($0).inserted }
        return errors.isEmpty ? String((outputs.last ?? "").suffix(4000)) : errors.prefix(20).joined(separator: "\n")
    }

    /// The compilers' errors and Gradle's explanation, without the steps before it.
    static func failure(in output: String) -> String {
        guard let start = output.range(of: "FAILURE:") else { return String(output.suffix(4000)) }
        let errors = output[..<start.lowerBound].split(separator: "\n").filter { $0.hasPrefix("e: ") || $0.contains(": error: ") }
        let explanation = output[start.lowerBound...].components(separatedBy: "\n* Try:").first ?? ""
        return (errors.prefix(20).map(String.init) + [String(explanation.prefix(4000))]).joined(separator: "\n")
    }

    static func count(_ number: Int) -> String { "\(number) \(number == 1 ? "library" : "libraries")" }
}
