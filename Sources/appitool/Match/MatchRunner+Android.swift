import Foundation
import Rainbow

extension MatchRunner {
    /// Executes Android keystore synchronization or addition using Match Git storage.
    public func runAndroid(_ config: MatchAndroidConfig) async throws -> MatchAndroidResult {
        guard !config.password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MatchError.missingPassword
        }

        if !config.silent {
            let modeStr = switch config.action {
            case .add: "Add".green.bold
            case .create: "Create".green.bold
            case .sync: "Sync".cyan.bold
            }
            Log("🔐 [Match] Initializing Android keystore (\(config.buildType.rawValue))...".cyan.bold)
            Log("   Git Repo:    ".dim + "\(config.gitUrl)".bold)
            Log("   Branch:      ".dim + "\(config.gitBranch)")
            Log("   Package:     ".dim + "\(config.packageName)".bold)
            Log("   Build Type:  ".dim + "\(config.buildType.rawValue)")
            Log("   Mode:        ".dim + modeStr)
        }

        let storage = GitStorage(
            gitUrl: config.gitUrl,
            gitBranch: config.gitBranch,
            gitToken: config.gitToken,
            shallowClone: (config.action == .sync),
            silent: config.silent
        )

        defer {
            storage.cleanup()
        }

        // 1. Clone Git repository
        if !config.silent {
            Log("📥 [Match] Cloning keystores repository...".dim)
        }
        try await storage.download()

        // 2. Decrypt repository files
        if !config.silent {
            Log("🔓 [Match] Decrypting repository assets...".dim)
        }
        let encryption = MatchEncryption()
        try await encryption.decryptDirectory(storage.workingDirectory, password: config.password)

