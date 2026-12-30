import ArgumentParser
import Foundation
import AppleServices
import GoogleServices

/// Reusable CLI options and environment resolution for App Store Connect credentials.
struct AppleCredentialsOptions: ParsableArguments, Sendable {
    @Option(name: .long, help: "App Store Connect Key ID (defaults to APPLE_KEY_ID in .env).")
    var appleKeyId: String?

    @Option(name: .long, help: "App Store Connect Issuer ID (defaults to APPLE_ISSUER_ID in .env).")
    var appleIssuerId: String?

    @Option(name: .long, help: "App Store Connect Key (file path, raw PEM, or Base64 string; defaults to APPLE_KEY in .env).")
    var appleKey: String?

    /// Resolves the credentials by checking CLI flags first, falling back to environment variables.
    func resolve() -> (keyId: String, issuerId: String, key: String)? {
        guard let resolvedKeyId = appleKeyId ?? EnvLoader.value(for: "APPLE_KEY_ID"),
              let resolvedIssuerId = appleIssuerId ?? EnvLoader.value(for: "APPLE_ISSUER_ID"),
              let resolvedKey = appleKey ?? EnvLoader.value(for: "APPLE_KEY"),
              !resolvedKeyId.isEmpty, !resolvedIssuerId.isEmpty, !resolvedKey.isEmpty else {
            return nil
        }
        return (resolvedKeyId, resolvedIssuerId, resolvedKey)
    }

    /// Initializes and returns an `AppStoreService` if credentials are available.
    func makeService() throws -> AppStoreService? {
        guard let creds = resolve() else { return nil }
        return try AppStoreService(keyId: creds.keyId, issuerId: creds.issuerId, key: creds.key)
    }

    /// Returns an `AppStoreService` or throws a descriptive `ValidationError`.
    func requireService() throws -> AppStoreService {
        guard let service = try makeService() else {
            throw ValidationError("Missing App Store Connect credentials. Provide flags or set APPLE_KEY, APPLE_KEY_ID, and APPLE_ISSUER_ID in .env.")
        }
        return service
    }
}

/// Reusable CLI options and environment resolution for Google Play credentials.
struct GoogleCredentialsOptions: ParsableArguments, Sendable {
    @Option(name: .shortAndLong, help: "Google Service Account Key (file path, raw JSON, or Base64 string; defaults to GOOGLE_KEY in .env).")
    var googleKey: String?

    /// Resolves the credentials by checking CLI flags first, falling back to environment variables.
    func resolveKey() -> String? {
        guard let resolvedKey = googleKey ?? EnvLoader.value(for: "GOOGLE_KEY"), !resolvedKey.isEmpty else {
            return nil
        }
        return resolvedKey
    }

    /// Initializes and returns a `GooglePlayService` if credentials are available.
    func makeService() throws -> GooglePlayService? {
        guard let key = resolveKey() else { return nil }
        return try GooglePlayService(key: key)
    }

    /// Returns a `GooglePlayService` or throws a descriptive `ValidationError`.
    func requireService() throws -> GooglePlayService {
        guard let service = try makeService() else {
            throw ValidationError("Missing Google Play Service Account key. Provide -g, --google-key or set GOOGLE_KEY in .env.")
        }
        return service
    }
}

/// Reusable CLI options and environment resolution for Firebase project-level operations (e.g. tester groups).
struct FirebaseProjectOptions: ParsableArguments, Sendable {
    @OptionGroup
    var googleCredentials: GoogleCredentialsOptions

    @Option(name: .long, help: "Firebase/Google Cloud project number or project ID (defaults to FIREBASE_PROJECT_ID in .env).")
    var project: String?

    var googleKey: String? {
        googleCredentials.googleKey
    }

    /// Resolves the Google Key from option or environment.
    func resolveKey() -> String? {
        googleCredentials.resolveKey()
    }

