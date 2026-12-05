import ArgumentParser
import Foundation
import Rainbow

extension NotifyTask.Status: ExpressibleByArgument {}

struct SlackCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "slack",
        abstract: "Sends a message to Slack via an incoming webhook or a bot token (chat.postMessage).",
        discussion: """
        --title and -m may use {{variables}}: status, git_branch, git_commit, git_commit_message, git_tag,
        with -p also platform, version, build_number, bundle_id, scheme, configuration, flavor, plus any
        --var key=value. Without -m, SLACK_SUCCESS_MESSAGE or SLACK_FAILURE_MESSAGE (by --status) is used.

        Examples:
          appitool slack -m "<!here> {{version}} ({{build_number}}) is out" -p ios
          appitool slack -m "Deployed {{git_tag}} to {{env}}" --var env=staging
        """
    )

    @Option(name: .long, help: "Message title (default: appitool). Without it, SLACK_SUCCESS_TITLE or SLACK_FAILURE_TITLE is appended to the default.")
    var title: String?

    @Option(name: .shortAndLong, help: "Message text with {{variables}} (Slack mrkdwn; mentions such as <@U123>, <!here>, <!subteam^ID> are sent as-is). Defaults to SLACK_SUCCESS_MESSAGE or SLACK_FAILURE_MESSAGE by --status.")
    var message: String?

    @Option(name: .long, help: "Message color: success (green) or failure (red).")
    var status: NotifyTask.Status = .success

    @OptionGroup var templateOptions: MessageTemplateOptions

    @Option(name: .long, help: "Slack incoming webhook URL (defaults to SLACK_URL in .env).")
    var url: String?

    @Option(name: .long, help: "Slack bot token, xoxb-… (defaults to SLACK_BOT_TOKEN in .env). Takes precedence over SLACK_URL.")
    var token: String?

    @Option(name: .long, help: "Channel ID or name for bot token delivery (defaults to SLACK_CHANNEL in .env).")
    var channel: String?

    @Option(name: .long, help: "Parent message ts to reply in a thread (bot token only).")
    var threadTs: String?

    enum Destination: Equatable {
        case webhook(url: String)
        case bot(token: String, channel: String)
    }

    func execute() async throws {
        let destination = try resolveDestination()
        let (title, message) = try await renderedText()
        let task = NotifyTask()

        do {
            switch destination {
            case .webhook(let url):
                try await task.run(.init(
                    provider: .slack,
                    status: status,
                    title: title,
                    message: message,
                    slackUrl: url,
                    footer: "appitool",
                    slackRawText: true
                ))
                Log("🟢 Slack message sent via webhook.".bold)
            case .bot(let token, let channel):
                let ts = try await task.postSlackMessage(.init(
                    provider: .slack,
                    status: status,
                    title: title,
                    message: message,
                    slackToken: token,
                    slackChannel: channel,
                    slackThreadTs: nonEmpty(threadTs),
                    footer: "appitool",
                    slackRawText: true
                ))
                Log("🟢 Slack message sent to \(channel) (ts: \(ts)).".bold)
            }
        } catch {
            throw CommandError("Failed to send Slack message: \(error.localizedDescription)")
        }
    }

    /// The title and message to send, with `{{variables}}` replaced (see `MessageTemplateOptions`).
    func renderedText(env: (String) -> String? = { EnvLoader.value(for: $0) }) async throws -> (title: String, message: String) {
        try await templateOptions.render(
            title: title, message: message, status: status, envPrefix: "SLACK",
            escape: FlowNotificationTemplate.slackEscape, env: env
        )
    }

    /// Explicit options win over `.env`; an explicit `--url` never falls back to `SLACK_BOT_TOKEN`.
    func resolveDestination() throws -> Destination {
        let explicitUrl = nonEmpty(url)
        let explicitToken = nonEmpty(token)

        if explicitUrl != nil, explicitToken != nil {
            throw CommandError("Use either --url (webhook) or --token (bot token), not both.")
        }

        let resolvedToken = explicitToken ?? (explicitUrl == nil ? EnvLoader.value(for: "SLACK_BOT_TOKEN") : nil)
        if let resolvedToken {
            guard let resolvedChannel = nonEmpty(channel) ?? EnvLoader.value(for: "SLACK_CHANNEL") else {
                throw CommandError("Missing Slack channel. Provide --channel or configure SLACK_CHANNEL in .env.")
            }
            return .bot(token: resolvedToken, channel: resolvedChannel)
        }

        guard nonEmpty(channel) == nil, nonEmpty(threadTs) == nil else {
            throw CommandError("--channel and --thread-ts require a bot token (--token or SLACK_BOT_TOKEN); webhooks post to their configured channel.")
        }
        guard let resolvedUrl = explicitUrl ?? EnvLoader.value(for: "SLACK_URL") else {
            throw CommandError("Missing Slack destination. Provide --url or --token, or configure SLACK_URL or SLACK_BOT_TOKEN in .env.")
        }
        return .webhook(url: resolvedUrl)
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
