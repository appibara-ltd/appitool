import Crypto
import Foundation
import SwiftASN1
import X509

/// The anchors a signature may chain to. `anchor apple` is satisfied by `appleRoot`,
/// `anchor apple generic` by any of `appleGeneric`.
public struct TrustAnchors: Sendable {
    public var appleRoot: [Certificate]
    public var appleGeneric: [Certificate]

    public init(appleRoot: [Certificate], appleGeneric: [Certificate]) {
        self.appleRoot = appleRoot
        self.appleGeneric = appleGeneric
    }

    /// Apple's published roots.
    public static let apple = TrustAnchors(appleRoot: AppleRoots.appleRoot, appleGeneric: AppleRoots.all)
}

/// What a CMS signature over a CodeDirectory establishes: who signed, through which chain,
/// and whether that chain ends at an Apple root.
public struct SignatureTrust: Sendable {
    /// Leaf first; the last element is the anchor (an Apple root, or a self-signed certificate).
    public let chain: [Certificate]
    /// DER of each certificate in `chain`, for `certificate N = H"…"` hashes.
    public let chainDER: [[UInt8]]
    /// The chain ends at Apple Root CA.
    public let anchoredToAppleRoot: Bool
    /// The chain ends at any Apple root.
    public let anchoredToApple: Bool
    /// When the signer says it signed (signed attribute), used as the validity time.
    public let signingTime: Date?

    public var leaf: Certificate? { chain.first }
}

/// Reads the CMS blob of a code signature (detached SignedData over the first CodeDirectory),
/// checks the signer's signature and builds the certificate chain. Synchronous, no network.
enum CMSVerifier {
    enum Failure: Error, Equatable {
        case malformed(String)
        case badSignature(String)
    }

    // OIDs used below.
    static let dataOID: ASN1ObjectIdentifier = [1, 2, 840, 113_549, 1, 7, 1]
    static let signedDataOID: ASN1ObjectIdentifier = [1, 2, 840, 113_549, 1, 7, 2]
    static let messageDigestOID: ASN1ObjectIdentifier = [1, 2, 840, 113_549, 1, 9, 4]
    static let signingTimeOID: ASN1ObjectIdentifier = [1, 2, 840, 113_549, 1, 9, 5]
    /// Apple's CDHashes attribute: a plist `{cdhashes: [Data]}` binding every CodeDirectory.
    static let cdHashesOID: ASN1ObjectIdentifier = [1, 2, 840, 113_635, 100, 9, 1]

    struct Parsed {
        var encapsulatedContent: [UInt8]?
        var certificates: [(Certificate, [UInt8])] = []
        var signerIssuer: DistinguishedName?
        var signerSerial: ArraySlice<UInt8>?
        var signerKeyIdentifier: ArraySlice<UInt8>?
        var digestAlgorithm: ASN1ObjectIdentifier?
        var signedAttributes: [UInt8]?
        var messageDigest: [UInt8]?
        var signingTime: Date?
        var cdHashes: [Data]?
        var signatureAlgorithm: ASN1ObjectIdentifier?
        var signature: [UInt8] = []
    }

    /// Verifies `cms` over `codeDirectory` and returns the trust it establishes.
    /// `codeDirectories` are every CodeDirectory's cdhash, checked against Apple's CDHashes attribute.
    static func verify(cms: Data, codeDirectory: Data, cdhashes: [Data], anchors: TrustAnchors, now: Date) throws -> SignatureTrust {
        let parsed = try parse(cms)
        guard let signer = signer(in: parsed) else { throw Failure.malformed("signing certificate not found in the CMS signature") }
        guard let digestOID = parsed.digestAlgorithm, let digest = digest(Array(codeDirectory), oid: digestOID) else {
            throw Failure.malformed("unsupported CMS digest algorithm")
        }
        guard let algorithm = signatureAlgorithm(parsed.signatureAlgorithm, digest: digestOID) else {
            throw Failure.malformed("unsupported CMS signature algorithm")
        }
        let signedBytes: [UInt8]
        if let attributes = parsed.signedAttributes {
            guard let messageDigest = parsed.messageDigest, messageDigest == digest else {
                throw Failure.badSignature("CMS message digest does not match the CodeDirectory")
            }
            signedBytes = attributes
        } else {
            signedBytes = Array(codeDirectory)
        }
        guard signer.0.publicKey.isValidSignature(parsed.signature, for: signedBytes, signatureAlgorithm: algorithm) else {
            throw Failure.badSignature("CMS signature does not verify")
        }
        if let listed = parsed.cdHashes {
            for hash in cdhashes where !listed.contains(hash) {
                throw Failure.badSignature("a CodeDirectory is not bound by the CMS signature")
            }
        }

        let time = parsed.signingTime ?? now
        let pool = parsed.certificates
        let built = chain(leaf: signer, pool: pool, anchors: anchors.appleGeneric, at: time)
        let anchor = built.last?.0
        let isAppleGeneric = anchor.map { root in anchors.appleGeneric.contains(root) } ?? false
        let isAppleRoot = anchor.map { root in anchors.appleRoot.contains(root) } ?? false
        return SignatureTrust(
            chain: built.map(\.0),
            chainDER: built.map(\.1),
            anchoredToAppleRoot: isAppleRoot && built.count > 1,
            anchoredToApple: isAppleGeneric && built.count > 1,
            signingTime: parsed.signingTime
        )
    }