    /// Resolves the Firebase project identifier (project number or project ID).
    func resolveProject(fallbackAppId: String? = nil) -> String? {
        if let project, !project.isEmpty {
            return project
        }
        if let envProj = EnvLoader.value(for: "FIREBASE_PROJECT_ID") ?? EnvLoader.value(for: "GOOGLE_PROJECT_ID"), !envProj.isEmpty {
            return envProj
        }
        if let appId = AppIdentifierResolver.firebaseAppId(explicit: fallbackAppId, platform: nil), appId.contains(":") {
            let segments = appId.split(separator: ":")
            if segments.count >= 2 {
                return String(segments[1])
            }
        }
        return nil
    }

    /// Resolves credentials from CLI options or environment and creates a `FirebaseService`.
    func makeService() throws -> FirebaseService? {
        guard let key = resolveKey() else { return nil }
        return try FirebaseService(key: key)
    }

    /// Returns a `FirebaseService` or throws a descriptive `ValidationError`.
    func requireService() throws -> FirebaseService {
        guard let service = try makeService() else {
            throw ValidationError("Missing Google Service Account key for Firebase. Provide --google-key or set GOOGLE_KEY in .env.")
        }
        return service
    }

    /// Returns the Firebase project identifier or throws a descriptive `ValidationError`.
    func requireProject(fallbackAppId: String? = nil) throws -> String {
        guard let project = resolveProject(fallbackAppId: fallbackAppId) else {
            throw ValidationError("Missing project identifier (configure FIREBASE_PROJECT_ID in .env, or provide --project).")
        }
        return project
    }

    /// Resolves the string Google Cloud / Firebase `project_id` required by Cloud Firestore,
    /// checking `--project`, `FIREBASE_PROJECT_ID` / `GOOGLE_PROJECT_ID`, and the Service Account JSON `project_id`.
    func requireProjectId(fallbackServiceProjectId: String?) throws -> String {
        if let explicit = project?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let envProj = EnvLoader.value(for: "FIREBASE_PROJECT_ID") ?? EnvLoader.value(for: "GOOGLE_PROJECT_ID"),
           !envProj.isEmpty {
            return envProj
        }
        if let saProjectId = fallbackServiceProjectId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saProjectId.isEmpty {
            return saProjectId
        }
        throw ValidationError(
            "Missing Firebase project ID. Provide --project, set FIREBASE_PROJECT_ID in .env, or use a Service Account JSON containing project_id."
        )
    }
}

/// Reusable CLI options and environment resolution for Firebase application-level operations (e.g. releases).
struct FirebaseCredentialsOptions: ParsableArguments, Sendable {
    @OptionGroup
    var projectOptions: FirebaseProjectOptions

    @Option(name: .customLong("firebase-app-id"), help: "Firebase App ID (defaults to FIREBASE_IOS_APP_ID or FIREBASE_ANDROID_APP_ID in .env).")
    var firebaseAppId: String?

    var googleKey: String? {
        projectOptions.googleKey
    }

    var project: String? {
        projectOptions.project
    }

    enum Platform: String, ExpressibleByArgument, CaseIterable, Sendable {
        case ios
        case android
    }

    @Option(name: .shortAndLong, help: "Target platform for Firebase App ID resolution (ios, android).")
    var platform: Platform?

    /// Resolves the Google Key from option or environment.
    func resolveKey() -> String? {
        projectOptions.resolveKey()
    }

    /// Resolves the Firebase App ID from option or environment, targeting iOS or Android.
    func resolveAppId(for platform: Platform? = nil) -> String? {
        AppIdentifierResolver.firebaseAppId(explicit: firebaseAppId, platform: platform ?? self.platform)
    }

    /// Resolves the Firebase project identifier (project number or project ID).
    func resolveProject() -> String? {
        projectOptions.resolveProject(fallbackAppId: resolveAppId())
    }

    /// Resolves credentials from CLI options or environment and creates a `FirebaseService`.
    func makeService() throws -> FirebaseService? {
        try projectOptions.makeService()
    }

