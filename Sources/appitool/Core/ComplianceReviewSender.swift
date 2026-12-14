import ArgumentParser
import Compliance
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where `compliance review --send` sends the semantic review.
enum ComplianceReviewProvider: String, CaseIterable, ExpressibleByArgument, Sendable {
    /// The Claude API (Messages).
    case anthropic
    /// Any server with an OpenAI-style `chat/completions` endpoint, local ones included.
    case openai
    /// TypeSafe's Jev judge.
    case typesafe

    /// The environment variable that holds the key.
    var apiKeyVariable: String {
        switch self {
        case .anthropic: return "ANTHROPIC_API_KEY"
        case .openai: return "OPENAI_API_KEY"
        case .typesafe: return "TYPESAFE_API_KEY"
        }
    }

    var defaultEndpoint: URL {
        switch self {
        case .anthropic: return URL(string: "https://api.anthropic.com/v1/messages")!
        case .openai: return URL(string: "https://api.openai.com/v1/chat/completions")!
        case .typesafe: return URL(string: "https://api.typesafe.ai/v1/systemone")!
        }
    }

    /// Nil when `--model` is required.
    var defaultModel: String? {
        switch self {
        case .anthropic: return "claude-opus-5-5"
        case .openai: return nil
        case .typesafe: return TypeSafeReview.defaultModel
        }
    }

    var displayName: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openai: return "the OpenAI-compatible endpoint"
        case .typesafe: return "TypeSafe"
        }
    }
}

