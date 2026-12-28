import ArgumentParser
import Foundation
import Testing
@testable import appitool

@Suite("Flow Notification Template Tests")
struct FlowNotificationTemplateTests {
    private struct StageError: LocalizedError {
        var errorDescription: String? { "Archive failed: <Pods> & more" }
    }

    private func context(_ templates: NotificationTemplates = NotificationTemplates(), kokono: NotificationTemplates = NotificationTemplates()) -> FlowContext {
        var context = FlowContext(
            platform: .ios,
            distribution: .appstore,
            projectDirectory: URL(fileURLWithPath: "/tmp/MyApp"),
            bundleId: "com.example.app",
            scheme: "MyApp",
            configuration: "Release",
            matchGitUrl: "https://secret-token@github.com/org/certs.git",
            matchGitToken: "ghp_secret_token",
            matchPassword: "match-secret",
            matchKeychainPassword: "keychain-secret",
            teamId: "ABCDE12345",
            appleKeyId: "KEYID12345",
            appleIssuerId: "issuer-uuid-secret",
            appleKey: "-----BEGIN PRIVATE KEY-----secret",
            googleKey: "{\"private_key\":\"google-secret\"}",
            slackUrl: "https://hooks.slack.com/services/secret",
            kokonoUrl: "https://kokono.me/notify?token=kokono-secret",
            kokonoPublicKey: "kokono-public-secret",
            slackTemplates: templates,
            kokonoTemplates: kokono
        )
        context.version = "1.2.0"
        context.buildNumber = "42"
        context.metadata["git_tag"] = "🍏_1.2.0_42"
        context.metadata["firebase_download_uri"] = "https://firebase.example/signed-download-secret"
        return context
    }

    // MARK: - Rendering

    @Test("render replaces known variables, escapes values, and keeps unknown ones")
    func render() {
        let rendered = FlowNotificationTemplate.render(
            "<!here> {{ version }} ({{build_number}}) {{scheme}} {{error}} {{verison}} {{verison}}",
            variables: ["version": "1.2", "build_number": "7", "error": "a < b & c"]
        )
        #expect(rendered.text == "<!here> 1.2 (7)  a &lt; b &amp; c {{verison}} {{verison}}")
        #expect(rendered.unknown == ["verison"])
    }

    @Test("render keeps unclosed braces and text without placeholders as written")
    func renderLiteral() {
        #expect(FlowNotificationTemplate.render("plain text", variables: [:]).text == "plain text")
        let unclosed = FlowNotificationTemplate.render("v{{version} {{", variables: ["version": "1"])
        #expect(unclosed.text == "v{{version} {{")
        #expect(unclosed.unknown.isEmpty)
    }

    // MARK: - Variables

    @Test("variables never contain credentials, tokens, webhook URLs, or signed download links")
    func noSecrets() {
        let variables = context().notificationVariables(status: .failure, failingStage: .build, error: StageError())
        let secrets = [
            "secret-token", "ghp_secret_token", "match-secret", "keychain-secret", "KEYID12345", "issuer-uuid-secret",
            "BEGIN PRIVATE KEY", "google-secret", "hooks.slack.com", "kokono-secret", "kokono-public-secret", "signed-download-secret",
        ]
        for secret in secrets {
            let leaked = variables.filter { $0.value.contains(secret) }.map(\.key)
            #expect(leaked.isEmpty, "\(secret) leaked through \(leaked)")
        }
    }

    @Test("every flow variable is defined, and every defined variable is documented")
    func variablesAreDocumented() {
        let variables = context().notificationVariables(status: .success)
        let flowNames: Set<String> = Set(FlowNotificationTemplate.flowVariables.map(\.name))
        #expect(flowNames.isSubset(of: Set(variables.keys)))
        let undocumented = Set(variables.keys).subtracting(FlowNotificationTemplate.knownNames)
        #expect(undocumented.isEmpty)
    }