    /// Returns a `FirebaseService` or throws a descriptive `ValidationError`.
    func requireService() throws -> FirebaseService {
        try projectOptions.requireService()
    }

    /// Returns the Firebase App ID or throws a descriptive `ValidationError`.
    func requireAppId(for platform: Platform? = nil) throws -> String {
        guard let appId = resolveAppId(for: platform) else {
            throw ValidationError("Missing Firebase App ID (configure FIREBASE_IOS_APP_ID / FIREBASE_ANDROID_APP_ID in .env or via --firebase-app-id).")
        }
        return appId
    }
}

extension NotifyTask.KokonoFormat: ExpressibleByArgument {}

/// Where KokoNo notifications go, and how they are sent.
struct KokonoConnection: Equatable, Sendable {
    /// `https://…?token=<token>`, or nil if none is configured.
    let url: String?
    /// One key, or several separated by commas.
    let publicKey: String?
    let format: NotifyTask.KokonoFormat

    /// Options first, then `KOKONO_TOKEN`, then `KOKONO_URL`.
    ///
    /// `KOKONO_E2E_PUBLIC_KEY` and `KOKONO_FORMAT` belong to the connection in the environment, so they are
    /// ignored for a URL or token given on the command line. An empty option turns off the environment's one.
    static func resolve(
        url: String?, token: String?, publicKey: String?, format: NotifyTask.KokonoFormat?, optionPrefix: String = "--",
        env: (String) -> String? = { EnvLoader.value(for: $0) }
    ) throws -> Self {
        func nonEmpty(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
            return trimmed
        }

        let isExplicit = url != nil || token != nil
        let resolvedUrl: String?
        if isExplicit {
            guard nonEmpty(url) == nil || nonEmpty(token) == nil else {
                throw ValidationError("Use either \(optionPrefix)url or \(optionPrefix)token, not both.")
            }
            resolvedUrl = try nonEmpty(token).map { try Self.url(token: $0, source: "\(optionPrefix)token") } ?? nonEmpty(url)
        } else {
            resolvedUrl = try nonEmpty(env("KOKONO_TOKEN")).map { try Self.url(token: $0, source: "KOKONO_TOKEN") } ?? nonEmpty(env("KOKONO_URL"))
        }

        var resolvedFormat = format
        if resolvedFormat == nil, !isExplicit, let value = nonEmpty(env("KOKONO_FORMAT")) {
            guard let known = NotifyTask.KokonoFormat(rawValue: value) else {
                throw ValidationError("KOKONO_FORMAT must be json or protobuf, got \"\(value)\".")
            }
            resolvedFormat = known
        }
        return Self(
            url: resolvedUrl,
            publicKey: nonEmpty(publicKey ?? (isExplicit ? nil : env("KOKONO_E2E_PUBLIC_KEY"))),
            format: resolvedFormat ?? .standard
        )
    }

    /// The address of KokoNo with a token, which is Base64.
    private static func url(token: String, source: String) throws -> String {
        guard token.range(of: "^[A-Za-z0-9+/_-]+=*$", options: .regularExpression) != nil else {
            // The value may be a whole URL with a token, so it is not shown.
            throw ValidationError("\(source) must be only the token of a KokoNo connection, not its URL.")
        }
        return "https://notify.kokono.me?token=\(token)"
    }
}

/// Reusable CLI options and environment resolution for Webhook notifications.
struct NotificationOptions: ParsableArguments, Sendable {
    @Option(name: .long, help: "Slack incoming webhook URL (defaults to SLACK_URL in .env).")
    var slackUrl: String?

    @Option(name: .long, help: "KokoNo notification URL (defaults to KOKONO_URL in .env).")
    var kokonoUrl: String?

    @Option(name: .long, help: "Token of a KokoNo connection, instead of its URL (defaults to KOKONO_TOKEN in .env, which takes precedence over KOKONO_URL).")
    var kokonoToken: String?

