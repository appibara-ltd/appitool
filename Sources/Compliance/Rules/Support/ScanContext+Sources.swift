import Foundation

/// The file sets the source checks read, and searches over them.
extension ScanContext {
    /// Swift and Objective-C(++) sources and headers.
    public static let sourceIncludes = ["*.swift", "*.m", "*.mm", "*.h"]

    var iosDirectory: String { layout.iosSourceDirectory }
    var infoPlist: String { layout.infoPlist }
    var storeAssetsDirectory: String { layout.storeAssetsDirectory }
    var hasIOSDirectory: Bool { !layout.iosSourceDirectory.isEmpty }
    var hasStoreAssets: Bool { files.isDirectory(layout.storeAssetsDirectory) }

    /// The app's source files: everything under the iOS source directory (skipping build and
    /// dependency folders) plus the `--include` roots. Empty when the source directory is unknown.
    func appSources(includes: [String] = ScanContext.sourceIncludes) -> [String] {
        guard hasIOSDirectory else { return [] }
        return files.grepFiles(from: [iosDirectory], includes: includes, includeExtraRoots: true)
    }

    /// Source files anywhere in the repository, plus the `--include` roots.
    func repoSources(includes: [String] = ScanContext.sourceIncludes) -> [String] {
        files.grepFiles(from: ["."], includes: includes, includeExtraRoots: true)
    }

    /// The first app source file with a line that matches `pattern`.
    func firstAppSource(matching pattern: any SearchPattern, ignoreCase: Bool = false) -> String? {
        let compiled = pattern.compiled(ignoreCase: ignoreCase)
        return appSources().first { SourceSearch.fileContains(compiled, file: $0, files: files, ignoreCase: ignoreCase, codeOnly: true) }
    }

    /// True when any app source file has a line that matches `pattern`.
    func appSourcesContain(_ pattern: any SearchPattern, ignoreCase: Bool = false) -> Bool {
        firstAppSource(matching: pattern, ignoreCase: ignoreCase) != nil
    }

    /// The first source file in the repository with a line that matches `pattern`.
    func firstRepoSource(matching pattern: any SearchPattern, ignoreCase: Bool = false) -> String? {
        let compiled = pattern.compiled(ignoreCase: ignoreCase)
        return repoSources().first { SourceSearch.fileContains(compiled, file: $0, files: files, ignoreCase: ignoreCase, codeOnly: true) }
    }

    /// `<store assets>/<locale>/metadata/<file>` for every locale, in locale order.
    func metadataFiles(_ names: [String]) -> [String] {
        layout.locales.flatMap { locale in names.map { "\(layout.localeMetadataDirectory(locale))/\($0)" } }
    }

    /// Every listing text file: the app-level `metadata/` folder and each locale's `metadata/` folder.
    func allMetadataFiles() -> [String] {
        guard hasStoreAssets else { return [] }
        let folders = [layout.appMetadataDirectory] + layout.locales.map { layout.localeMetadataDirectory($0) }
        return folders.flatMap { folder in
            files.walk(from: folder).filter { $0.entry.isRegularFile }.map(\.printed)
        }
    }

    /// Screenshot folders of a locale: `<store assets>/<locale>/<display type>/`, skipping
    /// `metadata`, `header` and `search`, sorted.
    func screenshotFolders(_ locale: String) -> [String] {
        let localeFolder = "\(storeAssetsDirectory)/\(locale)"
        return files.walk(from: localeFolder)
            .filter { $0.depth == 1 && $0.entry.isDirectory && !Layout.nonScreenshotFolders.contains(String($0.entry.name)) }
            .map(\.printed)
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// The last path component, ignoring trailing slashes.
    static func basename(_ path: String) -> String {
        var value = path
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value.split(separator: "/").last.map(String.init) ?? value
    }
}
