import ArgumentParser
import Foundation
import MarketingRenderer

extension MarketingSchema.Document: ExpressibleByArgument {}

/// Prints every layout or content JSON key with its type and rules, so files can be written
/// without opening the docs.
struct MarketingSchemaCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "schema",
        abstract: "Print every layout, content or batch manifest JSON key with its type and rules.",
        discussion: """
        Without -t, prints the layout, content and batch manifest references.

        Examples:
          appitool marketing schema -t layout
          appitool marketing schema -t content
          appitool marketing schema -t batch
        """
    )

    @Option(name: .shortAndLong, help: "Which JSON to describe: layout, content or batch. Defaults to all.")
    var type: MarketingSchema.Document?

    func execute() async throws {
        let documents = type.map { [$0] } ?? MarketingSchema.Document.allCases
        Log(documents.map { MarketingSchema.reference(for: $0) }.joined(separator: "\n"), terminator: "")
    }
}
