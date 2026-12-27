import AppleServices
import ArgumentParser
import Foundation
import Rainbow

/// Creates a page, or the next version of an approved one. It makes something or fails; it never does nothing.
struct AppleProductPagesCreateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Creates a custom product page, or the next version of one whose newest version is approved."
    )

    @OptionGroup
    var app: AppleProductPageAppOptions

    @OptionGroup
    var selection: AppleProductPageSelection

    @Option(name: .long, help: "Deep link the page opens in the app (e.g. myapp://winter).")
    var deepLink: String?

    @Flag(name: .long, help: "Show what would be created without creating it.")
    var dryRun: Bool = false

    @Flag(name: .long, help: "Output raw JSON.")
    var json: Bool = false

    var logsToStandardError: Bool { json }

    func validate() throws {
        if deepLink != nil && CLIValues.trimmedNonEmpty(deepLink) == nil {
            throw ValidationError("--deep-link can't be empty.")
        }
        if dryRun && json {
            throw ValidationError("--json can't be combined with --dry-run: nothing is created, so there is no ID to print.")
        }
    }

    func execute() async throws {
        let service = try app.appleCredentials.requireService()
        let (appId, project) = try await app.resolve(service: service)
        let link = CLIValues.trimmedNonEmpty(deepLink)
        let existing = try selection.find(in: try await service.fetchProductPages(appId: appId))

        let pageId: String
        if let existing {
            try Self.requireNoOpenVersion(existing)
            if dryRun {
                Log("🟡 [Dry Run] Would create the next version of product page \(AppleProductPageSupport.label(existing)).".yellow)
                return
            }
            try await createVersion(service: service, pageId: existing.id, deepLink: link, failure: "Could not create the next version of product page \(AppleProductPageSupport.label(existing))")
            pageId = existing.id
        } else {
            let name = selection.resolvedName
            if dryRun {
                Log("🟡 [Dry Run] Would create product page '\(name)' with its first version.".yellow)
                return
            }
            pageId = try await createPage(service: service, appId: appId, name: name, deepLink: link)
        }

        let page: ProductPageInfo
        do {
            page = try await service.fetchProductPage(id: pageId)
        } catch {
            throw CommandError(
                "Product page [ID: \(pageId)] was created or got a new version, but reading it back failed: \(error.localizedDescription)",
                hint: "Look at it with 'appitool apple product-pages check --product-page \(pageId)'."
            )
        }
        if let previous = existing?.newestVersion, let current = page.newestVersion, current.id != previous.id {
            await warnAboutLostValues(service: service, previous: previous, current: current)
        }

        if json {
            print(try AppleProductPageJSON.string(AppleProductPageJSON(page: page)))
            return
        }
        let what = page.newestVersion.map { existing == nil ? "" : "\(AppleProductPageSupport.label($0)) of " } ?? ""
        Log("🟢 Created \(what)product page \(AppleProductPageSupport.label(page)).".green.bold)
        AppleProductPageSupport.logDetails(page)
        AppleProductPageSupport.logFolder(project: project, pageId: page.id)
    }

    /// Fails when the newest version can still be edited or is in review: App Store Connect allows one at a time.
    static func requireNoOpenVersion(_ page: ProductPageInfo) throws {
        guard page.status != .approved, let version = page.newestVersion else { return }
        let label = AppleProductPageSupport.label(page)
        if page.status == .editable {
            throw CommandError("Product page \(label) already has \(AppleProductPageSupport.label(version)) to edit; nothing was created.")
        }
        throw CommandError(
            "Product page \(label) has \(AppleProductPageSupport.label(version)) in a review submission; nothing was created.",
            hint: AppleProductPageSupport.lockedHint
        )
    }

    private func createPage(service: AppStoreService, appId: String, name: String, deepLink: String?) async throws -> String {
        Log("🆕 Creating product page '\(name)'...".dim)
        let pageId: String
        do {
            pageId = try await service.createProductPage(appId: appId, name: name)
        } catch {
            throw CommandError(
                "Could not create product page '\(name)': \(error.localizedDescription)",
                hint: AppleProductPageSupport.hint(for: error)
            )
        }

        // App Store Connect may or may not have added the first version itself.
        let failure = "Product page '\(name)' was created [ID: \(pageId)], but its first version is not ready"
        let versions: [ProductPageVersionInfo]
        do {
            versions = try ProductPageVersionInfo.newestFirst(try await service.fetchProductPageVersions(pageId: pageId))
        } catch {
            throw CommandError("\(failure): \(error.localizedDescription)", hint: Self.recoveryHint(pageId: pageId))
        }
        guard let first = versions.first else {
            try await createVersion(service: service, pageId: pageId, deepLink: deepLink, failure: failure, hint: Self.recoveryHint(pageId: pageId))
            return pageId
        }
        if let deepLink {
            do {
                try await service.updateProductPageDeepLink(versionId: first.id, deepLink: deepLink)
            } catch {
                throw CommandError(
                    "Product page '\(name)' was created [ID: \(pageId)], but its deep link could not be set: \(error.localizedDescription)",
                    hint: "Set it with 'appitool apple product-pages update --id \(pageId) --deep-link <url>'."
                )
            }
        }
        return pageId
    }

    private static func recoveryHint(pageId: String) -> String {
        "Look at it with 'appitool apple product-pages check --product-page \(pageId)'. If it has no version, run 'appitool apple product-pages create --product-page \(pageId)'."
    }

    private func createVersion(service: AppStoreService, pageId: String, deepLink: String?, failure: String, hint: String? = nil) async throws {
        Log("🆕 Creating a version of product page [ID: \(pageId)]...".dim)
        do {
            _ = try await service.createProductPageVersion(pageId: pageId, deepLink: deepLink)
        } catch {
            throw CommandError("\(failure): \(error.localizedDescription)", hint: hint ?? AppleProductPageSupport.hint(for: error))
        }
    }

    /// Whether a new version starts as a copy of the last one isn't documented, so compare them. The version exists
    /// already: a failure here is only a warning.
    private func warnAboutLostValues(service: AppStoreService, previous: ProductPageVersionInfo, current: ProductPageVersionInfo) async {
        if let link = previous.deepLink, current.deepLink == nil {
            Log("🟡 The previous version had the deep link \(link); the new one has none. Set it with 'apple product-pages update --deep-link'.".yellow)
        }
        do {
            let before = try await service.fetchProductPageLocalizations(versionId: previous.id)
            let after = try await service.fetchProductPageLocalizations(versionId: current.id)
            let lost = Self.localesWithLostPromotionalText(previous: before, current: after)
            guard !lost.isEmpty else { return }
            Log("🟡 The new version has no promotional text for \(lost.joined(separator: ", ")), but the previous one had. Add it in App Store Connect.".yellow)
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
}
