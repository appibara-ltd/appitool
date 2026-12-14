import Foundation

/// The parts of a Mach-O file the artifact checks read: linked dylibs (`otool -L`), undefined
/// symbols (`nm -u`) and the code signature blob. Fat files are split into slices; the arm64
/// slice is preferred, else the first.
public struct MachO: Sendable {
    public struct Dylib: Sendable, Equatable {
        public enum Kind: Sendable { case id, load, weak, reexport, lazy, upward }
        public let path: String
        public let kind: Kind
        public let compatibilityVersion: UInt32
        public let currentVersion: UInt32

        /// The line `otool -L` prints for it (without the leading tab).
        public var otoolLine: String {
            var suffix = ""
            switch kind {
            case .weak: suffix = ", weak"
            case .reexport: suffix = ", reexport"
            case .lazy: suffix = ", lazy"
            case .upward: suffix = ", upward"
            case .id, .load: break
            }
            return "\(path) (compatibility version \(Dylib.version(compatibilityVersion)), current version \(Dylib.version(currentVersion))\(suffix))"
        }

        static func version(_ value: UInt32) -> String {
            "\(value >> 16).\((value >> 8) & 0xFF).\(value & 0xFF)"
        }
    }

    public struct Slice: Sendable {
        public let cpuType: Int32
        /// Offset of the slice in the file.
        public let offset: Int
        public let size: Int
        public let dylibs: [Dylib]
        public let undefinedSymbols: [String]
        /// `LC_CODE_SIGNATURE` data, relative to the slice: offset and size.
        public let codeSignature: (offset: Int, size: Int)?
        public let cStrings: [String]
        public let objcMethodNames: [String]
        public let objcClassNames: [String]

        public var hasTextSections: Bool {
            !cStrings.isEmpty || !objcMethodNames.isEmpty || !objcClassNames.isEmpty
        }
    }

    public static let cpuARM64: Int32 = 0x0100_000C

    public let data: Data
    public let slices: [Slice]

    /// The slice the checks read: arm64 when present, else the first.
    public var preferred: Slice? {
        slices.first { $0.cpuType == MachO.cpuARM64 } ?? slices.first
    }

    public init?(data: Data) {
        self.data = data
        let reader = ByteReader(data)
        let magicBE = reader.u32be(0)
        var slices: [Slice] = []
        if magicBE == 0xCAFE_BABE || magicBE == 0xCAFE_BABF {
            let wide = magicBE == 0xCAFE_BABF
            let count = Int(reader.u32be(4))
            // 0xCAFEBABE is also the Java class magic; a real fat header has few architectures.
            guard count > 0, count < 32 else { return nil }
            for index in 0..<count {
                let base = 8 + index * (wide ? 32 : 20)
                let cpu = Int32(bitPattern: reader.u32be(base))
                // fat64 offsets and sizes are 64-bit: a value beyond Int.max is malformed, not a trap.
                guard let offset = Int(exactly: wide ? reader.u64be(base + 8) : UInt64(reader.u32be(base + 8))),
                      let size = Int(exactly: wide ? reader.u64be(base + 16) : UInt64(reader.u32be(base + 12))),
                      offset >= 0, size > 0, offset <= data.count, size <= data.count - offset,
                      let slice = MachO.parseThin(reader, offset: offset, size: size, cpu: cpu) else { continue }
                slices.append(slice)
            }
        } else if let slice = MachO.parseThin(reader, offset: 0, size: data.count, cpu: nil) {
            slices.append(slice)
        }
        guard !slices.isEmpty else { return nil }
        self.slices = slices
    }