    /// Verifies an attached (encapsulated) CMS SignedData blob (such as `embedded.mobileprovision`)
    /// and returns its verified payload plus the signer's trust chain.
    static func verifyEncapsulated(cms: Data, anchors: TrustAnchors, now: Date) throws -> (content: Data, trust: SignatureTrust) {
        let parsed = try parse(cms)
        guard let content = parsed.encapsulatedContent, !content.isEmpty else {
            throw Failure.malformed("CMS signature has no encapsulated content")
        }
        guard let signer = signer(in: parsed) else {
            throw Failure.malformed("signing certificate not found in the CMS signature")
        }
        guard let digestOID = parsed.digestAlgorithm, let digest = digest(content, oid: digestOID) else {
            throw Failure.malformed("unsupported CMS digest algorithm")
        }
        guard let algorithm = signatureAlgorithm(parsed.signatureAlgorithm, digest: digestOID) else {
            throw Failure.malformed("unsupported CMS signature algorithm")
        }
        let signedBytes: [UInt8]
        if let attributes = parsed.signedAttributes {
            guard let messageDigest = parsed.messageDigest, messageDigest == digest else {
                throw Failure.badSignature("CMS message digest does not match the encapsulated content")
            }
            signedBytes = attributes
        } else {
            signedBytes = content
        }
        guard signer.0.publicKey.isValidSignature(parsed.signature, for: signedBytes, signatureAlgorithm: algorithm) else {
            throw Failure.badSignature("CMS signature does not verify")
        }
        let time = parsed.signingTime ?? now
        let built = chain(leaf: signer, pool: parsed.certificates, anchors: anchors.appleGeneric, at: time)
        let anchor = built.last?.0
        let isAppleGeneric = anchor.map { root in anchors.appleGeneric.contains(root) } ?? false
        let isAppleRoot = anchor.map { root in anchors.appleRoot.contains(root) } ?? false
        let trust = SignatureTrust(
            chain: built.map(\.0),
            chainDER: built.map(\.1),
            anchoredToAppleRoot: isAppleRoot && built.count > 1,
            anchoredToApple: isAppleGeneric && built.count > 1,
            signingTime: parsed.signingTime
        )
        return (Data(content), trust)
    }

    // MARK: Chain

    /// Leaf to anchor, each certificate signed by the next and valid at `time`. Stops at an anchor,
    /// at a self-signed certificate, or where no issuer verifies (an incomplete chain).
    static func chain(leaf: (Certificate, [UInt8]), pool: [(Certificate, [UInt8])], anchors: [Certificate], at time: Date) -> [(Certificate, [UInt8])] {
        var chain = [leaf]
        guard valid(leaf.0, at: time) else { return [] }
        let anchorPool = anchors.map { ($0, der($0)) }
        while chain.count < 8 {
            let current = chain[chain.count - 1].0
            if anchors.contains(current) { return chain }
            if current.issuer == current.subject, current.publicKey.isValidSignature(current.signature, for: current) {
                return chain
            }
            let candidates = anchorPool + pool
            guard let issuer = candidates.first(where: { candidate in
                candidate.0 != current
                    && candidate.0.subject == current.issuer
                    && isCertificateAuthority(candidate.0)
                    && valid(candidate.0, at: time)
                    && candidate.0.publicKey.isValidSignature(current.signature, for: current)
            }) else { return chain }
            chain.append(issuer)
        }
        return chain
    }

    static func valid(_ certificate: Certificate, at time: Date) -> Bool {
        certificate.notValidBefore <= time && time <= certificate.notValidAfter
    }

    static func isCertificateAuthority(_ certificate: Certificate) -> Bool {
        guard let constraints = try? certificate.extensions.basicConstraints else { return false }
        if case .isCertificateAuthority = constraints { return true }
        return false
    }

    static func der(_ certificate: Certificate) -> [UInt8] {
        var serializer = DER.Serializer()
        guard (try? serializer.serialize(certificate)) != nil else { return [] }
        return serializer.serializedBytes
    }

