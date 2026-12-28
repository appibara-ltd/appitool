import ArgumentParser
import Foundation
import Rainbow

struct GoogleProductPagesUpdateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Changes the name of a local product page. The ID can't change, because it is part of the store link."
    )

    @OptionGroup
    var app: GoogleProductPageAppOptions

    @Option(name: .long, help: "ID of the product page (see 'google product-pages list').")
    var id: String

    @Option(name: .shortAndLong, help: "New name.")
    var name: String

    @Flag(name: .long, help: "Show what would change without changing it.")
    var dryRun: Bool = false

    func validate() throws {
        if CLIValues.trimmedNonEmpty(id) == nil { throw ValidationError("--id can't be empty.") }
        if CLIValues.trimmedNonEmpty(name) == nil { throw ValidationError("--name can't be empty.") }
    }

    func execute() async throws {
        let page = try app.resolve().requirePage(id: id.trimmingCharacters(in: .whitespacesAndNewlines))
        let newName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = "product page \(GoogleProductPageSupport.label(page)): name → '\(newName)'"
        if dryRun {
            Log("🟡 [Dry Run] Would update local \(summary).".yellow)
            return
        }
        var file = page.file
        file.name = newName
        try file.write(to: page.folder)
        Log("🟢 Updated local \(summary).".green.bold)
        Log("💡 If the page is already in Play Console, change its name there too.".dim)
    }
}
