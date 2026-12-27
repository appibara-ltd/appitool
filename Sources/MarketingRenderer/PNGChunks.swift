#if os(WASI)
// FoundationEssentials has no ICU: it keeps the WebAssembly module tens of MB smaller.
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Walks the chunks of a PNG file.
enum PNGChunks {
    /// Calls `body` with every chunk's type and the range of its data, until `body` returns
    /// false or the file ends (also in the middle of a chunk). Does nothing for other files.
    static func forEach(in bytes: UnsafeRawBufferPointer, _ body: (_ type: String, _ data: Range<Int>) -> Bool) {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard bytes.count > 8, bytes.prefix(8).elementsEqual(signature) else { return }
        var offset = 8
        // Each chunk: length (4 bytes, big-endian), type (4), data, CRC (4).
        while bytes.count - offset >= 12 {
            let value = bytes[offset..<(offset + 4)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            guard let length = Int(exactly: value), length <= bytes.count - offset - 12 else { return }
            let start = offset + 8
            let type = String(decoding: bytes[(offset + 4)..<start], as: UTF8.self)
            guard body(type, start..<(start + length)) else { return }
            offset = start + length + 4
        }
    }
}
