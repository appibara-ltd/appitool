import Crypto
import Foundation
import SwiftASN1
import X509

/// A compiled code requirement (`0xfade0c00`), as `csreq` writes it, and an evaluator for the
/// clauses Xcode and App Store signing emit. Unsupported clauses evaluate to "unknown"; the
/// caller then reports the requirement as not fully evaluated instead of passing it.
public indirect enum Requirement: Equatable, Sendable {
    public enum Match: Equatable, Sendable {
        case exists
        case absent
        case equal(String)
        case contains(String)
        case beginsWith(String)
        case endsWith(String)
        /// A comparison this evaluator does not implement (numeric or date matches).
        case unsupported(UInt32)
    }

    case constant(Bool)
    case identifier(String)
    case anchorApple
    case anchorAppleGeneric
    case anchorHash(slot: Int32, hash: Data)
    case infoKeyValue(key: String, value: String)
    case infoKeyField(key: String, match: Match)
    case and(Requirement, Requirement)
    case or(Requirement, Requirement)
    case not(Requirement)
    case cdhash(Data)
    case certificateField(slot: Int32, field: String, match: Match)
    case certificateGeneric(slot: Int32, oid: Data, match: Match)
    case certificatePolicy(slot: Int32, oid: Data, match: Match)
    case entitlementField(key: String, match: Match)
    case platform(Int32)
    /// A clause that parses but is not evaluated here (named anchors, trust settings, notarization).
    case unsupported(String)

    /// The designated requirement (type 3) in a requirements set blob (`0xfade0c01`), or nil.
    /// Throws when a requirement is present but cannot be parsed.
    public static func designated(inSet blob: Data) throws -> Requirement? {
        let reader = ByteReader(blob)
        guard reader.u32be(0) == 0xFADE_0C01 else { return nil }
        let count = Int(reader.u32be(8))
        for index in 0..<min(count, 16) {
            let type = reader.u32be(12 + index * 8)
            let offset = Int(reader.u32be(16 + index * 8))
            guard type == 3 else { continue }
            let length = Int(reader.u32be(offset + 4))
            return try parse(reader.slice(offset, length))
        }
        return nil
    }

    public struct ParseError: Error, Equatable {
        public let reason: String
    }

    /// Parses one requirement blob (`0xfade0c00`, kind 1: expression).
    public static func parse(_ blob: Data) throws -> Requirement {
        let reader = ByteReader(blob)
        guard reader.u32be(0) == 0xFADE_0C00, reader.u32be(8) == 1 else {
            throw ParseError(reason: "not a requirement expression")
        }
        var cursor = Cursor(reader: reader, offset: 12, end: min(Int(reader.u32be(4)), blob.count))
        return try cursor.expression(depth: 0)
    }

    struct Cursor {
        let reader: ByteReader
        var offset: Int
        let end: Int

        mutating func u32() throws -> UInt32 {
            guard offset + 4 <= end else { throw ParseError(reason: "truncated requirement") }
            defer { offset += 4 }
            return reader.u32be(offset)
        }

        mutating func i32() throws -> Int32 { try Int32(bitPattern: u32()) }

        mutating func data() throws -> Data {
            let length = try Int(u32())
            guard length >= 0, offset + length <= end else { throw ParseError(reason: "truncated requirement") }
            let value = reader.slice(offset, length)
            offset += (length + 3) & ~3
            return value
        }

        mutating func string() throws -> String { try String(decoding: data(), as: UTF8.self) }

        mutating func match() throws -> Match {
            let op = try u32()
            switch op {
            case 0: return .exists
            case 14: return .absent
            case 1: return try .equal(string())
            case 2: return try .contains(string())
            case 3: return try .beginsWith(string())
            case 4: return try .endsWith(string())
            case 5, 6, 7, 8:
                _ = try data()
                return .unsupported(op)
            default:
                // Date matches carry a timestamp whose layout this reader does not take apart.
                throw ParseError(reason: "unsupported match operation \(op)")
            }
        }

        mutating func expression(depth: Int) throws -> Requirement {
            guard depth < 64 else { throw ParseError(reason: "requirement nests too deeply") }
            let raw = try u32()
            let op = raw & 0x00FF_FFFF
            switch op {
            case 0: return .constant(false)
            case 1: return .constant(true)
            case 2: return try .identifier(string())
            case 3: return .anchorApple
            case 4:
                let slot = try i32()
                return try .anchorHash(slot: slot, hash: data())
            case 5:
                let key = try string()
                return try .infoKeyValue(key: key, value: string())
            case 6:
                let left = try expression(depth: depth + 1)
                return try .and(left, expression(depth: depth + 1))
            case 7:
                let left = try expression(depth: depth + 1)
                return try .or(left, expression(depth: depth + 1))
            case 8: return try .cdhash(data())
            case 9: return try .not(expression(depth: depth + 1))
            case 10:
                let key = try string()
                return try .infoKeyField(key: key, match: match())
            case 11:
                let slot = try i32()
                let field = try string()
                return try .certificateField(slot: slot, field: field, match: match())
            case 12:
                _ = try i32()
                return .unsupported("certificate trusted")
            case 13: return .unsupported("certificate trusted")
            case 14:
                let slot = try i32()
                let oid = try data()
                return try .certificateGeneric(slot: slot, oid: oid, match: match())
            case 15: return .anchorAppleGeneric
            case 16:
                let key = try string()
                return try .entitlementField(key: key, match: match())
            case 17:
                let slot = try i32()
                let oid = try data()
                return try .certificatePolicy(slot: slot, oid: oid, match: match())
            case 18:
                let name = try string()
                return .unsupported("anchor apple " + name)
            case 19:
                let name = try string()
                return .unsupported("named code " + name)
            case 20: return try .platform(i32())
            case 21: return .unsupported("notarized")
            case 23: return .unsupported("legacy Developer ID")
            default:
                throw ParseError(reason: "unsupported requirement operation \(op)")
            }
        }
    }

    // MARK: Evaluation

    /// What a requirement is checked against.
    public struct Context {
        public var identifier: String
        public var cdhashes: [Data]
        public var platform: UInt8
        public var info: [String: Any]
        public var entitlements: [String: Any]
        public var trust: SignatureTrust?
    }

    /// Three-valued result: nil means "could not be evaluated".
    public func evaluate(_ context: Context) -> Bool? {
        switch self {
        case .constant(let value):
            return value
        case .identifier(let identifier):
            return context.identifier == identifier
        case .anchorApple:
            return context.trust?.anchoredToAppleRoot ?? false
        case .anchorAppleGeneric:
            return context.trust?.anchoredToApple ?? false
        case .anchorHash(let slot, let hash):
            guard let der = Requirement.certificateDER(slot, context.trust) else { return false }
            return Data(Insecure.SHA1.hash(data: der)) == hash
        case .infoKeyValue(let key, let value):
            return (context.info[key] as? String) == value
        case .infoKeyField(let key, let match):
            return Requirement.apply(match, to: context.info[key].flatMap(Requirement.text))
        case .and(let left, let right):
            let l = left.evaluate(context)
            if l == false { return false }
            let r = right.evaluate(context)
            if r == false { return false }
            return l == true && r == true ? true : nil
        case .or(let left, let right):
            let l = left.evaluate(context)
            if l == true { return true }
            let r = right.evaluate(context)
            if r == true { return true }
            return l == false && r == false ? false : nil
        case .not(let inner):
            return inner.evaluate(context).map { !$0 }
        case .cdhash(let hash):
            return context.cdhashes.contains(hash.prefix(20))
        case .certificateField(let slot, let field, let match):
            guard let certificate = Requirement.certificate(slot, context.trust) else {
                return Requirement.apply(match, to: nil)
            }
            guard let values = Requirement.fieldValues(certificate, field) else { return nil }
            if case .absent = match { return values.isEmpty }
            if case .exists = match { return !values.isEmpty }
            if values.isEmpty { return Requirement.apply(match, to: nil) }
            let results = values.map { Requirement.apply(match, to: $0) }
            if results.contains(true) { return true }
            return results.contains(where: { $0 == nil }) ? nil : false
        case .certificateGeneric(let slot, let oid, let match):
            guard let certificate = Requirement.certificate(slot, context.trust) else {
                return Requirement.apply(match, to: nil)
            }
            guard let wanted = Requirement.objectIdentifier(oid) else { return nil }
            let present = certificate.extensions.contains { $0.oid == wanted }
            switch match {
            case .exists: return present
            case .absent: return !present
            default: return nil
            }
        case .certificatePolicy:
            return nil
        case .entitlementField(let key, let match):
            let value = context.entitlements[key]
            switch match {
            case .exists: return value != nil
            case .absent: return value == nil
            default: return Requirement.apply(match, to: value.flatMap(Requirement.text))
            }
        case .platform(let value):
            return Int32(context.platform) == value
        case .unsupported:
            return nil
        }
    }

    static func text(_ value: Any) -> String? {
        PlistValue.kind(value) == .string ? value as? String : nil
    }

    static func apply(_ match: Match, to value: String?) -> Bool? {
        switch match {
        case .exists: return value != nil
        case .absent: return value == nil
        case .equal(let expected): return value.map { $0 == expected } ?? false
        case .contains(let expected): return value.map { $0.contains(expected) } ?? false
        case .beginsWith(let expected): return value.map { $0.hasPrefix(expected) } ?? false
        case .endsWith(let expected): return value.map { $0.hasSuffix(expected) } ?? false
        case .unsupported: return nil
        }
    }

    /// Slot 0 is the leaf, positive slots count up from it, -1 is the anchor and lower slots count down from it.
    static func index(_ slot: Int32, count: Int) -> Int? {
        let index = slot >= 0 ? Int(slot) : count + Int(slot)
        return index >= 0 && index < count ? index : nil
    }

    static func certificate(_ slot: Int32, _ trust: SignatureTrust?) -> Certificate? {
        guard let trust, let index = index(slot, count: trust.chain.count) else { return nil }
        return trust.chain[index]
    }

    static func certificateDER(_ slot: Int32, _ trust: SignatureTrust?) -> [UInt8]? {
        guard let trust, let index = index(slot, count: trust.chainDER.count) else { return nil }
        return trust.chainDER[index]
    }

    static let subjectFields: [String: ASN1ObjectIdentifier] = [
        "CN": [2, 5, 4, 3], "C": [2, 5, 4, 6], "L": [2, 5, 4, 7], "ST": [2, 5, 4, 8], "STREET": [2, 5, 4, 9],
        "O": [2, 5, 4, 10], "OU": [2, 5, 4, 11], "UID": [0, 9, 2342, 19_200_300, 100, 1, 1],
        "emailAddress": [1, 2, 840, 113_549, 1, 9, 1], "D": [2, 5, 4, 13],
    ]

    /// Every value of `subject.X` / `issuer.X` in the certificate, or nil for a field this evaluator does not know.
    static func fieldValues(_ certificate: Certificate, _ field: String) -> [String]? {
        let parts = field.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, let oid = subjectFields[parts[1]] else { return nil }
        let name: DistinguishedName
        switch parts[0] {
        case "subject": name = certificate.subject
        case "issuer": name = certificate.issuer
        default: return nil
        }
        return name.flatMap { $0 }.filter { $0.type == oid }.map { String($0.value) ?? $0.value.description }
    }

    /// The OID whose DER content bytes are `bytes`.
    static func objectIdentifier(_ bytes: Data) -> ASN1ObjectIdentifier? {
        guard bytes.count < 128 else { return nil }
        return try? ASN1ObjectIdentifier(derEncoded: [0x06, UInt8(bytes.count)] + Array(bytes))
    }
}