    static func signer(in parsed: Parsed) -> (Certificate, [UInt8])? {
        parsed.certificates.first { entry in
            let certificate = entry.0
            if let serial = parsed.signerSerial {
                return stripLeadingZero(certificate.serialNumber.bytes).elementsEqual(serial)
                    && (parsed.signerIssuer.map { $0 == certificate.issuer } ?? true)
            }
            if let identifier = parsed.signerKeyIdentifier,
               let subjectKey = try? certificate.extensions.subjectKeyIdentifier {
                return subjectKey.keyIdentifier.elementsEqual(identifier)
            }
            return false
        }
    }

    // MARK: Algorithms

    static let sha1: ASN1ObjectIdentifier = [1, 3, 14, 3, 2, 26]
    static let sha256: ASN1ObjectIdentifier = [2, 16, 840, 1, 101, 3, 4, 2, 1]
    static let sha384: ASN1ObjectIdentifier = [2, 16, 840, 1, 101, 3, 4, 2, 2]
    static let sha512: ASN1ObjectIdentifier = [2, 16, 840, 1, 101, 3, 4, 2, 3]

    static func digest(_ bytes: [UInt8], oid: ASN1ObjectIdentifier) -> [UInt8]? {
        switch oid {
        case sha1: return Array(Insecure.SHA1.hash(data: bytes))
        case sha256: return Array(SHA256.hash(data: bytes))
        case sha384: return Array(SHA384.hash(data: bytes))
        case sha512: return Array(SHA512.hash(data: bytes))
        default: return nil
        }
    }

    static func signatureAlgorithm(_ oid: ASN1ObjectIdentifier?, digest: ASN1ObjectIdentifier) -> Certificate.SignatureAlgorithm? {
        let rsaEncryption: ASN1ObjectIdentifier = [1, 2, 840, 113_549, 1, 1, 1]
        let ecPublicKey: ASN1ObjectIdentifier = [1, 2, 840, 10045, 2, 1]
        guard let oid else { return nil }
        switch oid {
        case [1, 2, 840, 113_549, 1, 1, 5]: return .sha1WithRSAEncryption
        case [1, 2, 840, 113_549, 1, 1, 11]: return .sha256WithRSAEncryption
        case [1, 2, 840, 113_549, 1, 1, 12]: return .sha384WithRSAEncryption
        case [1, 2, 840, 113_549, 1, 1, 13]: return .sha512WithRSAEncryption
        case [1, 2, 840, 10045, 4, 3, 2]: return .ecdsaWithSHA256
        case [1, 2, 840, 10045, 4, 3, 3]: return .ecdsaWithSHA384
        case [1, 2, 840, 10045, 4, 3, 4]: return .ecdsaWithSHA512
        case [1, 3, 101, 112]: return .ed25519
        case rsaEncryption:
            switch digest {
            case sha1: return .sha1WithRSAEncryption
            case sha256: return .sha256WithRSAEncryption
            case sha384: return .sha384WithRSAEncryption
            case sha512: return .sha512WithRSAEncryption
            default: return nil
            }
        case ecPublicKey:
            switch digest {
            case sha256: return .ecdsaWithSHA256
            case sha384: return .ecdsaWithSHA384
            case sha512: return .ecdsaWithSHA512
            default: return nil
            }
        default:
            return nil
        }
    }

    // MARK: Parsing

    static func children(_ node: ASN1Node) -> [ASN1Node] {
        if case .constructed(let collection) = node.content { return Array(collection) }
        return []
    }

    static func primitive(_ node: ASN1Node) -> ArraySlice<UInt8>? {
        if case .primitive(let bytes) = node.content { return bytes }
        // A BER constructed OCTET STRING: the concatenation of its parts.
        let parts = children(node).compactMap(primitive)
        return parts.isEmpty ? nil : ArraySlice(parts.flatMap { $0 })
    }

    static func isContext(_ node: ASN1Node, _ number: UInt) -> Bool {
        node.identifier.tagClass == .contextSpecific && node.identifier.tagNumber == number
    }

    /// The first TLV of `bytes`: the CMS blob may be followed by zero padding.
    static func firstElement(_ bytes: [UInt8]) -> [UInt8] {
        guard bytes.count >= 2 else { return bytes }
        let lengthByte = bytes[1]
        if lengthByte == 0x80 { return bytes }  // indefinite length: let the BER parser find the end
        var length = 0
        var header = 2
        if lengthByte & 0x80 == 0 {
            length = Int(lengthByte)
        } else {
            let count = Int(lengthByte & 0x7F)
            guard count <= 4, bytes.count >= 2 + count else { return bytes }
            for index in 0..<count { length = length << 8 | Int(bytes[2 + index]) }
            header += count
        }
        guard header + length <= bytes.count else { return bytes }
        return Array(bytes[0..<header + length])
    }

