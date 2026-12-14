import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Rainbow

/// A task that dispatches notifications to Slack (incoming webhook or bot token) and KokoNo.
struct NotifyTask: Task {
    enum Provider: String, Sendable, CaseIterable {
        case slack
        case kokono

        var displayName: String {
            switch self {
            case .slack: return "Slack"
            case .kokono: return "KokoNo"
            }
        }
    }

    enum Status: String, Sendable {
        case success
        case failure

        var emoji: String {
            switch self {
            case .success: return "🎉"
            case .failure: return "💥"
            }
        }

        var colorHex: String {
            switch self {
            case .success: return "#2EB67D" // Slack green
            case .failure: return "#E01E5A" // Slack red
            }
        }
    }

    struct Input: Sendable {
        let provider: Provider
        let status: Status
        let title: String
        let message: String
        let metadata: [String: String]
        let slackUrl: String?
        /// Slack bot token (`xoxb-…`). When set, Slack messages go through `chat.postMessage` instead of `slackUrl`.
        let slackToken: String?
        /// Channel ID or name for `chat.postMessage` (required with `slackToken`).
        let slackChannel: String?
        /// Parent message `ts` to reply in a thread (bot token only).
        let slackThreadTs: String?
        /// Footer shown on the Slack attachment.
        let footer: String
        /// Sends title/message to Slack unescaped so mrkdwn control syntax (mentions, links, dates) is parsed.
        /// When `false`, `&`, `<`, `>` are escaped and shown literally.
        let slackRawText: Bool
        /// Attachment color for Slack instead of the status color, e.g. `#ECB22E` for a warning.
        let slackColor: String?
        /// Asks Slack not to turn URLs and channel names in the text into links, and not to unfurl them.
        let slackNoLinks: Bool
        let kokonoUrl: String?
        let kokonoPublicKey: String?
        let urlSession: URLSession

        init(
            provider: Provider,
            status: Status,
            title: String,
            message: String,
            metadata: [String: String] = [:],
            slackUrl: String? = nil,
            slackToken: String? = nil,
            slackChannel: String? = nil,
            slackThreadTs: String? = nil,
            footer: String = "appitool flow",
            slackRawText: Bool = false,
            slackColor: String? = nil,
            slackNoLinks: Bool = false,
            kokonoUrl: String? = nil,
            kokonoPublicKey: String? = nil,
            urlSession: URLSession = HTTPDefaults.urlSession
        ) {
            self.provider = provider
            self.status = status
            self.title = title
            self.message = message
            self.metadata = metadata
            self.slackUrl = slackUrl
            self.slackToken = slackToken
            self.slackChannel = slackChannel
            self.slackThreadTs = slackThreadTs
            self.footer = footer
            self.slackRawText = slackRawText
            self.slackColor = slackColor
            self.slackNoLinks = slackNoLinks
            self.kokonoUrl = kokonoUrl
            self.kokonoPublicKey = kokonoPublicKey
            self.urlSession = urlSession
        }
    }

    enum NotifyError: LocalizedError, Sendable {
        case missingWebhookUrl(String)
        case invalidWebhookUrl(String)
        case invalidPublicKey(String)
        case missingSlackChannel
        case slackAPIError(String)
        case requestFailed(statusCode: Int, response: String)

        var errorDescription: String? {
            switch self {
            case .missingWebhookUrl(let provider):
                return "Missing URL for \(provider)."
            case .invalidWebhookUrl(let url):
                return "Invalid URL: \(url)"
            case .invalidPublicKey(let reason):
                return "Invalid KokoNo public key: \(reason)"
            case .missingSlackChannel:
                return "Missing Slack channel for bot token delivery."
            case .slackAPIError(let error):
                return "Slack API error: \(error)"
            case .requestFailed(let code, let response):
                return "Notification request failed with HTTP \(code): \(response)"
            }
        }
    }

    // MARK: - Task Runner

    func run(_ input: Input) async throws {
        switch input.provider {
        case .slack:
            if let token = input.slackToken, !token.isEmpty {
                try await postSlackMessage(input)
            } else {
                try await sendSlackNotification(input)
            }
        case .kokono:
            try await sendKokoNoNotification(input)
        }
    }

