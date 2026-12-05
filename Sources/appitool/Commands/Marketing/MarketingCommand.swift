import ArgumentParser
import Foundation

/// Marketing images (App Store / Google Play screenshots with texts, tags and phone frames)
/// rendered by the MarketingRenderer library: a layout JSON says where things go, a
/// content JSON says what goes there.
struct MarketingCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "marketing",
        abstract: "Render store marketing images from a layout JSON and a content JSON.",
        subcommands: [
            MarketingRenderCommand.self,
            MarketingBatchCommand.self,
            MarketingSchemaCommand.self,
            MarketingTemplateCommand.self,
            MarketingValidateCommand.self,
        ]
    )
}
