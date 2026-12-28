import ArgumentParser
import Foundation
import Rainbow

struct GoogleProductPagesCheckCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Shows whether a local product page is missing, invalid, ready, or exported, and every problem found."
    )

    @OptionGroup
    var app: GoogleProductPageAppOptions

    @Option(name: .shortAndLong, help: "Name of the product page (defaults to '\(AppleProductPageSelection.defaultName)').")
    var name: String?

    @Option(name: .long, help: "ID of the product page, instead of --name.")
    var productPage: String?

    @Option(name: .long, help: "Exit with code 1 unless the page has this status (missing, invalid, ready, exported).")
    var status: GoogleProductPageStatus?

    @Flag(name: .long, help: "Output raw JSON.")
    var json: Bool = false

    var logsToStandardError: Bool { json }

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

    func execute() async throws {
        let store = try app.resolve()
        let id = CLIValues.trimmedNonEmpty(productPage)
        let wantedName = CLIValues.trimmedNonEmpty(name) ?? AppleProductPageSelection.defaultName
        let page = try id.map { try store.page(id: $0) } ?? store.page(named: wantedName)
        let current = page?.status ?? .missing

        if json {
            print(try AppleProductPageJSON.string(GoogleProductPageJSON(page: page, packageName: store.packageName)))
        } else if let page {
            Log("📄 Product page \(GoogleProductPageSupport.label(page)): " + GoogleProductPageSupport.badge(current))
            GoogleProductPageSupport.logDetails(page, packageName: store.packageName)
            GoogleProductPageSupport.logProblems(page)
            Log("💡 \(GoogleProductPageSupport.localOnlyNote)".dim)
        } else {
            Log("📄 Product page '\(id ?? wantedName)': " + GoogleProductPageSupport.badge(current))
        }
        if let warning = GoogleProductPageSupport.countWarning(try GoogleProductPage.scan(root: store.root).ids.count) {
            Log("🟡 \(warning)".yellow)
        }

        if let status, status != current {
            Log("🟡 The status is '\(current.rawValue)', not '\(status.rawValue)'.".yellow)
            throw ExitCode.failure
        }
    }
}
