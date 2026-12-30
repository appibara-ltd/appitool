import Foundation

/// `--prebuilds` of an Android app build: uses the files that exist and never compiles extra ones.
struct AndroidPrebuildsUse {
    let overlay: AndroidPrebuilds.Overlay
    let prebuilds: AndroidPrebuilds

    /// Prebuilt files only save time, so a problem with them is shown, and the app is built without them.
    /// - Parameter dryRun: only shows what would be used.
    static func prepare(
        projectDirectory: URL, configuration: String, flavor: String?, restorer: TemporaryFileRestorer, dryRun: Bool = false
    ) async -> AndroidPrebuildsUse? {
        do {
            // The folder with package.json, also when 'android' was given.
            let folders = [projectDirectory, projectDirectory.deletingLastPathComponent()]
            let root = folders.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("package.json").path) }
            guard let root, let project = ReactNativePrebuilds(root: root) else {
                return notUsed("this isn't a React Native project with installed packages")
            }
            let prebuilds = try AndroidPrebuilds(project: project)
            if let missing = prebuilds.missingSetup {
                return notUsed(missing, hint: AndroidPrebuilds.setupHint)
            }
            let variant = try PrebuildVariant.resolve(.android, configuration: configuration, flavor: flavor, root: project.root)
            let units = try await project.units(.android, libraries: try await project.libraries(), toolchain: .android(), variant: variant)
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("appitool-prebuilds-\(UUID().uuidString)")
            let server = project.serverCandidates(units)
            let overlay = dryRun ? nil : try prebuilds.overlay(units, server: server, work: work, restorer: restorer)
            let reused = dryRun ? prebuilds.folder.stored(units).count : overlay?.files.count ?? 0
            PrebuildServer.logPlan(units, reused: reused, command: "appitool prebuilds build -p android\(variant.options)")
            return overlay.map { AndroidPrebuildsUse(overlay: $0, prebuilds: prebuilds) }
        } catch {
            return notUsed(error.localizedDescription)
        }
    }

    private static func notUsed(_ reason: String, hint: String? = nil) -> AndroidPrebuildsUse? {
        Log("🟡 Prebuilt libraries aren't used: \(reason). The app is built as without --prebuilds.".yellow)
        if let hint { Log("   💡 \(hint)") }
        return nil
    }

    /// After the build.
    func recordUse() {
        try? PrebuildUsage.add(overlay.files, app: prebuilds.app, in: prebuilds.folder.url)
        PrebuildServer.log(PrebuildServer.read(overlay.serverFiles))
    }

    /// All files of the build that were compiled before it. Complete after the build.
    var dependencies: [BuildProvenance.PrebuiltFile] {
        overlay.dependencies + PrebuildServer.read(overlay.serverFiles).map(\.dependency)
    }
}
