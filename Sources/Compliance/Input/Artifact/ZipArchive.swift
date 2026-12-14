import CStb
import Foundation

/// A read-only ZIP reader for IPAs: the end-of-central-directory record (with the ZIP64
/// locator), the central directory, and stored or deflated entries. Deflate goes through stb's
/// zlib decoder, so no zlib dependency is needed. Every entry's CRC is checked.
public struct ZipArchive: Sendable {
    public struct Entry: Sendable, Equatable {
        public let name: String
        public let method: UInt16
        public let flags: UInt16
        public let crc32: UInt32
        public let compressedSize: UInt64
        public let uncompressedSize: UInt64
        public let localHeaderOffset: UInt64
        /// Upper 16 bits of the external attributes: the Unix mode, when the archive was made on Unix.
        public let unixMode: UInt16

        public var isDirectory: Bool { name.hasSuffix("/") }
    }

    public enum ZipError: Error, Equatable {
        case notAZip
        case truncated
        case unsupportedMethod(UInt16)
        case encrypted
        case badCRC(String)
        case inflateFailed(String)
    }

    public let data: Data
    public let entries: [Entry]

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        self.data = data
        self.entries = try ZipArchive.centralDirectory(data)
    }

    // MARK: Reading the directory

    static func centralDirectory(_ data: Data) throws -> [Entry] {
        let bytes = ByteReader(data)
        guard data.count >= 22 else { throw ZipError.notAZip }
        // The end-of-central-directory record sits in the last 64 KiB + 22 bytes.
        var eocd: Int?
        let lowest = max(0, data.count - 65_557)
        var position = data.count - 22
        while position >= lowest {
            if bytes.u32(position) == 0x0605_4B50 {
                eocd = position
                break
            }
            position -= 1
        }
        guard let end = eocd else { throw ZipError.notAZip }
        var count = UInt64(bytes.u16(end + 10))
        var size = UInt64(bytes.u32(end + 12))
        var offset = UInt64(bytes.u32(end + 16))

        // ZIP64: a locator 20 bytes before the record points at the ZIP64 end record.
        if end >= 20, bytes.u32(end - 20) == 0x0706_4B50 {
            guard let record = Int(exactly: bytes.u64(end - 20 + 8)),
                  record <= data.count - 56, bytes.u32(record) == 0x0606_4B50 else { throw ZipError.truncated }
            count = bytes.u64(record + 32)
            size = bytes.u64(record + 40)
            offset = bytes.u64(record + 48)
        }
        // ZIP64 values are 64-bit and untrusted: compare without overflowing.
        guard offset <= UInt64(data.count), size <= UInt64(data.count) - offset else { throw ZipError.truncated }

        var entries: [Entry] = []
        var cursor = Int(offset)
        for _ in 0..<count {
            guard cursor + 46 <= data.count, bytes.u32(cursor) == 0x0201_4B50 else { throw ZipError.truncated }
            let flags = bytes.u16(cursor + 8)
            let method = bytes.u16(cursor + 10)
            let crc = bytes.u32(cursor + 16)
            var compressed = UInt64(bytes.u32(cursor + 20))
            var uncompressed = UInt64(bytes.u32(cursor + 24))
            let nameLength = Int(bytes.u16(cursor + 28))
            let extraLength = Int(bytes.u16(cursor + 30))
            let commentLength = Int(bytes.u16(cursor + 32))
            let external = bytes.u32(cursor + 38)
            var local = UInt64(bytes.u32(cursor + 42))
            let nameStart = cursor + 46
            guard nameStart + nameLength + extraLength <= data.count else { throw ZipError.truncated }
            let nameData = data.subdata(in: data.startIndex + nameStart..<data.startIndex + nameStart + nameLength)
            // Bit 11: UTF-8 names. Otherwise CP437; its ASCII range covers real IPAs.
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)

            // ZIP64 extra field (0x0001): only the fields whose 32-bit value is 0xFFFFFFFF follow, in order.
            var extra = nameStart + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd {
                let tag = bytes.u16(extra)
                let length = Int(bytes.u16(extra + 2))
                if tag == 0x0001 {
                    var field = extra + 4
                    if uncompressed == 0xFFFF_FFFF, field + 8 <= extra + 4 + length { uncompressed = bytes.u64(field); field += 8 }
                    if compressed == 0xFFFF_FFFF, field + 8 <= extra + 4 + length { compressed = bytes.u64(field); field += 8 }
                    if local == 0xFFFF_FFFF, field + 8 <= extra + 4 + length { local = bytes.u64(field); field += 8 }
                }
                extra += 4 + length
            }

            entries.append(Entry(
                name: name,
                method: method,
                flags: flags,
                crc32: crc,
                compressedSize: compressed,
                uncompressedSize: uncompressed,
                localHeaderOffset: local,
                unixMode: UInt16(truncatingIfNeeded: external >> 16)
            ))
            cursor = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    // MARK: Reading entries

    /// The entry's uncompressed bytes, CRC-checked.
    public func contents(of entry: Entry) throws -> Data {
        if entry.flags & 1 != 0 { throw ZipError.encrypted }
        let bytes = ByteReader(data)
        guard let header = Int(exactly: entry.localHeaderOffset), data.count >= 30, header <= data.count - 30,
              bytes.u32(header) == 0x0403_4B50 else { throw ZipError.truncated }
        let start = header + 30 + Int(bytes.u16(header + 26)) + Int(bytes.u16(header + 28))
        guard entry.compressedSize <= UInt64(data.count), start + Int(entry.compressedSize) <= data.count else { throw ZipError.truncated }
        guard let expectedSize = Int(exactly: entry.uncompressedSize) else { throw ZipError.inflateFailed(entry.name) }
        let raw = data.subdata(in: data.startIndex + start..<data.startIndex + start + Int(entry.compressedSize))

        let output: Data
        switch entry.method {
        case 0:
            output = raw
        case 8:
            output = try ZipArchive.inflate(raw, size: expectedSize, name: entry.name)
        default:
            throw ZipError.unsupportedMethod(entry.method)
        }
        guard output.count == expectedSize else { throw ZipError.inflateFailed(entry.name) }
        guard CRC32.checksum(output) == entry.crc32 else { throw ZipError.badCRC(entry.name) }
        return output
    }

    /// Raw deflate (no zlib header) into a buffer of the known size.
    static func inflate(_ raw: Data, size: Int, name: String) throws -> Data {
        if size == 0 { return Data() }
        // stb's decoder takes 32-bit lengths: a member (or its compressed data) of 2 GB or more
        // can't be inflated here, and converting its size would trap.
        guard let outputLength = Int32(exactly: size), let inputLength = Int32(exactly: raw.count) else {
            throw ZipError.inflateFailed(name)
        }
        var output = Data(count: size)
        let written: Int32 = output.withUnsafeMutableBytes { outBuffer in
            raw.withUnsafeBytes { inBuffer in
                guard let out = outBuffer.baseAddress?.assumingMemoryBound(to: CChar.self),
                      let input = inBuffer.baseAddress?.assumingMemoryBound(to: CChar.self)
                else { return -1 }
                return stbi_zlib_decode_noheader_buffer(out, outputLength, input, inputLength)
            }
        }
        guard written == outputLength else { throw ZipError.inflateFailed(name) }
        return output
    }
}

