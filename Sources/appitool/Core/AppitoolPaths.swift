import Foundation

extension Date {
    /// Standardized timestamp string formatted as `yyyy_MM_dd_HH_mm` (e.g. `2026_10_13_17_15`).
    public var appitoolTimestamp: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy_MM_dd_HH_mm"
        return formatter.string(from: self)
    }
}

/// Centralized path resolver for `~/.appitool` directory structure.
package enum AppitoolPaths {
    /// Replaces `~/.appitool` in tests, so they never touch the user's files.
    @TaskLocal static var testRoot: URL?

    /// Returns the base directory URL for `~/.appitool`.
    package static var rootDirectory: URL {
        testRoot ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".appitool")
    }

    /// Returns the root directory URL for a platform (`~/.appitool/<platform>`).
    package static func platformDirectory(_ platform: String) -> URL {
        rootDirectory.appendingPathComponent(platform)
    }

    /// Folder name of a project under `~/.appitool/<platform>/`: the bundle ID (iOS) or package name
    /// (Android) when resolved, otherwise the target name. Identifiers are unique and filesystem-safe,
    /// while target names collide across projects (e.g. Capacitor's `App`) and Android app names are
    /// display text. Both are sanitized; identifiers with unresolved `$(...)` references fall back.
    package static func projectKey(identifier: String?, fallback: String) -> String {
        if let id = identifier?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty, !id.contains("$") {
            return sanitizeSegment(id)
        }
        return sanitizeSegment(fallback)
    }

    /// Resolves the standardized build output directory:
    /// `~/.appitool/<platform>/<target>/build/<name>/`
    /// Defaults to `Date().appitoolTimestamp` (`yyyy_MM_dd_HH_mm`) when `name` is nil or blank.
    package static func buildDirectory(
        platform: String,
        target: String,
        name: String? = nil
    ) -> URL {
        let folderName: String
        if let rawName = name?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            folderName = sanitizeSegment(rawName)
        } else {
            folderName = Date().appitoolTimestamp
        }
        return platformDirectory(platform)
            .appendingPathComponent(sanitizeSegment(target))
            .appendingPathComponent("build")
            .appendingPathComponent(folderName)
    }

    /// Android artifact base name shared by `build android` and flow presets:
    /// `<Target>_[<flavor>_]<buildType>` (build type lowercased, e.g. `MyApp_staging_release`).
    static func androidArtifactName(target: String, flavor: String?, buildType: String) -> String {
        let flavorSuffix = CLIValues.trimmedNonEmpty(flavor).map { "\($0)_" } ?? ""
        return "\(target)_\(flavorSuffix)\(buildType.lowercased())"
    }

    /// Builds a filesystem-safe tag folder name (`<version>_<buildNumber>[_adhoc|_development]`)
    /// when both `version` and `buildNumber` are resolved non-empty literal values.
    /// Returns `nil` when either value is missing, blank, or contains an unresolved variable reference (`$`).
    static func buildTagName(
        version: String?,
        buildNumber: String?,
        distribution: BuildCommand.Distribution
    ) -> String? {
        guard let rawVersion = version?.trimmingCharacters(in: .whitespacesAndNewlines),
              let rawBuild = buildNumber?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawVersion.isEmpty,
              !rawBuild.isEmpty,
              !rawVersion.contains("$"),
              !rawBuild.contains("$")
        else {
            return nil
        }
        let normalizedVersion = rawVersion
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        let normalizedBuild = rawBuild
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        return sanitizeSegment("\(normalizedVersion)_\(normalizedBuild)\(distribution.tagSuffix)")
    }

    /// Resolves the root build directory for a target:
    /// `~/.appitool/<platform>/<target>/build/`
    package static func targetBuildRoot(
        platform: String,
        target: String
    ) -> URL {
        platformDirectory(platform)
            .appendingPathComponent(sanitizeSegment(target))
            .appendingPathComponent("build")
    }

    /// Resolves the derivedData path for an iOS target:
    /// `~/.appitool/ios/<target>/derivedData/`
    package static func iosDerivedDataDirectory(target: String) -> URL {
        platformDirectory("ios")
            .appendingPathComponent(sanitizeSegment(target))
            .appendingPathComponent("derivedData")
    }

    /// Resolves the Swift Package Manager checkout directory for an iOS target
    /// (`xcodebuild -clonedSourcePackagesDirPath`), kept outside derivedData so cleaning
    /// derived data does not force packages to be fetched again:
    /// `~/.appitool/ios/<target>/SourcePackages/`
    package static func iosSourcePackagesDirectory(target: String) -> URL {
        platformDirectory("ios")
            .appendingPathComponent(sanitizeSegment(target))
            .appendingPathComponent("SourcePackages")
    }

    /// Checkouts of builds with prebuilt Swift packages, which need only a few. In the other folder, Xcode would remove
    /// those it doesn't need and fetch them again for the next normal build:
    /// `~/.appitool/ios/<target>/SourcePackages-prebuilds/`
    package static func iosPrebuildsSourcePackagesDirectory(target: String) -> URL {
        platformDirectory("ios")
            .appendingPathComponent(sanitizeSegment(target))
            .appendingPathComponent("SourcePackages-prebuilds")
    }

    /// Resolves Xcode's compilation cache for an iOS target (`--compilation-cache`), kept outside derivedData so that
    /// a build with new derived data still finds what was compiled before:
    /// `~/.appitool/ios/<target>/compilationCache/`
    package static func iosCompilationCacheDirectory(target: String) -> URL {
        platformDirectory("ios")
            .appendingPathComponent(sanitizeSegment(target))
            .appendingPathComponent("compilationCache")
    }

    /// Resolves the folder of prebuilt native libraries, shared by all projects:
    /// `~/.appitool/<platform>/prebuilds/`
    package static func prebuildsDirectory(platform: String) -> URL {
        platformDirectory(platform).appendingPathComponent("prebuilds")
    }

    /// Resolves the directory for Android keystores:
    /// `~/.appitool/android/keystores/`
    package static var androidKeystoresDirectory: URL {
        platformDirectory("android")
            .appendingPathComponent("keystores")
    }

    /// Resolves the file path for an Android keystore by package name:
    /// `~/.appitool/android/keystores/<packageName>.keystore`
    package static func androidKeystoreFile(packageName: String) -> URL {
        androidKeystoresDirectory
            .appendingPathComponent("\(packageName).keystore")
    }

    /// Resolves the centralized store assets root directory (`~/.appitool/assets/`).
    package static var assetsRootDirectory: URL {
        rootDirectory.appendingPathComponent("assets")
    }

    /// Pre-`assets` location of downloaded store assets (`~/.appitool/screenshots/`); only `clean --assets` uses it.
    package static var legacyScreenshotsRootDirectory: URL {
        rootDirectory.appendingPathComponent("screenshots")
    }

    /// Environment variable overriding where store assets are downloaded to and uploaded from.
    package static let storeAssetsPathKey = "STORE_ASSETS_PATH"

    /// Store assets root of a running test, so commands with default folders never touch the user's files.
    @TaskLocal static var testStoreAssetsRoot: URL?

    /// Custom store assets root from `STORE_ASSETS_PATH` (absolute, `~`-prefixed, or relative to the current
    /// directory), or `nil` when the variable is unset or empty.
    package static func customStoreAssetsRoot(environmentValue: String? = EnvLoader.value(for: storeAssetsPathKey)) -> URL? {
        if let testStoreAssetsRoot { return testStoreAssetsRoot }
        guard let raw = CLIValues.trimmedNonEmpty(environmentValue) else { return nil }
        return ScreenshotFileResolver.expandPath(raw)
    }

    /// Resolves the per-project store assets directory:
    /// - `STORE_ASSETS_PATH` set: `<STORE_ASSETS_PATH>/<store>/` (the path is project-specific, so no project folder)
    /// - otherwise: `~/.appitool/assets/<project>/<store>/`
    package static func assetsDirectory(
        project: String,
        store: String,
        customRoot: URL? = customStoreAssetsRoot()
    ) -> URL {
        if let customRoot {
            return customRoot.appendingPathComponent(sanitizeSegment(store))
        }
        return assetsRootDirectory
            .appendingPathComponent(sanitizeSegment(project))
            .appendingPathComponent(sanitizeSegment(store))
    }

    /// Store folder of custom product pages, next to `apple` so that uploads of the default page never read it.
    package static let productPagesStore = "apple-product-pages"

    /// Resolves the store assets directory of one custom product page: `<store root>/apple-product-pages/<page id>/`.
    /// The ID keeps the folder the same when the page is renamed.
    package static func productPageAssetsDirectory(
        project: String,
        pageId: String,
        customRoot: URL? = customStoreAssetsRoot()
    ) -> URL {
        assetsDirectory(project: project, store: productPagesStore, customRoot: customRoot)
            .appendingPathComponent(sanitizeSegment(pageId))
    }

    /// Store folder of Google Play custom store listings, next to `google` so that uploads of the default listing never
    /// read it.
    package static let googleProductPagesStore = "google-product-pages"

    /// Resolves the folder holding all Google Play product pages: `<store root>/google-product-pages/`.
    package static func googleProductPagesDirectory(
        project: String,
        customRoot: URL? = customStoreAssetsRoot()
    ) -> URL {
        assetsDirectory(project: project, store: googleProductPagesStore, customRoot: customRoot)
    }

    private static func sanitizeSegment(_ raw: String) -> String {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for char in ["/", "\\", ":", "\0"] {
            clean = clean.replacingOccurrences(of: char, with: "_")
        }
        while clean.contains("..") {
            clean = clean.replacingOccurrences(of: "..", with: "_")
        }
        if clean.isEmpty || clean == "." {
            return "default"
        }
        return clean
    }
}

