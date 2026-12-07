import Foundation
import Rainbow

/// Result of re-encrypting the Match repository with a new password.
public struct MatchReencryptResult: Sendable {
    /// Repository-relative paths of the re-encrypted files.
    public let files: [String]
    /// Whether the change was committed and pushed (false with `dryRun` or when nothing was encrypted).
    public let pushed: Bool
}

extension MatchRunner {
    /// Re-encrypts every certificate, profile, and keystore in the Match repository with `newPassword` and pushes
    /// them in one commit. Files are decrypted with `oldPassword` first, so a wrong password pushes nothing.
    /// With `dryRun`, the repository is re-encrypted locally and verified but not pushed.
    public func reencrypt(
        gitUrl: String,
        gitBranch: String,
        gitToken: String?,
        oldPassword: String,
        newPassword: String,
        dryRun: Bool = false,
        silent: Bool = true
    ) async throws -> MatchReencryptResult {
        guard !oldPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !newPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MatchError.missingPassword
        }
        guard oldPassword != newPassword else {
            throw MatchError.encryptionFailed("The new password is the same as the current one.")
        }

        if !silent {
            Log("🔐 [Match] Changing the repository password...".cyan.bold)
            Log("   Git Repo:  ".dim + "\(gitUrl)".bold)
            Log("   Branch:    ".dim + "\(gitBranch)")
            Log("   Mode:      ".dim + (dryRun ? "Dry run".yellow : "Read-Write".green))
        }

        let storage = GitStorage(gitUrl: gitUrl, gitBranch: gitBranch, gitToken: gitToken, shallowClone: true, silent: silent)
        defer { storage.cleanup() }

        if !silent { Log("📥 [Match] Cloning repository...".dim) }
        try await storage.download()

        if !silent { Log("🔑 [Match] Re-encrypting repository assets...".dim) }
        let paths = try await MatchEncryption().reencryptDirectory(
            storage.workingDirectory, oldPassword: oldPassword, newPassword: newPassword
        )
        let root = URL(fileURLWithPath: storage.workingDirectory).standardizedFileURL.path + "/"
        let files = paths.map { $0.hasPrefix(root) ? String($0.dropFirst(root.count)) : $0 }

        guard !files.isEmpty else {
            Log("🟡 [Match] No encrypted files found on branch '\(gitBranch)'; nothing to change.".yellow)
            return MatchReencryptResult(files: [], pushed: false)
        }
        if dryRun {
            Log("🟡 [Match] Dry run: \(files.count) file(s) decrypt with the current password and were re-encrypted locally; nothing was pushed.".yellow)
            return MatchReencryptResult(files: files, pushed: false)
        }

        if !silent { Log("📤 [Match] Pushing \(files.count) re-encrypted file(s)...".dim) }
        try await storage.saveChanges(
            filesToCommit: paths,
            commitMessage: "[appitool] Changed the Match encryption password"
        )
        return MatchReencryptResult(files: files, pushed: true)
    }
}