/// Builds requirement blobs: the inverse of `Requirement.parse`, for tests and synthetic signatures.
public enum RequirementEncoder {
    public static func blob(_ requirement: Requirement) -> Data {
        var body = Data()
        encode(requirement, into: &body)
        var out = Data()
        append(0xFADE_0C00, &out)
        append(UInt32(12 + body.count), &out)
        append(1, &out)
        out.append(body)
        return out
    }

    /// A requirements set holding one designated requirement.
    public static func designatedSet(_ requirement: Requirement) -> Data {
        let encoded = blob(requirement)
        var out = Data()
        append(0xFADE_0C01, &out)
        append(UInt32(20 + encoded.count), &out)
        append(1, &out)
        append(3, &out)
        append(20, &out)
        out.append(encoded)
        return out
    }

    static func append(_ value: UInt32, _ data: inout Data) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }

    static func append(data value: Data, _ out: inout Data) {
        append(UInt32(value.count), &out)
        out.append(value)
        while out.count % 4 != 0 { out.append(0) }
    }

    static func append(string value: String, _ out: inout Data) {
        append(data: Data(value.utf8), &out)
    }

    static func append(match: Requirement.Match, _ out: inout Data) {
        switch match {
        case .exists: append(0, &out)
        case .absent: append(14, &out)
        case .equal(let value): append(1, &out); append(string: value, &out)
        case .contains(let value): append(2, &out); append(string: value, &out)
        case .beginsWith(let value): append(3, &out); append(string: value, &out)
        case .endsWith(let value): append(4, &out); append(string: value, &out)
        case .unsupported(let op): append(op, &out); append(data: Data(), &out)
        }
    }

    static func encode(_ requirement: Requirement, into out: inout Data) {
        switch requirement {
        case .constant(let value): append(value ? 1 : 0, &out)
        case .identifier(let value): append(2, &out); append(string: value, &out)
        case .anchorApple: append(3, &out)
        case .anchorHash(let slot, let hash): append(4, &out); append(UInt32(bitPattern: slot), &out); append(data: hash, &out)
        case .infoKeyValue(let key, let value): append(5, &out); append(string: key, &out); append(string: value, &out)
        case .and(let left, let right): append(6, &out); encode(left, into: &out); encode(right, into: &out)
        case .or(let left, let right): append(7, &out); encode(left, into: &out); encode(right, into: &out)
        case .cdhash(let hash): append(8, &out); append(data: hash, &out)
        case .not(let inner): append(9, &out); encode(inner, into: &out)
        case .infoKeyField(let key, let match): append(10, &out); append(string: key, &out); append(match: match, &out)
        case .certificateField(let slot, let field, let match):
            append(11, &out); append(UInt32(bitPattern: slot), &out); append(string: field, &out); append(match: match, &out)
        case .certificateGeneric(let slot, let oid, let match):
            append(14, &out); append(UInt32(bitPattern: slot), &out); append(data: oid, &out); append(match: match, &out)
        case .anchorAppleGeneric: append(15, &out)
        case .entitlementField(let key, let match): append(16, &out); append(string: key, &out); append(match: match, &out)
        case .certificatePolicy(let slot, let oid, let match):
            append(17, &out); append(UInt32(bitPattern: slot), &out); append(data: oid, &out); append(match: match, &out)
        case .platform(let value): append(20, &out); append(UInt32(bitPattern: value), &out)
        case .unsupported: append(21, &out)
        }
    }

    /// DER content bytes of a dotted OID, as `certificate N[field.…]` stores it.
    public static func oidBytes(_ dotted: String) -> Data {
        let arcs = dotted.split(separator: ".").compactMap { UInt64($0) }
        guard arcs.count >= 2 else { return Data() }
        var out = [UInt8(arcs[0] * 40 + arcs[1])]
        for arc in arcs.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(arc & 0x7F)]
            var value = arc >> 7
            while value > 0 {
                chunk.insert(UInt8(value & 0x7F) | 0x80, at: 0)
                value >>= 7
            }
            out += chunk
        }
        return Data(out)
    }
}
