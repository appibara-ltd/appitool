import ArgumentParser
import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Rainbow

struct SelfUpdateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "self-update",
        abstract: "Check for updates and automatically upgrade appitool to the latest release."
    )

    private static let repo = "appibara-ltd/appitool"
    private static let latestReleaseURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
    private static let checksumsName = "checksums.txt"
    static let aliasName = "aptl"

    enum SymlinkUpdateResult: Equatable, Sendable {
        case created(URL)
        case updated(URL, previousDestination: String?)
        case unchanged(URL)
        case skippedNonSymlink(URL)
        case skippedForeignSymlink(URL, destination: String?)
        case skippedSameName
    }

    @Flag(name: .long, help: "Check for available updates without installing.")
    var check: Bool = false

    @Flag(name: .long, help: "Force update even if the current version is already up to date.")
    var force: Bool = false

    @Flag(name: .long, help: "Skip the GitHub build provenance (attestation) check (sigstore-swift, cross-checked with 'gh' when installed).")
    var skipAttestation: Bool = false

    /// Resolves the `gh` executable used for provenance checks. Tests replace it to inject a fake `gh`.
    nonisolated(unsafe) static var locateGH: @Sendable () -> String? = { ReleaseAttestationVerifier.locateGH() }

    private var currentPlatform: (os: String, arch: String) {
        let osName: String
        #if os(macOS)
        osName = "darwin"
        #elseif os(Linux)
        osName = "linux"
        #elseif os(Windows)
        osName = "windows"
        #else
        osName = "unknown"
        #endif

        let archName: String
        #if arch(arm64)
        archName = "arm64"
        #elseif arch(x86_64)
        archName = "x86_64"
        #else
        archName = "unknown"
        #endif

        return (osName, archName)
    }

    func execute() async throws {
        let currentVersionString = appitool.configuration.version
        Log("🌊 Checking for updates (current version: \(currentVersionString))...")

        let release = try await fetchLatestRelease()
        let latestTag = release.tagName
        let latestVersionClean = latestTag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))

        let isUpdateAvailable: Bool
        if let currentSemVer = SemanticVersion(currentVersionString),
           let latestSemVer = SemanticVersion(latestVersionClean) {
            isUpdateAvailable = latestSemVer > currentSemVer
        } else {
            isUpdateAvailable = latestVersionClean != currentVersionString
        }

        if !isUpdateAvailable && !force {
            Log("🟢 appitool is already up to date (\(currentVersionString)).".dim)
            if !check {
                let currentExecutableURL = resolvedExecutableURL()
                if currentExecutableURL.lastPathComponent == "appitool",
                   FileManager.default.isWritableFile(atPath: currentExecutableURL.deletingLastPathComponent().path) {
                    ensureAliasSymlink(for: currentExecutableURL)
                }
            }
            return
        }

        if check {
            if isUpdateAvailable {
                Log("🎉 A new version of appitool is available: ".green.bold + "\(currentVersionString)".dim + " → " + "\(latestTag)".green.bold)
                Log("   Run 'appitool self-update' to upgrade.")
            } else {
                Log("🟢 appitool is up to date (\(currentVersionString)).".dim)
            }
            return
        }

        Log("   🟢 Found update: \(latestTag)".cyan)

        let platform = currentPlatform
        let expectedArtifactNames = [
            "appitool-\(platform.os)-\(platform.arch).tar.gz",
            "appitool-\(platform.os)-universal.tar.gz"
        ]

        guard let tarballAsset = release.assets.first(where: { expectedArtifactNames.contains($0.name) }) else {
            Log("🔴 Error: No compatible release artifact found for \(platform.os) (\(platform.arch)) in release \(latestTag).".red)
            if !release.assets.isEmpty {
                Log("   Available assets for \(latestTag):".yellow)
                for asset in release.assets {
                    Log("   • \(asset.name)".dim)
                }
            }
            throw ExitCode.failure
        }

        guard let checksumsAsset = release.assets.first(where: { $0.name == Self.checksumsName }) else {
            throw CommandError("Could not locate '\(Self.checksumsName)' in release assets for \(latestTag).")
        }

        let artifactName = tarballAsset.name
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        Log("   🔄 Downloading \(artifactName)...")
        let tarballData = try await downloadData(for: tarballAsset)
        let checksumsData = try await downloadData(for: checksumsAsset)

        let tarballPath = tempDir.appendingPathComponent(artifactName)
        try tarballData.write(to: tarballPath)

        Log("   🔄 Verifying SHA256 checksum...")
        guard let checksumsString = String(data: checksumsData, encoding: .utf8) else {
            throw CommandError("Invalid checksums file format.")
        }

        let calculatedHash = SHA256.hash(data: tarballData).map { String(format: "%02x", $0) }.joined()
        guard let expectedHash = parseChecksum(from: checksumsString, for: artifactName) else {
            throw CommandError("Checksum for '\(artifactName)' not found in \(Self.checksumsName).")
        }

        if calculatedHash.lowercased() != expectedHash.lowercased() {
            Log("🔴 Error: Checksum verification failed!".red)
            Log("   Expected: \(expectedHash)")
            Log("   Actual:   \(calculatedHash)")
            throw ExitCode.failure
        }
        Log("   🟢 Checksum verified.")

        try await verifyProvenance(artifact: tarballPath, sha256: calculatedHash, workDirectory: tempDir)

        Log("   🔄 Unpacking archive...")
        try await runProcess("tar", arguments: ["-xzf", tarballPath.path, "-C", tempDir.path])
        let extractedBinary = tempDir.appendingPathComponent("appitool")
        guard FileManager.default.fileExists(atPath: extractedBinary.path) else {
            throw CommandError("'appitool' binary was not found in the extracted archive.")
        }

        // Locate current running binary
        let currentExecutableURL = resolvedExecutableURL()
        let targetDirectory = currentExecutableURL.deletingLastPathComponent()

        let fileManager = FileManager.default
        let isWritable = fileManager.isWritableFile(atPath: targetDirectory.path) &&
            (!fileManager.fileExists(atPath: currentExecutableURL.path) || fileManager.isWritableFile(atPath: currentExecutableURL.path))

        if !isWritable {
            throw CommandError(
                "Permission denied to write to '\(currentExecutableURL.path)'.",
                hint: "   Please re-run with sudo: sudo appitool self-update"
            )
        }

        Log("   🔄 Replacing binary at \(currentExecutableURL.path)...")
        let backupURL = currentExecutableURL.appendingPathExtension("old")
        if fileManager.fileExists(atPath: backupURL.path) {
            try? fileManager.removeItem(at: backupURL)
        }
        if fileManager.fileExists(atPath: currentExecutableURL.path) {
            try fileManager.moveItem(at: currentExecutableURL, to: backupURL)
        }

        do {
            try fileManager.moveItem(at: extractedBinary, to: currentExecutableURL)
            try? fileManager.removeItem(at: backupURL)
        } catch {
            if fileManager.fileExists(atPath: backupURL.path) {
                try? fileManager.moveItem(at: backupURL, to: currentExecutableURL)
            }
            throw error
        }

        ensureAliasSymlink(for: currentExecutableURL)

        Log("\n" + "🎉 appitool successfully updated to \(latestTag)!".green.bold)
    }

    // MARK: - Symlink Management

    private func resolvedExecutableURL() -> URL {
        (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    }

    private func ensureAliasSymlink(for executableURL: URL) {
        let targetName = executableURL.lastPathComponent
        do {
            switch try Self.ensureSymlink(for: executableURL) {
            case .created(let url):
                Log("   🔗 Created symlink \(url.path) -> \(targetName)".dim)
            case .updated(let url, _):
                Log("   🔗 Updated symlink \(url.path) -> \(targetName)".dim)
            case .unchanged, .skippedSameName:
                break
            case .skippedNonSymlink(let url):
                Log("   🟡 Skipped creating symlink '\(url.path)' because a non-symlink file already exists there.".yellow)
            case .skippedForeignSymlink(let url, let destination):
                let targetInfo = destination.map { " (points to '\($0)')" } ?? ""
                Log("   🟡 Skipped updating symlink '\(url.path)'\(targetInfo) because it does not point to '\(targetName)'.".yellow)
            }
        } catch {
            Log("   🟡 Could not create/update '\(Self.aliasName)' symlink: \(error.localizedDescription)".yellow)
        }
    }

    /// Creates or updates `<dir>/aptl -> <executable>` next to the installed binary without overwriting
    /// regular files or symlinks pointing to other tools.
    static func ensureSymlink(
        for executableURL: URL,
        aliasName: String = Self.aliasName,
        fileManager: FileManager = .default
    ) throws -> SymlinkUpdateResult {
        let targetName = executableURL.lastPathComponent
        guard targetName != aliasName else {
            return .skippedSameName
        }

        let symlinkURL = executableURL.deletingLastPathComponent().appendingPathComponent(aliasName, isDirectory: false)

        // Use attributesOfItem (lstat) instead of fileExists so dangling symlinks are detected.
        if let attributes = try? fileManager.attributesOfItem(atPath: symlinkURL.path) {
            let fileType = attributes[.type] as? FileAttributeType
            guard fileType == .typeSymbolicLink else {
                return .skippedNonSymlink(symlinkURL)
            }
            let existingDestination = try? fileManager.destinationOfSymbolicLink(atPath: symlinkURL.path)
            if existingDestination == targetName {
                return .unchanged(symlinkURL)
            }
            let pointsToAppitool = existingDestination.map { dest in
                URL(fileURLWithPath: dest).lastPathComponent == targetName
                    || symlinkURL.resolvingSymlinksInPath().standardizedFileURL == executableURL.standardizedFileURL
            } ?? false
            guard pointsToAppitool else {
                return .skippedForeignSymlink(symlinkURL, destination: existingDestination)
            }
            try fileManager.removeItem(at: symlinkURL)
            try fileManager.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: targetName)
            return .updated(symlinkURL, previousDestination: existingDestination)
        }

        try fileManager.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: targetName)
        return .created(symlinkURL)
    }

    // MARK: - Build Provenance

    /// Verifies the GitHub artifact attestation with sigstore-swift, cross-checked with `gh` when it is
    /// installed; aborts the update when either rejects it.
    private func verifyProvenance(artifact: URL, sha256: String, workDirectory: URL) async throws {
        if skipAttestation {
            Log("   🟡 Skipping build provenance check (--skip-attestation).".yellow)
            return
        }
        let verifier = ReleaseAttestationVerifier(ghPath: Self.locateGH(), token: githubToken)
        Log("   🔄 Verifying build provenance...")
        do {
            switch try await verifier.verify(artifact: artifact, sha256: sha256, workDirectory: workDirectory) {
            case .verified(gh: .agreed):
                Log("   🟢 Build provenance verified (\(verifier.signerWorkflow));")
            case .verified(gh: .unavailable):
                Log("   🟢 Build provenance verified (\(verifier.signerWorkflow)).")
                // Log("   🟡 gh not installed: cross-check skipped.".yellow)
            }
        } catch {
            throw CommandError(
                error.localizedDescription,
                hint: "   Re-run with --skip-attestation to update without this check."
            )
        }
    }

    // MARK: - Networking & Helpers

    private var githubToken: String? {
        EnvLoader.value(for: "GITHUB_TOKEN") ?? EnvLoader.value(for: "GH_TOKEN")
    }

    private func fetchLatestRelease() async throws -> GitHubRelease {
        var request = URLRequest(url: Self.latestReleaseURL)
        request.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")
        request.setValue("appitool-self-update", forHTTPHeaderField: "User-Agent")
        if let token = githubToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await HTTPDefaults.urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            let body = String(data: data, encoding: .utf8) ?? ""
            if (statusCode == 403 || statusCode == 429) && githubToken == nil {
                Log("🔴 Error: GitHub API rate limit exceeded (HTTP \(statusCode)).".red)
                Log("   Set GITHUB_TOKEN (or GH_TOKEN) to authenticate API requests:".yellow)
                Log("   export GITHUB_TOKEN=\"ghp_...\"".dim)
            } else if statusCode == 404 {
                Log("🔴 Error: Release not found on GitHub (HTTP 404).".red)
            } else {
                Log("🔴 Error: Failed to fetch latest release from GitHub (HTTP \(statusCode)): \(body)".red)
            }
            throw ExitCode.failure
        }

        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    private func downloadData(for asset: GitHubAsset) async throws -> Data {
        let targetURL = githubToken != nil ? asset.url : asset.browserDownloadUrl
        var request = URLRequest(url: targetURL)
        request.setValue("appitool-self-update", forHTTPHeaderField: "User-Agent")
        if let token = githubToken {
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await HTTPDefaults.urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw CommandError("Failed to download asset '\(asset.name)' from \(targetURL) (HTTP \(statusCode)).")
        }
        return data
    }

    private func parseChecksum(from content: String, for filename: String) -> String? {
        let lines = content.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.contains(filename) {
                let parts = trimmed.split(separator: " ").map(String.init)
                if let hash = parts.first, !hash.isEmpty {
                    return hash
                }
            }
        }
        return nil
    }

    @discardableResult
    private func runProcess(_ executable: String, arguments: [String]) async throws -> String {
        do {
            let result = try await ProcessRunner.run(
                executable,
                arguments: arguments,
                combineOutput: true
            )
            guard result.isSuccess else {
                throw ValidationError("Process '\(executable) \(arguments.joined(separator: " "))' failed (exit code \(result.exitCode)): \(result.stdout)")
            }
            return result.stdout
        } catch let error as ValidationError {
            throw error
        } catch {
            throw ValidationError("Process '\(executable) \(arguments.joined(separator: " "))' failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Models

private struct GitHubRelease: Decodable {
    let tagName: String
    let name: String?
    let body: String?
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case assets
    }
}

private struct GitHubAsset: Decodable {
    let name: String
    let url: URL
    let browserDownloadUrl: URL

    enum CodingKeys: String, CodingKey {
        case name
        case url
        case browserDownloadUrl = "browser_download_url"
    }
}

private struct SemanticVersion: Comparable {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ string: String) {
        let cleaned = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let parts = cleaned.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        self.major = parts[0]
        self.minor = parts[1]
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}
