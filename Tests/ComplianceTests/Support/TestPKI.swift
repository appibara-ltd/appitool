import Crypto
import Foundation
@_spi(CMS) import X509
@testable import Compliance

/// A throwaway three-level chain shaped like Apple's (root → "WWDR" intermediate → developer
/// leaf with Apple's critical extension), with keys, for CMS-signed synthetic bundles.
struct TestPKI {
    let rootKey = P256.Signing.PrivateKey()
    let intermediateKey = P256.Signing.PrivateKey()
    let leafKey = P256.Signing.PrivateKey()
    let root: Certificate
    let intermediate: Certificate
    let leaf: Certificate

    static let appleDeveloperOID = "1.2.840.113635.100.6.1.2"
    static let wwdrOID = "1.2.840.113635.100.6.2.1"

    init(team: String = "TEAM123", leafName: String = "Apple Development: Test Person (ABC123)", leafNotAfter: Date? = nil) throws {
        let now = Date()
        let rootName = try DistinguishedName {
            CommonName("Test Root CA")
            OrganizationName("Test")
        }
        let intermediateName = try DistinguishedName {
            CommonName("Test Worldwide Developer Relations")
            OrganizationalUnitName("G9")
            OrganizationName("Test")
        }
        let leafSubject = try DistinguishedName {
            CommonName(leafName)
            OrganizationalUnitName(team)
            OrganizationName("Test Person")
        }
        root = try Certificate(
            version: .v3,
            serialNumber: .init(),
            publicKey: .init(rootKey.publicKey),
            notValidBefore: now - 86_400,
            notValidAfter: now + 86_400 * 3650,
            issuer: rootName,
            subject: rootName,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
                Critical(KeyUsage(keyCertSign: true, cRLSign: true))
            },
            issuerPrivateKey: .init(rootKey)
        )
        intermediate = try Certificate(
            version: .v3,
            serialNumber: .init(),
            publicKey: .init(intermediateKey.publicKey),
            notValidBefore: now - 86_400,
            notValidAfter: now + 86_400 * 1825,
            issuer: rootName,
            subject: intermediateName,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                Critical(KeyUsage(keyCertSign: true, cRLSign: true))
                Certificate.Extension(oid: [1, 2, 840, 113_635, 100, 6, 2, 1], critical: false, value: [0x05, 0x00])
            },
            issuerPrivateKey: .init(rootKey)
        )
        leaf = try Certificate(
            version: .v3,
            serialNumber: .init(),
            publicKey: .init(leafKey.publicKey),
            notValidBefore: now - 86_400,
            notValidAfter: leafNotAfter ?? now + 86_400 * 365,
            issuer: intermediateName,
            subject: leafSubject,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                Certificate.Extension(oid: [1, 2, 840, 113_635, 100, 6, 1, 2], critical: true, value: [0x05, 0x00])
            },
            issuerPrivateKey: .init(intermediateKey)
        )
    }

    /// Anchors that treat this test root as Apple's.
    var anchors: TrustAnchors { TrustAnchors(appleRoot: [root], appleGeneric: [root]) }

    /// A detached CMS signature over a CodeDirectory, as codesign makes one.
    func sign(_ codeDirectory: Data, key: P256.Signing.PrivateKey? = nil, signingTime: Date = Date()) -> Data {
        let bytes = try? CMS.sign(
            codeDirectory,
            signatureAlgorithm: .ecdsaWithSHA256,
            additionalIntermediateCertificates: [intermediate],
            certificate: leaf,
            privateKey: .init(key ?? leafKey),
            signingTime: signingTime
        )
        return Data(bytes ?? [])
    }

    /// An attached CMS SignedData envelope carrying `content` (e.g. `embedded.mobileprovision`).
    func signEncapsulated(_ content: Data, key: P256.Signing.PrivateKey? = nil, signingTime: Date = Date()) -> Data {
        let bytes = try? CMS.sign(
            content,
            signatureAlgorithm: .ecdsaWithSHA256,
            additionalIntermediateCertificates: [intermediate],
            certificate: leaf,
            privateKey: .init(key ?? leafKey),
            signingTime: signingTime,
            detached: false
        )
        return Data(bytes ?? [])
    }

    /// The designated requirement Xcode writes for a development-signed app.
    static func xcodeRequirement(identifier: String, team: String = "TEAM123") -> Requirement {
        .and(
            .and(.identifier(identifier), .anchorAppleGeneric),
            .and(
                .certificateField(slot: 0, field: "subject.OU", match: .equal(team)),
                .and(
                    .certificateGeneric(slot: 0, oid: RequirementEncoder.oidBytes(appleDeveloperOID), match: .exists),
                    .certificateGeneric(slot: 1, oid: RequirementEncoder.oidBytes(wwdrOID), match: .exists)
                )
            )
        )
    }
}
