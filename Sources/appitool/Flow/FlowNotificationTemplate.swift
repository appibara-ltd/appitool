import Foundation

/// Custom title/message templates for one notification provider: `SLACK_SUCCESS_TITLE`, ...
/// or `KOKONO_SUCCESS_TITLE`, .... Unset templates keep the default text.
struct NotificationTemplates: Sendable, Equatable {
    var successTitle: String?
    var successMessage: String?
    var failureTitle: String?
    var failureMessage: String?

    init(successTitle: String? = nil, successMessage: String? = nil, failureTitle: String? = nil, failureMessage: String? = nil) {
        self.successTitle = successTitle
        self.successMessage = successMessage
        self.failureTitle = failureTitle
        self.failureMessage = failureMessage
    }

    func title(for status: NotifyTask.Status) -> String? {
        status == .success ? successTitle : failureTitle
    }

    func message(for status: NotifyTask.Status) -> String? {
        status == .success ? successMessage : failureMessage
    }
}

/// `{{name}}` placeholders in flow notification templates. Values are flow state that is safe to
/// post to a channel: credentials, passwords, tokens, webhook URLs and signed download links are
/// never exposed.
enum FlowNotificationTemplate {
    /// Variables set by the flow itself (always defined; empty when unknown in this run).
    static let flowVariables: [(name: String, description: String)] = [
        ("status", "`success` or `failure`"),
        ("platform", "`ios` or `android`"),
        ("platform_icon", "🍎 or 🤖"),
        ("distribution", "`appstore`, `adhoc` or `development`"),
        ("distribution_icon", "🚀, 🧪 or 🛠️"),
        ("version", "Version (marketing version / versionName)"),
        ("build_number", "Build number (CFBundleVersion / versionCode)"),
        ("bundle_id", "iOS bundle ID or Android package name"),
        ("scheme", "Xcode scheme (iOS)"),
        ("configuration", "Xcode build configuration (iOS)"),
        ("target", "Xcode app target (iOS)"),
        ("team_id", "Apple team ID (iOS)"),
        ("flavor", "Gradle product flavor (Android)"),
        ("format", "`aab` or `apk` (Android)"),
        ("firebase_app_id", "Firebase app ID"),
        ("preset", "Flow preset name"),
        ("release_tag", "Release Git tag name (`🍏_<version>_<build>[_adhoc]`)"),
        ("release_notes", "Release notes (`--release-notes` or generated from Git)"),
        ("artifact_paths", "Built artifact paths, comma-separated"),
        ("project_dir", "Project directory path"),
        ("duration", "Elapsed time, e.g. `4m 12s`"),
        ("failing_stage", "Stage that failed, e.g. `🔨 Build Compilation` (failure only)"),
        ("error", "Error message (failure only)"),
    ]

    /// Values the presets record while the flow runs (empty when the stage that sets them did not run).
    static let stageVariables: [(name: String, description: String)] = [
        ("git_tag", "Release Git tag that was created and pushed"),
        ("export_method", "Xcode export method (`app-store-connect`, `release-testing`, ...)"),
        ("ipa_path", "Exported IPA path"),
        ("appstore_version", "Latest App Store Connect version before the upload"),
        ("appstore_build_number", "Latest App Store Connect build number before the upload"),
        ("appstore_uploaded_version", "Version uploaded to App Store Connect"),
        ("appstore_uploaded_build_number", "Build number uploaded to App Store Connect"),
        ("appstore_build_upload_id", "App Store Connect build upload ID"),
        ("appstore_build_id", "App Store Connect build ID"),
        ("android_package_name", "Package name from the Android manifest"),
        ("android_application_id", "applicationId from build.gradle"),
        ("android_namespace", "namespace from build.gradle"),
        ("android_version_name", "versionName from build.gradle"),
        ("android_version_code", "versionCode from build.gradle"),
        ("android_flavors", "Product flavors, comma-separated"),
        ("gradle_task", "Gradle task that built the artifact"),
        ("gradle_build_type", "Gradle build type (`release`, `debug`)"),
        ("googleplay_version", "Latest Google Play version before the upload"),
        ("googleplay_version_code", "Google Play version code (latest, then uploaded)"),
        ("googleplay_edit_id", "Google Play edit ID"),
        ("googleplay_track", "Google Play track (`internal`)"),
        ("firebase_version", "Latest Firebase App Distribution version before the upload"),
        ("firebase_build_number", "Latest Firebase App Distribution build number before the upload"),
        ("firebase_release_name", "Firebase App Distribution release resource name"),
        ("firebase_console_uri", "Firebase console link of the release"),
        ("firebase_testing_uri", "Tester link of the release"),
        ("firebase_test_groups", "Firebase tester groups"),
        ("attestation_path", "Signed build provenance bundle path (`--attest`)"),
    ]

    /// Metadata keys that are never exposed: `binaryDownloadUri` is a signed link that lets
    /// anyone download the build.
    static let hiddenMetadataKeys: Set<String> = ["firebase_download_uri"]

    static var knownNames: Set<String> {
        Set(flowVariables.map(\.name)).union(stageVariables.map(\.name))
    }

