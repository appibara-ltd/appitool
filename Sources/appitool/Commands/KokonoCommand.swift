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
          appitool kokono -m "Done" --format json
          appitool kokono -m "Build failed" --status failure --image ./screenshot.png
          appitool kokono -m "Production is down" --status failure --critical
          appitool kokono -m "**Nightly** build: [log](https://ci.example.com/7)" --markdown
          appitool kokono -m "Build 128 is running" --tag b128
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

    @Option(name: .long, help: "Token of a KokoNo connection, instead of its URL (defaults to KOKONO_TOKEN in .env, which takes precedence over KOKONO_URL).")
    var token: String?

    @Option(name: .long, help: "KokoNo public key for end-to-end (E2E) encryption: the connection's own key, or the keys of its devices separated by commas (defaults to KOKONO_E2E_PUBLIC_KEY in .env).")
    var e2e: String?

    @Option(name: .long, help: "Request format (defaults to KOKONO_FORMAT in .env, then protobuf).")
    var format: NotifyTask.KokonoFormat?

    @Option(name: .long, help: "One photo: a JPEG, PNG, WebP or GIF file, or an https link to one. Files, and links with E2E encryption, are converted to a small WebP; other links may have up to 3 MB. The owner of the connection needs KokoNo Pro.")
    var image: String?

    @Flag(name: .long, help: "Critical alert: makes a sound even on a silent device, if its owner allows that in the KokoNo app. The owner of the connection needs KokoNo Pro.")
    var critical = false

    @Flag(name: .long, help: "The title and message are Markdown, which the KokoNo app shows formatted. Notifications show the text without the marks.")
    var markdown = false

    @Option(name: .long, help: "A website that opens when the notification is tapped, starting with https:// or http://. Up to 500 characters.")
    var link: String?

    @Option(name: .long, help: "Joins it with the earlier notifications of the same tag, for example b128 for build 128. The KokoNo app shows the latest one, and the others as its history. Up to 13 characters, never encrypted.")
    var tag: String?

    func execute() async throws {
        let connection = try KokonoConnection.resolve(url: url, token: token, publicKey: e2e, format: format)
        guard let resolvedUrl = connection.url else {
            throw CommandError("Missing KokoNo connection. Provide --token or --url, or configure KOKONO_TOKEN or KOKONO_URL in .env.")
        }

        let photo: KokonoPhoto?
        do {
            photo = try image.map { try KokonoPhoto(pathOrLink: $0) }
        } catch {
            throw CommandError(error.localizedDescription)
        }

        let (title, message) = try await renderedText()
        let task = NotifyTask()

        do {
            try await task.run(.init(
                provider: .kokono,
                status: status,
                title: title,
                message: message,
                kokonoUrl: resolvedUrl,
                kokonoPublicKey: connection.publicKey,
                kokonoFormat: connection.format,
                kokonoPhoto: photo,
                kokonoCritical: critical,
                kokonoMarkdown: markdown,
                kokonoLink: link,
                kokonoTag: tag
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
