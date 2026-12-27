import AppleServices
import ArgumentParser
import Foundation
import Rainbow

struct AppleProductPagesUpdateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Changes the name, visibility, or deep link of a custom product page."
    )

    @OptionGroup
    var appleCredentials: AppleCredentialsOptions

    @Option(name: .long, help: "ID of the product page (see 'apple product-pages list').")
    var id: String

    @Option(name: .shortAndLong, help: "New name.")
    var name: String?

    @Flag(name: .long, inversion: .prefixedNo, help: "Show or hide the page (unchanged when omitted).")
    var visible: Bool?

    @Option(name: .long, help: "Set or replace the deep link of the editable version (e.g. myapp://winter).")
    var deepLink: String?

    @Flag(name: .long, help: "Remove the deep link of the editable version.")
    var noDeepLink: Bool = false

    @Flag(name: .long, help: "Show what would change without changing it.")
    var dryRun: Bool = false

    func validate() throws {
        if CLIValues.trimmedNonEmpty(id) == nil {
            throw ValidationError("--id can't be empty.")
        }
        if name != nil && CLIValues.trimmedNonEmpty(name) == nil {
            throw ValidationError("--name can't be empty.")
        }
        if deepLink != nil && noDeepLink {
            throw ValidationError("Use either --deep-link or --no-deep-link, not both.")
        }
        if deepLink != nil && CLIValues.trimmedNonEmpty(deepLink) == nil {
            throw ValidationError("--deep-link can't be empty; use --no-deep-link to remove it.")
        }
        if name == nil && visible == nil && deepLink == nil && !noDeepLink {
            throw ValidationError("Nothing to change. Use --name, --visible, --no-visible, --deep-link, or --no-deep-link.")
        }
    }

    func execute() async throws {
        let service = try appleCredentials.requireService()
        let page = try await service.fetchProductPage(id: id.trimmingCharacters(in: .whitespacesAndNewlines))
        let label = AppleProductPageSupport.label(page)
        let newName = CLIValues.trimmedNonEmpty(name)
        let newLink = CLIValues.trimmedNonEmpty(deepLink)

        // The deep link belongs to a version, so check that one can be edited before the first change.
        var linkVersion: ProductPageVersionInfo?
        if newLink != nil || noDeepLink {
            let version = try Self.editableVersion(of: page)
            if noDeepLink && version.deepLink == nil {
                Log("💡 \(AppleProductPageSupport.label(version)) of product page \(label) has no deep link to remove.")
            } else {
                linkVersion = version
            }
        }

        var changes: [String] = []
        if let newName { changes.append("name → '\(newName)'") }
        if let visible { changes.append(visible ? "visible" : "hidden") }
        if let linkVersion {
            changes.append("deep link of version \(linkVersion.number ?? "-") → \(newLink ?? "removed")")
        }
        guard !changes.isEmpty else { return }
        let summary = changes.joined(separator: ", ")
        if dryRun {
            Log("🟡 [Dry Run] Would update product page \(label): \(summary).".yellow)
            return
        }

        var updatedPage = false
        do {
            if newName != nil || visible != nil {
                try await service.updateProductPage(id: page.id, name: newName, visible: visible)
                updatedPage = true
            }
            if let linkVersion {
                try await service.updateProductPageDeepLink(versionId: linkVersion.id, deepLink: newLink)
            }
        } catch {
            throw CommandError(
                "Could not update \(updatedPage ? "the deep link of " : "")product page \(label): \(error.localizedDescription)"
                    + (updatedPage ? " Its name and visibility were already updated as asked." : ""),
                hint: AppleProductPageSupport.hint(for: error)
            )
        }
        Log("🟢 Updated product page \(label): \(summary).".green.bold)
    }

    static func editableVersion(of page: ProductPageInfo) throws -> ProductPageVersionInfo {
        if page.status == .editable, let version = page.newestVersion { return version }
        let state = page.newestVersion.map { "its newest is \(AppleProductPageSupport.label($0))" } ?? "it has no version"
        throw CommandError(
            "Product page \(AppleProductPageSupport.label(page)) has no version whose deep link can be changed: \(state). Nothing was changed.",
            hint: page.status == .locked
                ? AppleProductPageSupport.lockedHint
                : "Create the next version with 'appitool apple product-pages create --product-page \(page.id)'."
        )
    }
}
