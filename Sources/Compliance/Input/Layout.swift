import Foundation

/// The project layout, detected once per run.
///
/// Paths keep the form they were found in, because rules print them in messages and the finding
/// id hashes them: config values verbatim, searched paths with a leading `./`, project-model
/// paths root-relative without one. An empty string means "not found".
public struct Layout: Sendable, Equatable {
    public var iosSourceDirectory: String
    /// Info.plist resolved through the project model, if any.
    public var projectInfoPlist: String
    public var infoPlist: String
    /// The App Store folder of appitool's store assets (`<root>/apple`): per-locale listing text in
    /// `<locale>/metadata/<field>.txt`, app-level fields in `metadata/<field>.txt`, and screenshots in
    /// `<locale>/<display type>/` (`iphone-67`, `ipad-pro-129`, …). Inside the repository it is printed
    /// with a leading `./`, under the home folder with `~/`, elsewhere as an absolute path.
    public var storeAssetsDirectory: String
    public var xcstrings: String
    public var privacyManifest: String
    public var reviewPrepNotes: String
    public var paywallGlobs: [String]
    /// Every paywall/subscription view, collected glob by glob (a file matching two globs appears twice).
    public var paywallFiles: [String]
    /// The shallowest paywall file, used in messages.
    public var subscriptionView: String
    public var locales: [String]
    public var localesFromConfig: Bool
    public var subscriptionDisclosureKey: String
    public var trialDisclosureKey: String
    public var checkFamilyControls: Bool
    /// `INFOPLIST_KEY_*` build settings of the app target (Info.plist key → value), which Xcode
    /// writes into the built Info.plist. Read together with `infoPlist` (see `EffectiveInfoPlist`).
    public var infoPlistBuildSettings: [String: String] = [:]
    /// Path settings of the project's own config that were ignored because they point outside
    /// the scanned project (see `PrecheckConfig.allowsPathsOutsideProject`), as `key=value`.
    public var ignoredConfigPaths: [String] = []

    public static let defaultPaywallGlobs = [
        "*SubscriptionView*.swift", "*PaywallView*.swift", "*Paywall*.swift",
        "*[Ss]ubscription*View.swift", "*[Pp]urchase*View.swift",
    ]

    /// Directories that look like extensions, tests or frameworks.
    static let nonAppTargetWords = ["Watch", "Extension", "Widget", "Intents", "Clip", "Notification", "Share", "Sticker", "Tests", "UITests", "Framework"]

    /// Folders inside a locale folder that hold no screenshots: listing text and the two creative assets.
    public static let nonScreenshotFolders: Set<String> = ["metadata", "header", "search"]

    /// `<store assets>/<locale>/metadata`: the locale's listing text files.
    public func localeMetadataDirectory(_ locale: String) -> String {
        "\(storeAssetsDirectory)/\(locale)/metadata"
    }

    /// `<store assets>/metadata`: app-level fields (review notes, demo account, copyright, categories).
    public var appMetadataDirectory: String {
        "\(storeAssetsDirectory)/metadata"
    }

    /// The one-line layout summary printed before the findings.
    public var summary: String {
        let ios = iosSourceDirectory.isEmpty ? "?" : iosSourceDirectory
        let store = storeAssetsDirectory.isEmpty ? "?" : storeAssetsDirectory
        let strings = xcstrings.isEmpty ? "?" : xcstrings
        return "layout — ios='\(ios)' store='\(store)' xcstrings='\(strings)' locales=\(locales.count)"
    }

