import Crypto
import CryptoExtras
import Foundation
import SwiftASN1
import X509

/// Creates an Android signing keystore without `keytool`: an RSA key and a self-signed certificate
/// in a password-protected PKCS#12 file, in the same layout `keytool -genkeypair -storetype PKCS12`
/// writes (JDK 12+ defaults):
/// - private key: PKCS#8 shrouded key bag, PBES2 (PBKDF2-HMAC-SHA256, AES-256-CBC)
/// - certificate: certificate bag inside PBES2-encrypted data
/// - integrity: HMAC-SHA256 with a key from the PKCS#12 KDF (RFC 7292, appendix B)
///
/// With PKCS#12 the key password is the keystore password, as with `keytool`.
struct AndroidKeystoreGenerator {
    struct Options: Sendable, Equatable {
        var alias: String
        var password: String
        var commonName: String
        var organizationalUnit: String?
        var organization: String?
        var locality: String?
        var state: String?
        var country: String?
        var validityDays: Int = 10_000
        var keySize: Int = 2048
    }

    enum GeneratorError: LocalizedError, Equatable {
        case passwordTooShort
        case emptyAlias
        case invalidValidity
        case unsupportedKeySize(Int)
        case invalidCountry(String)

        var errorDescription: String? {
            switch self {
            case .passwordTooShort: "Keystore password must be at least \(AndroidKeystoreGenerator.minimumPasswordLength) characters."
            case .emptyAlias: "Key alias cannot be empty."
            case .invalidValidity: "Validity must be at least 1 day."
            case .unsupportedKeySize(let size): "Unsupported key size \(size). Use 2048, 3072, or 4096."
            case .invalidCountry(let value): "Country must be a two-letter ISO 3166 code (e.g. TR), got '\(value)'."
            }
        }
    }

    static let minimumPasswordLength = 6
    static let supportedKeySizes = [2048, 3072, 4096]

    /// PBKDF2 rounds for key and certificate encryption (swift-crypto's minimum for its checked API).
    static let pbkdf2Rounds = 210_000
    /// PKCS#12 MAC iterations (keytool's default).
    static let macIterations = 10_000

    /// Generates the keystore file bytes.
    static func generate(_ options: Options, now: Date = Date()) throws -> Data {
        try validate(options)

        let rsaKey = try _RSA.Signing.PrivateKey(keySize: rsaKeySize(options.keySize))
        let privateKey = Certificate.PrivateKey(rsaKey)
        let name = try distinguishedName(options)
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: privateKey.publicKey,
            notValidBefore: now,
            notValidAfter: now.addingTimeInterval(TimeInterval(options.validityDays) * 86_400),
            issuer: name,
            subject: name,
            signatureAlgorithm: .sha256WithRSAEncryption,
            extensions: try Certificate.Extensions {
                SubjectKeyIdentifier(hash: privateKey.publicKey)
            },
            issuerPrivateKey: privateKey
        )
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)

        return try PKCS12Writer.pfx(
            privateKeyPKCS8: [UInt8](rsaKey.pkcs8DERRepresentation),
            certificateDER: serializer.serializedBytes,
            alias: options.alias,
            password: options.password,
            now: now
        )
    }

    static func validate(_ options: Options) throws {
        guard options.password.count >= minimumPasswordLength else { throw GeneratorError.passwordTooShort }
        guard !options.alias.trimmingCharacters(in: .whitespaces).isEmpty else { throw GeneratorError.emptyAlias }
        guard options.validityDays >= 1 else { throw GeneratorError.invalidValidity }
        guard supportedKeySizes.contains(options.keySize) else { throw GeneratorError.unsupportedKeySize(options.keySize) }
        if let country = options.country,
           country.count != 2 || !country.allSatisfy({ $0.isASCII && $0.isLetter }) {
            throw GeneratorError.invalidCountry(country)
        }
    }

    /// A random password for keystores created without one (stored in the Match metadata).
    static func randomPassword(length: Int = 32) -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet.randomElement(using: &generator)! })
    }

    private static func rsaKeySize(_ bits: Int) -> _RSA.Signing.KeySize {
        switch bits {
        case 3072: .bits3072
        case 4096: .bits4096
        default: .bits2048
        }
    }

    private static func distinguishedName(_ options: Options) throws -> DistinguishedName {
        try DistinguishedName {
            if let country = options.country { CountryName(country.uppercased()) }
            if let state = options.state { StateOrProvinceName(state) }
            if let locality = options.locality { LocalityName(locality) }
            if let organization = options.organization { OrganizationName(organization) }
            if let unit = options.organizationalUnit { OrganizationalUnitName(unit) }
            CommonName(options.commonName)
        }
    }
}

// MARK: - PKCS#12

