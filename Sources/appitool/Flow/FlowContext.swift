import Foundation
import Rainbow

/// Holds the shared mutable state and artifacts throughout a single flow lifecycle execution.
struct FlowContext: Sendable {
    enum Platform: String, Sendable {
        case ios
        case android

        var icon: String {
            switch self {
            case .ios: return "🍎"
            case .android: return "🤖"
            }
        }

        var tagPrefix: String {
            switch self {
            case .ios: return "🍏_"
            case .android: return "🤖_"
            }
        }
    }

    let platform: Platform
    let distribution: BuildCommand.Distribution
    let projectDirectory: URL
    let isDryRun: Bool
    let startTime: Date

    // Tracking
    var currentStage: FlowStage?
    var stageDurations: [FlowStage: TimeInterval] = [:]

    // Configuration / Project Identifiers
    var bundleId: String? // Bundle ID (iOS) or Package Name (Android)
    var projectPath: URL?
    var workspacePath: String?
    var xcodeProjectPath: String?
    var scheme: String?
    var configuration: String?
    var targetName: String?

    // Match / Code Signing Configuration
    var matchGitUrl: String?
    var matchGitBranch: String?
    var matchGitToken: String?
    var matchPassword: String?
    var matchKeychainName: String?
    var matchKeychainPassword: String?
    var matchReadonly: Bool = true
    var teamId: String?
    var appleKeyId: String?
    var appleIssuerId: String?
    var appleKey: String?

    // Firebase Configuration
    var firebaseAppId: String?
    var googleKey: String?

    // Match / Code Signing Artifacts
    var installedCertificates: [String] = []
    var installedProfiles: [String: MatchTask.ProfileInfo] = [:]

    /// `--compilation-cache`: Xcode reuses files compiled by earlier builds.
    var iosCompilationCache: Bool = false

    /// `--prebuilds`: use the libraries that `prebuilds build` compiled.
    var prebuilds: Bool = false
    /// Those the build used, for the provenance.
    var prebuiltFiles: [BuildProvenance.PrebuiltFile] = []

    // Android Product Flavors & Packaging Format
    var androidFlavors: [AndroidTasks.AndroidFlavor] = []
    var androidFlavor: String? = nil
    var androidFormat: GradleTask.BuildFormat? = nil
    /// Gradle `--max-workers`; nil uses Gradle's default.
    var androidMaxWorkers: Int? = nil
    var androidSigningConfig: GradleTask.SigningConfig? = nil
    var androidSigningTempUrl: URL? = nil

    // Pre-build state
    var version: String?
    var buildNumber: String?

    // Explicit `--app-version` / `--build-number`: win over the project values and the automatic bump.
    var versionOverride: String?
    var buildNumberOverride: String?

    // `--no-version-check` turns off the released-version check of store (`-d appstore`) flows.
    var checkStoreVersion: Bool = true

    // Build / Post-build state
    var artifactPaths: [URL] = []

    // Pre-release state
    var changelog: String?
    var releaseNotesFrom: String?
    var releaseNotesLocale: String = "en-US"

    var resolvedVersionAndBuild: (version: String, buildNumber: String)? {
        let resolvedVersion = [
            version,
            metadata["appstore_uploaded_version"],
            metadata["appstore_version"],
            metadata["googleplay_version"],
            metadata["firebase_version"],
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty && !$0.contains("$") }

        let resolvedBuild = [
            buildNumber,
            metadata["appstore_uploaded_build_number"],
            metadata["googleplay_version_code"],
            metadata["appstore_build_number"],
            metadata["firebase_build_number"],
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty && !$0.contains("$") }

        guard let resolvedVersion, let resolvedBuild else {
            return nil
        }
        return (resolvedVersion, resolvedBuild)
    }

    /// Standardized release tag name (`🍏_<version>_<buildNumber>[_adhoc|_development]` or `🤖_<version>_<buildNumber>[_adhoc|_development]`).
    var releaseTagName: String? {
        guard let (resolvedVersion, resolvedBuild) = resolvedVersionAndBuild else {
            return nil
        }
        return "\(platform.tagPrefix)\(resolvedVersion)_\(resolvedBuild)\(distribution.tagSuffix)"
    }

    /// Standardized build output directory name (`<version>_<buildNumber>[_adhoc|_development]`),
    /// omitting platform prefix because builds are already grouped under `~/.appitool/<ios|android>/`.
    var buildDirectoryName: String? {
        guard let (resolvedVersion, resolvedBuild) = resolvedVersionAndBuild else {
            return nil
        }
        return AppitoolPaths.buildTagName(
            version: resolvedVersion,
            buildNumber: resolvedBuild,
            distribution: distribution
        )
    }

    // Custom metadata dictionary for stages to pass data
    var metadata: [String: String] = [:]

    // Notification configuration
    var slackUrl: String?
    var kokonoUrl: String?
    var kokonoPublicKey: String?
    var kokonoFormat: NotifyTask.KokonoFormat
    /// Custom title/message templates (`SLACK_SUCCESS_TITLE`, `KOKONO_SUCCESS_TITLE`, ...); unset ones keep the default text.
    var slackTemplates: NotificationTemplates
    var kokonoTemplates: NotificationTemplates

    // Preconfigured flow preset
    var preset: (any FlowPreset)?

