import ArgumentParser
import Foundation
import Rainbow

/// Deletes the local folder of a page. Destructive: skipped in CI mode unless `--no-ci`.
struct GoogleProductPagesDeleteCommand: DestructiveCommand {
    static let configuration = CommandConfiguration(
        commandName: "delete",
        abstract: "Deletes the local folder of a product page with its texts and images. The page in Play Console stays."
    )

    var destructiveCommandDescription: String { "google product-pages delete" }

    @OptionGroup
    var app: GoogleProductPageAppOptions

    @OptionGroup
    var ciOptions: GlobalCIOptions

    @Option(name: .long, help: "ID of the product page (see 'google product-pages list').")
    var id: String

    @Flag(name: .long, help: "Show what would be deleted without deleting it.")
    var dryRun: Bool = false

    func validate() throws {
        if CLIValues.trimmedNonEmpty(id) == nil { throw ValidationError("--id can't be empty.") }
    }

    func execute() async throws {
        let page = try app.resolve().requirePage(id: id.trimmingCharacters(in: .whitespacesAndNewlines))
        let label = "\(GoogleProductPageSupport.label(page)) with \(page.locales.count) language(s) and \(page.imageCount) image(s)"
        if dryRun {
            Log("🟡 [Dry Run] Would delete local product page \(label): \(page.folder.path)".yellow)
            return
        }
        try FileManager.default.removeItem(at: page.folder)
        Log("🟢 Deleted local product page \(label).".green.bold)
        Log("💡 If the page is in Play Console, it stays there. Delete it there too if you no longer need it.".dim)
    }
}