    /// Dispatches notification to all providers that have their webhook URL provided.
    /// `slackText` replaces the title and message for Slack only; it is sent as mrkdwn
    /// unescaped, so any user-provided values in it must already be escaped. `kokonoText`
    /// replaces them for KokoNo only.
    func notifyAllConfigured(
        status: Status,
        title: String,
        message: String,
        metadata: [String: String] = [:],
        slackUrl: String? = nil,
        slackText: (title: String, message: String)? = nil,
        kokonoUrl: String? = nil,
        kokonoText: (title: String, message: String)? = nil,
        kokonoPublicKey: String? = nil
    ) async {
        if let slackUrl, !slackUrl.isEmpty {
            do {
                try await run(.init(
                    provider: .slack,
                    status: status,
                    title: slackText?.title ?? title,
                    message: slackText?.message ?? message,
                    metadata: metadata,
                    slackUrl: slackUrl,
                    slackRawText: slackText != nil
                ))
                Log("🟢 Slack notification sent successfully.".dim)
            } catch {
                Log("🚧 Failed to send Slack notification: \(error.localizedDescription)".yellow)
            }
        }

        if let kokonoUrl, !kokonoUrl.isEmpty {
            do {
                try await run(.init(
                    provider: .kokono,
                    status: status,
                    title: kokonoText?.title ?? title,
                    message: kokonoText?.message ?? message,
                    metadata: metadata,
                    kokonoUrl: kokonoUrl,
                    kokonoPublicKey: kokonoPublicKey
                ))
                Log("🟢 KokoNo notification sent successfully.".dim)
            } catch {
                Log("🚧 Failed to send KokoNo notification: \(error.localizedDescription)".yellow)
            }
        }
    }

    // MARK: - Slack Provider

