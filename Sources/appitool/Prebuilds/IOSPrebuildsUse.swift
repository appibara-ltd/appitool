import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// `--prebuilds` of an iOS app build. A React Native app is built in a temporary clone of the project, with the libraries
/// that exist. Prebuilt Swift packages need no clone: a temporary workspace holds them and the project.
struct IOSPrebuildsUse {
    private(set) var clone: ProjectClone?
    private(set) var workspace: URL?
    /// Files that are in the app.
    private(set) var files: [String] = []
    /// Other stored files this build has read.
    private var notes: [String] = []
    private(set) var dependencies: [BuildProvenance.PrebuiltFile] = []

    /// Prebuilt files only save time, so a problem with them is shown, and the app is built without them.
    /// - Parameters:
    ///   - container: the workspace or project to build.
    ///   - configuration: the one the app is built with.
    ///   - key: folder of the app in `~/.appitool/ios`.
    ///   - simulator: whether the app is built for the simulator.
    ///   - dryRun: only shows what would be used.
    static func prepare(
        container: URL, key: String, configuration: String, restorer: TemporaryFileRestorer, simulator: Bool = false, dryRun: Bool = false
    ) async -> IOSPrebuildsUse? {
        let work = Work(key: key, restorer: restorer)
        var use = IOSPrebuildsUse()
        var isReactNative = false
        do {
            isReactNative = try await use.addLibraries(container: container, configuration: configuration, work: work, dryRun: dryRun)
        } catch {
            log("Prebuilt libraries", error)
        }
        do {
            let container = use.clone?.url(of: container) ?? container
            let hasPackages = try await use.addPackages(
                container: container, configuration: configuration, work: work, simulator: simulator, dryRun: dryRun
            )
            if !isReactNative, !hasPackages {
                log("Prebuilt libraries", CommandError("this project has neither installed React Native packages nor resolved Swift packages"))
            }
        } catch {
            log("Prebuilt Swift packages", error)
        }
        return use.clone == nil && use.workspace == nil ? nil : use
    }

    /// - Returns: whether this is a React Native project.
    private mutating func addLibraries(container: URL, configuration: String, work: Work, dryRun: Bool) async throws -> Bool {
        let ios = container.resolvingSymlinksInPath().deletingLastPathComponent()
        guard ios.lastPathComponent == "ios", let project = ReactNativePrebuilds(root: ios.deletingLastPathComponent()),
              FileManager.default.fileExists(atPath: ios.appendingPathComponent("Podfile").path) else { return false }
        let prebuilds = IOSPrebuilds(project: project)
        if let missing = prebuilds.missingSetup { throw CommandError(missing, hint: IOSPrebuilds.setupHint) }

        let variant = try PrebuildVariant.resolve(.ios, configuration: configuration, flavor: nil, root: project.root)
        let libraries = try await project.libraries()
        let units = try await project.units(.ios, libraries: libraries, toolchain: .ios(), variant: variant)
        let reused = dryRun ? prebuilds.folder.stored(units) : prebuilds.folder.usable(units)
        PrebuildServer.logPlan(units, reused: reused.count, command: "appitool prebuilds build -p ios\(variant.options)")
        // Also without a file of ours: the project's own pods can have a patched library from the server.
        guard !dryRun else { return true }
        let names = reused.map(\.fileName)
        let own = try prebuilds.folder.dependencies(names)

        try work.start()
        Log("   Clone:       ".dim + work.folder.path.dim)
        let clone = try prebuilds.cloneToBuild(in: work.folder.appendingPathComponent("project"))
        Log("📦 Installing pods in the clone...".dim)
        let downloaded = try await prebuilds.install(
            reused, server: project.serverCandidates(units), libraries: libraries, clone: clone, work: work.folder
        )
        PrebuildServer.log(downloaded)
        self.clone = clone
        files += names
        dependencies += own + downloaded.map(\.dependency)
        return true
    }