        // 3. Dispatch action
        switch config.action {
        case .add:
            guard let rawKeystorePath = config.keystorePath, !rawKeystorePath.isEmpty else {
                throw MatchError.missingKeystorePath
            }
            return try await importAndroidKeystore(
                config: config, sourcePath: rawKeystorePath, storage: storage, encryption: encryption
            )
        case .create:
            return try await createAndroidKeystore(config: config, storage: storage, encryption: encryption)
        case .sync:
            return try resolveAndroidKeystore(config: config, storage: storage)
        }
    }

    // MARK: - Create Keystore

    /// Generates a keystore, adds it like `.add`, and copies it to the local keystores directory like `.sync`.
    /// Never replaces an existing keystore for the same package and build type.
    private func createAndroidKeystore(
        config: MatchAndroidConfig,
        storage: GitStorage,
        encryption: MatchEncryption
    ) async throws -> MatchAndroidResult {
        guard let options = config.newKeystore else {
            throw MatchError.missingKeystoreCredentials("Keystore options are required to create a keystore.")
        }

        let androidDir = URL(fileURLWithPath: storage.workingDirectory)
            .appendingPathComponent("android")
            .appendingPathComponent(config.buildType.rawValue)
        let fm = FileManager.default
        for ext in Self.androidKeystoreExtensions {
            let existing = androidDir.appendingPathComponent("\(config.packageName).\(ext)")
            if fm.fileExists(atPath: existing.path) {
                throw MatchError.keystoreAlreadyExists(
                    packageName: config.packageName,
                    buildType: config.buildType.rawValue,
                    path: "android/\(config.buildType.rawValue)/\(existing.lastPathComponent)"
                )
            }
        }

        if !config.silent {
            Log("🔑 [Match] Generating RSA \(options.keySize) keystore (alias '\(options.alias)', valid \(options.validityDays) days)...".dim)
        }
        let keystoreData = try AndroidKeystoreGenerator.generate(options)

        let tempDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        let tempKeystore = tempDir.appendingPathComponent("\(config.packageName).keystore")
        try keystoreData.write(to: tempKeystore, options: .atomic)

        let addConfig = MatchAndroidConfig(
            gitUrl: config.gitUrl,
            gitBranch: config.gitBranch,
            gitToken: config.gitToken,
            password: config.password,
            action: .add,
            packageName: config.packageName,
            buildType: config.buildType,
            alias: options.alias,
            storePassword: options.password,
            keyPassword: options.password, // PKCS#12: the key password is the keystore password.
            silent: config.silent
        )
        _ = try await importAndroidKeystore(
            config: addConfig, sourcePath: tempKeystore.path, storage: storage, encryption: encryption
        )

        try fm.createDirectory(at: AppitoolPaths.androidKeystoresDirectory, withIntermediateDirectories: true)
        let localKeystore = AppitoolPaths.androidKeystoreFile(packageName: config.packageName)
        if fm.fileExists(atPath: localKeystore.path) {
            try fm.removeItem(at: localKeystore)
        }
        try fm.copyItem(at: tempKeystore, to: localKeystore)

        return MatchAndroidResult(
            keystorePath: localKeystore.path,
            alias: options.alias,
            storePassword: options.password,
            keyPassword: options.password
        )
    }

    static let androidKeystoreExtensions = ["keystore", "jks", "p12"]

    // MARK: - Import / Add Keystore

    private func importAndroidKeystore(
        config: MatchAndroidConfig,
        sourcePath rawKeystorePath: String,
        storage: GitStorage,
        encryption: MatchEncryption
    ) async throws -> MatchAndroidResult {
        let sourcePath = NSString(string: rawKeystorePath).expandingTildeInPath
        let sourceUrl = URL(fileURLWithPath: sourcePath)
        let fm = FileManager.default

        guard fm.fileExists(atPath: sourceUrl.path) else {
            throw MatchError.missingKeystoreCredentials("Keystore file not found at path: \(sourceUrl.path)")
        }

        let androidDir = URL(fileURLWithPath: storage.workingDirectory)
            .appendingPathComponent("android")
            .appendingPathComponent(config.buildType.rawValue)
        try fm.createDirectory(at: androidDir, withIntermediateDirectories: true)

        let ext = sourceUrl.pathExtension.isEmpty ? "keystore" : sourceUrl.pathExtension
        let targetKeystoreUrl = androidDir.appendingPathComponent("\(config.packageName).\(ext)")

        if fm.fileExists(atPath: targetKeystoreUrl.path) {
            try fm.removeItem(at: targetKeystoreUrl)
        }
        try fm.copyItem(at: sourceUrl, to: targetKeystoreUrl)

        var filesToCommit: [String] = [targetKeystoreUrl.path]

        // Write metadata JSON if credentials are provided
        if let alias = config.alias, let storePassword = config.storePassword, let keyPassword = config.keyPassword {
            let metadata = AndroidKeystoreMetadata(
                packageName: config.packageName,
                buildType: config.buildType.rawValue,
                alias: alias,
                storePassword: storePassword,
                keyPassword: keyPassword
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted
            let data = try encoder.encode(metadata)
            let targetJsonUrl = androidDir.appendingPathComponent("\(config.packageName).json")
            try data.write(to: targetJsonUrl, options: .atomic)
            filesToCommit.append(targetJsonUrl.path)
        }

        // Encrypt repository files before commit
        try encryption.encryptDirectory(storage.workingDirectory, password: config.password)

        try await storage.saveChanges(
            filesToCommit: filesToCommit,
            commitMessage: "[appitool] Added Android \(config.buildType.rawValue) keystore for \(config.packageName)"
        )

        if !config.silent {
            Log("   ✓ Keystore for '\(config.packageName)' successfully added and encrypted in Match repo!".green.bold)
        }

        return MatchAndroidResult(
            keystorePath: targetKeystoreUrl.path,
            alias: config.alias ?? "",
            storePassword: config.storePassword ?? "",
            keyPassword: config.keyPassword ?? ""
        )
    }

    // MARK: - Resolve / Sync Keystore

    private func resolveAndroidKeystore(
        config: MatchAndroidConfig,
        storage: GitStorage
    ) throws -> MatchAndroidResult {
        let androidDir = URL(fileURLWithPath: storage.workingDirectory)
            .appendingPathComponent("android")
            .appendingPathComponent(config.buildType.rawValue)

        let fm = FileManager.default
        var foundKeystoreUrl: URL? = nil

        for ext in Self.androidKeystoreExtensions {
            let testUrl = androidDir.appendingPathComponent("\(config.packageName).\(ext)")
            if fm.fileExists(atPath: testUrl.path) {
                foundKeystoreUrl = testUrl
                break
            }
        }

        guard let matchedKeystoreUrl = foundKeystoreUrl else {
            let expectedPath = androidDir.appendingPathComponent("\(config.packageName).keystore").path
            throw MatchError.keystoreNotFound(
                packageName: config.packageName,
                buildType: config.buildType.rawValue,
                expectedPath: expectedPath
            )
        }

        // Read metadata JSON if present
        var metadata: AndroidKeystoreMetadata? = nil
        let jsonUrl = androidDir.appendingPathComponent("\(config.packageName).json")
        if fm.fileExists(atPath: jsonUrl.path), let data = try? Data(contentsOf: jsonUrl) {
            metadata = try? JSONDecoder().decode(AndroidKeystoreMetadata.self, from: data)
        }

        let resolvedAlias = config.alias ?? metadata?.alias
        let resolvedStorePassword = config.storePassword ?? metadata?.storePassword
        let resolvedKeyPassword = config.keyPassword ?? metadata?.keyPassword

        guard let finalAlias = resolvedAlias,
              let finalStorePassword = resolvedStorePassword,
              let finalKeyPassword = resolvedKeyPassword else {
            throw MatchError.missingKeystoreCredentials(
                "Alias and passwords for '\(config.packageName)' not found in metadata JSON or arguments."
            )
        }

        // Copy keystore to ~/.appitool/android/keystores/<packageName>.keystore because storage.cleanup() removes the working directory
        let keystoresDir = AppitoolPaths.androidKeystoresDirectory
        try fm.createDirectory(at: keystoresDir, withIntermediateDirectories: true)

        let destKeystoreUrl = AppitoolPaths.androidKeystoreFile(packageName: config.packageName)
        if fm.fileExists(atPath: destKeystoreUrl.path) {
            try? fm.removeItem(at: destKeystoreUrl)
        }
        try fm.copyItem(at: matchedKeystoreUrl, to: destKeystoreUrl)

        if !config.silent {
            Log("   ✓ Keystore for '\(config.packageName)' successfully resolved and decrypted.".green)
        }

        return MatchAndroidResult(
            keystorePath: destKeystoreUrl.path,
            alias: finalAlias,
            storePassword: finalStorePassword,
            keyPassword: finalKeyPassword,
            tempUrl: destKeystoreUrl
        )
    }
}
