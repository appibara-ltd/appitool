import AppleServices
import ArgumentParser
import Foundation
import Rainbow

struct AppleProductPagesListCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Lists custom product pages with their link, visibility, and newest version."
    )

    @OptionGroup
    var app: AppleProductPageAppOptions

    @Option(name: .long, help: "Show only one product page (ID or exact name).")
    var productPage: String?

    @Flag(name: .long, help: "Show all versions of each page, newest first, and its local folder.")
    var versions: Bool = false

    @Flag(name: .long, help: "Output raw JSON.")
    var json: Bool = false

    var logsToStandardError: Bool { json }

    func validate() throws {
        if productPage != nil && CLIValues.trimmedNonEmpty(productPage) == nil {
            throw ValidationError("--product-page can't be empty.")
        }
    }

    func execute() async throws {
        let service = try app.appleCredentials.requireService()
        let (appId, project) = try await app.resolve(service: service)
        var pages = try await service.fetchProductPages(appId: appId)
        if let value = CLIValues.trimmedNonEmpty(productPage) {
            pages = [try AppleProductPageSupport.page(idOrName: value, in: pages)]
        }

        if json {
            print(try AppleProductPageJSON.string(pages.map { AppleProductPageJSON(page: $0, includesVersions: versions) }))
            return
        }
        guard !pages.isEmpty else {
            Log("🟡 App '\(appId)' has no custom product pages.".yellow)
            return
        }
        for page in pages {
            Log("\n📄 \(page.name ?? "-")".bold + " [ID: \(page.id)] ".dim + AppleProductPageSupport.badge(page.status))
            AppleProductPageSupport.logDetails(page)
            guard versions else { continue }
            AppleProductPageSupport.logFolder(project: project, pageId: page.id)
            Log("   Versions:".dim)
            for version in page.versions {
                Log("     • \(version.number ?? "-") [\(version.state ?? "UNKNOWN")]" + " [ID: \(version.id)]".dim + (version.deepLink.map { " → \($0)" } ?? ""))
            }
        }
        Log("")
    }
}
