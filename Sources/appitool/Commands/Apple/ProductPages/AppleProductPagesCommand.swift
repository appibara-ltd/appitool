import AppleServices
import ArgumentParser
import Foundation
import Rainbow

/// Custom product pages: extra versions of the App Store product page, each with its own link and screenshots.
struct AppleProductPagesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "product-pages",
        abstract: "List, check, create, update, delete, export, and import custom product pages.",
        subcommands: [
            AppleProductPagesListCommand.self,
            AppleProductPagesCheckCommand.self,
            AppleProductPagesCreateCommand.self,
            AppleProductPagesUpdateCommand.self,
            AppleProductPagesDeleteCommand.self,
            AppleProductPagesExportCommand.self,
            AppleProductPagesImportCommand.self,
        ]
    )
}

extension ProductPageStatus: ExpressibleByArgument {}

/// The app whose product pages a command works on. Product pages exist only for iOS, so there is no `--platform`.
struct AppleProductPageAppOptions: ParsableArguments, Sendable {
    @OptionGroup
    var appleCredentials: AppleCredentialsOptions

    @Option(name: .shortAndLong, help: "Target bundle identifier (defaults to APPLE_BUNDLE_ID in .env or local Xcode project).")
    var bundleId: String?

    @Option(name: .long, help: "App Store Connect App ID (numeric; takes precedence over --bundle-id).")
    var appId: String?

    /// App Store Connect ID of the app, and the name of its folder in the store assets directory.
    func resolve(service: AppStoreService) async throws -> (appId: String, project: String) {
        let candidate = await AppleAssetAppOptions.appCandidate(appId: appId, bundleId: bundleId)
        let resolved = try await AppleAssetAppOptions.resolveAppId(candidate, service: service)
        return (resolved, candidate.bundleId ?? resolved)
    }

    /// The page with this ID or exact name, and its local folder. Reads App Store Connect only.
    func resolvePage(_ idOrName: String) async throws -> (page: ProductPageInfo, folder: URL) {
        let service = try appleCredentials.requireService()
        let (appId, project) = try await resolve(service: service)
        let page = try AppleProductPageSupport.page(
            idOrName: idOrName.trimmingCharacters(in: .whitespacesAndNewlines), in: try await service.fetchProductPages(appId: appId)
        )
        return (page, AppitoolPaths.productPageAssetsDirectory(project: project, pageId: page.id))
    }
}

/// Which page `check` and `create` mean: a name or an ID, `Appitool` without either.
struct AppleProductPageSelection: ParsableArguments, Sendable {
    static let defaultName = "Appitool"

    @Option(name: .shortAndLong, help: "Name of the product page (defaults to '\(Self.defaultName)').")
    var name: String?

    @Option(name: .long, help: "ID of an existing product page, instead of --name.")
    var productPage: String?

    func validate() throws {
        if name != nil && productPage != nil {
            throw ValidationError("Use either -n, --name or --product-page, not both.")
        }
        if name != nil && CLIValues.trimmedNonEmpty(name) == nil {
            throw ValidationError("--name can't be empty.")
        }
        if productPage != nil && CLIValues.trimmedNonEmpty(productPage) == nil {
            throw ValidationError("--product-page can't be empty.")
        }
    }

    /// The name to look for or create when no ID was given.
    var resolvedName: String { CLIValues.trimmedNonEmpty(name) ?? Self.defaultName }

    /// The page, or `nil` when there is none with that name. An unknown ID is an error: Apple assigns the IDs, so such
    /// a page can't be created.
    func find(in pages: [ProductPageInfo]) throws -> ProductPageInfo? {
        guard let id = CLIValues.trimmedNonEmpty(productPage) else {
            return try AppleProductPageSupport.page(named: resolvedName, in: pages)
        }
        guard let page = pages.first(where: { $0.id == id }) else {
            throw CommandError(
                "This app has no product page with ID '\(id)'.",
                hint: "List them with 'appitool apple product-pages list'. To look for a name, use -n, --name."
            )
        }
        return page
    }
}

enum AppleProductPageSupport {
    /// The page with exactly this name, or `nil`. Several pages with the same name are an error.
    static func page(named name: String, in pages: [ProductPageInfo]) throws -> ProductPageInfo? {
        let matches = pages.filter { $0.name == name }
        guard matches.count < 2 else {
            throw CommandError(
                "\(matches.count) product pages are named '\(name)': \(matches.map(\.id).joined(separator: ", ")).",
                hint: "Use --product-page with one of these IDs."
            )
        }
        return matches.first
    }

    /// The page with this ID or exact name; none is an error.
    static func page(idOrName value: String, in pages: [ProductPageInfo]) throws -> ProductPageInfo {
        if let page = try pages.first(where: { $0.id == value }) ?? page(named: value, in: pages) { return page }
        let names = pages.map { "\($0.name ?? "-") [\($0.id)]" }.joined(separator: ", ")
        throw CommandError("This app has no product page with the ID or name '\(value)' (available: \(names.isEmpty ? "none" : names)).")
    }

    /// What to do about a page whose newest version is in a review submission.
    static let lockedHint = "Remove it from the submission, wait for the review, or cancel it, in App Store Connect."

    static func label(_ page: ProductPageInfo) -> String { "'\(page.name ?? "-")' [ID: \(page.id)]" }

    static func label(_ version: ProductPageVersionInfo) -> String {
        "version \(version.number ?? "-") [\(version.state ?? "UNKNOWN")]"
    }

