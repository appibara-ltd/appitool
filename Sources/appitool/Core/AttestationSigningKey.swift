import Crypto
import Foundation
import Sigstore

/// An ECDSA P-256 private key for `flow --attest --attest-key`, used as a sigstore-swift `Keypair`.
/// The cryptography is swift-crypto's `P256.Signing` (CryptoKit on Apple platforms, BoringSSL
/// elsewhere); bundles signed with it carry the public key's hint instead of a certificate.
struct AttestationSigningKey: Keypair {
    enum KeyError: LocalizedError, Equatable, Sendable {
        case unreadable(what: String)
        case encrypted
        case notP256(what: String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let what):
                return "Could not read the \(what): expected a file path, a PEM block, or Base64."
            case .encrypted:
                return "Encrypted private keys are not supported; store the PEM key in a secret instead."
            case .notP256(let what):
                return "The \(what) is not an ECDSA P-256 key."
            }
        }
    }

    let privateKey: P256.Signing.PrivateKey
    let publicKey: SigstorePublicKey
    /// Base64 of the SHA-256 of the public key's SubjectPublicKeyInfo, as sigstore-go's keypairs use.
    let hint: Data

    var hashAlgorithm: Dev_Sigstore_Common_V1_HashAlgorithm { .sha2256 }
    var signingAlgorithm: Dev_Sigstore_Common_V1_PublicKeyDetails { .pkixEcdsaP256Sha256 }
    var keyAlgorithm: String { "ECDSA" }

    init(privateKey: P256.Signing.PrivateKey) throws {
        let spki = privateKey.publicKey.derRepresentation
        self.privateKey = privateKey
        self.publicKey = try SigstorePublicKey(spki: spki)
        self.hint = Data(Data(SHA256.hash(data: spki)).base64EncodedString().utf8)
    }

    /// Loads a PKCS #8 ("PRIVATE KEY") or SEC 1 ("EC PRIVATE KEY") P-256 key given as a file path,
    /// a PEM block, or Base64 of either PEM or DER.
    init(material: String) throws {
        let decoded = try Self.decode(material, what: "attestation private key")
        if decoded.pem?.contains("ENCRYPTED") == true {
            throw KeyError.encrypted
        }
        do {
            if let pem = decoded.pem {
                try self.init(privateKey: P256.Signing.PrivateKey(pemRepresentation: pem))
            } else {
                try self.init(privateKey: P256.Signing.PrivateKey(derRepresentation: decoded.der))
            }
        } catch {
            throw KeyError.notP256(what: "attestation private key")
        }
    }

    /// A new random key (swift-crypto).
    static func generate() throws -> AttestationSigningKey {
        try AttestationSigningKey(privateKey: P256.Signing.PrivateKey())
    }

    /// The private key as a PKCS #8 PEM block ("PRIVATE KEY"), as `--attest-key` reads it.
    var privateKeyPEM: String {
        let pem = privateKey.pemRepresentation
        return pem.hasSuffix("\n") ? pem : pem + "\n"
    }

    /// The hint as text: the value bundles signed with this key carry in `publicKey.hint`.
    var hintString: String { String(decoding: hint, as: UTF8.self) }

    func publicKeyPem() throws -> String {
        let pem = privateKey.publicKey.pemRepresentation
        return pem.hasSuffix("\n") ? pem : pem + "\n"
    }

    /// Signs the SHA-256 digest of `data` (ASN.1 DER ECDSA signature).
    func signData(_ data: Data) async throws -> (signature: Data, digest: Data) {
        let digest = SHA256.hash(data: data)
        let signature = try privateKey.signature(for: digest).derRepresentation
        return (signature, Data(digest))
    }

    /// The DER SubjectPublicKeyInfo of an ECDSA P-256 public key given as a file path, a PEM
    /// "PUBLIC KEY" block, or Base64 of either PEM or DER (`appitool attestation verify --key`).
    static func publicKeySPKI(material: String) throws -> Data {
        let decoded = try decode(material, what: "public key")
        do {
            if let pem = decoded.pem {
                return try P256.Signing.PublicKey(pemRepresentation: pem).derRepresentation
            }
            return try P256.Signing.PublicKey(derRepresentation: decoded.der).derRepresentation
        } catch {
            throw KeyError.notP256(what: "public key")
        }
    }

    /// Resolves key material to PEM text, or else DER bytes. Never includes the material in errors.
    private static func decode(_ material: String, what: String) throws -> (pem: String?, der: Data) {
        let trimmed = material.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw KeyError.unreadable(what: what)
        }
        if trimmed.contains("-----BEGIN ") {
            return (trimmed, Data())
        }
        let path = (trimmed as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        if !trimmed.contains("\n"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue {
            let contents = try Data(contentsOf: URL(fileURLWithPath: path))
            if let text = String(data: contents, encoding: .utf8), text.contains("-----BEGIN ") {
                return (text.trimmingCharacters(in: .whitespacesAndNewlines), Data())
            }
            return (nil, contents)
        }
        guard let data = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters), !data.isEmpty else {
            throw KeyError.unreadable(what: what)
        }
        if let text = String(data: data, encoding: .utf8), text.contains("-----BEGIN ") {
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), Data())
        }
        return (nil, data)
    }
}
