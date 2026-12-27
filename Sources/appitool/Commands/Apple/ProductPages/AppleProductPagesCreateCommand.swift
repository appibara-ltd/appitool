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
                Log("🟡 [Dry Run] Would create product page '\(name)' with its first version, in the app's primary language.".yellow)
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

    /// The page starts with the app's primary language; App Store Connect requires one.
    private func createPage(service: AppStoreService, appId: String, name: String, deepLink: String?) async throws -> String {
        do {
            let locale = try await service.fetchPrimaryLocale(appId: appId)
            Log("🆕 Creating product page '\(name)' (\(locale))...".dim)
            return try await service.createProductPage(appId: appId, name: name, locale: locale, deepLink: deepLink)
        } catch {
            throw CommandError(
                "Could not create product page '\(name)': \(error.localizedDescription)",
                hint: AppleProductPageSupport.hint(for: error)
            )
        }
    }

    private func createVersion(service: AppStoreService, pageId: String, deepLink: String?, failure: String) async throws {
        Log("🆕 Creating a version of product page [ID: \(pageId)]...".dim)
        do {
            _ = try await service.createProductPageVersion(pageId: pageId, deepLink: deepLink)
        } catch {
            throw CommandError("\(failure): \(error.localizedDescription)", hint: AppleProductPageSupport.hint(for: error))
        }
    }

    /// Whether a new version starts as a copy of the last one isn't documented, so compare them. The version exists
    /// already: a failure here is only a warning.
    private func warnAboutLostValues(service: AppStoreService, previous: ProductPageVersionInfo, current: ProductPageVersionInfo) async {
        if let link = previous.deepLink, current.deepLink == nil {
            Log("🟡 The previous version had the deep link \(link); the new one has none. Set it with 'apple product-pages update --deep-link'.".yellow)
        }
        await AppleProductPageSupport.warnAboutLostPromotionalText(service: service, previous: previous, current: current)
    }
}