/// Writes the PKCS#12 (RFC 7292) structures for a single private key entry.
enum PKCS12Writer {
    enum OID {
        static let data = "1.2.840.113549.1.7.1"
        static let encryptedData = "1.2.840.113549.1.7.6"
        static let pkcs8ShroudedKeyBag = "1.2.840.113549.1.12.10.1.2"
        static let certBag = "1.2.840.113549.1.12.10.1.3"
        static let x509Certificate = "1.2.840.113549.1.9.22.1"
        static let friendlyName = "1.2.840.113549.1.9.20"
        static let localKeyId = "1.2.840.113549.1.9.21"
        static let pbes2 = "1.2.840.113549.1.5.13"
        static let pbkdf2 = "1.2.840.113549.1.5.12"
        static let hmacWithSHA256 = "1.2.840.113549.2.9"
        static let aes256CBC = "2.16.840.1.101.3.4.1.42"
        static let sha256 = "2.16.840.1.101.3.4.2.1"
    }

    static func pfx(
        privateKeyPKCS8: [UInt8],
        certificateDER: [UInt8],
        alias: String,
        password: String,
        now: Date
    ) throws -> Data {
        // keytool uses "Time <millis>" as the local key ID that links the key to its certificate.
        let localKeyId = Array("Time \(Int64(now.timeIntervalSince1970 * 1000))".utf8)
        let attributes = bagAttributes(alias: alias, localKeyId: localKeyId)

        // Certificate bag, in PBES2-encrypted data (keytool encrypts certificates too).
        let certBag = DERWriter.sequence(
            DERWriter.oid(OID.certBag),
            DERWriter.explicit(0, DERWriter.sequence(
                DERWriter.oid(OID.x509Certificate),
                DERWriter.explicit(0, DERWriter.octetString(certificateDER))
            )),
            attributes
        )
        let (certAlgorithm, certCiphertext) = try pbes2Encrypt(DERWriter.sequence(certBag), password: password)
        let certContentInfo = DERWriter.sequence(
            DERWriter.oid(OID.encryptedData),
            DERWriter.explicit(0, DERWriter.sequence(
                DERWriter.integer(0),
                DERWriter.sequence(
                    DERWriter.oid(OID.data),
                    certAlgorithm,
                    DERWriter.implicitPrimitive(0, certCiphertext)
                )
            ))
        )

        // Shrouded key bag (EncryptedPrivateKeyInfo), in plain data.
        let (keyAlgorithm, keyCiphertext) = try pbes2Encrypt(privateKeyPKCS8, password: password)
        let keyBag = DERWriter.sequence(
            DERWriter.oid(OID.pkcs8ShroudedKeyBag),
            DERWriter.explicit(0, DERWriter.sequence(keyAlgorithm, DERWriter.octetString(keyCiphertext))),
            attributes
        )
        let keyContentInfo = DERWriter.sequence(
            DERWriter.oid(OID.data),
            DERWriter.explicit(0, DERWriter.octetString(DERWriter.sequence(keyBag)))
        )

        let authenticatedSafe = DERWriter.sequence(certContentInfo, keyContentInfo)

        // MAC over the authenticated safe.
        let macSalt = randomBytes(20)
        let macKey = pkcs12KDF(password: password, salt: macSalt, id: 3, iterations: macIterations, length: 32)
        let mac = Array(HMAC<SHA256>.authenticationCode(for: authenticatedSafe, using: SymmetricKey(data: macKey)))

        let pfx = DERWriter.sequence(
            DERWriter.integer(3),
            DERWriter.sequence(
                DERWriter.oid(OID.data),
                DERWriter.explicit(0, DERWriter.octetString(authenticatedSafe))
            ),
            DERWriter.sequence(
                DERWriter.sequence(
                    DERWriter.sequence(DERWriter.oid(OID.sha256), DERWriter.null()),
                    DERWriter.octetString(mac)
                ),
                DERWriter.octetString(macSalt),
                DERWriter.integer(macIterations)
            )
        )
        return Data(pfx)
    }

    private static var macIterations: Int { AndroidKeystoreGenerator.macIterations }

    private static func bagAttributes(alias: String, localKeyId: [UInt8]) -> [UInt8] {
        DERWriter.set(
            DERWriter.sequence(DERWriter.oid(OID.friendlyName), DERWriter.set(DERWriter.bmpString(alias))),
            DERWriter.sequence(DERWriter.oid(OID.localKeyId), DERWriter.set(DERWriter.octetString(localKeyId)))
        )
    }

