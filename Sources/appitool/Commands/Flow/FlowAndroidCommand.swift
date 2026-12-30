import ArgumentParser
import Foundation

struct FlowAndroidCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "android",
        abstract: "Executes the automated 7-stage release flow for Android."
    )

    static var handlesErrors: Bool { false }

    @Option(name: .shortAndLong, help: "Distribution method (adhoc, development, appstore). Defaults to appstore.")
    var distribution: BuildCommand.Distribution = .appstore

    @Flag(name: .long, help: "Run in dry-run mode without modifying project files or uploading to stores.")
    var dryRun: Bool = false

    @Option(name: .long, help: "Target Android package name (defaults to GOOGLE_PACKAGE_NAME in .env).")
    var packageName: String?

    @Option(name: .long, help: "Packaging format (aab or apk). Defaults to apk for adhoc/development, aab for appstore.")
    var format: GradleTask.BuildFormat?

    @Option(name: .long, help: "Gradle product flavor (e.g. production, staging). Defaults to ANDROID_FLAVOR in .env.")
    var flavor: String?

    @Option(name: .long, help: "Firebase App ID for Android (defaults to FIREBASE_ANDROID_APP_ID in .env).")
    var firebaseAppId: String?

    @Option(name: .long, help: "versionName to build, e.g. 1.2.0. Replaces the project's versionName, including flavor/build type suffixes. Defaults to the project's versionName.")
    var appVersion: String?

    @Option(name: .long, help: "versionCode to build, e.g. 60. Skips the automatic increment; defaults to max(project, store) + 1.")
    var buildNumber: String?

    @Option(name: .long, help: BuildAndroidCommand.maxWorkersHelp)
    var maxWorkers: Int?

    @Flag(name: .long, help: BuildAndroidCommand.prebuildsHelp)
    var prebuilds: Bool = false

    @OptionGroup var googleCredentials: GoogleCredentialsOptions
    @OptionGroup var matchOptions: MatchStorageOptions
    @OptionGroup var notificationOptions: NotificationOptions
    @OptionGroup var releaseNotesOptions: ReleaseNotesOptions

    @Flag(name: .long, inversion: .prefixedNo, help: "Suppress xcodebuild standard output and logs.")
    var silent: Bool = true

    @Flag(name: .long, inversion: .prefixedNo, help: FlowCommand.versionCheckHelp)
    var versionCheck: Bool = true

    @Flag(name: .long, help: FlowCommand.attestHelp)
    var attest: Bool = false

    @Option(name: .long, help: FlowCommand.attestKeyHelp)
    var attestKey: String?

    func validate() throws {
        try FlowCommand.validateAndroidVersionOptions(buildNumber: buildNumber)
        if let maxWorkers, maxWorkers < 1 {
            throw ValidationError("--max-workers must be at least 1, got \(maxWorkers).")
        }
        if distribution == .appstore, format == .apk {
            throw ValidationError("Google Play requires an Android App Bundle for appstore distribution. Use --format aab (the default) or -d adhoc/development for APK builds.")
        }
    }

    func execute() async throws {
        guard attestKey == nil || attest else {
            throw ValidationError("--attest-key needs --attest.")
        }
        let attestation = try FlowCommand.resolveAttestation(attest, key: attestKey ?? EnvLoader.value(for: "APPITOOL_ATTEST_KEY"))
        let slackUrl = notificationOptions.resolveSlackUrl()
        let kokono = try notificationOptions.resolveKokono()
        let resolvedNotes = releaseNotesOptions.resolve()
        // Project detection is left to the preset (flavor-aware), so only option → .env here.
        let resolvedPackageName = AppIdentifierResolver.androidPackageName(explicit: packageName, detectFromProject: false)
        let resolvedFirebaseAppId = AppIdentifierResolver.firebaseAppId(explicit: firebaseAppId, platform: .android)
        let resolvedGoogleKey = googleCredentials.resolveKey()
        let resolvedFormat = format ?? (distribution == .appstore ? .aab : .apk)
        let resolvedFlavor = (flavor ?? EnvLoader.value(for: "ANDROID_FLAVOR"))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let match = matchOptions.resolve()
        let resolvedMaxWorkers = try BuildAndroidCommand.resolveMaxWorkers(maxWorkers)

        let preset: (any FlowPreset) = {
            switch distribution {
            case .adhoc:
                return AndroidAdHocPreset()
            case .development:
                return AndroidDevelopmentPreset()
            case .appstore:
                return AndroidInternalPreset()
            }
        }()

        var context = FlowContext(
            platform: .android,
            distribution: distribution,
            isDryRun: dryRun,
            bundleId: resolvedPackageName,
            matchGitUrl: match.gitUrl,
            matchGitBranch: match.gitBranch,
            matchGitToken: match.gitToken,
            matchPassword: match.password,
            firebaseAppId: resolvedFirebaseAppId,
            googleKey: resolvedGoogleKey,
            slackUrl: slackUrl,
            kokonoUrl: kokono.url,
            kokonoPublicKey: kokono.publicKey,
            kokonoFormat: kokono.format,
            slackTemplates: notificationOptions.resolveSlackTemplates(),
            kokonoTemplates: notificationOptions.resolveKokonoTemplates(),
            preset: preset,
            prebuilds: prebuilds,
            androidFlavor: (resolvedFlavor?.isEmpty == false) ? resolvedFlavor : nil,
            androidFormat: resolvedFormat,
            androidMaxWorkers: resolvedMaxWorkers,
            versionOverride: FlowCommand.trimmedVersionOption(appVersion),
            buildNumberOverride: FlowCommand.trimmedVersionOption(buildNumber),
            checkStoreVersion: versionCheck,
            changelog: resolvedNotes.releaseNotes,
            releaseNotesFrom: resolvedNotes.notesFrom,
            releaseNotesLocale: resolvedNotes.notesLocale,
            attestation: attestation?.environment,
            attestationKey: attestation?.key,
            silent: silent
        )

        let runner = FlowRunner()
        try await runner.run(context: &context)
    }
}
