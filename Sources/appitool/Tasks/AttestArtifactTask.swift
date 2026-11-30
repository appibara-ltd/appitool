import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Sigstore

/// Signs a build provenance statement with Sigstore and writes the bundle next to the artifact
/// (`<artifact>.sigstore.json`).
///
/// The signing identity is the GitHub Actions job: its OIDC token (audience `sigstore`) gets a
/// short-lived certificate from public-good Fulcio for an ephemeral key, and the signature is logged
/// in public-good Rekor and timestamped. Everything in the certificate and log entry is public,
/// including the repository and workflow names.
struct AttestArtifactTask: Task, Sendable {
    /// Signs `statement` (an in-toto statement, JSON) as `identityToken` and returns the Sigstore
    /// bundle JSON.
    typealias Signer = @Sendable (_ statement: Data, _ identityToken: String) async throws -> Data

    struct Input: Sendable {
        let provenance: BuildProvenance
        /// Where the bundle is written.
        let bundleURL: URL
        /// GitHub Actions' `ACTIONS_ID_TOKEN_REQUEST_URL`.
        let tokenRequestURL: String
        /// GitHub Actions' `ACTIONS_ID_TOKEN_REQUEST_TOKEN`.
        let tokenRequestToken: String
        let urlSession: URLSession
        let signer: Signer

        init(
            provenance: BuildProvenance,
            bundleURL: URL,
            tokenRequestURL: String,
            tokenRequestToken: String,
            urlSession: URLSession = HTTPDefaults.urlSession,
            signer: @escaping Signer = AttestArtifactTask.publicGoodSigner
        ) {
            self.provenance = provenance
            self.bundleURL = bundleURL
            self.tokenRequestURL = tokenRequestURL
            self.tokenRequestToken = tokenRequestToken
            self.urlSession = urlSession
            self.signer = signer
        }
    }

    enum AttestationError: LocalizedError, Sendable, Equatable {
        case invalidTokenRequestURL
        case tokenRequestFailed(statusCode: Int)
        case invalidTokenResponse

        var errorDescription: String? {
            switch self {
            case .invalidTokenRequestURL:
                return "ACTIONS_ID_TOKEN_REQUEST_URL is not a valid URL."
            case .tokenRequestFailed(let statusCode):
                return "Requesting the GitHub Actions OIDC token failed (HTTP \(statusCode)); the job needs `permissions: id-token: write`."
            case .invalidTokenResponse:
                return "Unexpected response to the GitHub Actions OIDC token request."
            }
        }
    }

    init() {}

    @discardableResult
    func run(_ input: Input) async throws -> URL {
        let statement = try input.provenance.statementJSON()
        let token = try await Self.requestIdentityToken(
            url: input.tokenRequestURL, bearer: input.tokenRequestToken, session: input.urlSession
        )
        let bundle = try await input.signer(statement, token)
        try bundle.write(to: input.bundleURL, options: .atomic)
        return input.bundleURL
    }

    /// Requests the job's OIDC token with audience `sigstore`, as `actions/attest-build-provenance`
    /// does: `GET <ACTIONS_ID_TOKEN_REQUEST_URL>&audience=sigstore` with
    /// `Authorization: bearer <ACTIONS_ID_TOKEN_REQUEST_TOKEN>`, answered with `{"value": "<jwt>"}`.
    static func requestIdentityToken(url: String, bearer: String, session: URLSession) async throws -> String {
        let separator = url.contains("?") ? "&" : "?"
        guard let requestURL = URL(string: url + separator + "audience=sigstore"), requestURL.scheme == "https" else {
            throw AttestationError.invalidTokenRequestURL
        }
        var request = URLRequest(url: requestURL)
        request.setValue("bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200...299).contains(statusCode) else {
            throw AttestationError.tokenRequestFailed(statusCode: statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["value"] as? String, !token.isEmpty else {
            throw AttestationError.invalidTokenResponse
        }
        return token
    }

    /// Signs with the public-good Sigstore services from its signing config (fetched over TUF):
    /// Fulcio, Rekor and a timestamp authority. The bundle is verified against the public-good
    /// trusted root before it is returned.
    static let publicGoodSigner: Signer = { statement, identityToken in
        let tufOptions = SigstoreTUF.Options().withCacheValidity(1)
        let signingConfig = try await fetchSigningConfigWithOptions(tufOptions)
        let trustedRoot = try await fetchTrustedRootWithOptions(tufOptions)
        let now = Date()
        let fulcio = try selectService(
            signingConfig.fulcioCertificateAuthorityURLs, supportedAPIVersions: fulcioAPIVersions, currentTime: now)
        let rekors = try selectServices(
            signingConfig.rekorLogURLs, config: signingConfig.rekorLogURLsConfig,
            supportedAPIVersions: rekorAPIVersions, currentTime: now)
        let timestampAuthorities = try selectServices(
            signingConfig.timestampAuthorityURLs, config: signingConfig.timestampAuthorityURLsConfig,
            supportedAPIVersions: timestampAuthorityAPIVersions, currentTime: now)

        let userAgent = "appitool/\(appitool.configuration.version)"
        let options = BundleOptions(
            certificateProvider: Fulcio(options: FulcioOptions(baseURL: fulcio.url, retries: 2, userAgent: userAgent)),
            certificateProviderOptions: CertificateProviderOptions(idToken: identityToken),
            timestampAuthorities: timestampAuthorities.map {
                TimestampAuthority(options: TimestampAuthorityOptions(url: $0.url, retries: 2, userAgent: userAgent))
            },
            transparencyLogs: rekors.map {
                Rekor(options: RekorOptions(baseURL: $0.url, retries: 2, version: $0.majorAPIVersion, userAgent: userAgent))
            },
            trustedRoot: trustedRoot
        )
        let signed = try await SigstoreSign.bundle(
            DSSEData(data: statement, payloadType: BuildProvenance.payloadType),
            keypair: try EphemeralKeypair(),
            options: options
        )
        return try SigstoreBundle.Bundle(signed).marshalJSON()
    }
}
