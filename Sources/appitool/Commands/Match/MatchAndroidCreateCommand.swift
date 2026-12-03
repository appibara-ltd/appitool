import ArgumentParser
import Foundation
import Rainbow

/// Creates a new Android signing keystore (without `keytool`) and stores it in Match.
struct MatchAndroidCreateCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Creates a new Android keystore (RSA key + self-signed certificate, PKCS#12) and adds it to the Match repository."
    )

    @Option(name: .long, help: "Target application package name (defaults to GOOGLE_PACKAGE_NAME in .env).")
    var packageName: String?

    @Option(name: .shortAndLong, help: "Build type (release, debug). Defaults to release.")
    var configuration: String = "release"

    @Option(name: .long, help: "Key alias (defaults to ANDROID_KEY_ALIAS in .env, then 'upload').")
    var alias: String?

    @Option(name: .long, help: "Keystore password, also used as the key password (defaults to ANDROID_KEYSTORE_PASSWORD in .env; a random password is generated and stored in Match when neither is set).")
    var keystorePassword: String?

    @Option(name: .long, help: "Certificate common name (CN). Defaults to the package name.")
    var commonName: String?

    @Option(name: .long, help: "Certificate organizational unit (OU).")
    var organizationalUnit: String?

    @Option(name: .long, help: "Certificate organization (O).")
    var organization: String?

    @Option(name: .long, help: "Certificate locality or city (L).")
    var locality: String?

    @Option(name: .long, help: "Certificate state or province (ST).")
    var state: String?

    @Option(name: .long, help: "Certificate two-letter country code (C), e.g. TR.")
    var country: String?

    @Option(name: .long, help: "Certificate validity in days. Defaults to 10000 (about 27 years).")
    var validityDays: Int = 10_000

    @Option(name: .long, help: "RSA key size: 2048, 3072, or 4096. Defaults to 2048.")
    var keySize: Int = 2048

    @Option(name: .shortAndLong, help: "Also write the keystore to this path (never overwrites an existing file).")
    var output: String?

    @Flag(name: .long, inversion: .prefixedNo, help: "Suppress verbose output (--silent / --no-silent).")
    var silent: Bool = true

    @OptionGroup
    var matchOptions: MatchStorageOptions

    func execute() async throws {
        let storage = try matchOptions.require()

        guard let targetPackage = AppIdentifierResolver.androidPackageName(explicit: packageName) else {
            throw CommandError("Missing package name. Provide --package-name, set GOOGLE_PACKAGE_NAME in .env, or run inside an Android project.")
        }
        guard let buildType = MatchAndroidConfig.BuildType(rawValue: configuration.lowercased()) else {
            throw CommandError("Invalid build type '\(configuration)'.", hint: "Use -c release or -c debug.")
        }

        let outputURL = output.map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }
        if let outputURL, FileManager.default.fileExists(atPath: outputURL.path) {
            throw CommandError("Output file already exists: \(outputURL.path)", hint: "Choose another -o path or remove the file.")
        }

        let providedPassword = keystorePassword ?? EnvLoader.value(for: "ANDROID_KEYSTORE_PASSWORD")
        let resolvedPassword = providedPassword.flatMap { $0.isEmpty ? nil : $0 }
        let options = AndroidKeystoreGenerator.Options(
            alias: alias ?? EnvLoader.value(for: "ANDROID_KEY_ALIAS") ?? "upload",
            password: resolvedPassword ?? AndroidKeystoreGenerator.randomPassword(),
            commonName: commonName ?? targetPackage,
            organizationalUnit: organizationalUnit,
            organization: organization,
            locality: locality,
            state: state,
            country: country,
            validityDays: validityDays,
            keySize: keySize
        )
        do {
            try AndroidKeystoreGenerator.validate(options)
        } catch {
            throw CommandError(error.localizedDescription)
        }

        let config = MatchAndroidConfig(
            gitUrl: storage.gitUrl,
            gitBranch: storage.gitBranch,
            gitToken: storage.gitToken,
            password: storage.password,
            action: .create,
            packageName: targetPackage,
            buildType: buildType,
            silent: silent,
            newKeystore: options
        )
        let result = try await MatchRunner().runAndroid(config)

        if let outputURL {
            try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: result.keystorePath), to: outputURL)
        }

        Log("\n🎉 Keystore created and added to Match storage!".green.bold)
        Log("   Package:      ".dim + "\(targetPackage)".bold)
        Log("   Build Type:   ".dim + "\(buildType.rawValue)")
        Log("   Key Alias:    ".dim + "\(result.alias)")
        Log("   Keystore:     ".dim + "\(result.keystorePath)".green)
        if let outputURL {
            Log("   Copy:         ".dim + "\(outputURL.path)".green)
        }
        Log("   Password:     ".dim + (resolvedPassword == nil
            ? "generated and stored in the Match metadata (used by match android sync, build android, and flow android)"
            : "the one you provided (also the key password)"))
        Log("   Back up the Match repository and its password: a lost upload key must be reset through Play Console support.".dim)
    }
}
