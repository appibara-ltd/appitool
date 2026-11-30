import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Sigstore

/// Signs a build provenance statement with Sigstore and writes the bundle next to the artifact
/// (`<artifact>.sigstore.json`).
///
/// - Keyless (`--attest`): the GitHub Actions job's OIDC token (audience `sigstore`) gets a
///   short-lived certificate from public-good Fulcio for an ephemeral key, and the signature is
///   logged in public-good Rekor and timestamped. Everything in the certificate and log entry is
///   public, including the repository and workflow names.
/// - Private key (`--attest --attest-key`): an ECDSA P-256 key signs, and a public-good timestamp
///   authority timestamps the signature (it only sees a hash of it). Nothing is logged publicly.
struct AttestArtifactTask: Task, Sendable {
    /// Signs `statement` (an in-toto statement, JSON) as `identityToken` and returns the Sigstore
    /// bundle JSON.
    typealias Signer = @Sendable (_ statement: Data, _ identityToken: String) async throws -> Data
    /// Signs `statement` with `key` and returns the Sigstore bundle JSON.
    typealias KeySigner = @Sendable (_ statement: Data, _ key: AttestationSigningKey) async throws -> Data

    /// How the statement is signed.
    enum Signing: Sendable {
        /// The GitHub Actions identity (`ACTIONS_ID_TOKEN_REQUEST_URL` / `_TOKEN`).
        case keyless(tokenRequestURL: String, tokenRequestToken: String, signer: Signer)
        /// A private key.
        case privateKey(AttestationSigningKey, signer: KeySigner)
    }

    struct Input: Sendable {
        let provenance: BuildProvenance
        /// Where the bundle is written.
        let bundleURL: URL
        let signing: Signing
        let urlSession: URLSession

        init(provenance: BuildProvenance, bundleURL: URL, signing: Signing, urlSession: URLSession = HTTPDefaults.urlSession) {
            self.provenance = provenance
            self.bundleURL = bundleURL
            self.signing = signing
            self.urlSession = urlSession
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
        let bundle: Data
        switch input.signing {
        case .keyless(let tokenRequestURL, let tokenRequestToken, let signer):
            let token = try await Self.requestIdentityToken(url: tokenRequestURL, bearer: tokenRequestToken, session: input.urlSession)
            bundle = try await signer(statement, token)
        case .privateKey(let key, let signer):
            bundle = try await signer(statement, key)
        }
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

    /// Signs with `key` and timestamps the signature with the public-good timestamp authorities from
    /// Sigstore's signing config (fetched over TUF). No certificate, no transparency log. The bundle
    /// is verified against the key and the public-good trusted root before it is returned.
    static let publicGoodTimestampedKeySigner: KeySigner = { statement, key in
        let tufOptions = SigstoreTUF.Options().withCacheValidity(1)
        let signingConfig = try await fetchSigningConfigWithOptions(tufOptions)
        let trustedRoot = try await fetchTrustedRootWithOptions(tufOptions)
        let timestampAuthorities = try selectServices(
            signingConfig.timestampAuthorityURLs, config: signingConfig.timestampAuthorityURLsConfig,
            supportedAPIVersions: timestampAuthorityAPIVersions, currentTime: Date())

        let userAgent = "appitool/\(appitool.configuration.version)"
        let keyVerifier = try SignatureVerifier(publicKey: key.publicKey)
        let keyMaterial = TrustedPublicKeyMaterial { _ in
            ExpiringKey(verifier: keyVerifier, validityPeriodStart: nil, validityPeriodEnd: nil)
        }
        let options = BundleOptions(
            timestampAuthorities: timestampAuthorities.map {
                TimestampAuthority(options: TimestampAuthorityOptions(url: $0.url, retries: 2, userAgent: userAgent))
            },
            trustedRoot: TrustedMaterialCollection([keyMaterial, trustedRoot])
        )
        let signed = try await SigstoreSign.bundle(
            DSSEData(data: statement, payloadType: BuildProvenance.payloadType), keypair: key, options: options
        )
        return try SigstoreBundle.Bundle(signed).marshalJSON()
    }
}
