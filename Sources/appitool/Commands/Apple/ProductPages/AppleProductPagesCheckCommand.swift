import AppleServices
import ArgumentParser
import Foundation
import Rainbow

/// Reads what can be done with a page. `check --status editable || create` makes sure there is a version to edit.
struct AppleProductPagesCheckCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Shows whether a custom product page is missing, editable, approved, or locked."
    )

    @OptionGroup
    var app: AppleProductPageAppOptions

    @OptionGroup
    var selection: AppleProductPageSelection

    @Option(name: .long, help: "Exit with code 1 unless the page has this status (missing, editable, approved, locked).")
    var status: ProductPageStatus?

    @Flag(name: .long, help: "Output raw JSON.")
    var json: Bool = false

    var logsToStandardError: Bool { json }

    func execute() async throws {
        let service = try app.appleCredentials.requireService()
        let (appId, project) = try await app.resolve(service: service)
        let page = try selection.find(in: try await service.fetchProductPages(appId: appId))
        let current = page?.status ?? .missing

        if json {
            print(try AppleProductPageJSON.string(AppleProductPageJSON(page: page)))
        } else if let page {
            Log("📄 Product page \(AppleProductPageSupport.label(page)): " + AppleProductPageSupport.badge(current))
            AppleProductPageSupport.logDetails(page)
            AppleProductPageSupport.logFolder(project: project, pageId: page.id)
        } else {
            Log("📄 Product page '\(selection.resolvedName)': " + AppleProductPageSupport.badge(current))
        }

        if let status, status != current {
            Log("🟡 The status is '\(current.rawValue)', not '\(status.rawValue)'.".yellow)
            throw ExitCode.failure
        }
    }
}
