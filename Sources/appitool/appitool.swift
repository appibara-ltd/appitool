import ArgumentParser
import Foundation

@main
struct appitool: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "appitool",
        abstract: "A unified CLI utility for Apple App Store Connect and Google Play operations.",
        version: "0.12.5",
        subcommands: [
            BuildCommand.self,
            CleanCommand.self,
            CheckCommand.self,
            FlowCommand.self,
            KokonoCommand.self,
            SlackCommand.self,
            SelfUpdateCommand.self,
            AttestationCommand.self,
            MatchCommand.self,
            AppleCommand.self,
            GoogleCommand.self,
            FirebaseCommand.self,
            InspectCommand.self,
            MarketingCommand.self,
            NotesCommand.self,
            SkillsCommand.self,
        ]
    )
    @OptionGroup
    var ciOptions: GlobalCIOptions
}