    public static func detect(files: FileIndex, config: PrecheckConfig, storeAssets: StoreAssetsLocation = StoreAssetsLocation()) -> Layout {
        var ignored: [String] = []
        /// A path setting of the config, or nil when it is unset or points outside a project whose
        /// own config it is (a cloned repository must not make the scan read `~/.ssh`).
        func configPath(_ key: String) -> String? {
            guard let value = config.string(key) else { return nil }
            if config.allowsPathsOutsideProject || files.isInsideRoot(value) { return value }
            ignored.append("\(key)=\(value)")
            return nil
        }

        var iosDirectory = ""
        var projectPlist = ""
        let resolution = ProjectModel.resolve(files: files)
        if let configured = configPath("iosSourceDir") {
            iosDirectory = configured
        } else if let resolution {
            iosDirectory = resolution.sourceDirectory
            projectPlist = resolution.infoPlist
        } else {
            iosDirectory = heuristicSourceDirectory(files: files)
        }

        let store = findStoreAssets(files: files, config: config, location: storeAssets, configuredPath: configPath("storeAssetsDir"))
        var strings = configPath("xcstringsPath") ?? detectFirst(files: files, name: "Localizable.xcstrings")
        if strings.isEmpty { strings = detectFirst(files: files, name: "*.xcstrings") }
        // A manifest inside a framework or resource bundle belongs to that SDK, never to the app.
        let privacy = pickShallowest(files.find(from: ".", name: "PrivacyInfo.xcprivacy").filter { !isInsideSDKBundle($0) })

        var trimmedIOS = iosDirectory
        if trimmedIOS.hasSuffix("/") { trimmedIOS.removeLast() }
        let infoPlist = projectPlist.isEmpty ? trimmedIOS + "/Info.plist" : projectPlist

        let globs = config.array("paywallGlobs") ?? defaultPaywallGlobs
        var paywalls: [String] = []
        let paywallStart = iosDirectory.isEmpty ? "." : iosDirectory
        for glob in globs {
            paywalls += files.find(from: paywallStart, name: glob).filter { !$0.contains("ViewModel") }
        }

        var locales: [String] = []
        var fromConfig = false
        if let configured = config.array("locales") {
            locales = configured
            fromConfig = true
        } else if files.isDirectory(store) {
            locales = storeLocales(files: files, storeAssetsDirectory: store)
        }

        return Layout(
            iosSourceDirectory: iosDirectory,
            projectInfoPlist: projectPlist,
            infoPlist: infoPlist,
            storeAssetsDirectory: store,
            xcstrings: strings,
            privacyManifest: privacy,
            reviewPrepNotes: configPath("reviewPrepNotes") ?? "",
            paywallGlobs: globs,
            paywallFiles: paywalls,
            subscriptionView: pickShallowest(paywalls),
            locales: locales,
            localesFromConfig: fromConfig,
            subscriptionDisclosureKey: config.string("disclosureKeys", "subscription") ?? "subscription_disclosure",
            trialDisclosureKey: config.string("disclosureKeys", "trial") ?? "subscription_trial_disclosure",
            checkFamilyControls: config.bool("optionalChecks", "familyControls"),
            infoPlistBuildSettings: resolution?.infoPlistKeys ?? [:],
            ignoredConfigPaths: ignored
        )
    }

    /// The path with the fewest `/`, byte order on a tie.
    public static func pickShallowest(_ paths: [String]) -> String {
        paths.min { lhs, rhs in
            let left = lhs.filter { $0 == "/" }.count
            let right = rhs.filter { $0 == "/" }.count
            if left != right { return left < right }
            return lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
        } ?? ""
    }

    /// Folder suffixes of an SDK's own bundle: what sits inside one is the SDK's, not the app's.
    static let sdkBundleSuffixes = [".framework", ".xcframework", ".bundle"]

    /// Whether a path lies inside a `.framework`, `.xcframework` or `.bundle` folder.
    public static func isInsideSDKBundle(_ path: String) -> Bool {
        path.split(separator: "/").dropLast().contains { part in sdkBundleSuffixes.contains { part.hasSuffix($0) } }
    }

    /// The shallowest path in the repository whose name (and optionally path) matches the globs.
    public static func detectFirst(files: FileIndex, type: FileIndex.EntryType? = nil, name: String, path: String? = nil) -> String {
        pickShallowest(files.find(from: ".", type: type, name: name, path: path))
    }

