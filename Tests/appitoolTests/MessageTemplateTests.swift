import ArgumentParser
import Foundation
import Testing
@testable import appitool

/// `appitool slack` templating: `{{variables}}` from --var, git, and the local project (-p),
/// plus the SLACK_* template fallback when -m is omitted.
@Suite("Slack and KokoNo Command Template Tests", .serialized)
struct SlackTemplateTests {
    private func command(_ args: [String]) throws -> SlackCommand {
        try CmdStub.parse(["slack"] + args)
    }

    private func env(_ values: [String: String]) -> (String) -> String? {
        { values[$0] }
    }

    private func makeAndroidProject() throws -> URL {
        let root = try TestFiles.makeTempDir()
        let app = root.appendingPathComponent("android/app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try """
        android {
            namespace "com.example.slack"
            defaultConfig {
                applicationId "com.example.slack"
                versionName "3.1.0"
                versionCode 77
            }
        }
        """.write(to: app.appendingPathComponent("build.gradle"), atomically: true, encoding: .utf8)
        return root
    }

    @Test("--var values fill the title and message; values are escaped, the template's mrkdwn is kept")
    func customVariables() async throws {
        let cmd = try command(["--title", "Deploy {{env}}", "-m", "<!here> {{env}}: {{note}} ({{status}})", "--var", "env=staging", "--var", "note=a<b&c=d"])
        let text = try await cmd.renderedText(env: env([:]))
        #expect(text.title == "Deploy staging")
        #expect(text.message == "<!here> staging: a&lt;b&amp;c=d (success)")
    }

    @Test("--var overrides built-ins; flow-only names render empty; unknown names stay as written")
    func knownAndUnknown() async throws {
        let cmd = try command(["-m", "{{status}} {{duration}}{{nope}}", "--status", "failure", "--var", "status=custom"])
        let text = try await cmd.renderedText(env: env([:]))
        #expect(text.message == "custom {{nope}}")
        #expect(text.title == "appitool")
    }

    @Test("--var rejects a missing = and invalid keys")
    func invalidVariables() async throws {
        for bad in ["noequals", "=value", "bad-key=x", "with space=x"] {
            let cmd = try command(["-m", "x", "--var", bad])
            await #expect(throws: ValidationError.self) { _ = try await cmd.renderedText(env: env([:])) }
        }
    }

    @Test("Without -m the SLACK_* template for --status is used, and its title is appended to appitool")
    func envFallback() async throws {
        let templates = env([
            "SLACK_SUCCESS_TITLE": "{{env}}", "SLACK_SUCCESS_MESSAGE": "ok {{env}}",
            "SLACK_FAILURE_TITLE": "broken", "SLACK_FAILURE_MESSAGE": "failed {{env}}",
        ])
        let success = try await command(["--var", "env=prod"]).renderedText(env: templates)
        #expect(success.title == "appitool prod")
        #expect(success.message == "ok prod")
        let failure = try await command(["--status", "failure", "--var", "env=prod"]).renderedText(env: templates)
        #expect(failure.title == "appitool broken")
        #expect(failure.message == "failed prod")
        // Explicit --title and -m win over the templates.
        let explicit = try await command(["--title", "T", "-m", "M"]).renderedText(env: templates)
        #expect(explicit.title == "T")
        #expect(explicit.message == "M")
    }

    @Test("Without -m and without a template the command fails before sending")
    func missingMessage() async throws {
        await #expect(throws: CommandError.self) { _ = try await command([]).renderedText(env: env([:])) }
        let onlyFailure = env(["SLACK_FAILURE_MESSAGE": "x"])
        await #expect(throws: CommandError.self) { _ = try await command([]).renderedText(env: onlyFailure) }
    }

    @Test("-p android reads version, build number and application ID from the project")
    func androidProject() async throws {
        let root = try makeAndroidProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let cmd = try command(["-m", "{{platform}} {{bundle_id}} {{version}} ({{build_number}})", "-p", "android", "--project-dir", root.path])
        let text = try await cmd.renderedText(env: env([:]))
        #expect(text.message == "android com.example.slack 3.1.0 (77)")
    }

    @Test("-p fails when the project for that platform is missing")
    func missingProject() async throws {
        let root = try TestFiles.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        for platform in ["ios", "android"] {
            let cmd = try command(["-m", "{{version}}", "-p", platform, "--project-dir", root.path])
            await #expect(throws: ValidationError.self) { _ = try await cmd.renderedText(env: env([:])) }
        }
    }

    @Test("git variables come from the repository; outside one they are empty")
    func gitVariables() async throws {
        let root = try TestFiles.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = await MessageTemplateOptions.gitVariables(in: root.path)
        #expect(outside["git_commit"] == "")

        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"], ["config", "commit.gpgsign", "false"], ["config", "tag.gpgsign", "false"]] {
            _ = try await ProcessRunner.git(args, in: root.path)
        }
        try "x".write(to: root.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        _ = try await ProcessRunner.git(["add", "."], in: root.path)
        _ = try await ProcessRunner.git(["commit", "-q", "-m", "Add f"], in: root.path)
        _ = try await ProcessRunner.git(["tag", "v1.0.0"], in: root.path)

        let cmd = try command(["-m", "{{git_branch}} {{git_tag}} {{git_commit_message}}", "--project-dir", root.path])
        let text = try await cmd.renderedText(env: env([:]))
        #expect(text.message == "main v1.0.0 Add f")
        let inside = await MessageTemplateOptions.gitVariables(in: root.path)
        #expect(inside["git_commit"]?.count ?? 0 >= 7)
    }

    @Test("referencedNames finds every placeholder")
    func referencedNames() {
        #expect(MessageTemplateOptions.referencedNames(in: "{{a}} {{ b }} {{c") == ["a", "b"])
    }

    @Test("The rendered text is what gets sent")
    func sends() async throws {
        let router = StubRouter().on("POST", "hooks.slack.test", .ok())
        let cmd = try command(["--title", "Release {{env}}", "-m", "<!here> {{env}}", "--var", "env=prod", "--url", "https://hooks.slack.test/x"])
        try await DefaultNetworkStub.with(router) { _ in try await cmd.execute() }
        let body = try #require(router.log.requests.first?.json())
        #expect(body["text"] as? String == "*Release prod*\n<!here> prod")
    }

    // MARK: - kokono

    private func kokono(_ args: [String]) throws -> KokonoCommand {
        try CmdStub.parse(["kokono"] + args)
    }

    @Test("kokono renders --title and -m as plain text with the same variables")
    func kokonoPlainText() async throws {
        let cmd = try kokono(["--title", "Deploy {{env}}", "-m", "{{env}}: {{note}} ({{status}})", "--status", "failure", "--var", "env=prod", "--var", "note=a<b&c"])
        let text = try await cmd.renderedText(env: env([:]))
        #expect(text.title == "Deploy prod")
        #expect(text.message == "prod: a<b&c (failure)")
    }

    @Test("kokono falls back to KOKONO_* templates by --status and fails without a message")
    func kokonoEnvFallback() async throws {
        let templates = env(["KOKONO_SUCCESS_TITLE": "{{env}}", "KOKONO_SUCCESS_MESSAGE": "ok {{env}}", "SLACK_FAILURE_MESSAGE": "slack only"])
        let success = try await kokono(["--var", "env=prod"]).renderedText(env: templates)
        #expect(success.title == "appitool prod")
        #expect(success.message == "ok prod")
        await #expect(throws: CommandError.self) { _ = try await kokono(["--status", "failure"]).renderedText(env: templates) }
    }

    @Test("kokono sends the rendered text")
    func kokonoSends() async throws {
        let router = StubRouter().on("POST", "kokono.test", .ok("{}"))
        let cmd = try kokono(["--title", "T {{env}}", "-m", "M {{env}}", "--var", "env=qa", "--url", "https://kokono.test/notify?token=t", "--format", "json"])
        try await DefaultNetworkStub.with(router) { _ in try await cmd.execute() }
        let body = try #require(router.log.requests.first?.json())
        #expect(body["title"] as? String == "T qa")
        #expect(body["message"] as? String == "M qa")
    }
}
