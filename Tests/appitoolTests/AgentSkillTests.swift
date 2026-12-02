import ArgumentParser
import Foundation
import Testing
@testable import appitool

@Suite("Agent Skill Tests")
struct AgentSkillTests {
    private let fm = FileManager.default

    @Test("The embedded skill matches docs/public/skills/appitool/SKILL.md")
    func contentMatchesDocsCopy() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // appitoolTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()
        let docsCopy = try String(contentsOf: repoRoot.appendingPathComponent("docs/public/skills/appitool/SKILL.md"), encoding: .utf8)
        #expect(AgentSkill.content == docsCopy)
        #expect(AgentSkill.content.hasPrefix("---\nname: appitool\ndescription: "))
    }

    @Test("install writes .agents/skills/appitool/SKILL.md and a relative Claude Code symlink")
    func freshInstall() throws {
        let root = try TestFiles.makeTempDir()
        defer { try? fm.removeItem(at: root) }

        #expect(try AgentSkill.install(root: root) == .created)
        let skill = AgentSkill.skillFile(root: root)
        #expect(try String(contentsOf: skill, encoding: .utf8) == AgentSkill.content)

        let link = AgentSkill.claudeLink(root: root)
        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == "../../.agents/skills/appitool")
        // Claude Code sees the same SKILL.md through the link.
        #expect(try String(contentsOf: link.appendingPathComponent("SKILL.md"), encoding: .utf8) == AgentSkill.content)

        // A second install keeps the link and overwrites the file.
        try "edited".write(to: skill, atomically: true, encoding: .utf8)
        #expect(try AgentSkill.install(root: root) == .alreadyLinked)
        #expect(try String(contentsOf: skill, encoding: .utf8) == AgentSkill.content)
    }

    @Test("install never replaces an existing Claude Code skill folder, file, or other symlink")
    func keepsExistingClaudeEntries() throws {
        let root = try TestFiles.makeTempDir()
        defer { try? fm.removeItem(at: root) }
        let link = AgentSkill.claudeLink(root: root)

        // A hand-written skill folder.
        try fm.createDirectory(at: link, withIntermediateDirectories: true)
        try "mine".write(to: link.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        #expect(try AgentSkill.install(root: root) == .keptExisting)
        #expect(try String(contentsOf: link.appendingPathComponent("SKILL.md"), encoding: .utf8) == "mine")
        #expect(fm.fileExists(atPath: AgentSkill.skillFile(root: root).path))

        // A symlink pointing somewhere else (even a broken one).
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../../somewhere-else")
        #expect(try AgentSkill.install(root: root) == .keptExisting)
        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == "../../somewhere-else")
    }

    @Test("skills install: project dir, refuses to overwrite without --force, and option validation")
    func command() async throws {
        let root = try TestFiles.makeTempDir()
        defer { try? fm.removeItem(at: root) }

        let install = try #require(try appitool.parseAsRoot(["skills", "install", "--project-dir", root.path]) as? SkillsInstallCommand)
        #expect(install.root.path == root.standardizedFileURL.path)
        try await install.execute()
        #expect(fm.fileExists(atPath: AgentSkill.skillFile(root: root).path))

        await #expect(throws: CommandError.self) { try await install.execute() }

        let forced = try #require(try appitool.parseAsRoot(["skills", "install", "--project-dir", root.path, "--force"]) as? SkillsInstallCommand)
        try await forced.execute()

        let global = try #require(try appitool.parseAsRoot(["skills", "install", "--global"]) as? SkillsInstallCommand)
        #expect(global.root == fm.homeDirectoryForCurrentUser)

        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["skills", "install", "--global", "--project-dir", root.path]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["skills", "install", root.path]) }
    }
}
