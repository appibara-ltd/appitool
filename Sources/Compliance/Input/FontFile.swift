import Foundation

/// The names inside a font file (its `name` table) and the vendor in its `OS/2` table, read
/// without any system font API so it works the same on macOS and Linux. Reads TrueType (`.ttf`),
/// OpenType (`.otf`) and collections (`.ttc`, `.otc`); a collection gives one face per font in it.
public enum FontFile {
    /// What a file holds, from its first four bytes rather than its extension.
    public enum Format: String, Sendable, Codable {
        case trueType = "TrueType"
        case openType = "OpenType (CFF)"
        case collection = "font collection"
        case woff = "WOFF"
        case woff2 = "WOFF2"
        case unknown = "not a font"
    }

    /// One font in a file.
    public struct Face: Sendable, Equatable, Codable {
        /// The typographic family (name 16), else the family (name 1).
        public var family: String?
        /// The typographic subfamily (name 17), else the subfamily (name 2), such as `Bold Italic`.
        public var style: String?
        /// The family as older software groups it (name 1); differs from `family` for weights
        /// beyond Regular and Bold, such as `Inter SemiBold`.
        public var legacyFamily: String?
        /// Name 4, such as `Inter Bold`.
        public var fullName: String?
        /// Name 6, such as `Inter-Bold`: the name iOS registers the font under.
        public var postScriptName: String?
        /// Name 0.
        public var copyright: String?
        /// Name 7.
        public var trademark: String?
        /// Name 8.
        public var manufacturer: String?
        /// The four-letter vendor id of the `OS/2` table (`achVendID`), trailing spaces removed.
        public var vendorID: String?

        public init(family: String? = nil, style: String? = nil, legacyFamily: String? = nil, fullName: String? = nil,
                    postScriptName: String? = nil, copyright: String? = nil, trademark: String? = nil,
                    manufacturer: String? = nil, vendorID: String? = nil) {
            self.family = family
            self.style = style
            self.legacyFamily = legacyFamily
            self.fullName = fullName
            self.postScriptName = postScriptName
            self.copyright = copyright
            self.trademark = trademark
            self.manufacturer = manufacturer
            self.vendorID = vendorID
        }

        /// Why the face is one Apple designed, or nil. The App Store finds Apple's fonts by markers
        /// inside the file, not by their names, so these are read from the file too: Apple's vendor
        /// id (`APPL`), Apple named as copyright holder, trademark owner or manufacturer, or a
        /// PostScript name starting with a dot, which only Apple's own system fonts use.
        public var appleMarker: String? {
            if vendorID == "APPL" { return "OS/2 vendor id APPL" }
            for (field, value) in [("copyright", copyright), ("trademark", trademark), ("manufacturer", manufacturer)] {
                if let value, FontFile.namesApple(value) { return "\(field): \(value)" }
            }
            if let postScriptName, postScriptName.hasPrefix(".") { return "PostScript name \(postScriptName)" }
            return nil
        }
    }

    /// A read file: its format and its faces (none when it is not a font this reader opens).
    public struct Contents: Sendable, Equatable {
        public var format: Format
        public var faces: [Face]
        /// Why no face could be read, or nil.
        public var problem: String?
    }

    /// Extensions of the font files the App Store validates and this reader opens.
    public static let extensions: Set<String> = ["ttf", "otf", "ttc", "otc"]

