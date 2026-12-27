import AppleServices
import ArgumentParser
import Foundation
import Rainbow

/// Deletes a page with all its versions. Destructive: skipped in CI mode unless `--no-ci`.
struct AppleProductPagesDeleteCommand: DestructiveCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Deletes a custom product page with all its versions."
    )

    var destructiveCommandDescription: String { "apple product-pages delete" }

    @OptionGroup
    var appleCredentials: AppleCredentialsOptions

    @OptionGroup
    var ciOptions: GlobalCIOptions

    @Option(name: .long, help: "ID of the product page (see 'apple product-pages list').")
    var id: String

    @Flag(name: .long, help: "Show which page would be deleted without deleting it.")
    var dryRun: Bool = false

    func validate() throws {
        if CLIValues.trimmedNonEmpty(id) == nil {
            throw ValidationError("--id can't be empty.")
        }
    }

    func execute() async throws {
        let service = try appleCredentials.requireService()
        let page = try await service.fetchProductPage(id: id.trimmingCharacters(in: .whitespacesAndNewlines))
        let label = "\(AppleProductPageSupport.label(page)) with \(page.versions.count) version(s)"
        if dryRun {
            Log("🟡 [Dry Run] Would delete product page \(label).".yellow)
            return
        }

        Log("🚮 Deleting product page \(label)...".dim)
        do {
            if try await service.deleteProductPage(id: page.id) {
                Log("🟢 Deleted product page \(label).".green.bold)
            } else {
                Log("🟡 Product page \(label) no longer exists (already deleted).".yellow)
            }
        } catch {
            throw CommandError(
                "Could not delete product page \(label): \(error.localizedDescription)",
                hint: AppleProductPageSupport.hint(for: error)
            )
        }
    }
}
