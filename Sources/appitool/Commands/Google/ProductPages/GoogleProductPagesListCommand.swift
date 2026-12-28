import ArgumentParser
import Foundation
import Rainbow

struct GoogleProductPagesListCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Lists local product pages with their store link, languages, and status."
    )

    @OptionGroup
    var app: GoogleProductPageAppOptions

    @Option(name: .long, help: "Show only one product page (ID or exact name).")
    var productPage: String?

    @Flag(name: .long, help: "Output raw JSON.")
    var json: Bool = false

    var logsToStandardError: Bool { json }

    func validate() throws {
        if productPage != nil && CLIValues.trimmedNonEmpty(productPage) == nil {
            throw ValidationError("--product-page can't be empty.")
        }
    }

    func execute() async throws {
        let store = try app.resolve()
        let pages = try CLIValues.trimmedNonEmpty(productPage).map { [try store.requirePage(idOrName: $0)] } ?? store.pages()
        let unregistered = productPage == nil ? try GoogleProductPage.scan(root: store.root).unregistered : []

        if json {
            print(try AppleProductPageJSON.string(pages.map { GoogleProductPageJSON(page: $0, packageName: store.packageName) }))
        } else if pages.isEmpty {
            Log("🟡 No local product pages in \(store.root.path).".yellow)
        } else {
            for page in pages {
                Log("\n📄 \(page.name)".bold + " [ID: \(page.id)] ".dim + GoogleProductPageSupport.badge(page.status))
                GoogleProductPageSupport.logDetails(page, packageName: store.packageName)
                if !page.problems.isEmpty { Log("   Problems:  ".dim + "\(page.problems.count) (see 'product-pages check --product-page \(page.id)')") }
            }
            Log("\n💡 \(GoogleProductPageSupport.localOnlyNote)".dim)
        }
        for id in unregistered {
            Log("🟡 The folder '\(id)' has no \(GoogleProductPageFile.fileName). Make it a page with 'appitool google product-pages create --id \(id) -n <name>'.".yellow)
        }
        if let warning = GoogleProductPageSupport.countWarning(pages.count) { Log("🟡 \(warning)".yellow) }
    }
}
