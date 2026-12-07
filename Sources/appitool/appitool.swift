import ArgumentParser
import Foundation
#if canImport(Glibc)
@preconcurrency import Glibc // `stdout` is a mutable C global; Swift 6 rejects it without @preconcurrency.
#elseif canImport(Musl)
@preconcurrency import Musl
#endif

@main
struct appitool: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "appitool",
        abstract: "A unified CLI utility for Apple App Store Connect and Google Play operations.",
        version: "0.12.7",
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

    /// Line-buffers stdout before running the command. When stdout is a pipe (CI logs, `| tee`), libc buffers it
    /// in 4 KB blocks, so progress lines would only appear once a later step fills the buffer.
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        await main(nil)
    }
}
