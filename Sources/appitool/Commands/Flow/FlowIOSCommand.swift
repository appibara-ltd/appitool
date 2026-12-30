import ArgumentParser
import Foundation

struct FlowIOSCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "ios",
        abstract: "Executes the automated 7-stage release flow for iOS."
    )

    static var handlesErrors: Bool { false }

    @Option(name: .shortAndLong, help: "Distribution method (adhoc, development, appstore). Defaults to appstore.")
    var distribution: BuildCommand.Distribution = .appstore

    @Flag(name: .long, help: "Run in dry-run mode without modifying project files or uploading to stores.")
    var dryRun: Bool = false

    @Option(name: .shortAndLong, help: "Target iOS bundle identifier (defaults to APPLE_BUNDLE_ID in .env).")
    var bundleId: String?

    @Option(name: .shortAndLong, help: "Xcode scheme to build (defaults to XCODE_SCHEME in .env).")
    var scheme: String?

    @Option(name: .shortAndLong, help: "Build configuration (Debug, Release). Defaults to XCODE_CONFIGURATION in .env.")
    var configuration: String?

    @Option(name: .long, help: "Firebase App ID for iOS (defaults to FIREBASE_IOS_APP_ID in .env).")
    var firebaseAppId: String?

    @Option(name: .long, help: "Marketing version (MARKETING_VERSION / CFBundleShortVersionString) to build, e.g. 1.2.0. Defaults to the project's version.")
    var appVersion: String?

    @Option(name: .long, help: "Build number (CURRENT_PROJECT_VERSION / CFBundleVersion) to build, e.g. 42. Skips the automatic increment; defaults to max(project, store) + 1.")
    var buildNumber: String?

    @OptionGroup var appleCredentials: AppleCredentialsOptions
    @OptionGroup var googleCredentials: GoogleCredentialsOptions
    @OptionGroup var matchOptions: MatchOptions
    @OptionGroup var notificationOptions: NotificationOptions
    @OptionGroup var releaseNotesOptions: ReleaseNotesOptions

    @Flag(name: .long, help: BuildAndroidCommand.prebuildsHelp)
    var prebuilds: Bool = false

    @Flag(name: .long, help: BuildIOSCommand.compilationCacheHelp)
    var compilationCache: Bool = false

    @Flag(name: .long, inversion: .prefixedNo, help: "Suppress xcodebuild standard output and logs.")
    var silent: Bool = true

    @Flag(name: .long, inversion: .prefixedNo, help: "Wait for App Store Connect build processing to apply TestFlight release notes.")
    var waitProcessing: Bool = true

    @Option(name: .long, help: UpdateBuildNotesTask.processingTimeoutHelp)
    var processingTimeout: Int = UpdateBuildNotesTask.defaultProcessingTimeout

    @Flag(name: .long, inversion: .prefixedNo, help: FlowCommand.versionCheckHelp)
    var versionCheck: Bool = true

    @Flag(name: .long, help: FlowCommand.attestHelp)
    var attest: Bool = false

    @Option(name: .long, help: FlowCommand.attestKeyHelp)
    var attestKey: String?

    func validate() throws {
        try FlowCommand.validateIOSVersionOptions(appVersion: appVersion, buildNumber: buildNumber)
        try UpdateBuildNotesTask.validate(processingTimeout: processingTimeout)
    }

    func execute() async throws {
        guard attestKey == nil || attest else {
            throw ValidationError("--attest-key needs --attest.")
        }
        let attestation = try FlowCommand.resolveAttestation(attest, key: attestKey ?? EnvLoader.value(for: "APPITOOL_ATTEST_KEY"))
        let slackUrl = notificationOptions.resolveSlackUrl()
        let kokono = try notificationOptions.resolveKokono()
        let resolvedNotes = releaseNotesOptions.resolve()
        // Project detection is left to the preset (scheme-aware), so only option → .env here.
        let resolvedBundleId = await AppIdentifierResolver.iosBundleId(explicit: bundleId, detectFromProject: false)
        let resolvedScheme = scheme ?? EnvLoader.value(for: "XCODE_SCHEME")
        let resolvedConfiguration = configuration ?? EnvLoader.value(for: "XCODE_CONFIGURATION")
        let appleCreds = appleCredentials.resolve()
        let match = matchOptions.resolve()
        let resolvedTeamId = match.teamId
        let resolvedFirebaseAppId = AppIdentifierResolver.firebaseAppId(explicit: firebaseAppId, platform: .ios)
        let resolvedGoogleKey = googleCredentials.resolveKey()

        let preset: (any FlowPreset) = {
            switch distribution {
            case .adhoc:
                return IOSAdHocPreset()
            case .development:
                return IOSDevelopmentPreset()
            case .appstore:
                return IOSInternalPreset()
            }
        }()

        var context = FlowContext(
            platform: .ios,
            distribution: distribution,
            isDryRun: dryRun,
            bundleId: resolvedBundleId,
            scheme: resolvedScheme,
            configuration: resolvedConfiguration,
            matchGitUrl: match.gitUrl,
            matchGitBranch: match.gitBranch,
            matchGitToken: match.gitToken,
            matchPassword: match.password,
            matchKeychainName: match.keychainName,
            matchKeychainPassword: match.keychainPassword,
            matchReadonly: match.readonly,
            teamId: resolvedTeamId,
            appleKeyId: appleCreds?.keyId,
            appleIssuerId: appleCreds?.issuerId,
            appleKey: appleCreds?.key,
            firebaseAppId: resolvedFirebaseAppId,
            googleKey: resolvedGoogleKey,
            slackUrl: slackUrl,
            kokonoUrl: kokono.url,
            kokonoPublicKey: kokono.publicKey,
            kokonoFormat: kokono.format,
            slackTemplates: notificationOptions.resolveSlackTemplates(),
            kokonoTemplates: notificationOptions.resolveKokonoTemplates(),
            preset: preset,
            iosCompilationCache: compilationCache,
            prebuilds: prebuilds,
            versionOverride: FlowCommand.trimmedVersionOption(appVersion),
            buildNumberOverride: FlowCommand.trimmedVersionOption(buildNumber),
            checkStoreVersion: versionCheck,
            changelog: resolvedNotes.releaseNotes,
            releaseNotesFrom: resolvedNotes.notesFrom,
            releaseNotesLocale: resolvedNotes.notesLocale,
            attestation: attestation?.environment,
            attestationKey: attestation?.key,
            silent: silent,
            waitForProcessing: waitProcessing,
            processingTimeout: TimeInterval(processingTimeout * 60)
        )

        let runner = FlowRunner()
        try await runner.run(context: &context)
    }
}
