import AppStoreConnectAPI
import AppleServices
import ArgumentParser
import Foundation
import Rainbow

/// What the `apple assets` commands work on: an App Store version, or a version of a custom product page.
struct AppleAssetTarget: Sendable {
    /// One language of the target; images are placed on it.
    struct Language: Sendable, Equatable {
        let parent: PlacementParent
        let id: String
        let locale: String

        init(_ localization: Components.Schemas.AppStoreVersionLocalization) {
            parent = .versionLocalization(localization.id)
            id = localization.id
            locale = localization.attributes?.locale ?? localization.id
        }

        init(_ localization: ProductPageLocalizationInfo) {
            parent = .productPageLocalization(localization.id)
            id = localization.id
            locale = localization.locale
        }
    }

    /// ID of the App Store version or the product page version.
    let id: String
    /// Version string of the app (`1.2.0`), or number of the product page version (`2`).
    let versionString: String?
    let state: String
    let isEditable: Bool
    /// The product page, or `nil` for an App Store version.
    let productPage: ProductPageInfo?

    init(_ version: Components.Schemas.AppStoreVersion) {
        id = version.id
        versionString = version.attributes?.versionString
        state = version.attributes?.appVersionState?.rawValue ?? version.attributes?.appStoreState?.rawValue ?? "UNKNOWN"
        isEditable = AppStoreService.editableVersionStates.contains(state)
        productPage = nil
    }

    init(page: ProductPageInfo, version: ProductPageVersionInfo) {
        id = version.id
        versionString = version.number
        state = version.state ?? "UNKNOWN"
        isEditable = page.status == .editable && page.newestVersion?.id == version.id
        productPage = page
    }

    /// For messages: `1.2.0`, or `1 of product page Winter`.
    var label: String {
        let version = versionString ?? id
        return productPage.map { "\(version) of product page \($0.name ?? $0.id)" } ?? version
    }

    func fetchLanguages(service: AppStoreService) async throws -> [Language] {
        if productPage != nil {
            return try await service.fetchProductPageLocalizations(versionId: id).map(Language.init)
        }
        return try await service.fetchAppStoreVersionLocalizations(versionId: id).map(Language.init)
    }

    /// All languages, or the one matching `locale` (an error when it doesn't exist).
    func fetchLanguages(service: AppStoreService, matching locale: String?) async throws -> [Language] {
        guard let locale = CLIValues.trimmedNonEmpty(locale) else { return try await fetchLanguages(service: service) }
        return [try Self.language(locale, in: try await fetchLanguages(service: service), of: self)]
    }

    static func language(_ locale: String, in languages: [Language], of target: AppleAssetTarget) throws -> Language {
        if let match = languages.first(where: { $0.locale.caseInsensitiveCompare(locale) == .orderedSame }) { return match }
        let available = languages.map(\.locale).sorted().joined(separator: ", ")
        throw AppStoreServiceError.notFound(
            "Localization '\(locale)' was not found on version '\(target.label)' (available locales: \(available.isEmpty ? "none" : available))."
        )
    }
}

/// `--product-page` of the `apple assets` commands.
struct AppleAssetPageOptions: ParsableArguments, Sendable {
    @Option(name: .long, help: "Work on a custom product page (ID or exact name) instead of the app version.")
    var productPage: String?

    var value: String? { CLIValues.trimmedNonEmpty(productPage) }

    /// `--app-version` and `--platform` choose an app version, which a product page doesn't belong to.
    func validate(with app: AppleAssetAppOptions) throws {
        guard productPage != nil else { return }
        guard value != nil else { throw ValidationError("--product-page can't be empty.") }
        if CLIValues.trimmedNonEmpty(app.appVersion) != nil {
            throw ValidationError("Cannot combine --product-page with --app-version.")
        }
        guard try app.parsedPlatform() == .IOS else {
            throw ValidationError("Custom product pages exist only for iOS; --product-page can't be combined with --platform \(app.platform).")
        }
    }

    /// Resolves the app version, or with `--product-page` the page's newest version (or `pageVersion`).
    /// - Parameter requireEditable: Fail unless the version can be edited; product pages name what to do instead.
    func resolveTarget(
        app: AppleAssetAppOptions,
        service: AppStoreService,
        appId: String,
        pageVersion: String? = nil,
        requireEditable: Bool
    ) async throws -> AppleAssetTarget {
        let target: AppleAssetTarget
        if let value {
            Log("🔍 Resolving product page '\(value)' for App ID '\(appId)'...".dim)
            let page = try AppleProductPageSupport.page(idOrName: value, in: try await service.fetchProductPages(appId: appId))
            let version = requireEditable
                ? try AppleProductPageSupport.editableVersion(of: page)
                : try AppleProductPageSupport.version(pageVersion, of: page)
            target = AppleAssetTarget(page: page, version: version)
        } else {
            let platform = try app.parsedPlatform()
            Log("🔍 Resolving App Store version for App ID '\(appId)' (\(platform.rawValue))...".dim)
            target = AppleAssetTarget(try await service.resolveAppStoreVersion(
                appId: appId,
                platform: platform,
                versionString: app.appVersion,
                requireEditable: requireEditable
            ))
        }
        Log("   Using version \(target.label) [ID: \(target.id), State: \(target.state)]".dim)
        return target
    }
}

/// `--page-version` of the reading commands (`list`, `download`).
struct AppleAssetPageVersionOptions: ParsableArguments, Sendable {
    @Option(name: .long, help: "Product page version to read (with --product-page; defaults to the newest).")
    var pageVersion: String?

    func validate(with page: AppleAssetPageOptions) throws {
        guard pageVersion != nil else { return }
        guard page.value != nil else { throw ValidationError("--page-version requires --product-page.") }
        guard CLIValues.trimmedNonEmpty(pageVersion) != nil else { throw ValidationError("--page-version can't be empty.") }
    }
}

extension AppleAssetSlot {
    /// Custom product pages take iPhone and iPad screenshots, a header and a search results image
    /// (`appAssetLibraryRefData`, feature `CUSTOM_PRODUCT_PAGES`; see `apple assets specs`).
    var isAllowedOnProductPages: Bool {
        guard let slot = screenshotSlot else { return true }
        return slot.placementType == .APP_SCREENSHOT
            && (slot.placementGroup.hasPrefix("IPHONE_") || slot.placementGroup.hasPrefix("IPAD_"))
    }
}