    /// - Returns: whether the project has Swift packages from elsewhere.
    private mutating func addPackages(
        container: URL, configuration: String, work: Work, simulator: Bool, dryRun: Bool
    ) async throws -> Bool {
        guard let project = try await SwiftPackageProject.load(container) else { return false }
        let prebuilds = SwiftPackagePrebuilds(project: project, configuration: configuration, toolchain: try await .ios())
        let plan = dryRun ? prebuilds.plan() : prebuilds.usablePlan()
        Log("   Packages:    ".dim + "\(plan.reused.count) reused, \(plan.missing.count) missing, \(plan.units.count - plan.reused.count - plan.missing.count) with the app".bold)
        if !plan.missing.isEmpty {
            let option = configuration.lowercased() == "release" ? "" : " -c \(configuration)"
            Log("   💡 Missing Swift packages are compiled with the app. Prepare them with 'appitool prebuilds build -p ios\(option)'.".dim)
        }
        let reused = plan.reusedUnits
        guard !dryRun, !reused.isEmpty else { return true }
        let names = reused.map(\.fileName)
        let own = try prebuilds.folder.dependencies(names)
        try work.start()
        workspace = try await prebuilds.place(reused, in: work.folder, simulator: simulator)
        files += names
        notes = plan.notes
        dependencies += own
        return true
    }

    private static func log(_ subject: String, _ error: any Error) {
        Log("🟡 \(subject) aren't used: \(error.localizedDescription). The app is built as without --prebuilds.".yellow)
        if let hint = (error as? CommandError)?.hint { Log("   💡 \(hint)") }
    }

    /// The temporary folder. It has the same path each time, so that paths in the derived data stay valid.
    private final class Work {
        let folder: URL
        private let key: String
        private let restorer: TemporaryFileRestorer
        private var isStarted = false

        init(key: String, restorer: TemporaryFileRestorer) {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("appitool-ios-\(key)")
            (self.key, self.restorer) = (key, restorer)
        }

        func start() throws {
            guard !isStarted else { return }
            try IOSPrebuildsUse.lock(AppitoolPaths.platformDirectory("ios").appendingPathComponent(key))
            restorer.removeOnRestore(folder)
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            isStarted = true
        }
    }

    /// Until the command ends. A second build of the app would delete the clone of the first.
    private static func lock(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.path, O_RDONLY)
        guard descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            if descriptor >= 0 { close(descriptor) }
            throw CommandError("another build of this app with --prebuilds is running")
        }
    }

    /// What to give to Xcode in place of the project's own workspace or project.
    func containers(workspace: String?, project: String?) -> (workspace: String?, project: String?) {
        func path(_ original: String?) -> String? {
            original.flatMap { path in clone.map { $0.url(of: URL(fileURLWithPath: path))?.path } ?? path }
        }
        guard let own = self.workspace else { return (path(workspace), path(project)) }
        // Xcode builds the workspace. The app's scheme is looked up in its project.
        let companion = workspace.map { URL(fileURLWithPath: $0).deletingPathExtension().appendingPathExtension("xcodeproj").path }
            .flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        return (own.path, path(project ?? companion))
    }

    /// Checkouts and arguments of a build with prebuilt Swift packages.
    func sourcePackages(_ usual: String, key: String) -> String {
        workspace == nil ? usual : AppitoolPaths.iosPrebuildsSourcePackagesDirectory(target: key).path
    }
    var arguments: [String] {
        guard let workspace else { return [] }
        return ["-onlyUsePackageVersionsFromResolvedFile", SwiftPackagePrebuilds.moduleSetting(in: workspace.deletingLastPathComponent())]
    }

    func recordUse(app: String) {
        try? PrebuildUsage.add(
            files + notes, app: app, in: AppitoolPaths.prebuildsDirectory(platform: PrebuildPlatform.ios.rawValue)
        )
    }
}
