import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Rainbow
import SwiftProtobuf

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

    /// How a notification is sent to KokoNo.
    enum KokonoFormat: String, CaseIterable, Sendable {
        case json
        case protobuf

        static let standard = Self.protobuf

        var contentType: String {
            switch self {
            case .json: return "application/json"
            case .protobuf: return "application/x-protobuf"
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
        let kokonoFormat: KokonoFormat
        /// Sent as a form, whatever `kokonoFormat` is.
        let kokonoPhoto: KokonoPhoto?
        /// Asks devices to make a sound even when they are silent.
        let kokonoCritical: Bool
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
            kokonoFormat: KokonoFormat = .standard,
            kokonoPhoto: KokonoPhoto? = nil,
            kokonoCritical: Bool = false,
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
            self.kokonoFormat = kokonoFormat
            self.kokonoPhoto = kokonoPhoto
            self.kokonoCritical = kokonoCritical
            self.urlSession = urlSession
        }
    }

    enum NotifyError: LocalizedError, Sendable {
        case missingWebhookUrl(String)
        case invalidWebhookUrl(String)
        case invalidPublicKey(String)
        case missingSlackChannel
        case slackAPIError(String)
        case protobufNotSupported(host: String, statusCode: Int)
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
            case .protobufNotSupported(let host, let code):
                return "\(host) does not accept protobuf (HTTP \(code)). Send JSON instead: use --format json in kokono, --kokono-format json in flow, or KOKONO_FORMAT=json."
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
        kokonoPublicKey: String? = nil,
        kokonoFormat: KokonoFormat = .standard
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
                    kokonoPublicKey: kokonoPublicKey,
                    kokonoFormat: kokonoFormat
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

    /// What is sent, in either format. Title and message are both plain or both encrypted; the server refuses a mix.
    private enum KokonoContent {
        case plain(title: String, message: String)
        case encrypted(title: KokoNoEncryptedData, message: KokoNoEncryptedData)
    }

    /// The server cuts longer texts itself, but it cannot cut encrypted ones.
    private static let maxKokonoTitleLength = 100
    private static let maxKokonoMessageLength = 2048

    private func sendKokoNoNotification(_ input: Input) async throws {
        let (url, token) = try kokonoEndpoint(input.kokonoUrl)
        let title = Self.truncated(input.title, to: Self.maxKokonoTitleLength)
        let message = kokonoMessage(input)

        let content: KokonoContent
        if let publicKey = input.kokonoPublicKey, !publicKey.isEmpty {
            content = .encrypted(
                title: try encryptKokoNo(message: title, recipientPublicKeyB64: publicKey),
                message: try encryptKokoNo(message: message, recipientPublicKeyB64: publicKey)
            )
        } else {
            content = .plain(title: title, message: message)
        }

        // A form is answered in JSON.
        let format = input.kokonoPhoto == nil ? input.kokonoFormat : .json
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(format.contentType, forHTTPHeaderField: "Accept")
        request.setValue("appitool/\(appitool.configuration.version)", forHTTPHeaderField: "User-Agent")
        if let photo = input.kokonoPhoto {
            let boundary = "appitool-\(UInt64.random(in: .min ... .max))"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.httpBody = try await kokonoForm(content, photo: photo, token: token, boundary: boundary, input: input)
        } else {
            switch format {
            case .json:
                request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                request.httpBody = try kokonoJSON(content, token: token, isCritical: input.kokonoCritical)
            case .protobuf:
                request.setValue(format.contentType, forHTTPHeaderField: "Content-Type")
                request.httpBody = try kokonoProtobuf(content, token: token, isCritical: input.kokonoCritical)
            }
        }

        let (data, response) = try await input.urlSession.data(for: request)
        if let response = response as? HTTPURLResponse {
            try checkKokonoResponse(response, data: data, format: format, host: url.host ?? "The server")
        }
        if let warning = Self.kokonoWarning(data, format: format) {
            Log("🟡 \(warning)".yellow)
        }
    }

    /// Splits `https://…?token=<token>` into the address to send to and the token, which goes into the request body.
    private func kokonoEndpoint(_ urlString: String?) throws -> (url: URL, token: String) {
        guard let urlString, !urlString.isEmpty else {
            throw NotifyError.missingWebhookUrl("KokoNo")
        }
        guard var components = URLComponents(string: urlString), components.url != nil else {
            throw NotifyError.invalidWebhookUrl(urlString)
        }
        guard let token = components.queryItems?.first(where: { $0.name == "token" })?.value, !token.isEmpty else {
            throw NotifyError.missingWebhookUrl("KokoNo token in URL (expected ?token=<token>)")
        }
        components.query = nil
        guard let url = components.url else {
            throw NotifyError.invalidWebhookUrl(urlString)
        }
        return (url, token)
    }

    /// The message followed by the metadata lines. The message is cut first, so the metadata stays complete if it fits.
    private func kokonoMessage(_ input: Input) -> String {
        let limit = Self.maxKokonoMessageLength
        guard !input.metadata.isEmpty else { return Self.truncated(input.message, to: limit) }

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
        guard !input.message.isEmpty else { return Self.truncated(metadataLines, to: limit) }

        let ending = "\n\n" + metadataLines
        let available = limit - ending.utf16.count
        let message = available > 0 ? Self.truncated(input.message, to: available) : input.message
        return Self.truncated(message + ending, to: limit)
    }

    /// Cuts a text to `limit` UTF-16 units, which is how the KokoNo servers count, without splitting a character.
    static func truncated(_ text: String, to limit: Int) -> String {
        guard text.utf16.count > limit else { return text }
        let ellipsis = "..."
        var result = ""
        var available = limit - ellipsis.utf16.count
        for character in text {
            available -= character.utf16.count
            guard available >= 0 else { break }
            result.append(character)
        }
        return result + ellipsis
    }

    private func kokonoJSON(_ content: KokonoContent, token: String, isCritical: Bool) throws -> Data {
        func object(_ data: KokoNoEncryptedData) -> [String: String] {
            ["key": data.key, "iv": data.iv, "ciphertext": data.ciphertext, "tag": data.tag]
        }
        var payload: [String: Any]
        switch content {
        case .plain(let title, let message):
            payload = ["token": token, "title": title, "message": message]
        case .encrypted(let title, let message):
            payload = ["token": token, "encrypted": 1, "title": object(title), "message": object(message)]
        }
        if isCritical { payload["critical"] = 1 }
        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    private func kokonoProtobuf(_ content: KokonoContent, token: String, isCritical: Bool) throws -> Data {
        func payload(_ data: KokoNoEncryptedData) -> KokonoEncryptedPayload {
            var payload = KokonoEncryptedPayload()
            payload.key = data.key
            payload.iv = data.iv
            payload.ciphertext = data.ciphertext
            payload.tag = data.tag
            return payload
        }
        var request = KokonoPushRequest()
        request.token = token
        request.critical = isCritical
        switch content {
        case .plain(let title, let message):
            request.titleString = title
            request.messageString = message
        case .encrypted(let title, let message):
            request.encrypted = 1
            request.titleEncrypted = payload(title)
            request.messageEncrypted = payload(message)
        }
        return try request.serializedData()
    }

    /// A `multipart/form-data` body with the fields of the JSON and the photo, which must be the last one.
    private func kokonoForm(
        _ content: KokonoContent, photo: KokonoPhoto, token: String, boundary: String, input: Input
    ) async throws -> Data {
        func json(_ data: KokoNoEncryptedData) throws -> String {
            let object = ["key": data.key, "iv": data.iv, "ciphertext": data.ciphertext, "tag": data.tag]
            // Encrypted requests may only be 3 KB without the photo, so no `\/` for the `/` in Base64.
            let json = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
            return String(decoding: json, as: UTF8.self)
        }

        var fields = [("token", token)]
        if input.kokonoCritical { fields.append(("critical", "1")) }
        let file: Data?
        switch (content, photo) {
        case (.plain(let title, let message), .file(let data)):
            fields += [("title", title), ("message", message)]
            file = data
        case (.plain(let title, let message), .link(let link)):
            fields += [("title", title), ("message", message), ("image", link)]
            file = nil
        case (.encrypted(let title, let message), _):
            // Nobody else may see the photo, so a link is downloaded here instead of by the server.
            let sealed = try KokonoPhoto.seal(try await photo.data(urlSession: input.urlSession))
            let key = try encryptKokoNo(message: sealed.key, recipientPublicKeyB64: input.kokonoPublicKey ?? "")
            fields += [
                ("encrypted", "1"), ("title", try json(title)), ("message", try json(message)),
                ("image_key", try json(key)), ("image_proof", sealed.proof),
            ]
            file = sealed.file
        }

        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        if let file {
            // The server needs a file name to see a file here. The real one stays private.
            let headers = "Content-Disposition: form-data; name=\"image\"; filename=\"photo\"\r\nContent-Type: application/octet-stream"
            body.append(Data("--\(boundary)\r\n\(headers)\r\n\r\n".utf8))
            body.append(file)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        return body
    }

    /// What was left out of a sent message and why, for example its photo, or nil if nothing was.
    static func kokonoWarning(_ response: Data, format: KokonoFormat) -> String? {
        switch format {
        case .json:
            return (try? JSONSerialization.jsonObject(with: response) as? [String: Any])?["warning"] as? String
        case .protobuf:
            guard let warning = try? KokonoPushResponse(serializedBytes: response).warning, !warning.isEmpty else { return nil }
            return warning
        }
    }

    /// The HTTP status decides whether it worked. The server's reason is reported in the same words for both formats.
    private func checkKokonoResponse(_ response: HTTPURLResponse, data: Data, format: KokonoFormat, host: String) throws {
        let code = response.statusCode
        let isSuccess = (200...299).contains(code)
        let contentType = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        let reason: String?

        if contentType.hasPrefix(KokonoFormat.protobuf.contentType) {
            reason = try? KokonoPushResponse(serializedBytes: data).error
        } else if format == .protobuf, isSuccess || contentType.hasPrefix(KokonoFormat.json.contentType) {
            // A server without protobuf takes the request for an empty one, so its own reason would mislead.
            throw NotifyError.protobufNotSupported(host: host, statusCode: code)
        } else {
            reason = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        }

        guard !isSuccess else { return }
        throw NotifyError.requestFailed(statusCode: code, response: reason ?? String(data: data, encoding: .utf8) ?? "")
    }
}