/// Little-endian reads over `Data`, bounds-checked (out of range reads give 0).
struct ByteReader {
    let data: Data

    init(_ data: Data) {
        self.data = data
    }

    func u8(_ offset: Int) -> UInt8 {
        guard offset >= 0, offset < data.count else { return 0 }
        return data[data.startIndex + offset]
    }

    func u16(_ offset: Int) -> UInt16 {
        UInt16(u8(offset)) | UInt16(u8(offset + 1)) << 8
    }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }

    func u64(_ offset: Int) -> UInt64 {
        UInt64(u32(offset)) | UInt64(u32(offset + 4)) << 32
    }

    /// Big-endian reads (code signature blobs).
    func u32be(_ offset: Int) -> UInt32 {
        UInt32(u8(offset)) << 24 | UInt32(u8(offset + 1)) << 16 | UInt32(u8(offset + 2)) << 8 | UInt32(u8(offset + 3))
    }

    func u64be(_ offset: Int) -> UInt64 {
        UInt64(u32be(offset)) << 32 | UInt64(u32be(offset + 4))
    }

    /// A NUL-terminated string starting at `offset`.
    func cString(_ offset: Int, limit: Int? = nil) -> String {
        guard offset >= 0, offset < data.count else { return "" }
        var end = offset
        let stop = min(data.count, limit ?? data.count)
        while end < stop, data[data.startIndex + end] != 0 { end += 1 }
        return String(decoding: data[(data.startIndex + offset)..<(data.startIndex + end)], as: UTF8.self)
    }

    func slice(_ offset: Int, _ length: Int) -> Data {
        guard offset >= 0, length >= 0, offset + length <= data.count else { return Data() }
        return data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + length))
    }
}

/// CRC-32 (IEEE), as ZIP uses.
enum CRC32 {
    static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = value & 1 != 0 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { buffer in
            for byte in buffer {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