    @Option(name: .long, help: "KokoNo public key for end-to-end (E2E) encryption: the connection's own key, or the keys of its devices separated by commas (defaults to KOKONO_E2E_PUBLIC_KEY in .env).")
    var kokonoPublicKey: String?

    @Option(name: .long, help: "Format of KokoNo requests (defaults to KOKONO_FORMAT in .env, then protobuf).")
    var kokonoFormat: NotifyTask.KokonoFormat?

    @Option(name: .long, help: "Text appended to the Slack success title, with {{variables}} (defaults to SLACK_SUCCESS_TITLE in .env).")
    var slackSuccessTitle: String?

    @Option(name: .long, help: "Slack success message, with {{variables}} (defaults to SLACK_SUCCESS_MESSAGE in .env).")
    var slackSuccessMessage: String?

    @Option(name: .long, help: "Text appended to the Slack failure title, with {{variables}} (defaults to SLACK_FAILURE_TITLE in .env).")
    var slackFailureTitle: String?

    @Option(name: .long, help: "Slack failure message, with {{variables}} (defaults to SLACK_FAILURE_MESSAGE in .env).")
    var slackFailureMessage: String?

    @Option(name: .long, help: "Text appended to the KokoNo success title, with {{variables}} (defaults to KOKONO_SUCCESS_TITLE in .env).")
    var kokonoSuccessTitle: String?

    @Option(name: .long, help: "KokoNo success message, with {{variables}} (defaults to KOKONO_SUCCESS_MESSAGE in .env).")
    var kokonoSuccessMessage: String?

    @Option(name: .long, help: "Text appended to the KokoNo failure title, with {{variables}} (defaults to KOKONO_FAILURE_TITLE in .env).")
    var kokonoFailureTitle: String?

    @Option(name: .long, help: "KokoNo failure message, with {{variables}} (defaults to KOKONO_FAILURE_MESSAGE in .env).")
    var kokonoFailureMessage: String?

    /// Resolves the Slack title/message templates: CLI options first, then environment variables.
    /// Empty values count as unset, so the default text is kept.
    func resolveSlackTemplates(env: (String) -> String? = { EnvLoader.value(for: $0) }) -> NotificationTemplates {
        Self.templates(
            prefix: "SLACK", env: env,
            successTitle: slackSuccessTitle, successMessage: slackSuccessMessage,
            failureTitle: slackFailureTitle, failureMessage: slackFailureMessage
        )
    }

    /// Resolves the KokoNo title/message templates, like `resolveSlackTemplates()`.
    func resolveKokonoTemplates(env: (String) -> String? = { EnvLoader.value(for: $0) }) -> NotificationTemplates {
        Self.templates(
            prefix: "KOKONO", env: env,
            successTitle: kokonoSuccessTitle, successMessage: kokonoSuccessMessage,
            failureTitle: kokonoFailureTitle, failureMessage: kokonoFailureMessage
        )
    }

    private static func templates(
        prefix: String, env: (String) -> String?,
        successTitle: String?, successMessage: String?, failureTitle: String?, failureMessage: String?
    ) -> NotificationTemplates {
        func resolve(_ option: String?, _ suffix: String) -> String? {
            let value = option ?? env("\(prefix)_\(suffix)")
            return value?.isEmpty == false ? value : nil
        }
        return NotificationTemplates(
            successTitle: resolve(successTitle, "SUCCESS_TITLE"),
            successMessage: resolve(successMessage, "SUCCESS_MESSAGE"),
            failureTitle: resolve(failureTitle, "FAILURE_TITLE"),
            failureMessage: resolve(failureMessage, "FAILURE_MESSAGE")
        )
    }

    /// Resolves the Slack URL by checking the CLI flag first, falling back to the environment variable.
    func resolveSlackUrl(env: (String) -> String? = { EnvLoader.value(for: $0) }) -> String? {
        let url = slackUrl ?? env("SLACK_URL")
        return url?.isEmpty == false ? url : nil
    }