    // Attestation (`--attest`): the GitHub Actions run that signs the build provenance, or nil
    var attestation: GitHubActionsAttestationEnvironment?
    // `--attest-key`: sign with this private key instead of the GitHub Actions identity
    var attestationKey: AttestationSigningKey?

    /// Line logged after prebuild: the version and build number the build stage will use.
    var buildVersionSummary: String {
        "📌 Building \(version ?? "-")(\(buildNumber ?? "-"))"
    }

    /// Applies `versionOverride` / `buildNumberOverride` after the project values were read in setup.
    mutating func applyVersionOverrides(versionLabel: String, buildNumberLabel: String) {
        if let versionOverride {
            Log("   • Using --app-version for the \(versionLabel): \(versionOverride.bold) (project: \(version ?? "-"))".dim)
            version = versionOverride
        }
        if let buildNumberOverride {
            Log("   • Using --build-number for the \(buildNumberLabel): \(buildNumberOverride.bold) (project: \(buildNumber ?? "-"))".dim)
            buildNumber = buildNumberOverride
        }
    }

    // Build configuration
    var silent: Bool = false
    var waitForProcessing: Bool = true
    var processingTimeout: TimeInterval
    let fileRestorer: TemporaryFileRestorer

    init(
        platform: Platform,
        distribution: BuildCommand.Distribution,
        projectDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        isDryRun: Bool = false,
        bundleId: String? = nil,
        workspacePath: String? = nil,
        xcodeProjectPath: String? = nil,
        scheme: String? = nil,
        configuration: String? = nil,
        targetName: String? = nil,
        matchGitUrl: String? = nil,
        matchGitBranch: String? = nil,
        matchGitToken: String? = nil,
        matchPassword: String? = nil,
        matchKeychainName: String? = nil,
        matchKeychainPassword: String? = nil,
        matchReadonly: Bool = true,
        teamId: String? = nil,
        appleKeyId: String? = nil,
        appleIssuerId: String? = nil,
        appleKey: String? = nil,
        firebaseAppId: String? = nil,
        googleKey: String? = nil,
        slackUrl: String? = nil,
        kokonoUrl: String? = nil,
        kokonoPublicKey: String? = nil,
        kokonoFormat: NotifyTask.KokonoFormat = .standard,
        slackTemplates: NotificationTemplates = NotificationTemplates(),
        kokonoTemplates: NotificationTemplates = NotificationTemplates(),
        preset: (any FlowPreset)? = nil,
        iosCompilationCache: Bool = false,
        prebuilds: Bool = false,
        androidFlavor: String? = nil,
        androidFormat: GradleTask.BuildFormat? = nil,
        androidMaxWorkers: Int? = nil,
        versionOverride: String? = nil,
        buildNumberOverride: String? = nil,
        checkStoreVersion: Bool = true,
        changelog: String? = nil,
        releaseNotesFrom: String? = nil,
        releaseNotesLocale: String = "en-US",
        attestation: GitHubActionsAttestationEnvironment? = nil,
        attestationKey: AttestationSigningKey? = nil,
        silent: Bool = false,
        waitForProcessing: Bool = true,
        processingTimeout: TimeInterval = TimeInterval(UpdateBuildNotesTask.defaultProcessingTimeout * 60),
        fileRestorer: TemporaryFileRestorer = TemporaryFileRestorer(),
    ) {
        self.platform = platform
        self.distribution = distribution
        self.projectDirectory = projectDirectory
        self.isDryRun = isDryRun
        self.startTime = Date()
        self.bundleId = bundleId
        self.workspacePath = workspacePath
        self.xcodeProjectPath = xcodeProjectPath
        self.scheme = scheme
        self.configuration = configuration
        self.targetName = targetName
        self.matchGitUrl = matchGitUrl
        self.matchGitBranch = matchGitBranch
        self.matchGitToken = matchGitToken
        self.matchPassword = matchPassword
        self.matchKeychainName = matchKeychainName
        self.matchKeychainPassword = matchKeychainPassword
        self.matchReadonly = matchReadonly
        self.teamId = teamId
        self.appleKeyId = appleKeyId
        self.appleIssuerId = appleIssuerId
        self.appleKey = appleKey
        self.firebaseAppId = firebaseAppId
        self.googleKey = googleKey
        self.slackUrl = slackUrl
        self.kokonoUrl = kokonoUrl
        self.kokonoPublicKey = kokonoPublicKey
        self.kokonoFormat = kokonoFormat
        self.slackTemplates = slackTemplates
        self.kokonoTemplates = kokonoTemplates
        self.preset = preset
        self.iosCompilationCache = iosCompilationCache
        self.prebuilds = prebuilds
        self.androidFlavor = androidFlavor
        self.androidFormat = androidFormat
        self.androidMaxWorkers = androidMaxWorkers
        self.versionOverride = versionOverride
        self.buildNumberOverride = buildNumberOverride
        self.checkStoreVersion = checkStoreVersion
        self.changelog = changelog
        self.releaseNotesFrom = releaseNotesFrom
        self.releaseNotesLocale = releaseNotesLocale
        self.attestation = attestation
        self.attestationKey = attestationKey
        self.silent = silent
        self.waitForProcessing = waitForProcessing
        self.processingTimeout = processingTimeout
        self.fileRestorer = fileRestorer
    }
}