    /// True for a file name with a font extension, in any case.
    public static func isFontFile(_ name: String) -> Bool {
        extensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Files larger than this are not read.
    static let maxBytes = 64 << 20

    public static func read(_ url: URL) -> Contents {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
        if let size, size > maxBytes {
            return Contents(format: .unknown, faces: [], problem: "larger than \(maxBytes >> 20) MB, not read")
        }
        guard let data = try? Data(contentsOf: url) else {
            return Contents(format: .unknown, faces: [], problem: "could not be read")
        }
        return parse(data)
    }

    public static func parse(_ data: Data) -> Contents {
        let bytes = [UInt8](data)
        let reader = Reader(bytes: bytes)
        guard let tag = reader.u32(0) else {
            return Contents(format: .unknown, faces: [], problem: "too short to be a font")
        }
        switch tag {
        case 0x0001_0000, fourCC("true"):
            return single(reader, format: .trueType)
        case fourCC("OTTO"):
            return single(reader, format: .openType)
        case fourCC("ttcf"):
            guard let count = reader.u32(8), count > 0, count <= 256 else {
                return Contents(format: .collection, faces: [], problem: "a font collection with no readable fonts")
            }
            var faces: [Face] = []
            for index in 0..<Int(count) {
                guard let offset = reader.u32(12 + 4 * index), let face = face(reader, at: Int(offset)) else {
                    return Contents(format: .collection, faces: faces, problem: "font \(index + 1) of the collection could not be read")
                }
                faces.append(face)
            }
            return Contents(format: .collection, faces: faces, problem: nil)
        case fourCC("wOFF"):
            return Contents(format: .woff, faces: [], problem: "a WOFF web font: its names are compressed, and iOS cannot install it")
        case fourCC("wOF2"):
            return Contents(format: .woff2, faces: [], problem: "a WOFF2 web font: its names are compressed, and iOS cannot install it")
        default:
            return Contents(format: .unknown, faces: [], problem: "not a TrueType or OpenType font")
        }
    }

    static func single(_ reader: Reader, format: Format) -> Contents {
        guard let face = face(reader, at: 0) else {
            return Contents(format: format, faces: [], problem: "its table directory or name table could not be read")
        }
        return Contents(format: format, faces: [face], problem: nil)
    }

    /// The face whose table directory starts at `offset`, or nil when it has no readable `name` table.
    static func face(_ reader: Reader, at offset: Int) -> Face? {
        guard let tableCount = reader.u16(offset + 4), tableCount > 0 else { return nil }
        var tables: [UInt32: (offset: Int, length: Int)] = [:]
        for index in 0..<Int(tableCount) {
            let record = offset + 12 + 16 * index
            guard let tag = reader.u32(record), let start = reader.u32(record + 8), let length = reader.u32(record + 12) else { return nil }
            tables[tag] = (Int(start), Int(length))
        }
        guard let name = tables[fourCC("name")], let names = names(reader, table: name.offset, length: name.length) else { return nil }
        var face = Face(
            family: names[16] ?? names[1],
            style: names[17] ?? names[2],
            legacyFamily: names[1],
            fullName: names[4],
            postScriptName: names[6],
            copyright: names[0],
            trademark: names[7],
            manufacturer: names[8]
        )
        if let os2 = tables[fourCC("OS/2")], os2.length >= 62, let vendor = reader.slice(os2.offset + 58, 4) {
            let text = String(decoding: vendor.filter { $0 >= 0x20 && $0 < 0x7F }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            face.vendorID = text.isEmpty ? nil : text
        }
        return face
    }

    /// Name id to text, picking for each id the record a reader is most likely to show: Windows
    /// English (US), then any Windows or Unicode record, then Macintosh Roman.
    static func names(_ reader: Reader, table: Int, length: Int) -> [Int: String]? {
        guard let count = reader.u16(table + 2), let storage = reader.u16(table + 4) else { return nil }
        var best: [Int: (rank: Int, text: String)] = [:]
        for index in 0..<Int(count) {
            let record = table + 6 + 12 * index
            guard let platform = reader.u16(record), let encoding = reader.u16(record + 2),
                  let language = reader.u16(record + 4), let nameID = reader.u16(record + 6),
                  let size = reader.u16(record + 8), let start = reader.u16(record + 10) else { return nil }
            guard [0, 1, 2, 4, 6, 7, 8, 16, 17].contains(nameID) else { continue }
            guard Int(storage) + Int(start) + Int(size) <= length,
                  let raw = reader.slice(table + Int(storage) + Int(start), Int(size)) else { continue }
            let rank: Int
            let text: String?
            switch platform {
            case 3 where language == 0x0409:
                rank = 0; text = utf16BE(raw)
            case 3, 0:
                rank = 1; text = utf16BE(raw)
            case 1 where encoding == 0:
                rank = 2; text = String(bytes: raw, encoding: .macOSRoman)
            default:
                continue
            }
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)), !text.isEmpty else { continue }
            if let current = best[Int(nameID)], current.rank <= rank { continue }
            best[Int(nameID)] = (rank, text)
        }
        return best.mapValues(\.text)
    }

    static func utf16BE(_ bytes: [UInt8]) -> String? {
        guard bytes.count % 2 == 0 else { return nil }
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var index = 0
        while index < bytes.count {
            units.append(UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]))
            index += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// Apple named as a company (`Apple Inc.`, `Apple Computer`), not the word alone.
    static func namesApple(_ text: String) -> Bool {
        text.range(of: #"\bApple (Inc|Computer)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func fourCC(_ text: StaticString) -> UInt32 {
        text.withUTF8Buffer { $0.reduce(0) { $0 << 8 | UInt32($1) } }
    }

    /// Big-endian reads that return nil past the end instead of trapping.
    struct Reader {
        let bytes: [UInt8]

        func u16(_ at: Int) -> UInt16? {
            guard at >= 0, at + 2 <= bytes.count else { return nil }
            return UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1])
        }

        func u32(_ at: Int) -> UInt32? {
            guard at >= 0, at + 4 <= bytes.count else { return nil }
            return bytes[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) }
        }

        func slice(_ at: Int, _ count: Int) -> [UInt8]? {
            guard at >= 0, count >= 0, at + count <= bytes.count else { return nil }
            return Array(bytes[at..<(at + count)])
        }
    }
}

/// When the App Store refuses an upload that bundles a font Apple designs or licenses (ITMS-91182).
/// Before the date it only warns.
public enum AppleFontPolicy {
    /// 2027-10-01, UTC.
    public static let rejectionDate = Date(timeIntervalSince1970: 1_822_348_800)

    public static func isRefused(at date: Date) -> Bool { date >= rejectionDate }

    /// Where Apple explains the check.
    public static let technote = "https://developer.apple.com/documentation/technotes/tn3214-validating-the-fonts-you-ship-in-your-app"
}