    public init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data)
    }

    static func parseThin(_ reader: ByteReader, offset base: Int, size: Int, cpu fatCPU: Int32?) -> Slice? {
        let magic = reader.u32(base)
        let is64: Bool
        switch magic {
        case 0xFEED_FACF: is64 = true
        case 0xFEED_FACE: is64 = false
        default: return nil
        }
        let cpu = Int32(bitPattern: reader.u32(base + 4))
        let commandCount = Int(reader.u32(base + 16))
        let commandsSize = Int(reader.u32(base + 20))
        var cursor = base + (is64 ? 32 : 28)
        let end = min(cursor + commandsSize, base + size)

        var dylibs: [Dylib] = []
        var symtab: (symoff: Int, nsyms: Int, stroff: Int, strsize: Int)?
        var signature: (offset: Int, size: Int)?
        var cStrings: [String] = []
        var objcMethodNames: [String] = []
        var objcClassNames: [String] = []
        for _ in 0..<commandCount {
            guard cursor + 8 <= end else { break }
            let command = reader.u32(cursor)
            let commandSize = Int(reader.u32(cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= end else { break }
            let kind: Dylib.Kind?
            switch command {
            case 0xD: kind = .id
            case 0xC: kind = .load
            case 0x8000_0018: kind = .weak
            case 0x8000_001F: kind = .reexport
            case 0x20: kind = .lazy
            case 0x8000_0023: kind = .upward
            default: kind = nil
            }
            if let kind {
                let nameOffset = Int(reader.u32(cursor + 8))
                let path = reader.cString(cursor + nameOffset, limit: cursor + commandSize)
                dylibs.append(Dylib(
                    path: path,
                    kind: kind,
                    compatibilityVersion: reader.u32(cursor + 20),
                    currentVersion: reader.u32(cursor + 16)
                ))
            } else if command == 0x2 {
                symtab = (Int(reader.u32(cursor + 8)), Int(reader.u32(cursor + 12)), Int(reader.u32(cursor + 16)), Int(reader.u32(cursor + 20)))
            } else if command == 0x1D {
                signature = (Int(reader.u32(cursor + 8)), Int(reader.u32(cursor + 12)))
            } else if command == 0x19 || command == 0x1 {
                let is64Seg = command == 0x19
                let headerSize = is64Seg ? 72 : 56
                let stride = is64Seg ? 80 : 68
                if commandSize >= headerSize {
                    let nsects = Int(reader.u32(cursor + (is64Seg ? 64 : 48)))
                    let maxSects = (commandSize - headerSize) / stride
                    for secIndex in 0..<min(nsects, maxSects) {
                        let sec = cursor + headerSize + secIndex * stride
                        let sectname = reader.cString(sec, limit: sec + 16)
                        let segname = reader.cString(sec + 16, limit: sec + 32)
                        guard segname == "__TEXT" else { continue }
                        let sectSize = is64Seg ? Int(clamping: reader.u64(sec + 40)) : Int(reader.u32(sec + 36))
                        let sectOffset = Int(reader.u32(sec + (is64Seg ? 48 : 40)))
                        guard sectOffset > 0, sectSize > 0, sectSize <= 64 * 1024 * 1024,
                              sectOffset <= size, sectSize <= size - sectOffset else { continue }
                        let strings = parseCStringSection(reader, offset: base + sectOffset, size: sectSize)
                        switch sectname {
                        case "__cstring": cStrings += strings
                        case "__objc_methname": objcMethodNames += strings
                        case "__objc_classname": objcClassNames += strings
                        default: break
                        }
                    }
                }
            }
            cursor += commandSize
        }

        // nm -u: undefined, non-debugging symbols, in symbol table order.
        var undefined: [String] = []
        if let symtab {
            let entrySize = is64 ? 16 : 12
            for index in 0..<symtab.nsyms {
                let entry = base + symtab.symoff + index * entrySize
                guard entry + entrySize <= base + size else { break }
                let type = reader.u8(entry + 4)
                let value = is64 ? reader.u64(entry + 8) : UInt64(reader.u32(entry + 8))
                let isStab = type & 0xE0 != 0
                let isUndefined = type & 0x0E == 0
                // An undefined external with a value is a common symbol, which nm does not list as undefined.
                guard !isStab, isUndefined, value == 0 || type & 0x01 == 0 else { continue }
                let nameOffset = Int(reader.u32(entry))
                guard nameOffset < symtab.strsize else { continue }
                let name = reader.cString(base + symtab.stroff + nameOffset, limit: base + symtab.stroff + symtab.strsize)
                if !name.isEmpty { undefined.append(name) }
            }
        }
        return Slice(
            cpuType: fatCPU ?? cpu,
            offset: base,
            size: size,
            dylibs: dylibs,
            undefinedSymbols: undefined,
            codeSignature: signature,
            cStrings: cStrings,
            objcMethodNames: objcMethodNames,
            objcClassNames: objcClassNames
        )
    }

    static func parseCStringSection(_ reader: ByteReader, offset: Int, size: Int) -> [String] {
        let slice = reader.slice(offset, size)
        guard !slice.isEmpty else { return [] }
        return slice.split(separator: 0).compactMap { bytes in
            bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
        }
    }

    /// `otool -L` lines for the preferred slice.
    public var otoolLines: [String] {
        preferred?.dylibs.map(\.otoolLine) ?? []
    }

    /// `nm -u` output for the preferred slice, one symbol per line.
    public var nmUndefined: String {
        (preferred?.undefinedSymbols ?? []).joined(separator: "\n")
    }

    /// The slice's code signature superblob, if it has one.
    public func signatureBlob(_ slice: Slice) -> Data? {
        guard let signature = slice.codeSignature, signature.size > 0 else { return nil }
        return ByteReader(data).slice(slice.offset + signature.offset, signature.size).nilIfEmpty
    }
}

extension Data {
    var nilIfEmpty: Data? { isEmpty ? nil : self }
}