    /// Directories holding an Info.plist or an app entry
    /// point, scored by Swift-file count (depth ≤ 4); directories that look like extensions,
    /// tests or frameworks only win when nothing else exists.
    static func heuristicSourceDirectory(files: FileIndex) -> String {
        var candidates = Set<String>()
        for plist in files.find(from: ".", name: "Info.plist") {
            candidates.insert(ProjectModel.parentDirectory(plist))
        }
        for source in files.grepFiles(from: ["."], includes: ["*.swift"]) {
            guard let text = files.text(source) else { continue }
            if text.contains("@main") || text.contains("@UIApplicationMain") || text.contains("class AppDelegate") {
                candidates.insert(ProjectModel.parentDirectory(source))
            }
        }
        let ordered = candidates.filter { !$0.isEmpty }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var best = ""
        var bestCount = -1
        var alternative = ""
        var alternativeCount = -1
        for directory in ordered {
            let count = files.find(from: directory, maxDepth: 4, name: "*.swift").count
            if nonAppTargetWords.contains(where: { directory.contains($0) }) {
                if count > alternativeCount {
                    alternativeCount = count
                    alternative = directory
                }
            } else if count > bestCount {
                bestCount = count
                best = directory
            }
        }
        return best.isEmpty ? alternative : best
    }

    /// The store assets folder, first found of: `--store-assets`, the config's `storeAssetsDir`,
    /// `STORE_ASSETS_PATH/apple`, an `apple` folder in the repository laid out like store assets,
    /// and `~/.appitool/assets/<bundle id>/apple` when it exists. Empty when none applies.
    static func findStoreAssets(files: FileIndex, config: PrecheckConfig, location: StoreAssetsLocation, configuredPath: String? = nil) -> String {
        if let explicit = location.explicit { return files.printedPath(for: explicit) }
        if let configured = configuredPath { return configured }
        if let environment = location.environment { return files.printedPath(for: environment) }
        let inRepository = files.find(from: ".", type: .directory, name: "apple")
            .filter { isStoreAssetsDirectory(files: files, $0) }
        if !inRepository.isEmpty { return pickShallowest(inRepository) }
        if let fallback = location.fallback, files.isDirectory(fallback.path) { return files.printedPath(for: fallback) }
        return ""
    }

    /// True when the folder holds app-level `metadata/`, or a locale folder with any subfolder
    /// (`metadata/`, or screenshots only, as after `appitool apple assets download`).
    static func isStoreAssetsDirectory(files: FileIndex, _ path: String) -> Bool {
        if files.isDirectory("\(path)/metadata") { return true }
        return storeLocales(files: files, storeAssetsDirectory: path).contains { locale in
            files.walk(from: "\(path)/\(locale)").contains { $0.depth == 1 && $0.entry.isDirectory }
        }
    }

    /// Locale folders under the store assets folder (`xx` or `xx-YY`), sorted.
    static func storeLocales(files: FileIndex, storeAssetsDirectory: String) -> [String] {
        let url = files.url(for: storeAssetsDirectory)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return [] }
        return names
            .filter { name in
                var isDirectory: ObjCBool = false
                let child = url.appendingPathComponent(name)
                let values = try? child.resourceValues(forKeys: [.isSymbolicLinkKey])
                guard values?.isSymbolicLink != true,
                      FileManager.default.fileExists(atPath: child.path, isDirectory: &isDirectory),
                      isDirectory.boolValue
                else { return false }
                return isLocaleName(name)
            }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// `^[a-z]{2}(-[A-Za-z]{2,4})?$`
    public static func isLocaleName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        func lower(_ s: Unicode.Scalar) -> Bool { ("a"..."z").contains(s) }
        func letter(_ s: Unicode.Scalar) -> Bool { lower(s) || ("A"..."Z").contains(s) }
        guard scalars.count >= 2, lower(scalars[0]), lower(scalars[1]) else { return false }
        if scalars.count == 2 { return true }
        guard scalars[2] == "-" else { return false }
        let region = scalars[3...]
        return (2...4).contains(region.count) && region.allSatisfy(letter)
    }
}

/// Where the caller found store assets outside the config file. The library reads no
/// environment variables, so the command resolves these and passes them in.
public struct StoreAssetsLocation: Sendable, Equatable {
    /// `--store-assets`: wins over everything else.
    public var explicit: URL?
    /// `STORE_ASSETS_PATH/apple`: used when neither `--store-assets` nor the config names a folder.
    public var environment: URL?
    /// `~/.appitool/assets/<bundle id>/apple`: used last, and only when it exists.
    public var fallback: URL?

    public init(explicit: URL? = nil, environment: URL? = nil, fallback: URL? = nil) {
        self.explicit = explicit
        self.environment = environment
        self.fallback = fallback
    }
}