    static func parse(_ cms: Data) throws -> Parsed {
        let root: ASN1Node
        do {
            root = try BER.parse(firstElement(Array(cms)))
        } catch {
            throw Failure.malformed("CMS signature is not valid BER")
        }
        let info = children(root)
        guard info.count >= 2, (try? ASN1ObjectIdentifier(derEncoded: info[0])) == signedDataOID,
              isContext(info[1], 0), let signedData = children(info[1]).first
        else { throw Failure.malformed("CMS signature is not SignedData") }

        var parsed = Parsed()
        var signerInfos: [ASN1Node] = []
        for node in children(signedData) {
            if node.identifier == .sequence {
                let encap = children(node)
                if encap.count >= 2,
                   (try? ASN1ObjectIdentifier(derEncoded: encap[0])) == dataOID,
                   isContext(encap[1], 0),
                   let octet = children(encap[1]).first,
                   let bytes = primitive(octet) {
                    parsed.encapsulatedContent = Array(bytes)
                }
            } else if isContext(node, 0) {
                for certificate in children(node) {
                    let bytes = Array(certificate.encodedBytes)
                    if let parsedCertificate = try? Certificate(derEncoded: bytes) {
                        parsed.certificates.append((parsedCertificate, bytes))
                    }
                }
            } else if node.identifier == .set {
                signerInfos = children(node)
            }
        }
        // The last SET is signerInfos (digestAlgorithms is the first).
        guard signerInfos.count == 1, let signerInfo = signerInfos.first else {
            throw Failure.malformed("CMS signature must have exactly one signer")
        }
        let fields = children(signerInfo)
        guard fields.count >= 5 else { throw Failure.malformed("CMS signer info is incomplete") }

        // sid: issuerAndSerialNumber, or [0] subjectKeyIdentifier.
        let sid = fields[1]
        if isContext(sid, 0) {
            parsed.signerKeyIdentifier = primitive(sid)
        } else {
            let parts = children(sid)
            if parts.count == 2 {
                parsed.signerIssuer = try? DistinguishedName(derEncoded: parts[0])
                parsed.signerSerial = primitive(parts[1]).map(stripLeadingZero)
            }
        }
        parsed.digestAlgorithm = children(fields[2]).first.flatMap { try? ASN1ObjectIdentifier(derEncoded: $0) }

        var index = 3
        if isContext(fields[index], 0) {
            let attributes = fields[index]
            // Signed over the DER SET OF: the implicit [0] tag becomes a SET tag.
            var bytes = Array(attributes.encodedBytes)
            bytes[0] = 0x31
            parsed.signedAttributes = bytes
            for attribute in children(attributes) {
                let parts = children(attribute)
                guard parts.count == 2, let oid = try? ASN1ObjectIdentifier(derEncoded: parts[0]),
                      let value = children(parts[1]).first else { continue }
                switch oid {
                case messageDigestOID:
                    parsed.messageDigest = primitive(value).map(Array.init)
                case signingTimeOID:
                    parsed.signingTime = date(value)
                case cdHashesOID:
                    if let data = primitive(value),
                       let plist = try? PropertyListSerialization.propertyList(from: Data(data), options: [], format: nil) as? [String: Any] {
                        parsed.cdHashes = (plist["cdhashes"] as? [Data])?.map { $0.prefix(20) }
                    }
                default:
                    break
                }
            }
            index += 1
        }
        guard index + 1 < fields.count else { throw Failure.malformed("CMS signer info is incomplete") }
        parsed.signatureAlgorithm = children(fields[index]).first.flatMap { try? ASN1ObjectIdentifier(derEncoded: $0) }
        parsed.signature = primitive(fields[index + 1]).map(Array.init) ?? []
        return parsed
    }

    static func stripLeadingZero(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var value = bytes
        while value.count > 1, value.first == 0 { value = value.dropFirst() }
        return value
    }

    /// UTCTime or GeneralizedTime.
    static func date(_ node: ASN1Node) -> Date? {
        var components = DateComponents()
        components.timeZone = TimeZone(identifier: "UTC")
        if let time = try? UTCTime(derEncoded: node) {
            components.year = time.year; components.month = time.month; components.day = time.day
            components.hour = time.hours; components.minute = time.minutes; components.second = time.seconds
        } else if let time = try? GeneralizedTime(derEncoded: node) {
            components.year = time.year; components.month = time.month; components.day = time.day
            components.hour = time.hours; components.minute = time.minutes; components.second = time.seconds
        } else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: components)
    }
}