    static func badge(_ status: ProductPageStatus) -> String {
        switch status {
        case .editable: return status.rawValue.green
        case .approved: return status.rawValue.cyan
        case .locked: return status.rawValue.yellow
        case .missing: return status.rawValue.red
        }
    }

    static func logDetails(_ page: ProductPageInfo) {
        Log("   Link:      ".dim + (page.url ?? "-"))
        Log("   Visible:   ".dim + (page.visible.map { $0 ? "yes" : "no" } ?? "-"))
        guard let version = page.newestVersion else {
            Log("   Version:   ".dim + "none")
            return
        }
        Log("   Version:   ".dim + "\(version.number ?? "-") [\(version.state ?? "UNKNOWN")]")
        if let deepLink = version.deepLink { Log("   Deep link: ".dim + deepLink) }
    }

    static func logFolder(project: String, pageId: String) {
        Log("   Folder:    ".dim + AppitoolPaths.productPageAssetsDirectory(project: project, pageId: pageId).path)
    }

    /// The version that can be edited; otherwise an error that says what to do.
    static func editableVersion(of page: ProductPageInfo) throws -> ProductPageVersionInfo {
        if page.status == .editable, let version = page.newestVersion { return version }
        let state = page.newestVersion.map { "its newest is \(label($0))" } ?? "it has no version"
        throw CommandError(
            "Product page \(label(page)) has no version to edit: \(state). Nothing was changed.",
            hint: page.status == .locked
                ? lockedHint
                : "Create the next version with 'appitool apple product-pages create --product-page \(page.id)'."
        )
    }

    /// The version with this number, or the newest one.
    static func version(_ number: String?, of page: ProductPageInfo) throws -> ProductPageVersionInfo {
        let wanted = CLIValues.trimmedNonEmpty(number)
        if let match = wanted.map({ value in page.versions.first { $0.number == value } }) ?? page.newestVersion { return match }
        let available = page.versions.compactMap(\.number).joined(separator: ", ")
        throw CommandError("Product page \(label(page)) has no version\(wanted.map { " '\($0)'" } ?? "") (available: \(available.isEmpty ? "none" : available)).")
    }

    /// Whether a new version starts as a copy of the last one isn't documented, so compare their texts. The change was
    /// already made when this runs: a failure is only a warning.
    static func warnAboutLostPromotionalText(service: AppStoreService, previous: ProductPageVersionInfo, current: ProductPageVersionInfo) async {
        do {
            let before = try await service.fetchProductPageLocalizations(versionId: previous.id)
            let after = try await service.fetchProductPageLocalizations(versionId: current.id)
            let lost = localesWithLostPromotionalText(previous: before, current: after)
            guard !lost.isEmpty else { return }
            Log("🟡 Version \(current.number ?? "-") has no promotional text for \(lost.joined(separator: ", ")), but the previous one had. Add it with 'apple metadata upload --product-page'.".yellow)
        } catch {
            Log("🟡 Could not compare the promotional texts with the previous version: \(error.localizedDescription)".yellow)
        }
    }

    /// Languages whose promotional text is empty although the previous version had one.
    static func localesWithLostPromotionalText(
        previous: [ProductPageLocalizationInfo],
        current: [ProductPageLocalizationInfo]
    ) -> [String] {
        let kept = Set(current.filter { CLIValues.trimmedNonEmpty($0.promotionalText) != nil }.map(\.locale))
        return previous
            .filter { CLIValues.trimmedNonEmpty($0.promotionalText) != nil && !kept.contains($0.locale) }
            .map(\.locale)
            .sorted()
    }

    static func missingLanguageHint(locale: String) -> String {
        "A product page can only have languages the app has. Add it to the app first: 'appitool apple locales create --locale \(locale)'."
    }

    /// Likely causes for App Store Connect refusing a change.
    static func hint(for error: any Error) -> String? {
        guard case AppStoreServiceError.apiError(status: let status, message: _) = error else { return nil }
        switch status {
        case 401, 403: return "The API key may lack permission to change product pages (App Manager or Admin role required)."
        default: return nil
        }
    }
}

/// Fixed `--json` format of `list`, `check` and `create`. Empty values are written as `null`, never left out.
struct AppleProductPageJSON: Encodable {
    struct Version: Encodable {
        let info: ProductPageVersionInfo

        enum CodingKeys: String, CodingKey { case id, number, state, deepLink }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(info.id, forKey: .id)
            try container.encode(info.number, forKey: .number)
            try container.encode(info.state, forKey: .state)
            try container.encode(info.deepLink, forKey: .deepLink)
        }
    }

    struct Page: Encodable {
        let info: ProductPageInfo
        let includesVersions: Bool

        enum CodingKeys: String, CodingKey { case id, name, url, visible, version, versions }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(info.id, forKey: .id)
            try container.encode(info.name, forKey: .name)
            try container.encode(info.url, forKey: .url)
            try container.encode(info.visible, forKey: .visible)
            try container.encode(info.newestVersion.map(Version.init), forKey: .version)
            if includesVersions { try container.encode(info.versions.map(Version.init), forKey: .versions) }
        }
    }

    let page: ProductPageInfo?
    var includesVersions = false

    enum CodingKeys: String, CodingKey { case status, page }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode((page?.status ?? .missing).rawValue, forKey: .status)
        try container.encode(page.map { Page(info: $0, includesVersions: includesVersions) }, forKey: .page)
    }

    static func string(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
