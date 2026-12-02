import ArgumentParser
import Foundation
import Rainbow

/// Installs the appitool agent skill into `.agents/skills/appitool/` and links it into `.claude/skills/` for Claude Code.
struct SkillsInstallCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "install",
        abstract: "Write .agents/skills/appitool/SKILL.md (Codex, Cursor, ...) and link it into .claude/skills/ (Claude Code)."
    )

    @Option(name: .long, help: "Project folder to install the skill into. Defaults to the current directory.")
    var projectDir: String?

    @Flag(name: .long, help: "Install for your user (~/.agents/skills and ~/.claude/skills) instead of the project.")
    var global: Bool = false

    @Flag(name: .long, help: "Overwrite an existing .agents/skills/appitool/SKILL.md.")
    var force: Bool = false

    func validate() throws {
        if global && CLIValues.trimmedNonEmpty(projectDir) != nil {
            throw ValidationError("Cannot combine --global with --project-dir.")
        }
    }

    /// The folder that gets `.agents/` and `.claude/`: the home directory with `--global`, otherwise the project.
    var root: URL {
        if global {
            return FileManager.default.homeDirectoryForCurrentUser
        }
        let path = CLIValues.trimmedNonEmpty(projectDir).map { ($0 as NSString).expandingTildeInPath }
            ?? FileManager.default.currentDirectoryPath
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    func execute() async throws {
        let root = root
        let skillFile = AgentSkill.skillFile(root: root)
        if !force && FileManager.default.fileExists(atPath: skillFile.path) {
            throw CommandError("\(skillFile.path) already exists.", hint: "Pass --force to overwrite it with the skill from appitool \(appitool.configuration.version).")
        }

        let linkStatus = try AgentSkill.install(root: root)
        let link = AgentSkill.claudeLink(root: root)

        Log("🧩 Installed the appitool agent skill (appitool \(appitool.configuration.version)).".green)
        Log("   Skill:       \(skillFile.path)")
        Log("                read by agents that use .agents/skills (Codex, Cursor, ...)".dim)
        switch linkStatus {
        case .created:
            Log("   Claude Code: \(link.path) → \(AgentSkill.claudeLinkDestination)")
        case .alreadyLinked:
            Log("   Claude Code: \(link.path) → \(AgentSkill.claudeLinkDestination) (already linked)")
        case .keptExisting:
            Log("🟡 Claude Code: \(link.path) already exists and was left unchanged, so Claude Code keeps using it.".yellow)
            Log("   To use this skill instead, remove it and run 'appitool skills install' again.".dim)
        }
        if !global {
            Log("\n💡 Commit .agents/skills/appitool and the .claude/skills/appitool link so everyone on the project gets the skill.".dim)
        }
        Log("")
    }
}