    /// Resolves the KokoNo connection (see `KokonoConnection.resolve`).
    func resolveKokono(env: (String) -> String? = { EnvLoader.value(for: $0) }) throws -> KokonoConnection {
        try .resolve(url: kokonoUrl, token: kokonoToken, publicKey: kokonoPublicKey, format: kokonoFormat, optionPrefix: "--kokono-", env: env)
    }
}

/// Reusable CLI options and environment resolution for the Match Git repository (URL, branch, credentials).
struct MatchGitOptions: ParsableArguments, Sendable {
    @Option(name: .long, help: "Git repository URL for Match storage (defaults to MATCH_GIT_URL in .env).")
    var matchGitUrl: String?

    @Option(name: .long, help: "Git branch name for Match storage (defaults to MATCH_GIT_BRANCH in .env or 'master').")
    var matchGitBranch: String?

    @Option(name: .long, help: "Git authentication token or SSH private/deploy key (HTTPS PAT, or SSH key as file path, raw PEM, or Base64; defaults to MATCH_GIT_TOKEN, GITHUB_TOKEN, or GH_TOKEN in .env).")
    var matchGitToken: String?

    /// Resolves the Match Git options by checking CLI flags first, falling back to environment variables.
    func resolve() -> (gitUrl: String?, gitBranch: String, gitToken: String?) {
        let resolvedGitUrl = matchGitUrl ?? EnvLoader.value(for: "MATCH_GIT_URL")
        let resolvedGitBranch = matchGitBranch ?? EnvLoader.value(for: "MATCH_GIT_BRANCH") ?? "master"
        let resolvedGitToken = matchGitToken
            ?? EnvLoader.value(for: "MATCH_GIT_TOKEN")
            ?? EnvLoader.value(for: "GITHUB_TOKEN")
            ?? EnvLoader.value(for: "GH_TOKEN")
        return (
            gitUrl: resolvedGitUrl?.isEmpty == false ? resolvedGitUrl : nil,
            gitBranch: resolvedGitBranch,
            gitToken: resolvedGitToken?.isEmpty == false ? resolvedGitToken : nil
        )
    }

    /// Returns the resolved Match Git options or throws a `ValidationError` when the URL is missing.
    func require() throws -> (gitUrl: String, gitBranch: String, gitToken: String?) {
        let resolved = resolve()
        guard let gitUrl = resolved.gitUrl else {
            throw ValidationError("Missing Git repository URL. Provide --match-git-url or configure MATCH_GIT_URL in .env.")
        }
        return (gitUrl: gitUrl, gitBranch: resolved.gitBranch, gitToken: resolved.gitToken)
    }
}

/// Reusable CLI options and environment resolution for Match Git storage.
struct MatchStorageOptions: ParsableArguments, Sendable {
    @OptionGroup var git: MatchGitOptions

    @Option(name: .long, help: "Passphrase for Match AES encryption/decryption (defaults to MATCH_PASSWORD in .env).")
    var matchPassword: String?

    var matchGitUrl: String? { git.matchGitUrl }
    var matchGitBranch: String? { git.matchGitBranch }
    var matchGitToken: String? { git.matchGitToken }

    /// Resolves Match storage options by checking CLI flags first, falling back to environment variables.
    func resolve() -> (
        gitUrl: String?,
        gitBranch: String,
        gitToken: String?,
        password: String?
    ) {
        let resolvedGit = git.resolve()
        let resolvedPassword = matchPassword ?? EnvLoader.value(for: "MATCH_PASSWORD")
        return (
            gitUrl: resolvedGit.gitUrl,
            gitBranch: resolvedGit.gitBranch,
            gitToken: resolvedGit.gitToken,
            password: resolvedPassword?.isEmpty == false ? resolvedPassword : nil
        )
    }

