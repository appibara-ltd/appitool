import ArgumentParser
import Foundation
import MarketingRenderer

extension MarketingSchema.Document: ExpressibleByArgument {}

/// Prints every layout or content JSON key with its type and rules, so files can be written
/// without opening the docs.
struct MarketingSchemaCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "schema",
        abstract: "Print every layout or content JSON key with its type and rules.",
        discussion: """
        Without -t, prints the layout reference, then the content reference.

        Examples:
          appitool marketing schema -t layout
          appitool marketing schema -t content
        """
    )

    @Option(name: .shortAndLong, help: "Which JSON to describe: layout or content. Defaults to both.")
    var type: MarketingSchema.Document?

    func execute() async throws {
        let documents = type.map { [$0] } ?? MarketingSchema.Document.allCases
        Log(documents.map { MarketingSchema.reference(for: $0) }.joined(separator: "\n"), terminator: "")
    }
}
