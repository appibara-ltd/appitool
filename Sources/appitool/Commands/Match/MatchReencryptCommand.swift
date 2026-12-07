import ArgumentParser
import Foundation
import Rainbow

/// Re-encrypts every certificate, profile, and keystore in the Match repository with a new password.
/// State-changing for every consumer of the repository: skipped as a no-op in CI mode unless `--no-ci` is passed.
struct MatchReencryptCommand: DestructiveCommand {
    static let configuration = CommandConfiguration(
        commandName: "reencrypt",
        abstract: "Re-encrypts the Match repository (iOS and Android) with a new password."
    )

    @Option(name: .long, help: "Current Match password (defaults to MATCH_PASSWORD in .env).")
    var oldPassword: String?

    @Option(name: .long, help: "New Match password.")
    var newPassword: String

    @Flag(name: .long, help: "Re-encrypt and verify locally without pushing.")
    var dryRun: Bool = false

    @Flag(name: .long, inversion: .prefixedNo, help: "Suppress verbose output (--silent / --no-silent).")
    var silent: Bool = true

    @OptionGroup
    var matchGit: MatchGitOptions

    @OptionGroup
    var ciOptions: GlobalCIOptions

    var destructiveCommandDescription: String {
        "match reencrypt"
    }

    func execute() async throws {
        let git = try matchGit.require()
        guard let currentPassword = Self.resolveOldPassword(oldPassword), !currentPassword.isEmpty else {
            throw ValidationError("Missing current password. Provide --old-password or configure MATCH_PASSWORD in .env.")
        }

        let result = try await MatchRunner().reencrypt(
            gitUrl: git.gitUrl,
            gitBranch: git.gitBranch,
            gitToken: git.gitToken,
            oldPassword: currentPassword,
            newPassword: newPassword,
            dryRun: dryRun,
            silent: silent
        )

        guard result.pushed else { return }
        Log("🟢 Re-encrypted \(result.files.count) file(s) on '\(git.gitBranch)' with the new password.".green.bold)
        if !silent {
            for file in result.files {
                Log("   ◦ \(file)".dim)
            }
        }
        Log("🟡 Update MATCH_PASSWORD everywhere it is set (.env files, CI secrets); the old password no longer decrypts the repository.".yellow)
    }

    /// `--old-password` wins; otherwise the current `MATCH_PASSWORD`.
    static func resolveOldPassword(_ explicit: String?) -> String? {
        if let explicit, !explicit.isEmpty { return explicit }
        return EnvLoader.value(for: "MATCH_PASSWORD")
    }
}
