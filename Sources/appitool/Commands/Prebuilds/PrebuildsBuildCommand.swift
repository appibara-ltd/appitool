import ArgumentParser
import Foundation
import Rainbow

struct PrebuildsBuildCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "build",
        abstract: "Compiles the native libraries that are missing and stores them in ~/.appitool for later builds."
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
        let project = try projectOptions.project()
        let builds = try projectOptions.variants(PrebuildsCheckCommand.platforms(requested: platform, root: project.root), root: project.root)
        let libraries = try await project.libraries()
        var failures: [any Error] = []
        for (platform, variant) in builds {
            do {
                switch platform {
                case .android: try await buildAndroid(project, variant: variant, libraries: libraries, workers: workers)
                case .ios: try await buildIOS(project, variant: variant, libraries: libraries)
                }
            } catch {
                // The other platform doesn't depend on it.
                failures.append(error)
            }
        }
        for failure in failures.dropLast() where !(failure is ExitCode) { Log("🔴 \(failure.localizedDescription)".red) }
        if let last = failures.last { throw last }
    }

    private func buildAndroid(
        _ project: ReactNativePrebuilds, variant: PrebuildVariant, libraries: [ReactNativePrebuilds.Library], workers: Int?
    ) async throws {
        let prebuilds = try AndroidPrebuilds(project: project)
        try await build(
            .android, variant: variant, project: project, libraries: libraries, toolchain: .android(), folder: prebuilds.folder, app: prebuilds.app,
            setup: prebuilds.missingSetup.map { ($0, AndroidPrebuilds.setupHint) }
        ) { missing, units, work in
            let result = try await prebuilds.compile(missing, of: units, work: work, variant: variant, maxWorkers: workers, silent: silent)
            return (result.files, Self.failure(in: result.output.stdout))
        }
    }

    private func buildIOS(_ project: ReactNativePrebuilds, variant: PrebuildVariant, libraries: [ReactNativePrebuilds.Library]) async throws {
        let prebuilds = IOSPrebuilds(project: project)
        try await build(
            .ios, variant: variant, project: project, libraries: libraries, toolchain: .ios(), folder: prebuilds.folder, app: Self.iosApp(project),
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
    private static func iosApp(_ project: ReactNativePrebuilds) async -> String {
        let identifiers = try? await XCodeTasks.getIosIdentifiers(workspaceRoot: project.root.appendingPathComponent("ios"))
        return AppitoolPaths.projectKey(identifier: identifiers?.bundleId, fallback: project.root.lastPathComponent)
    }

    /// Compiles what is missing with `compile` and stores it.
    private func build(
        _ platform: PrebuildPlatform, variant: PrebuildVariant, project: ReactNativePrebuilds, libraries: [ReactNativePrebuilds.Library],
        toolchain: PrebuildToolchain, folder: PrebuildFolder, app: String, setup: (missing: String, hint: String)?,
        compile: (_ missing: [PrebuildUnit], _ units: [PrebuildUnit], _ work: URL) async throws -> (files: [String: URL], failure: String)
    ) async throws {
        let units = try await project.units(platform, libraries: libraries, toolchain: toolchain, variant: variant, exclude: projectOptions.excluded)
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
        let after = try await now.units(platform, libraries: libraries, toolchain: toolchain, variant: variant, exclude: projectOptions.excluded)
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
