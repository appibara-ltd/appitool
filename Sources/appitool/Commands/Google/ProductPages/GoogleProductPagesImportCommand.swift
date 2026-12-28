import ArgumentParser
import Foundation

struct GoogleProductPagesImportCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: "Puts the texts of an edited listing.csv back into the text files of a local product page."
    )

    @OptionGroup
    var app: GoogleProductPageAppOptions

    @Option(name: .long, help: "Product page to change (ID or exact name).")
    var productPage: String

    @Option(name: .shortAndLong, help: "The listing.csv to read (UTF-8, separated by ',' or ';').")
    var file: String

    @Option(name: .long, help: "Import only this language.")
    var locale: String?

    @Flag(name: .long, help: "Show which texts would change without writing files.")
    var dryRun: Bool = false

    func validate() throws {
        if CLIValues.trimmedNonEmpty(productPage) == nil { throw ValidationError("--product-page can't be empty.") }
        if CLIValues.trimmedNonEmpty(file) == nil { throw ValidationError("--file can't be empty.") }
    }

    func execute() async throws {
        let page = try app.resolve().requirePage(idOrName: productPage.trimmingCharacters(in: .whitespacesAndNewlines))
        try ProductPageTexts.importFile(
            file, fields: GoogleProductPage.textFields.map(\.field), pageFolder: page.folder, locale: locale, dryRun: dryRun,
            nextStep: "Only local files changed. Export the page again and update it in Play Console."
        )
    }
}
