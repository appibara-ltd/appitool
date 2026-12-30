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
            let overlay = dryRun ? nil : try prebuilds.overlay(units, work: work, restorer: restorer)
            let reused = dryRun ? prebuilds.folder.stored(units).count : overlay?.files.count ?? 0
            let withApp = units.count { $0.skipReason != nil }
            let missing = units.count - withApp - reused
            Log("   Prebuilds:   ".dim + "\(reused) reused, \(missing) missing, \(withApp) with the app".bold)
            if missing > 0 {
                Log("   💡 Missing libraries are compiled with the app. Prepare them with 'appitool prebuilds build -p android\(variant.options)'.".dim)
            }
            return overlay.map { AndroidPrebuildsUse(overlay: $0, prebuilds: prebuilds) }
        } catch {
            return notUsed(error.localizedDescription)
        }
    }

    private static func notUsed(_ reason: String, hint: String? = nil) -> AndroidPrebuildsUse? {
        Log("🟡 Prebuilt libraries aren't used: \(reason). Everything is compiled with the app.".yellow)
        if let hint { Log("   💡 \(hint)") }
        return nil
    }

    func recordUse() {
        try? PrebuildUsage.add(overlay.files, app: prebuilds.app, in: prebuilds.folder.url)
    }
}
