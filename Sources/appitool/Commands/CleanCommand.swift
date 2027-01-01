import ArgumentParser
import Foundation
import Rainbow

struct CleanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "clean",
        abstract: "Cleans previously built archives/IPAs/AABs under ~/.appitool (iOS & Android), and optionally derived data, Swift package checkouts, downloaded store assets, and prebuilt libraries."
    )

    @Option(name: .shortAndLong, help: "Platform to clean (ios, android, or all). Defaults to all.")
    var platform: String = "all"

    @Flag(name: [.customLong("dd"), .long], help: "Also clean Xcode derived data directories and compilation caches (--compilation-cache) under ~/.appitool/ios.")
    var derivedData: Bool = false

    @Flag(name: [.customLong("ddo"), .long], help: "Only clean Xcode derived data directories and compilation caches without deleting build archives.")
    var derivedDataOnly: Bool = false

    @Flag(name: [.customLong("sp"), .long], help: "Also clean Swift package checkouts (SourcePackages) under ~/.appitool/ios. They are fetched again on the next build.")
    var sourcePackages: Bool = false

    @Flag(name: .long, help: "Also clean downloaded store assets under ~/.appitool/assets and the legacy ~/.appitool/screenshots (apple and apple-product-pages for ios, google and google-product-pages for android).")
    var assets: Bool = false

    @Flag(name: .long, help: "Also clean the native libraries that 'prebuilds build' stored. They are compiled again when needed.")
    var prebuilds: Bool = false

    @Option(name: .long, help: "With --prebuilds: only libraries that no app used for this many days.")
    var unusedFor: Int?

    @Option(name: .shortAndLong, help: "Clean everything of one app only, by bundle ID or package name: builds, derived data, caches, packages, store assets, and prebuilt libraries no other app uses. Keystores are kept.")
    var bundleId: String?

    @Flag(name: .long, help: "Preview items to be cleaned without deleting them.")
    var dryRun: Bool = false

    private enum ItemType: String {
        case build = "Build"
        case derivedData = "DerivedData"
        case compilationCache = "CompilationCache"
        case sourcePackages = "SourcePackages"
        case assets = "Assets"
        case prebuilds = "Prebuilds"
    }

    private struct CleanItem {
        let platform: String
        let url: URL
        let project: String
        let type: ItemType
        let size: Int64
        /// Set for a prebuilt library: its folder, which removes the library's files together.
        var prebuilds: PrebuildFolder? = nil
    }

    func validate() throws {
        if let unusedFor {
            guard prebuilds else { throw ValidationError("--unused-for needs --prebuilds.") }
            guard unusedFor > 0 else { throw ValidationError("--unused-for must be at least 1, got \(unusedFor).") }
        }
        if let bundleId {
            guard CLIValues.trimmedNonEmpty(bundleId) != nil else { throw ValidationError("--bundle-id is empty.") }
            guard !derivedDataOnly, unusedFor == nil else {
                throw ValidationError("--bundle-id cleans everything of the app; it can't be combined with --derived-data-only or --unused-for.")
            }
        }
        if derivedDataOnly, prebuilds { throw ValidationError("--prebuilds can't be combined with --derived-data-only.") }
    }

    /// Prebuilt libraries to remove: all, those unused for some days, or those only one app uses.
    static func prebuildsToClean(
        _ records: [PrebuildRecord], usage: PrebuildUsage, unusedFor days: Int?, app: String?, now: Date = Date()
    ) -> [PrebuildRecord] {
        records.filter { record in
            if let app { return usage.apps(of: record.fileName) == [app] }
            guard let days else { return true }
            let lastUse = max(usage.lastUse(of: record.fileName) ?? record.createdAt, record.createdAt)
            return now.timeIntervalSince(lastUse) > Double(days) * 86400
        }.sorted { $0.fileName < $1.fileName }
    }

    /// Store folders holding iOS assets.
    static let iosAssetStores: Set<String> = ["apple", AppitoolPaths.productPagesStore]

    /// Store folders holding Android assets.
    static let androidAssetStores: Set<String> = ["google", AppitoolPaths.googleProductPagesStore]

    /// Store folders `--assets` cleans for a `--platform` value; empty = every store folder.
    static func assetStores(platform: String) -> Set<String> {
        switch platform.lowercased() {
        case "ios": return iosAssetStores
        case "android": return androidAssetStores
        default: return []
        }
    }

    func run() async throws {
        let fm = FileManager.default
        let iosDir = AppitoolPaths.platformDirectory("ios")
        let androidDir = AppitoolPaths.platformDirectory("android")
        // One app: everything of it, in the folder with its name.
        let app = CLIValues.trimmedNonEmpty(bundleId).map { AppitoolPaths.projectKey(identifier: $0, fallback: $0) }
        let derivedData = derivedData || app != nil
        let sourcePackages = sourcePackages || app != nil
        let assets = assets || app != nil
        let prebuilds = prebuilds || app != nil

        let shouldCleanIos = platform.lowercased() == "all" || platform.lowercased() == "ios"
        let shouldCleanAndroid = !derivedDataOnly && (platform.lowercased() == "all" || platform.lowercased() == "android")

        // Current and legacy roots of downloaded store assets.
        let assetRoots = [AppitoolPaths.assetsRootDirectory, AppitoolPaths.legacyScreenshotsRootDirectory]
            .filter { fm.fileExists(atPath: $0.path) }
        // Store folders under <root>/<project>/ cleaned for the selected platform.
        let assetStores = Self.assetStores(platform: platform)

        let hasIos = fm.fileExists(atPath: iosDir.path)
        let hasAndroid = fm.fileExists(atPath: androidDir.path)
        let hasAssets = assets && !assetRoots.isEmpty

        guard (shouldCleanIos && hasIos) || (shouldCleanAndroid && hasAndroid) || hasAssets else {
            let target = derivedDataOnly ? "Xcode derived data" : (assets ? "build directories or downloaded assets" : "build directories")
            Log("🟢 No \(target) found under ~/.appitool for platform '\(platform)'. Nothing to clean.".green)
            return
        }

        let prefix = dryRun ? "[Dry Run] ".yellow.bold : ""
        let baseDesc = derivedDataOnly ? "Xcode derived data" : "build artifacts"
        let targetDesc = assets ? "\(baseDesc) and downloaded assets" : baseDesc
        Log("🧹 \(prefix)Scanning ~/.appitool for \(targetDesc)...".bold)

        var itemsToDelete: [CleanItem] = []

        // 1. Scan iOS hierarchy: ~/.appitool/ios/{{PROJECT_NAME}}/
        if shouldCleanIos && hasIos {
            let projectDirs = (try? fm.contentsOfDirectory(at: iosDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for projUrl in projectDirs {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: projUrl.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let projectName = projUrl.lastPathComponent
                if projectName == "prebuilds" || (app ?? projectName) != projectName { continue }

                // Check derivedData
                if derivedData || derivedDataOnly {
                    let derivedDataDir = projUrl.appendingPathComponent("derivedData")
                    if fm.fileExists(atPath: derivedDataDir.path) {
                        let size = calculateSize(of: derivedDataDir, fm: fm)
                        itemsToDelete.append(CleanItem(
                            platform: "iOS",
                            url: derivedDataDir,
                            project: projectName,
                            type: .derivedData,
                            size: size
                        ))
                    }
                    let compilationCacheDir = projUrl.appendingPathComponent("compilationCache")
                    if fm.fileExists(atPath: compilationCacheDir.path) {
                        itemsToDelete.append(CleanItem(
                            platform: "iOS",
                            url: compilationCacheDir,
                            project: projectName,
                            type: .compilationCache,
                            size: calculateSize(of: compilationCacheDir, fm: fm)
                        ))
                    }
                }

                // Check Swift package checkouts
                for name in sourcePackages ? ["SourcePackages", "SourcePackages-prebuilds"] : [] {
                    let sourcePackagesDir = projUrl.appendingPathComponent(name)
                    if fm.fileExists(atPath: sourcePackagesDir.path) {
                        itemsToDelete.append(CleanItem(
                            platform: "iOS",
                            url: sourcePackagesDir,
                            project: projectName,
                            type: .sourcePackages,
                            size: calculateSize(of: sourcePackagesDir, fm: fm)
                        ))
                    }
                }

                // Check build directories
                if !derivedDataOnly {
                    let buildDir = projUrl.appendingPathComponent("build")
                    if fm.fileExists(atPath: buildDir.path) {
                        let buildEntries = (try? fm.contentsOfDirectory(at: buildDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
                        for entry in buildEntries {
                            let size = calculateSize(of: entry, fm: fm)
                            itemsToDelete.append(CleanItem(
                                platform: "iOS",
                                url: entry,
                                project: projectName,
                                type: .build,
                                size: size
                            ))
                        }
                    }
                }
            }
        }

        // 2. Scan Android hierarchy: ~/.appitool/android/{{PROJECT_NAME}}/
        if shouldCleanAndroid && hasAndroid {
            let projectDirs = (try? fm.contentsOfDirectory(at: androidDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for projUrl in projectDirs {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: projUrl.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let projectName = projUrl.lastPathComponent

                // Ignore reserved/system folders like "keystores" or "tmp"
                if ["keystores", "tmp", "prebuilds"].contains(projectName) || (app ?? projectName) != projectName { continue }

                // Check build directories
                let buildDir = projUrl.appendingPathComponent("build")
                if fm.fileExists(atPath: buildDir.path) {
                    let buildEntries = (try? fm.contentsOfDirectory(at: buildDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
                    for entry in buildEntries {
                        let size = calculateSize(of: entry, fm: fm)
                        itemsToDelete.append(CleanItem(
                            platform: "Android",
                            url: entry,
                            project: projectName,
                            type: .build,
                            size: size
                        ))
                    }
                }
            }
        }

        // 3. Scan downloaded store assets: ~/.appitool/assets/{{PROJECT}}/{{STORE}}/ (and legacy ~/.appitool/screenshots/)
        for assetsDir in hasAssets ? assetRoots : [] {
            let projectDirs = (try? fm.contentsOfDirectory(at: assetsDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for projUrl in projectDirs {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: projUrl.path, isDirectory: &isDir), isDir.boolValue else { continue }
                guard (app ?? projUrl.lastPathComponent) == projUrl.lastPathComponent else { continue }
                let storeDirs = (try? fm.contentsOfDirectory(at: projUrl, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
                for storeUrl in storeDirs {
                    var isStoreDir: ObjCBool = false
                    guard fm.fileExists(atPath: storeUrl.path, isDirectory: &isStoreDir), isStoreDir.boolValue else { continue }
                    let store = storeUrl.lastPathComponent
                    guard assetStores.isEmpty || assetStores.contains(store) else { continue }
                    itemsToDelete.append(CleanItem(
                        platform: Self.androidAssetStores.contains(store) ? "Android" : (Self.iosAssetStores.contains(store) ? "iOS" : store),
                        url: storeUrl,
                        project: projUrl.lastPathComponent,
                        type: .assets,
                        size: calculateSize(of: storeUrl, fm: fm)
                    ))
                }
            }
        }

        // 4. Prebuilt libraries: ~/.appitool/{{PLATFORM}}/prebuilds/
        let prebuildFolders = [(PrebuildPlatform.ios, shouldCleanIos && !derivedDataOnly), (.android, shouldCleanAndroid)]
            .filter(\.1).map { (platform: $0.0, folder: PrebuildFolder(url: AppitoolPaths.prebuildsDirectory(platform: $0.0.rawValue))) }
        var keptPrebuilds: (count: Int, size: Int64) = (0, 0)
        for (platform, folder) in prebuildFolders {
            let records = folder.records()
            let selected = prebuilds ? Self.prebuildsToClean(
                records, usage: PrebuildUsage.read(in: folder.url), unusedFor: unusedFor, app: app
            ) : []
            itemsToDelete += selected.map { record in
                CleanItem(
                    platform: platform == .ios ? "iOS" : "Android", url: folder.zip(record.fileName), project: "shared",
                    type: .prebuilds, size: Int64(record.size), prebuilds: folder
                )
            }
            let names = Set(selected.map(\.fileName))
            let kept = records.filter { !names.contains($0.fileName) }
            keptPrebuilds.count += kept.count
            keptPrebuilds.size += kept.reduce(0) { $0 + Int64($1.size) }
        }
        defer {
            if keptPrebuilds.count > 0 {
                let hint = prebuilds ? "" : " Remove them with --prebuilds."
                Log("💡 Kept \(keptPrebuilds.count) prebuilt \(keptPrebuilds.count == 1 ? "library" : "libraries") (\(formatBytes(keptPrebuilds.size))).\(hint)".dim)
            }
            if let app, fm.fileExists(atPath: AppitoolPaths.androidKeystoreFile(packageName: app).path) {
                Log("🔑 Kept the keystore of \(app): a lost one can't be made again.")
            }
        }

        if itemsToDelete.isEmpty {
            let emptyMsg = derivedDataOnly
                ? "🟢 No Xcode derived data\(assets ? " or downloaded assets" : "") found to clean. ~/.appitool is clean!".green.bold
                : "🟢 No build artifacts\(assets ? " or downloaded assets" : "") found to clean. ~/.appitool is clean!".green.bold
            Log(emptyMsg)
            return
        }

        let totalBytes = itemsToDelete.reduce(0) { $0 + $1.size }
        let totalSizeStr = formatBytes(totalBytes)

        Log("\nFound \(itemsToDelete.count) item(s) to clean (Total: \(totalSizeStr)):".bold)
        for item in itemsToDelete {
            let badge: String
            switch item.type {
            case .build:
                badge = "[\(item.platform)][Build] ".magenta.bold
            case .derivedData:
                badge = "[\(item.platform)][Derived]".yellow.bold
            case .compilationCache:
                badge = "[\(item.platform)][Cache]  ".yellow.bold
            case .sourcePackages:
                badge = "[\(item.platform)][Packages]".blue.bold
            case .assets:
                badge = "[\(item.platform)][Assets] ".cyan.bold
            case .prebuilds:
                badge = "[\(item.platform)][Prebuilt]".green.bold
            }
            let baseAppitool = AppitoolPaths.rootDirectory.path + "/"
            let relativePath = item.url.path.replacingOccurrences(of: baseAppitool, with: "")
            Log("  • \(badge) [\(item.project)] \(relativePath) " + "(\(formatBytes(item.size)))".dim)
        }
        Log("")

        if dryRun {
            Log("🟡 Dry run complete. No files were deleted. Re-run without --dry-run to delete them.".yellow)
            return
        }

        var deletedCount = 0
        var freedBytes: Int64 = 0
        var failedCount = 0

        for item in itemsToDelete {
            do {
                if let folder = item.prebuilds {
                    folder.remove(item.url.deletingPathExtension().lastPathComponent)
                } else {
                    try fm.removeItem(at: item.url)
                }
                deletedCount += 1
                freedBytes += item.size
                Log("  ✅ Removed: ".green + "\(item.url.lastPathComponent)".bold + " (\(formatBytes(item.size)))".dim)
            } catch {
                failedCount += 1
                Log("  🔴 Failed to remove '\(item.url.path)': \(error.localizedDescription)".red)
            }
        }

        // Notes of the removed libraries, and of an app that is gone.
        for (_, folder) in prebuildFolders where prebuilds {
            try? app.map { try PrebuildUsage.remove(app: $0, in: folder.url) } ?? PrebuildUsage.update(in: folder.url) { _ in }
        }

        // Clean up empty directories under ios and android hierarchies
        if shouldCleanIos && hasIos {
            pruneEmptyDirectories(at: iosDir, fm: fm)
        }
        if shouldCleanAndroid && hasAndroid {
            pruneEmptyDirectories(at: androidDir, fm: fm)
        }
        for assetsDir in hasAssets ? assetRoots : [] {
            pruneEmptyDirectories(at: assetsDir, fm: fm)
            // Drop the root itself once empty (mainly retires the legacy ~/.appitool/screenshots folder).
            if let remaining = try? fm.contentsOfDirectory(atPath: assetsDir.path), remaining.isEmpty {
                try? fm.removeItem(at: assetsDir)
            }
        }

        let freedSizeStr = formatBytes(freedBytes)
        if failedCount == 0 {
            Log("\n🟢 Clean finished: Successfully deleted \(deletedCount) item(s) and freed \(freedSizeStr).".green.bold)
        } else {
            Log("\n🟡 Clean finished with warnings: \(deletedCount) deleted (\(freedSizeStr) freed), \(failedCount) failed.".yellow.bold)
        }
    }

    private func calculateSize(of url: URL, fm: FileManager) -> Int64 {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        }

        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey,
            .fileSizeKey
        ]

        // errorHandler returning true prevents early abort on broken symlinks or transient files
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [],
            errorHandler: { _, _ in true }
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: resourceKeys),
               values.isRegularFile == true {
                let size = values.totalFileAllocatedSize
                    ?? values.fileAllocatedSize
                    ?? values.fileSize
                    ?? ((try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? Int64).map(Int.init))
                    ?? 0
                total += Int64(size)
            }
        }
        return total
    }

    private func pruneEmptyDirectories(at url: URL, fm: FileManager) {
        guard fm.fileExists(atPath: url.path) else { return }
        guard let contents = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return }
        for item in contents {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue {
                pruneEmptyDirectories(at: item, fm: fm)
                if let subContents = try? fm.contentsOfDirectory(atPath: item.path), subContents.isEmpty {
                    try? fm.removeItem(at: item)
                }
            }
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
