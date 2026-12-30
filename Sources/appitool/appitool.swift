import ArgumentParser
import Foundation

@main
struct appitool: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "appitool",
        abstract: "A unified CLI utility for Apple App Store Connect and Google Play operations.",
        version: "0.13.12",
        subcommands: [
            BuildCommand.self,
            CleanCommand.self,
            CheckCommand.self,
            ComplianceCommand.self,
            FlowCommand.self,
            FontsCommand.self,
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
            PrebuildsCommand.self,
            SkillsCommand.self,
        ]
    )

    @OptionGroup
    var ciOptions: GlobalCIOptions

    /// Line-buffers stdout (see `StdoutBuffering`) before running the command.
    static func main() async {
        StdoutBuffering.lineBuffer()
        await main(nil)
    }
}
