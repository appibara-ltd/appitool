import ArgumentParser
import Foundation

struct ComplianceCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "compliance",
        abstract: "Checks an app against the App Store Review Guidelines before you submit it.",
        subcommands: [
            ComplianceCheckCommand.self,
            ComplianceReviewCommand.self,
        ]
    )
}
