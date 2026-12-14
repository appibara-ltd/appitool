import Crypto
import Foundation

/// An embedded code signature: the superblob in `LC_CODE_SIGNATURE` and its parts.
public struct CodeSignature: Sendable {
    public struct CodeDirectory: Sendable {
        public let blob: Data
        public let version: UInt32
        public let hashType: UInt8
        public let hashSize: Int
        public let pageSizeLog2: UInt8
        /// The platform byte (0 for non-platform code).
        public let platform: UInt8
        public let codeLimit: UInt64
        public let identifier: String
        public let teamID: String?
        /// Special slot hashes by slot number (1 = Info.plist … 7 = DER entitlements).
        public let specialHashes: [Int: Data]
        public let codeHashes: [Data]

        /// The CodeDirectory's own hash; the cdhash is its first 20 bytes.
        public var fullHash: Data { CodeSignature.digest(blob, type: hashType) }
        public var cdhash: Data { fullHash.prefix(20) }
    }

    public static let slotInfoPlist = 1
    public static let slotRequirements = 2
    public static let slotResources = 3
    public static let slotEntitlements = 5
    public static let slotDEREntitlements = 7

    public let codeDirectories: [CodeDirectory]
    /// Blobs by slot type (0 CodeDirectory, 2 requirements, 5 entitlements, 7 DER entitlements, 0x10000 CMS).
    public let blobs: [UInt32: Data]

    /// XML entitlements (`codesign -d --entitlements :-`).
    public var entitlementsXML: Data? {
        guard let blob = blobs[UInt32(CodeSignature.slotEntitlements)], blob.count > 8 else { return nil }
        return blob.subdata(in: blob.startIndex + 8..<blob.endIndex)
    }

    public var entitlements: [String: Any]? {
        guard let xml = entitlementsXML else { return nil }
        return (try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil)) as? [String: Any]
    }

    /// The CMS signature blob, empty for an ad-hoc signature.
    public var cms: Data? {
        guard let blob = blobs[0x10000], blob.count > 8 else { return nil }
        return blob.subdata(in: blob.startIndex + 8..<blob.endIndex)
    }

    public init?(superblob: Data) {
        let reader = ByteReader(superblob)
        guard reader.u32be(0) == 0xFADE_0CC0 else { return nil }
        let length = Int(reader.u32be(4))
        let count = Int(reader.u32be(8))
        guard length <= superblob.count, count < 64 else { return nil }
        var blobs: [UInt32: Data] = [:]
        var directories: [CodeDirectory] = []
        for index in 0..<count {
            let type = reader.u32be(12 + index * 8)
            let offset = Int(reader.u32be(16 + index * 8))
            guard offset + 8 <= length else { continue }
            let blobLength = Int(reader.u32be(offset + 4))
            guard blobLength >= 8, offset + blobLength <= length else { continue }
            let blob = reader.slice(offset, blobLength)
            blobs[type] = blob
            if type == 0 || (type >= 0x1000 && type < 0x1005), let directory = CodeSignature.parseDirectory(blob) {
                directories.append(directory)
            }
        }
        guard !directories.isEmpty else { return nil }
        self.codeDirectories = directories
        self.blobs = blobs
    }

    static func parseDirectory(_ blob: Data) -> CodeDirectory? {
        let reader = ByteReader(blob)
        guard reader.u32be(0) == 0xFADE_0C02 else { return nil }
        let version = reader.u32be(8)
        let hashOffset = Int(reader.u32be(16))
        let identOffset = Int(reader.u32be(20))
        let specialCount = Int(reader.u32be(24))
        let codeCount = Int(reader.u32be(28))
        var codeLimit = UInt64(reader.u32be(32))
        let hashSize = Int(reader.u8(36))
        let hashType = reader.u8(37)
        let platform = reader.u8(38)
        let pageSize = reader.u8(39)
        var team: String?
        if version >= 0x20200 {
            let teamOffset = Int(reader.u32be(48))
            if teamOffset > 0 { team = reader.cString(teamOffset) }
        }
        if version >= 0x20300 {
            let limit64 = reader.u64be(56)
            if limit64 > 0 { codeLimit = limit64 }
        }
        guard hashSize > 0, hashOffset >= specialCount * hashSize, hashOffset + codeCount * hashSize <= blob.count else { return nil }
        var special: [Int: Data] = [:]
        for slot in 1...max(specialCount, 1) where slot <= specialCount {
            special[slot] = reader.slice(hashOffset - slot * hashSize, hashSize)
        }
        let code = (0..<codeCount).map { reader.slice(hashOffset + $0 * hashSize, hashSize) }
        return CodeDirectory(
            blob: blob,
            version: version,
            hashType: hashType,
            hashSize: hashSize,
            pageSizeLog2: pageSize,
            platform: platform,
            codeLimit: codeLimit,
            identifier: reader.cString(identOffset),
            teamID: team,
            specialHashes: special,
            codeHashes: code
        )
    }

    /// The hash a CodeDirectory of this type uses (1 SHA-1, 2 SHA-256, 3 SHA-256 truncated, 4 SHA-384).
    static func digest(_ data: Data, type: UInt8) -> Data {
        switch type {
        case 1: return Data(Insecure.SHA1.hash(data: data))
        case 3: return Data(SHA256.hash(data: data)).prefix(20)
        case 4: return Data(SHA384.hash(data: data))
        default: return Data(SHA256.hash(data: data))
        }
    }

    /// Reads the signature of a Mach-O's preferred slice.
    public static func read(_ macho: MachO) -> CodeSignature? {
        guard let slice = macho.preferred, let blob = macho.signatureBlob(slice) else { return nil }
        return CodeSignature(superblob: blob)
    }
}
