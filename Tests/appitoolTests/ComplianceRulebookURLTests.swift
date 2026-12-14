import Compliance
import Foundation
import Testing
@testable import appitool

/// The rulebook given as a git URL (`--rulebook`, its environment variable or the config): the
/// repository is cloned and its rulebook folder loaded like a local one.
@Suite("Compliance rulebook from a URL", .serialized)
struct ComplianceRulebookURLTests {
    static let rule = """
    id: custom-rating-prompt
    guideline: "5.6.1"
    title: A custom rating prompt
    severity: block
    checks:
      - { by: precheck, ref: custom-review-prompt, severity: warn }
    fix: Use SKStoreReviewController.
    """

    @Test("GitHub repository, tree and blob links name the repository and the path after it")
    func parsesGitHubLinks() {
        #expect(ComplianceCheckTask.rulebookURL("https://github.com/org/rules")
                == .init(repository: "https://github.com/org/rules.git"))
        #expect(ComplianceCheckTask.rulebookURL("https://github.com/org/rules.git")
                == .init(repository: "https://github.com/org/rules.git"))
        #expect(ComplianceCheckTask.rulebookURL("https://github.com/org/rules/tree/main/compliance/rulebook")
                == .init(repository: "https://github.com/org/rules.git", refAndPath: ["main", "compliance", "rulebook"]))
        #expect(ComplianceCheckTask.rulebookURL("https://www.github.com/org/rules/blob/release/2026/rulebook/version.json?plain=1")
                == .init(repository: "https://github.com/org/rules.git", refAndPath: ["release", "2026", "rulebook", "version.json"]))
        #expect(ComplianceCheckTask.rulebookURL("https://github.com/org/rules/tree/my%20branch/rule%20book")
                == .init(repository: "https://github.com/org/rules.git", refAndPath: ["my branch", "rule book"]))
        // Other hosts and git URLs are cloned as given; the repository root is the rulebook.
        #expect(ComplianceCheckTask.rulebookURL("git@github.com:org/rules.git") == .init(repository: "git@github.com:org/rules.git"))
        #expect(ComplianceCheckTask.rulebookURL("https://gitlab.com/org/rules/-/tree/main/x") == .init(repository: "https://gitlab.com/org/rules/-/tree/main/x"))
    }

    /// A git repository with a rulebook on `main` at `rulebook/`, and a branch `release/2027` whose
    /// rulebook sits at `compliance/rules/`.
    static func repository() async throws -> URL {
        let fm = FileManager.default
        let repo = fm.temporaryDirectory.appendingPathComponent("rulebook-repo-\(UUID().uuidString)")
        try fm.createDirectory(at: repo.appendingPathComponent("rulebook"), withIntermediateDirectories: true)
        try rule.write(to: repo.appendingPathComponent("rulebook/custom-rating-prompt.yaml"), atomically: true, encoding: .utf8)
        try #"{"version": 3, "snapshotId": "s-86077aafd415"}"#.write(to: repo.appendingPathComponent("rulebook/version.json"), atomically: true, encoding: .utf8)
        func git(_ arguments: [String]) async throws {
            let result = try await ProcessRunner.git(["-C", repo.path, "-c", "user.name=t", "-c", "user.email=t@example.com"] + arguments)
            #expect(result.isSuccess, "\(arguments): \(result.stderr)")
        }
        try await git(["init", "--quiet", "--initial-branch=main"])
        try await git(["add", "."])
        try await git(["commit", "--quiet", "-m", "rulebook"])
        try await git(["checkout", "--quiet", "-b", "release/2027"])
        try fm.createDirectory(at: repo.appendingPathComponent("compliance"), withIntermediateDirectories: true)
        try await git(["mv", "rulebook", "compliance/rules"])
        try await git(["commit", "--quiet", "-m", "move"])
        try await git(["checkout", "--quiet", "main"])
        return repo
    }

    /// A repository whose root is the rulebook.
    static func rootRepository() async throws -> URL {
        let fm = FileManager.default
        let repo = fm.temporaryDirectory.appendingPathComponent("rulebook-root-\(UUID().uuidString)")
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        try rule.write(to: repo.appendingPathComponent("custom-rating-prompt.yaml"), atomically: true, encoding: .utf8)
        try #"{"version": 3, "snapshotId": "s-86077aafd415"}"#.write(to: repo.appendingPathComponent("version.json"), atomically: true, encoding: .utf8)
        for arguments in [["init", "--quiet", "--initial-branch=main"], ["add", "."], ["commit", "--quiet", "-m", "rulebook"]] {
            let result = try await ProcessRunner.git(["-C", repo.path, "-c", "user.name=t", "-c", "user.email=t@example.com"] + arguments)
            #expect(result.isSuccess, "\(arguments): \(result.stderr)")
        }
        return repo
    }

    @Test("a cloned repository's root, a branch with a slash and a blob link each give the rulebook folder")
    func fetches() async throws {
        let fm = FileManager.default
        let repo = try await Self.repository()
        defer { try? fm.removeItem(at: repo) }
        func fetch(_ refAndPath: [String]) async throws -> URL {
            let destination = fm.temporaryDirectory.appendingPathComponent("rulebook-clone-\(UUID().uuidString)")
            return try await ComplianceCheckTask.fetchRulebook(.init(repository: "file://" + repo.path, refAndPath: refAndPath), named: "test", into: destination)
        }
        let root = try await fetch([])
        #expect(fm.fileExists(atPath: root.appendingPathComponent("rulebook/version.json").path))
        let main = try await fetch(["main", "rulebook"])
        #expect(main.lastPathComponent == "rulebook")
        #expect(try Rulebook.load(directory: main).get().version == 3)
        let release = try await fetch(["release", "2027", "compliance", "rules"])
        #expect(try Rulebook.load(directory: release).get().rules.map(\.id) == ["custom-rating-prompt"])
        let blob = try await fetch(["release", "2027", "compliance", "rules", "version.json"])
        #expect(blob.path.hasSuffix("/compliance/rules"))

        await #expect(throws: CommandError.self) { _ = try await fetch(["no-such-branch", "rulebook"]) }
        await #expect(throws: CommandError.self) { _ = try await fetch(["main", "..", "..", "etc"]) }
        await #expect(throws: CommandError.self) { _ = try await ComplianceCheckTask.fetchRulebook("--upload-pack=x", into: fm.temporaryDirectory) }
    }

    @Test("the check run uses the cloned rulebook, names it by its URL and removes the clone")
    func runsWithURL() async throws {
        let fm = FileManager.default
        let project = fm.temporaryDirectory.appendingPathComponent("rulebook-project-\(UUID().uuidString)")
        try fm.createDirectory(at: project.appendingPathComponent("App"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: project) }
        try "@main struct App {}".write(to: project.appendingPathComponent("App/App.swift"), atomically: true, encoding: .utf8)
        let before = Set((try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path))?.filter { $0.hasPrefix("appitool-rulebook-") } ?? [])
        // The rule files sit at the repository root here, as in a repository that holds only a rulebook.
        let rootRepo = try await Self.rootRepository()
        defer { try? fm.removeItem(at: rootRepo) }
        let rootURL = "file://" + rootRepo.path
        let output = try await ComplianceCheckTask().run(.init(source: project.path, workingDirectory: project, rulebook: rootURL, toolVersion: "test"))
        let knowledge = try #require(output.result.report.knowledge)
        #expect(knowledge.source == .folder(rootURL))
        #expect(knowledge.version == 3)
        let after = Set((try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path))?.filter { $0.hasPrefix("appitool-rulebook-") } ?? [])
        #expect(after.subtracting(before).isEmpty)
    }

    @Test("a git URL as the config's rulebook is cloned; --rulebook still wins over the config")
    func runsWithConfigURL() async throws {
        let fm = FileManager.default
        let project = fm.temporaryDirectory.appendingPathComponent("rulebook-config-\(UUID().uuidString)")
        try fm.createDirectory(at: project.appendingPathComponent("App"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: project) }
        try "@main struct App {}".write(to: project.appendingPathComponent("App/App.swift"), atomically: true, encoding: .utf8)
        let rootRepo = try await Self.rootRepository()
        defer { try? fm.removeItem(at: rootRepo) }
        let rootURL = "file://" + rootRepo.path
        try #"{"rulebook": "\#(rootURL)"}"#.write(to: project.appendingPathComponent(".compliance.json"), atomically: true, encoding: .utf8)
        let fromConfig = try await ComplianceCheckTask().run(.init(source: project.path, workingDirectory: project, toolVersion: "test"))
        let knowledge = try #require(fromConfig.result.report.knowledge)
        #expect(knowledge.source == .folder(rootURL))
        #expect(knowledge.version == 3)

        // A local --rulebook folder is used instead of the config's URL, which is not cloned.
        let repo = try await Self.repository()
        defer { try? fm.removeItem(at: repo) }
        let local = repo.appendingPathComponent("rulebook")
        let fromFlag = try await ComplianceCheckTask().run(.init(source: project.path, workingDirectory: project, rulebook: local.path, toolVersion: "test"))
        #expect(try #require(fromFlag.result.report.knowledge).source == .folder(local.path))
    }

    @Test("a config rulebook URL that cannot be cloned stops the run and names the config")
    func configURLErrors() async throws {
        let fm = FileManager.default
        let project = fm.temporaryDirectory.appendingPathComponent("rulebook-config-\(UUID().uuidString)")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: project) }
        try #"{"rulebook": "ext::sh -c touch% /tmp/x"}"#.write(to: project.appendingPathComponent(".compliance.json"), atomically: true, encoding: .utf8)
        // Not a URL by appitool's reading: left to the scan as a folder, which reports a notice.
        _ = try await ComplianceCheckTask().run(.init(source: project.path, workingDirectory: project, toolVersion: "test"))

        await #expect(throws: CommandError.self) {
            _ = try await ComplianceCheckTask.fetchRulebook("ext::ssh://host/x", setting: ".compliance.json: rulebook", into: fm.temporaryDirectory.appendingPathComponent("rulebook-clone-\(UUID().uuidString)"))
        }
        let missing = fm.temporaryDirectory.appendingPathComponent("no-such-repo-\(UUID().uuidString)").path
        try #"{"rulebook": "file://\#(missing)"}"#.write(to: project.appendingPathComponent(".compliance.json"), atomically: true, encoding: .utf8)
        do {
            _ = try await ComplianceCheckTask().run(.init(source: project.path, workingDirectory: project, toolVersion: "test"))
            Issue.record("expected the clone to fail")
        } catch let error as CommandError {
            #expect(error.message.contains("Could not clone the rulebook"))
            #expect(error.message.contains("(.compliance.json: rulebook)"))
        }
    }

    @Test("--rulebook wins over the environment variable, which may hold a URL; neither leaves it to the config")
    func flagAndEnvironmentPrecedence() {
        let url = "https://github.com/org/rules/tree/main/rulebook"
        #expect(ComplianceCheckCommand.resolveRulebook(flag: "rules", environment: url) == "rules")
        #expect(ComplianceCheckCommand.resolveRulebook(flag: nil, environment: url) == url)
        #expect(ComplianceCheckCommand.resolveRulebook(flag: nil, environment: "  ") == nil)
        #expect(ComplianceCheckCommand.resolveRulebook(flag: nil, environment: nil) == nil)
    }
}
