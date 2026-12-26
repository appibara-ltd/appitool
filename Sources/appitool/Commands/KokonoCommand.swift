import ArgumentParser
import Foundation
import Rainbow

struct KokonoCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "kokono",
        abstract: "Sends a push notification via KokoNo (with optional E2E encryption).",
        discussion: """
        --title and -m may use {{variables}}: status, git_branch, git_commit, git_commit_message, git_tag,
        with -p also platform, version, build_number, bundle_id, scheme, configuration, flavor, plus any
        --var key=value. Without -m, KOKONO_SUCCESS_MESSAGE or KOKONO_FAILURE_MESSAGE (by --status) is used.

        Examples:
          appitool kokono -m "{{version}} ({{build_number}}) is out" -p android
          appitool kokono -m "Deployed {{git_tag}} to {{env}}" --var env=staging
          appitool kokono -m "Done" --format protobuf --url "https://notify.kokono.me?token=<token>"
        """
    )

    @Option(name: .long, help: "Notification title (default: appitool). Without it, KOKONO_SUCCESS_TITLE or KOKONO_FAILURE_TITLE is appended to the default.")
    var title: String?

    @Option(name: .shortAndLong, help: "Notification message with {{variables}}. Defaults to KOKONO_SUCCESS_MESSAGE or KOKONO_FAILURE_MESSAGE by --status.")
    var message: String?

    @Option(name: .long, help: "Picks the KOKONO_SUCCESS_* or KOKONO_FAILURE_* template and sets {{status}}: success or failure.")
    var status: NotifyTask.Status = .success

    @OptionGroup var templateOptions: MessageTemplateOptions

    @Option(name: .long, help: "KokoNo notification URL (defaults to KOKONO_URL in .env).")
    var url: String?

    @Option(name: .long, help: "Optional KokoNo public key for end-to-end (E2E) encryption (defaults to KOKONO_E2E_PUBLIC_KEY in .env).")
    var e2e: String?

    @Option(name: .long, help: "Request format (defaults to KOKONO_FORMAT in .env, then json). Only https://notify.kokono.me accepts protobuf.")
    var format: NotifyTask.KokonoFormat?

    func execute() async throws {
        let resolvedUrl = url ?? EnvLoader.value(for: "KOKONO_URL")
        guard let resolvedUrl, !resolvedUrl.isEmpty else {
            throw CommandError("Missing KokoNo URL. Provide --url or configure KOKONO_URL in .env.")
        }

        // Per-URL Keypair Isolation:
        // If URL is explicitly provided via option, public key must also be explicitly provided via option.
        // If not provided, it must NOT fall back to .env's key and should remain unencrypted.
        let resolvedPublicKey: String?
        if url != nil {
            resolvedPublicKey = e2e
        } else {
            resolvedPublicKey = e2e ?? EnvLoader.value(for: "KOKONO_E2E_PUBLIC_KEY")
        }

        let resolvedFormat = try NotifyTask.KokonoFormat.resolve(option: format, hasExplicitUrl: url != nil)

        let (title, message) = try await renderedText()
        let task = NotifyTask()

        do {
            try await task.run(.init(
                provider: .kokono,
                status: status,
                title: title,
                message: message,
                kokonoUrl: resolvedUrl,
                kokonoPublicKey: resolvedPublicKey,
                kokonoFormat: resolvedFormat
            ))
            Log("🟢 KokoNo notification sent successfully.".bold)
        } catch {
            throw CommandError("Failed to send KokoNo notification: \(error.localizedDescription)")
        }
    }

    /// The title and message to send, with `{{variables}}` replaced (see `MessageTemplateOptions`).
    func renderedText(env: (String) -> String? = { EnvLoader.value(for: $0) }) async throws -> (title: String, message: String) {
        try await templateOptions.render(
            title: title, message: message, status: status, envPrefix: "KOKONO",
            escape: FlowNotificationTemplate.plainText, env: env
        )
    }
}