/// Sends the semantic review to a model over HTTPS. The key is sent only to the endpoint it was
/// given for: redirects are refused, and no cookies, cached credentials or system proxy are used.
/// Errors never include the key or the server's reply body.
final class ComplianceReviewSender: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    struct Settings: Sendable {
        var provider: ComplianceReviewProvider
        var model: String
        var endpoint: URL
        /// Read from the environment by the command; nil only for a local OpenAI-compatible server.
        var apiKey: String?
    }

    /// The largest reply read.
    static let replyByteLimit = 2_000_000
    /// Tokens the Claude API may write; the answers for every check fit well within it.
    static let anthropicMaxTokens = 32_000
    /// Models that take server-side refusal fallbacks.
    static let fallbackModels: Set<String> = ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"]
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    let settings: Settings
    private let timeout: TimeInterval

    init(settings: Settings) {
        self.settings = settings
        // A whole review in one answer can take minutes; one TypeSafe question is quick.
        self.timeout = settings.provider == .typesafe ? 15 : 900
    }

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Never forward the key to another address.
        completionHandler(nil)
    }

    struct SendError: LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    // MARK: Endpoints

    /// An endpoint the key may go to: https, or http to this computer only (a local model server).
    static func isAllowedEndpoint(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty, url.user == nil else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && isLocalHost(host)
    }

    static func isLocalHost(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
    }

    // MARK: Request bodies

    /// The Claude Messages request: the prompt as one user turn, adaptive thinking left to the
    /// model's default, and refusal fallbacks on the models that take them.
    static func anthropicBody(model: String, prompt: String) -> JSONValue {
        var members = [
            JSONMember("model", .string(model)),
            JSONMember("max_tokens", .int(anthropicMaxTokens)),
            JSONMember("system", .string(SemanticReview.apiSystemPrompt)),
            JSONMember("messages", .array([
                .object([JSONMember("role", .string("user")), JSONMember("content", .string(prompt))]),
            ])),
        ]
        if fallbackModels.contains(model) {
            members.append(JSONMember("fallbacks", .string("default")))
        }
        return .object(members)
    }

    static func openAIBody(model: String, prompt: String) -> JSONValue {
        .object([
            JSONMember("model", .string(model)),
            JSONMember("messages", .array([
                .object([JSONMember("role", .string("system")), JSONMember("content", .string(SemanticReview.apiSystemPrompt))]),
                .object([JSONMember("role", .string("user")), JSONMember("content", .string(prompt))]),
            ])),
        ])
    }

    /// The HTTP request for a body; the key goes in the header each provider expects.
    func urlRequest(body: JSONValue) -> URLRequest {
        var request = URLRequest(url: settings.endpoint)
        request.httpMethod = "POST"
        request.httpBody = Data(body.serialized(pretty: false).utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("appitool/compliance-review", forHTTPHeaderField: "User-Agent")
        switch settings.provider {
        case .anthropic:
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            if let apiKey = settings.apiKey { request.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
            if Self.fallbackModels.contains(settings.model) {
                request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
            }
        case .openai, .typesafe:
            if let apiKey = settings.apiKey { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        }
        return request
    }

    // MARK: Replies

    /// The text of a Claude Messages reply. A refusal or a reply cut off at the token limit is an error.
    static func anthropicReply(_ data: Data) throws -> String {
        guard let json = try? JSONValue.parse(data) else { throw SendError("Anthropic returned a reply that is not JSON") }
        switch json["stop_reason"]?.stringValue {
        case "refusal"?: throw SendError("the model declined to answer (stop reason: refusal)")
        case "max_tokens"?: throw SendError("the answer was cut off at \(anthropicMaxTokens) tokens")
        default: break
        }
        let text = (json["content"]?.arrayValue ?? [])
            .filter { $0["type"]?.stringValue == "text" }
            .compactMap { $0["text"]?.stringValue }
            .joined()
        guard !text.isEmpty else { throw SendError("Anthropic returned no text") }
        return text
    }

    /// The text of a chat completions reply. A reply cut off at the length limit is an error.
    static func openAIReply(_ data: Data) throws -> String {
        guard let json = try? JSONValue.parse(data), let choice = json["choices"]?.arrayValue?.first else {
            throw SendError("the endpoint returned a reply that is not a chat completion")
        }
        if choice["finish_reason"]?.stringValue == "length" {
            throw SendError("the answer was cut off at the model's length limit")
        }
        guard let text = choice["message"]?["content"]?.stringValue, !text.isEmpty else {
            throw SendError("the endpoint returned no text")
        }
        return text
    }

    // MARK: Sending

    /// Sends the whole review as one prompt (Anthropic or OpenAI-compatible) and returns the reply text.
    func sendPrompt(_ prompt: String) async throws -> String {
        let body = settings.provider == .anthropic
            ? Self.anthropicBody(model: settings.model, prompt: prompt)
            : Self.openAIBody(model: settings.model, prompt: prompt)
        let data = try await post(body, retries: 1)
        if settings.provider == .anthropic {
            return try Self.anthropicReply(data)
        }
        return try Self.openAIReply(data)
    }

    /// Sends one TypeSafe job and returns its validated response.
    func sendTypeSafe(_ request: JSONValue) async throws -> JSONValue {
        let data = try await post(request, retries: 2)
        guard let json = try? JSONValue.parse(data) else { throw SendError("TypeSafe returned malformed JSON") }
        do {
            try TypeSafeReview.validate(json, request: request)
        } catch let error as TypeSafeReview.ResponseError {
            throw SendError("TypeSafe: \(error.message)")
        }
        return json
    }

    /// POST with retries on 429 and 5xx (Retry-After honored up to 5 seconds). A transport failure
    /// is not retried: the lost request may already have been billed.
    func post(_ body: JSONValue, retries: Int) async throws -> Data {
        let request = urlRequest(body: body)
        var attempt = 0
        while true {
            let exchange: (Data, URLResponse)
            do {
                exchange = try await session.data(for: request)
            } catch {
                throw SendError("could not reach \(settings.endpoint.host ?? "the endpoint") (\(Self.transportReason(error)))")
            }
            let (data, response) = exchange
            guard let status = (response as? HTTPURLResponse)?.statusCode else {
                throw SendError("\(settings.endpoint.host ?? "the endpoint") sent no HTTP status")
            }
            if (200..<300).contains(status) {
                guard data.count <= Self.replyByteLimit else { throw SendError("the reply is larger than 2 MB") }
                return data
            }
            guard [429, 500, 502, 503, 504, 529].contains(status), attempt < retries else {
                throw SendError("\(settings.endpoint.host ?? "the endpoint") answered HTTP \(status)\(Self.statusHint(status))")
            }
            let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
            let delay = min(max(header.flatMap { Double($0) } ?? Double(1 << attempt), 0), 5)
            try await _Concurrency.Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            attempt += 1
        }
    }

    static func statusHint(_ status: Int) -> String {
        switch status {
        case 401, 403: return " (check the API key)"
        case 404: return " (check --endpoint and --model)"
        case 413: return " (the request is too large)"
        default: return ""
        }
    }

    static func transportReason(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "timed out"
            case .cancelled: return "redirect refused"
            case .cannotFindHost, .dnsLookupFailed: return "host not found"
            case .cannotConnectToHost: return "connection refused"
            case .notConnectedToInternet: return "offline"
            default: return "network error \(urlError.code.rawValue)"
            }
        }
        return "network error"
    }
}
