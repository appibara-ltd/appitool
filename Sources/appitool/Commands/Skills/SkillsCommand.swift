import ArgumentParser
import Foundation

/// Agent skills that teach coding agents (Claude Code, Codex, Cursor, ...) how to use appitool.
struct SkillsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skills",
        abstract: "Install the appitool agent skill for coding agents (Claude Code, Codex, Cursor, ...).",
        subcommands: [
            SkillsInstallCommand.self,
        ]
    )
}
