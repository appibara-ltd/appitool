import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// `--prebuilds` of an iOS app build: the app is built in a temporary clone of the project, with the files that exist.
struct IOSPrebuildsUse {
    let clone: ProjectClone
    let files: [String]
    let dependencies: [BuildProvenance.PrebuiltFile]
    private let folder: PrebuildFolder

    /// Prebuilt files only save time, so a problem with them is shown, and the app is built without them.
    /// - Parameters:
    ///   - container: the workspace or project to build.
    ///   - configuration: the one the app is built with.
    ///   - key: folder of the app in `~/.appitool/ios`.
    ///   - dryRun: only shows what would be used.
    static func prepare(
        container: URL, key: String, configuration: String, restorer: TemporaryFileRestorer, dryRun: Bool = false
    ) async -> IOSPrebuildsUse? {
        do {
            let ios = container.resolvingSymlinksInPath().deletingLastPathComponent()
            guard let project = ReactNativePrebuilds(root: ios.deletingLastPathComponent()),
                  FileManager.default.fileExists(atPath: ios.appendingPathComponent("Podfile").path),
                  ios.lastPathComponent == "ios" else { return notUsed("this isn't a React Native project with installed packages") }
            let prebuilds = IOSPrebuilds(project: project)
            if let missing = prebuilds.missingSetup { return notUsed(missing, hint: IOSPrebuilds.setupHint) }

            let variant = try PrebuildVariant.resolve(.ios, configuration: configuration, flavor: nil, root: project.root)
            let libraries = try await project.libraries()
            let units = try await project.units(.ios, libraries: libraries, toolchain: .ios(), variant: variant)
            let reused = dryRun ? prebuilds.folder.stored(units) : prebuilds.folder.usable(units)
            let withApp = units.count { $0.skipReason != nil }
            let missing = units.count - withApp - reused.count
            Log("   Prebuilds:   ".dim + "\(reused.count) reused, \(missing) missing, \(withApp) with the app".bold)
            if missing > 0 {
                Log("   💡 Missing libraries are compiled with the app. Prepare them with 'appitool prebuilds build -p ios\(variant.options)'.".dim)
            }
            guard !reused.isEmpty, !dryRun else { return nil }
            let files = reused.map(\.fileName)
            let dependencies = try prebuilds.folder.dependencies(files)

            // The same path each time, so that paths in the derived data stay valid.
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("appitool-ios-\(key)")
            try lock(AppitoolPaths.platformDirectory("ios").appendingPathComponent(key))
            restorer.removeOnRestore(work)
            try? FileManager.default.removeItem(at: work)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            Log("   Clone:       ".dim + work.path.dim)
            let clone = try prebuilds.cloneToBuild(in: work.appendingPathComponent("project"))
            Log("📦 Installing pods in the clone...".dim)
            try await prebuilds.install(reused, libraries: libraries, clone: clone, work: work)
            return IOSPrebuildsUse(clone: clone, files: files, dependencies: dependencies, folder: prebuilds.folder)
        } catch {
            return notUsed(error.localizedDescription)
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

    private static func notUsed(_ reason: String, hint: String? = nil) -> IOSPrebuildsUse? {
        Log("🟡 Prebuilt libraries aren't used: \(reason). Everything is compiled with the app.".yellow)
        if let hint { Log("   💡 \(hint)") }
        return nil
    }

    /// Where a workspace or project of the app is in the clone.
    func path(_ original: String?) -> String? {
        original.flatMap { clone.url(of: URL(fileURLWithPath: $0))?.path }
    }

    func recordUse(app: String) {
        try? PrebuildUsage.add(files, app: app, in: folder.url)
    }
}