    /// Returns resolved Match storage options or throws a descriptive `ValidationError` when URL or password is missing.
    func require() throws -> (
        gitUrl: String,
        gitBranch: String,
        gitToken: String?,
        password: String
    ) {
        let resolved = resolve()
        guard let gitUrl = resolved.gitUrl, !gitUrl.isEmpty else {
            throw ValidationError("Missing Git repository URL. Provide --match-git-url or configure MATCH_GIT_URL in .env.")
        }
        guard let password = resolved.password, !password.isEmpty else {
            throw ValidationError("Missing encryption password. Provide --match-password or configure MATCH_PASSWORD in .env.")
        }
        return (
            gitUrl: gitUrl,
            gitBranch: resolved.gitBranch,
            gitToken: resolved.gitToken,
            password: password
        )
    }
}

/// Reusable CLI options and environment resolution for Apple/iOS Fastlane Match.
struct MatchOptions: ParsableArguments, Sendable {
    @OptionGroup var storage: MatchStorageOptions

    @Option(name: .long, help: "Custom keychain name or path (defaults to MATCH_KEYCHAIN_NAME in .env).")
    var keychainName: String?

    @Option(name: .long, help: "Password for unlocking custom keychain (defaults to MATCH_KEYCHAIN_PASSWORD in .env).")
    var keychainPassword: String?

    @Option(name: .long, help: "Apple Developer Portal Team ID (defaults to APPLE_TEAM_ID in .env).")
    var teamId: String?

    @Flag(name: .long, help: "Only fetch existing certificates and profiles without creating new ones.")
    var readonly: Bool = false

    /// Resolves Match options by checking CLI flags first, falling back to environment variables.
    func resolve(defaultReadonly: Bool = true) -> (
        gitUrl: String?,
        gitBranch: String,
        gitToken: String?,
        password: String?,
        keychainName: String?,
        keychainPassword: String?,
        teamId: String?,
        readonly: Bool
    ) {
        let resolvedStorage = storage.resolve()
        let resolvedKeychainName = keychainName ?? EnvLoader.value(for: "MATCH_KEYCHAIN_NAME") ?? "appitool"
        let resolvedKeychainPassword = keychainPassword ?? EnvLoader.value(for: "MATCH_KEYCHAIN_PASSWORD") ?? "appipass"
        let resolvedTeamId = teamId ?? EnvLoader.value(for: "APPLE_TEAM_ID")
        let isReadonly = defaultReadonly
            ? (readonly || (EnvLoader.value(for: "MATCH_READONLY") != "false"))
            : readonly
        return (
            gitUrl: resolvedStorage.gitUrl,
            gitBranch: resolvedStorage.gitBranch,
            gitToken: resolvedStorage.gitToken,
            password: resolvedStorage.password,
            keychainName: resolvedKeychainName.isEmpty ? "appitool" : resolvedKeychainName,
            keychainPassword: resolvedKeychainPassword.isEmpty ? "appipass" : resolvedKeychainPassword,
            teamId: resolvedTeamId?.isEmpty == false ? resolvedTeamId : nil,
            readonly: isReadonly
        )
    }
}

/// Reusable CLI options for flow release notes overrides.
struct ReleaseNotesOptions: ParsableArguments, Sendable {
    @Option(name: .long, help: "Custom release notes text (bypasses Git commit generation).")
    var releaseNotes: String?

    @Option(name: .long, help: "Starting Git tag or commit reference for release notes generation (overrides auto-tag detection).")
    var notesFrom: String?

    @Option(name: .long, help: "Locale/language code for store release notes (e.g., en-US, tr-TR; defaults to en-US).")
    var notesLocale: String?

    func resolve() -> (releaseNotes: String?, notesFrom: String?, notesLocale: String) {
        let trimmedNotes = releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFrom = notesFrom?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLocale = notesLocale?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            releaseNotes: trimmedNotes?.isEmpty == false ? trimmedNotes : nil,
            notesFrom: trimmedFrom?.isEmpty == false ? trimmedFrom : nil,
            notesLocale: trimmedLocale?.isEmpty == false ? trimmedLocale! : "en-US"
        )
    }
}