    @Test("variables hold the flow state")
    func variableValues() {
        let variables = context().notificationVariables(status: .failure, failingStage: .build, error: StageError())
        #expect(variables["status"] == "failure")
        #expect(variables["platform"] == "ios")
        #expect(variables["distribution"] == "appstore")
        #expect(variables["version"] == "1.2.0")
        #expect(variables["build_number"] == "42")
        #expect(variables["bundle_id"] == "com.example.app")
        #expect(variables["team_id"] == "ABCDE12345")
        #expect(variables["git_tag"] == "🍏_1.2.0_42")
        #expect(variables["release_tag"] == "🍏_1.2.0_42")
        #expect(variables["error"] == "Archive failed: <Pods> & more")
        #expect(variables["failing_stage"] == "\(FlowStage.build.emoji) \(FlowStage.build.displayName)")
        #expect(variables["flavor"] == "")
    }

    @Test("stage variables list exactly the metadata keys the presets record")
    func stageVariablesMatchSources() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/appitool")
        let pattern = try NSRegularExpression(pattern: #"metadata\["([a-z_]+)"\] = "#)
        var written = Set<String>()
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                written.insert((text as NSString).substring(with: match.range(at: 1)))
            }
        }
        let documented: Set<String> = Set(FlowNotificationTemplate.stageVariables.map(\.name))
        #expect(documented.union(FlowNotificationTemplate.hiddenMetadataKeys) == written)
    }

    // MARK: - Slack text

    @Test("no templates keeps the default Slack text")
    func noTemplates() {
        #expect(context().slackNotificationText(status: .success, defaultTitle: "🟢 AppiFlow", defaultMessage: "Done") == nil)
    }

    @Test("the title template is appended to the default title and the message template replaces the message")
    func successText() throws {
        let templates = NotificationTemplates(successTitle: "{{version}} ({{build_number}})", successMessage: "<!here> Tag {{git_tag}} {{nope}}")
        let text = try #require(context(templates).slackNotificationText(status: .success, defaultTitle: "🟢 AppiFlow 🍎 🚀", defaultMessage: "Done"))
        #expect(text.title == "🟢 AppiFlow 🍎 🚀 1.2.0 (42)")
        #expect(text.message == "<!here> Tag 🍏_1.2.0_42 {{nope}}")
        #expect(text.unknown == ["nope"])
    }

    @Test("failure templates get the error; a title-only template escapes the default message")
    func failureText() throws {
        let messageOnly = NotificationTemplates(failureMessage: "{{failing_stage}}: {{error}}")
        let text = try #require(context(messageOnly).slackNotificationText(
            status: .failure, defaultTitle: "💥 AppiFlow", defaultMessage: "x", failingStage: .build, error: StageError()
        ))
        #expect(text.title == "💥 AppiFlow")
        #expect(text.message == "\(FlowStage.build.emoji) \(FlowStage.build.displayName): Archive failed: &lt;Pods&gt; &amp; more")

        let titleOnly = NotificationTemplates(failureTitle: "{{version}}")
        let titled = try #require(context(titleOnly).slackNotificationText(
            status: .failure, defaultTitle: "💥 AppiFlow", defaultMessage: "a <b>", error: StageError()
        ))
        #expect(titled.title == "💥 AppiFlow 1.2.0")
        #expect(titled.message == "a &lt;b&gt;")
        // Success templates don't apply to failures.
        #expect(context(NotificationTemplates(successMessage: "ok")).slackNotificationText(status: .failure, defaultTitle: "t", defaultMessage: "m") == nil)
    }

    @Test("KokoNo templates render plain text and only use the KokoNo templates")
    func kokonoText() throws {
        let kokono = NotificationTemplates(failureTitle: "{{version}}", failureMessage: "{{failing_stage}}: {{error}}")
        let ctx = context(NotificationTemplates(failureMessage: "slack {{error}}"), kokono: kokono)
        let text = try #require(ctx.kokonoNotificationText(
            status: .failure, defaultTitle: "💥 AppiFlow", defaultMessage: "x", failingStage: .build, error: StageError()
        ))
        #expect(text.title == "💥 AppiFlow 1.2.0")
        #expect(text.message == "\(FlowStage.build.emoji) \(FlowStage.build.displayName): Archive failed: <Pods> & more")
        #expect(context(NotificationTemplates(successMessage: "s")).kokonoNotificationText(status: .success, defaultTitle: "t", defaultMessage: "m") == nil)
    }

    @Test("notifyAllConfigured sends each provider its own text")
    func providerTexts() async throws {
        let router = StubRouter()
            .on("POST", "hooks.slack.test", .ok())
            .on("POST", "kokono.test", .ok("{}"))
        try await DefaultNetworkStub.with(router) { _ in
            await NotifyTask().notifyAllConfigured(
                status: .success, title: "Default", message: "Body",
                slackUrl: "https://hooks.slack.test/x",
                kokonoUrl: "https://kokono.test/notify?token=t",
                kokonoText: (title: "🟢 AppiFlow 1.2", message: "a < b"),
                kokonoFormat: .json
            )
        }
        let slack = try #require(router.log.requests.first { $0.url.host == "hooks.slack.test" }?.json())
        #expect(slack["text"] as? String == "*Default*\nBody")
        let kokono = try #require(router.log.requests.first { $0.url.host == "kokono.test" }?.json())
        #expect(kokono["title"] as? String == "🟢 AppiFlow 1.2")
        #expect(kokono["message"] as? String == "a < b")
    }

    @Test("notifyAllConfigured sends the Slack text unescaped to Slack only")
    func slackOnlyOverride() async throws {
        let router = StubRouter()
            .on("POST", "hooks.slack.test", .ok())
            .on("POST", "kokono.test", .ok("{}"))
        try await DefaultNetworkStub.with(router) { _ in
            await NotifyTask().notifyAllConfigured(
                status: .success, title: "Default", message: "Body",
                slackUrl: "https://hooks.slack.test/x",
                slackText: (title: "🟢 AppiFlow 1.2", message: "<!here> done"),
                kokonoUrl: "https://kokono.test/notify?token=t",
                kokonoFormat: .json
            )
        }
        let slack = try #require(router.log.requests.first { $0.url.host == "hooks.slack.test" }?.json())
        #expect(slack["text"] as? String == "*🟢 AppiFlow 1.2*\n<!here> done")
        let kokono = try #require(router.log.requests.first { $0.url.host == "kokono.test" }?.json())
        #expect(kokono["title"] as? String == "Default")
    }

    // MARK: - Options

    @Test("Slack template options parse on flow and win over the environment")
    func options() throws {
        let command = try #require(try appitool.parseAsRoot([
            "flow", "ios", "-d", "appstore",
            "--slack-success-title", "{{version}}", "--slack-success-message", "ok {{git_tag}}",
            "--slack-failure-title", "{{build_number}}", "--slack-failure-message", "{{error}}",
        ]) as? FlowIOSCommand)
        let templates = command.notificationOptions.resolveSlackTemplates(env: { _ in nil })
        #expect(templates == NotificationTemplates(
            successTitle: "{{version}}", successMessage: "ok {{git_tag}}", failureTitle: "{{build_number}}", failureMessage: "{{error}}"
        ))
        let android = try #require(try appitool.parseAsRoot([
            "flow", "android", "-d", "adhoc", "--slack-failure-message", "x",
            "--kokono-success-title", "{{version}}", "--kokono-success-message", "ok", "--kokono-failure-title", "t", "--kokono-failure-message", "{{error}}",
        ]) as? FlowAndroidCommand)
        #expect(android.notificationOptions.slackFailureMessage == "x")
        #expect(android.notificationOptions.resolveKokonoTemplates(env: { _ in nil }) == NotificationTemplates(
            successTitle: "{{version}}", successMessage: "ok", failureTitle: "t", failureMessage: "{{error}}"
        ))
        // Without options the environment is used; empty values count as unset.
        let fromEnv = try #require(try appitool.parseAsRoot(["flow", "ios", "-d", "appstore"]) as? FlowIOSCommand)
        let environment = ["KOKONO_SUCCESS_MESSAGE": "env ok", "KOKONO_FAILURE_TITLE": "", "SLACK_SUCCESS_TITLE": "slack"]
        #expect(fromEnv.notificationOptions.resolveKokonoTemplates(env: { environment[$0] }) == NotificationTemplates(successMessage: "env ok"))
        #expect(fromEnv.notificationOptions.resolveSlackTemplates(env: { environment[$0] }) == NotificationTemplates(successTitle: "slack"))
    }
}