    /// Escaping for each provider: Slack values are escaped so they show literally while the
    /// template's own mrkdwn (mentions, links) still works; KokoNo is plain text.
    static let slackEscape: @Sendable (String) -> String = { NotifyTask.slackEscaped($0) }
    static let plainText: @Sendable (String) -> String = { $0 }

    /// Replaces `{{name}}` (spaces inside the braces allowed) with `escape(variables[name])`.
    /// Known names without a value become empty; unknown names stay as written and are
    /// returned so they can be reported.
    static func render(
        _ template: String,
        variables: [String: String],
        known: Set<String> = knownNames,
        escape: (String) -> String = slackEscape
    ) -> (text: String, unknown: [String]) {
        var result = ""
        var unknown: [String] = []
        var rest = Substring(template)
        while let open = rest.range(of: "{{") {
            result += rest[..<open.lowerBound]
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "}}") else {
                rest = rest[open.lowerBound...]
                break
            }
            let name = afterOpen[..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            if let value = variables[name] {
                result += escape(value)
            } else if !known.contains(name) {
                result += rest[open.lowerBound..<close.upperBound]
                if !unknown.contains(name) { unknown.append(name) }
            }
            rest = afterOpen[close.upperBound...]
        }
        result += rest
        return (result, unknown)
    }
}

extension FlowContext {
    /// Template variables for a notification (see `FlowNotificationTemplate`).
    func notificationVariables(status: NotifyTask.Status, failingStage: FlowStage? = nil, error: Error? = nil) -> [String: String] {
        var values = metadata.filter { !FlowNotificationTemplate.hiddenMetadataKeys.contains($0.key) }
        let flow: [String: String?] = [
            "status": status.rawValue,
            "platform": platform.rawValue,
            "platform_icon": platform.icon,
            "distribution": distribution.rawValue,
            "distribution_icon": distribution.icon,
            "version": version ?? resolvedVersionAndBuild?.version,
            "build_number": buildNumber ?? resolvedVersionAndBuild?.buildNumber,
            "bundle_id": bundleId,
            "scheme": scheme,
            "configuration": configuration,
            "target": targetName,
            "team_id": teamId,
            "flavor": androidFlavor,
            "format": androidFormat?.rawValue,
            "firebase_app_id": firebaseAppId,
            "preset": preset?.name,
            "release_tag": releaseTagName,
            "release_notes": changelog ?? metadata["release_notes"],
            "artifact_paths": artifactPaths.isEmpty ? nil : artifactPaths.map(\.path).joined(separator: ", "),
            "project_dir": projectDirectory.path,
            "duration": Date().timeIntervalSince(startTime).formattedDuration,
            "failing_stage": failingStage.map { "\($0.emoji) \($0.displayName)" },
            "error": error?.localizedDescription,
        ]
        for (name, value) in flow {
            values[name] = value ?? ""
        }
        return values
    }

    /// The title and message for one provider: the default title (`🟢 AppiFlow 🍎 🚀`) followed
    /// by the rendered title template, and the rendered message template or the default
    /// message. nil when no template applies, so the defaults are sent unchanged.
    func notificationText(
        templates: NotificationTemplates,
        escape: (String) -> String,
        status: NotifyTask.Status,
        defaultTitle: String,
        defaultMessage: String,
        failingStage: FlowStage? = nil,
        error: Error? = nil
    ) -> (title: String, message: String, unknown: [String])? {
        let titleTemplate = templates.title(for: status)
        let messageTemplate = templates.message(for: status)
        guard titleTemplate != nil || messageTemplate != nil else { return nil }

        let variables = notificationVariables(status: status, failingStage: failingStage, error: error)
        var unknown: [String] = []
        var title = escape(defaultTitle)
        if let titleTemplate {
            let rendered = FlowNotificationTemplate.render(titleTemplate, variables: variables, escape: escape)
            unknown += rendered.unknown
            if !rendered.text.isEmpty { title += " " + rendered.text }
        }
        var message = escape(defaultMessage)
        if let messageTemplate {
            let rendered = FlowNotificationTemplate.render(messageTemplate, variables: variables, escape: escape)
            unknown += rendered.unknown.filter { !unknown.contains($0) }
            message = rendered.text
        }
        return (title, message, unknown)
    }

    /// Slack text: values escaped for mrkdwn, sent unescaped.
    func slackNotificationText(
        status: NotifyTask.Status, defaultTitle: String, defaultMessage: String, failingStage: FlowStage? = nil, error: Error? = nil
    ) -> (title: String, message: String, unknown: [String])? {
        notificationText(
            templates: slackTemplates, escape: FlowNotificationTemplate.slackEscape, status: status,
            defaultTitle: defaultTitle, defaultMessage: defaultMessage, failingStage: failingStage, error: error
        )
    }

    /// KokoNo text: plain text.
    func kokonoNotificationText(
        status: NotifyTask.Status, defaultTitle: String, defaultMessage: String, failingStage: FlowStage? = nil, error: Error? = nil
    ) -> (title: String, message: String, unknown: [String])? {
        notificationText(
            templates: kokonoTemplates, escape: FlowNotificationTemplate.plainText, status: status,
            defaultTitle: defaultTitle, defaultMessage: defaultMessage, failingStage: failingStage, error: error
        )
    }
}
