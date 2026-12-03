import ArgumentParser
import Foundation

/// Group command for Android keystores via Git storage.
///
/// Actions are subcommands: `sync` (default; adds an existing keystore with `-k`) and `create`.
struct MatchAndroidCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "android",
        abstract: "Syncs, adds, or creates Android keystores using Git storage.",
        subcommands: [
            MatchAndroidSyncCommand.self,
            MatchAndroidCreateCommand.self,
        ],
        defaultSubcommand: MatchAndroidSyncCommand.self
    )
}