    /// PBES2 with PBKDF2-HMAC-SHA256 and AES-256-CBC. Returns the AlgorithmIdentifier and ciphertext.
    static func pbes2Encrypt(_ plaintext: [UInt8], password: String) throws -> (algorithm: [UInt8], ciphertext: [UInt8]) {
        let salt = randomBytes(16)
        let ivBytes = randomBytes(16)
        let rounds = AndroidKeystoreGenerator.pbkdf2Rounds
        let key = try KDF.Insecure.PBKDF2.deriveKey(
            from: Array(password.utf8), salt: salt, using: .sha256, outputByteCount: 32, rounds: rounds
        )
        let ciphertext = try AES._CBC.encrypt(plaintext, using: key, iv: AES._CBC.IV(ivBytes: ivBytes))

        let algorithm = DERWriter.sequence(
            DERWriter.oid(OID.pbes2),
            DERWriter.sequence(
                DERWriter.sequence(
                    DERWriter.oid(OID.pbkdf2),
                    DERWriter.sequence(
                        DERWriter.octetString(salt),
                        DERWriter.integer(rounds),
                        DERWriter.integer(32),
                        DERWriter.sequence(DERWriter.oid(OID.hmacWithSHA256), DERWriter.null())
                    )
                ),
                DERWriter.sequence(DERWriter.oid(OID.aes256CBC), DERWriter.octetString(ivBytes))
            )
        )
        return (algorithm, Array(ciphertext))
    }

    /// PKCS#12 key derivation (RFC 7292, appendix B.2) with SHA-256. `id` 3 derives MAC keys.
    static func pkcs12KDF(password: String, salt: [UInt8], id: UInt8, iterations: Int, length: Int) -> [UInt8] {
        let u = 32 // SHA-256 output size
        let v = 64 // SHA-256 block size

        // Password as a big-endian BMPString with a two-byte zero terminator.
        var passwordBytes: [UInt8] = []
        for unit in password.utf16 { passwordBytes += [UInt8(unit >> 8), UInt8(unit & 0xFF)] }
        passwordBytes += [0, 0]

        func repeated(_ bytes: [UInt8]) -> [UInt8] {
            guard !bytes.isEmpty else { return [] }
            let count = v * ((bytes.count + v - 1) / v)
            return (0..<count).map { bytes[$0 % bytes.count] }
        }

        let d = [UInt8](repeating: id, count: v)
        var i = repeated(salt) + repeated(passwordBytes)
        var output: [UInt8] = []

        while output.count < length {
            var a = Array(SHA256.hash(data: d + i))
            for _ in 1..<max(iterations, 1) { a = Array(SHA256.hash(data: a)) }
            output += a

            // I_j = (I_j + B + 1) mod 2^(v*8) for each v-byte block of I.
            let b = (0..<v).map { a[$0 % u] }
            for blockStart in stride(from: 0, to: i.count, by: v) {
                var carry: UInt16 = 1
                for k in stride(from: v - 1, through: 0, by: -1) {
                    let sum = UInt16(i[blockStart + k]) + UInt16(b[k]) + carry
                    i[blockStart + k] = UInt8(sum & 0xFF)
                    carry = sum >> 8
                }
            }
        }
        return Array(output.prefix(length))
    }

    static func randomBytes(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }
}

// MARK: - DER

/// Minimal DER encoder for the PKCS#12 structures above.
enum DERWriter {
    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    static func sequence(_ elements: [UInt8]...) -> [UInt8] { tlv(0x30, elements.flatMap { $0 }) }

    /// SET OF, with elements sorted by encoding as DER requires.
    static func set(_ elements: [UInt8]...) -> [UInt8] {
        tlv(0x31, elements.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 })
    }

    static func integer(_ value: Int) -> [UInt8] {
        precondition(value >= 0)
        var bytes: [UInt8] = []
        var remaining = value
        repeat {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        } while remaining > 0
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return tlv(0x02, bytes)
    }

    static func octetString(_ bytes: [UInt8]) -> [UInt8] { tlv(0x04, bytes) }

    static func null() -> [UInt8] { [0x05, 0x00] }

    static func bmpString(_ string: String) -> [UInt8] {
        tlv(0x1E, string.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
    }

    static func oid(_ dotted: String) -> [UInt8] {
        let arcs = dotted.split(separator: ".").map { UInt64($0)! }
        var bytes = base128(arcs[0] * 40 + arcs[1])
        for arc in arcs.dropFirst(2) { bytes += base128(arc) }
        return tlv(0x06, bytes)
    }

    /// [n] EXPLICIT (constructed, context-specific).
    static func explicit(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { tlv(0xA0 | tag, content) }

    /// [n] IMPLICIT primitive (context-specific), e.g. EncryptedContentInfo.encryptedContent.
    static func implicitPrimitive(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { tlv(0x80 | tag, content) }

    private static func length(_ count: Int) -> [UInt8] {
        guard count >= 0x80 else { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var remaining = count
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    private static func base128(_ value: UInt64) -> [UInt8] {
        var bytes = [UInt8(value & 0x7F)]
        var remaining = value >> 7
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0x7F) | 0x80, at: 0)
            remaining >>= 7
        }
        return bytes
    }
}