    private func sendSlackNotification(_ input: Input) async throws {
        guard let urlString = input.slackUrl, !urlString.isEmpty else {
            throw NotifyError.missingWebhookUrl("Slack")
        }

        guard let url = URL(string: urlString) else {
            throw NotifyError.invalidWebhookUrl(urlString)
        }

        let jsonData = try JSONSerialization.data(withJSONObject: slackPayload(input), options: [])

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonData

        let (data, response) = try await input.urlSession.data(for: request)
        if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
            let respStr = String(data: data, encoding: .utf8) ?? ""
            throw NotifyError.requestFailed(statusCode: httpResponse.statusCode, response: respStr)
        }
    }

    /// Posts a message with a bot token via Slack's `chat.postMessage` Web API.
    /// - Returns: The posted message's `ts`, usable as `slackThreadTs` for thread replies.
    @discardableResult
    func postSlackMessage(_ input: Input) async throws -> String {
        guard let token = input.slackToken, !token.isEmpty else {
            throw NotifyError.missingWebhookUrl("Slack bot token")
        }
        guard let channel = input.slackChannel, !channel.isEmpty else {
            throw NotifyError.missingSlackChannel
        }

        var payload = slackPayload(input)
        payload["channel"] = channel
        if let threadTs = input.slackThreadTs, !threadTs.isEmpty {
            payload["thread_ts"] = threadTs
        }

        var request = URLRequest(url: URL(string: "https://slack.com/api/chat.postMessage")!)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, response) = try await input.urlSession.data(for: request)
        if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
            let respStr = String(data: data, encoding: .utf8) ?? ""
            throw NotifyError.requestFailed(statusCode: httpResponse.statusCode, response: respStr)
        }

        // The Web API answers HTTP 200 with `"ok": false` and an `error` code on failure.
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NotifyError.slackAPIError("Invalid response: \(String(data: data, encoding: .utf8) ?? "")")
        }
        guard json["ok"] as? Bool == true else {
            throw NotifyError.slackAPIError((json["error"] as? String) ?? "unknown_error")
        }
        return (json["ts"] as? String) ?? ""
    }

    /// Builds the attachment payload shared by webhook and bot token delivery.
    private func slackPayload(_ input: Input) -> [String: Any] {
        // Format metadata fields
        let preferredOrder = ["Platform", "Distribution", "Version", "Build Number", "Bundle ID", "Package Name", "Failing Stage", "Elapsed Time", "Total Duration"]
        let sortedMetadata = input.metadata.sorted { first, second in
            let index1 = preferredOrder.firstIndex(of: first.key) ?? Int.max
            let index2 = preferredOrder.firstIndex(of: second.key) ?? Int.max
            if index1 != index2 {
                return index1 < index2
            }
            return first.key < second.key
        }

        let fields = sortedMetadata.map { key, value in
            [
                "title": key,
                "value": value,
                "short": true
            ] as [String: Any]
        }

        // Title and message go in the top-level `text`: Slack formats it as mrkdwn by default,
        // parses mentions (`<@U…>`, `<!here>`, `<!subteam^…>`), and uses it for mobile notifications.
        // The attachment only carries the status color, metadata fields, and footer.
        let title = input.slackRawText ? input.title : Self.slackEscaped(input.title)
        let message = input.slackRawText ? input.message : Self.slackEscaped(input.message)
        let text = message.isEmpty ? "*\(title)*" : "*\(title)*\n\(message)"

        var attachment: [String: Any] = [
            "fallback": "\(title)\n\(message)",
            "color": input.slackColor ?? input.status.colorHex,
            "footer": input.footer,
            "ts": Int(Date().timeIntervalSince1970)
        ]
        if !fields.isEmpty {
            attachment["fields"] = fields
        }

        var payload: [String: Any] = [
            "text": text,
            "attachments": [attachment]
        ]
        if input.slackNoLinks {
            payload["parse"] = "none"
            payload["unfurl_links"] = false
            payload["unfurl_media"] = false
        }
        return payload
    }

    /// Escapes Slack's control characters so arbitrary text (e.g. build errors) is shown literally.
    static func slackEscaped(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: - KokoNo Provider

    struct KokoNoEncryptedData: Sendable {
        let key: String // Base64 encoded raw X25519 public key (32 bytes)
        let iv: String // Base64 encoded 12-byte IV
        let ciphertext: String // Base64 encoded ciphertext
        let tag: String // Base64 encoded 16-byte authentication tag
    }

    /// Encrypts a message using ECIES Curve25519 (X25519) + HKDF-SHA256 + AES-256-GCM (matching KokoNo protocol).
    private func encryptKokoNo(message: String, recipientPublicKeyB64: String) throws -> KokoNoEncryptedData {
        guard let recipientKeyData = Data(base64Encoded: recipientPublicKeyB64) else {
            throw NotifyError.invalidPublicKey("Recipient public key is not valid Base64.")
        }

        let recipientPublicKey: Curve25519.KeyAgreement.PublicKey
        do {
            recipientPublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientKeyData)
        } catch {
            throw NotifyError.invalidPublicKey("Failed to parse X25519 public key: \(error.localizedDescription)")
        }

        // 1. Generate ephemeral key pair
        let ephemeralPrivateKey = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralPublicKeyRaw = ephemeralPrivateKey.publicKey.rawRepresentation

        // 2. Compute shared secret via Diffie-Hellman
        let sharedSecret: SharedSecret
        do {
            sharedSecret = try ephemeralPrivateKey.sharedSecretFromKeyAgreement(with: recipientPublicKey)
        } catch {
            throw NotifyError.invalidPublicKey("Key agreement failed: \(error.localizedDescription)")
        }

        // 3. Derive symmetric key using HKDF-SHA256
        guard let salt = "kokono-salt-v1".data(using: .utf8),
              let info = "kokono-info-v1".data(using: .utf8) else {
            throw NotifyError.invalidPublicKey("Failed to encode HKDF salt/info.")
        }

        let derivedKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: info,
            outputByteCount: 32
        )

        // 4. Generate random 12-byte IV / nonce
        let nonce = AES.GCM.Nonce()

        // 5. Encrypt message using AES-256-GCM
        guard let messageData = message.data(using: .utf8) else {
            throw NotifyError.invalidPublicKey("Failed to encode message as UTF-8.")
        }

        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.seal(messageData, using: derivedKey, nonce: nonce)
        } catch {
            throw NotifyError.invalidPublicKey("AES-GCM encryption failed: \(error.localizedDescription)")
        }

        return KokoNoEncryptedData(
            key: ephemeralPublicKeyRaw.base64EncodedString(),
            iv: Data(sealedBox.nonce).base64EncodedString(),
            ciphertext: sealedBox.ciphertext.base64EncodedString(),
            tag: sealedBox.tag.base64EncodedString()
        )
    }

    private func sendKokoNoNotification(_ input: Input) async throws {
        guard let urlString = input.kokonoUrl, !urlString.isEmpty else {
            throw NotifyError.missingWebhookUrl("KokoNo")
        }

        guard let components = URLComponents(string: urlString), let _ = components.url else {
            throw NotifyError.invalidWebhookUrl(urlString)
        }

        // Extract token from query parameter "?token=..." or URL
        guard let token = components.queryItems?.first(where: { $0.name == "token" })?.value, !token.isEmpty else {
            throw NotifyError.missingWebhookUrl("KokoNo token in URL (expected ?token=<token>)")
        }

        // Endpoint URL without query parameters (defaults to https://kokono.me/notify)
        var endpointComponents = components
        endpointComponents.query = nil
        guard let endpointUrl = endpointComponents.url else {
            throw NotifyError.invalidWebhookUrl(urlString)
        }

        let publicKey = input.kokonoPublicKey

        let maxKokonoMessageLength = 250
        var fullMessage: String

        if !input.metadata.isEmpty {
            let preferredOrder = ["Platform", "Distribution", "Version", "Build Number", "Bundle ID", "Package Name", "Failing Stage", "Elapsed Time", "Total Duration"]
            let sortedMetadata = input.metadata.sorted { first, second in
                let index1 = preferredOrder.firstIndex(of: first.key) ?? Int.max
                let index2 = preferredOrder.firstIndex(of: second.key) ?? Int.max
                if index1 != index2 {
                    return index1 < index2
                }
                return first.key < second.key
            }
            let metadataLines = sortedMetadata.map { "\($0.key): \($0.value)" }.joined(separator: "\n")

            if input.message.isEmpty {
                fullMessage = metadataLines
            } else {
                let separator = "\n\n"
                let metadataOverhead = separator.count + metadataLines.count
                if metadataOverhead < maxKokonoMessageLength {
                    let availableForMessage = maxKokonoMessageLength - metadataOverhead
                    var trimmedMessage = input.message
                    if trimmedMessage.count > availableForMessage {
                        let cutoff = max(0, availableForMessage - 3)
                        trimmedMessage = String(trimmedMessage.prefix(cutoff)) + "..."
                    }
                    fullMessage = trimmedMessage + separator + metadataLines
                } else {
                    fullMessage = input.message + separator + metadataLines
                }
            }
        } else {
            fullMessage = input.message
        }

        if fullMessage.count > maxKokonoMessageLength {
            fullMessage = String(fullMessage.prefix(maxKokonoMessageLength - 3)) + "..."
        }

        let payload: [String: Any]
        if let publicKey, !publicKey.isEmpty {
            // E2E Encrypted Payload
            let encryptedTitle = try encryptKokoNo(message: input.title, recipientPublicKeyB64: publicKey)
            let encryptedMessage = try encryptKokoNo(message: fullMessage, recipientPublicKeyB64: publicKey)

            payload = [
                "token": token,
                "encrypted": 1,
                "title": [
                    "key": encryptedTitle.key,
                    "iv": encryptedTitle.iv,
                    "ciphertext": encryptedTitle.ciphertext,
                    "tag": encryptedTitle.tag
                ],
                "message": [
                    "key": encryptedMessage.key,
                    "iv": encryptedMessage.iv,
                    "ciphertext": encryptedMessage.ciphertext,
                    "tag": encryptedMessage.tag
                ]
            ]
        } else {
            // Plaintext Payload
            payload = [
                "token": token,
                "title": input.title,
                "message": fullMessage
            ]
        }

        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])

        var request = URLRequest(url: endpointUrl)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("appitool/\(appitool.configuration.version)", forHTTPHeaderField: "User-Agent")
        request.httpBody = jsonData

        let (data, response) = try await input.urlSession.data(for: request)
        if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
            let respStr = String(data: data, encoding: .utf8) ?? ""
            throw NotifyError.requestFailed(statusCode: httpResponse.statusCode, response: respStr)
        }

        // Verify JSON response success flag if present
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let success = json["success"] as? Bool, !success {
            let message = (json["message"] as? String) ?? "Unknown KokoNo error"
            throw NotifyError.requestFailed(statusCode: 200, response: message)
        }
    }
}
