import AppleServices
import ArgumentParser
import Foundation

struct AppleProductPagesImportCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "import",
        abstract: "Puts the texts of an edited listing.csv back into the local text files of a custom product page."
    )

    @OptionGroup
    var app: AppleProductPageAppOptions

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
        let (page, pageFolder) = try await app.resolvePage(productPage)
        try ProductPageTexts.importFile(
            file, fields: [AppleMetadataField.promotionalText.field], pageFolder: pageFolder, locale: locale, dryRun: dryRun,
            nextStep: "Only local files changed. Send them with 'appitool apple metadata upload --product-page \(page.id)'."
        )
    }
}
