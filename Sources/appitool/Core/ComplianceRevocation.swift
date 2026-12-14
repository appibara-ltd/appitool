import AppleServices
import Compliance
import Foundation
import SwiftASN1
import X509
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Revocation lookups for `compliance check --path`, handed to the Compliance target as
/// a closure so the target itself never touches the network.
///
/// 1. OCSP: asks the responder named in the signing certificate (Apple's, for Apple-issued
///    certificates). No credentials are needed.
/// 2. App Store Connect, when credentials are configured and OCSP could not decide: is the
///    certificate's serial still listed for the account (the lookup `apple certificates list` makes)?
struct ComplianceRevocation: Sendable {
    let service: AppStoreService?
    let session: URLSession
    private let portal = PortalSerials()

    init(service: AppStoreService?, session: URLSession = .shared) {
        self.service = service
        self.session = session
    }

    func check(_ chain: [Certificate]) async -> ArtifactReview.RevocationStatus {
        guard let leaf = chain.first else { return .unknown("no signing certificate") }
        let ocsp = await ocspStatus(chain)
        switch ocsp {
        case .good, .revoked:
            return ocsp
        case .unknown(let reason):
            guard let listed = await portalLists(leaf) else { return ocsp }
            if listed { return .good }
            return .unknown(reason + "; the certificate is not listed for this App Store Connect account")
        }
    }

    // MARK: OCSP

    func ocspStatus(_ chain: [Certificate]) async -> ArtifactReview.RevocationStatus {
        guard chain.count >= 2, let root = chain.last else {
            return .unknown("the signing certificate has no issuer to ask")
        }
        // The scanner only asks about chains that end at an Apple root; check again here, so a
        // self-signed certificate can never make this send a request to a URL it names.
        guard AppleRoots.all.contains(root) else {
            return .unknown("the signing certificate does not chain to an Apple root")
        }
        let requester = RecordingOCSPRequester(session: session)
        // Apple marks its own extensions critical; the chain was already checked natively, so
        // this verifier only needs to accept them and run the OCSP policy.
        let critical = Array(Set(chain.flatMap { certificate in
            certificate.extensions.filter(\.critical).map(\.oid)
        }))
        var verifier = Verifier(rootCertificates: CertificateStore([root])) {
            AcceptCriticalExtensions(verifyingCriticalExtensions: critical)
            OCSPVerifierPolicy(failureMode: .hard, requester: requester)
        }
        let result = await verifier.validate(
            leaf: chain[0],
            intermediates: CertificateStore(Array(chain.dropFirst().dropLast()))
        )
        switch result {
        case .validCertificate:
            if let failure = requester.failure {
                return .unknown("the OCSP responder could not be reached (\(failure))")
            }
            return .good
        case .couldNotValidate(let failures):
            let text = String(describing: failures)
            if text.contains("revoked") { return .revoked("OCSP reports the signing certificate revoked") }
            if let failure = requester.failure {
                return .unknown("the OCSP responder could not be reached (\(failure))")
            }
            return .unknown("OCSP gave no usable answer")
        }
    }

    /// Seconds to wait for an OCSP responder.
    static let responderTimeout: TimeInterval = 10

    /// `http(s)://` on `apple.com` or one of its subdomains (Apple's responders are `ocsp.apple.com`
    /// and `ocsp2.apple.com`), with no user name or password in the URL.
    static func isAppleResponder(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), url.user == nil, url.password == nil
        else { return false }
        return host == "apple.com" || host.hasSuffix(".apple.com")
    }

    // MARK: App Store Connect

    /// nil when there are no credentials or the lookup failed.
    func portalLists(_ leaf: Certificate) async -> Bool? {
        guard let service else { return nil }
        guard let serials = await portal.serials(service) else { return nil }
        return serials.contains(Self.normalize(leaf.serialNumber.bytes))
    }

    static func normalize(_ bytes: ArraySlice<UInt8>) -> String {
        normalize(bytes.map { byte in
            let hex = String(byte, radix: 16, uppercase: true)
            return hex.count == 1 ? "0" + hex : hex
        }.joined())
    }

    static func normalize(_ hex: String) -> String {
        let cleaned = hex.uppercased().filter { $0.isHexDigit }
        let trimmed = cleaned.drop { $0 == "0" }
        return trimmed.isEmpty ? "0" : String(trimmed)
    }
}

/// Fetches the account's certificate serials once per run.
private actor PortalSerials {
    private var cached: Set<String>?
    private var failed = false

    func serials(_ service: AppStoreService) async -> Set<String>? {
        if let cached { return cached }
        if failed { return nil }
        do {
            let certificates = try await service.fetchCertificates()
            let serials = Set(certificates.compactMap { $0.attributes?.serialNumber }.map(ComplianceRevocation.normalize))
            cached = serials
            return serials
        } catch {
            failed = true
            return nil
        }
    }
}

/// Posts OCSP requests and remembers whether any could not be delivered.
private final class RecordingOCSPRequester: OCSPRequester, @unchecked Sendable {
    let session: URLSession
    private let lock = NSLock()
    private var recorded: String?

    init(session: URLSession) {
        self.session = session
    }

    var failure: String? {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    private func record(_ reason: String) {
        lock.lock()
        defer { lock.unlock() }
        if recorded == nil { recorded = reason }
    }

    func query(request: [UInt8], uri: String) async -> OCSPRequesterQueryResult {
        struct Failure: Error, CustomStringConvertible { let description: String }
        guard let url = URL(string: uri), ComplianceRevocation.isAppleResponder(url) else {
            record("responder URL is not Apple's")
            return .nonTerminalError(Failure(description: "responder URL is not Apple's"))
        }
        var urlRequest = URLRequest(url: url)
        // A responder that does not answer must not hold up the scan (or a CI job).
        urlRequest.timeoutInterval = ComplianceRevocation.responderTimeout
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = Data(request)
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                record("HTTP \(status) from \(url.host ?? uri)")
                return .nonTerminalError(Failure(description: "HTTP \(status)"))
            }
            return .response(Array(data))
        } catch {
            record(url.host ?? uri)
            return .nonTerminalError(error)
        }
    }
}

/// Accepts the critical extensions it names and nothing else.
private struct AcceptCriticalExtensions: VerifierPolicy {
    let verifyingCriticalExtensions: [ASN1ObjectIdentifier]

    mutating func chainMeetsPolicyRequirements(chain: UnverifiedCertificateChain) async -> PolicyEvaluationResult {
        .meetsPolicy
    }
}
