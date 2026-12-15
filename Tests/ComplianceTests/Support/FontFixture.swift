import Foundation

/// Minimal TrueType files for tests: a `name` table with the given records (Windows, English)
/// and an `OS/2` table carrying only the vendor id. Enough for a name reader, not for rendering.
enum FontFixture {
    /// Name ids used by the tests.
    static let copyright = 0, family = 1, style = 2, fullName = 4, postScript = 6, manufacturer = 8

    /// One font whose table offsets count from `base`, its position in the file.
    static func font(_ names: [Int: String], vendor: String = "TEST", base: Int = 0) -> [UInt8] {
        let sorted = names.sorted { $0.key < $1.key }
        var strings: [UInt8] = []
        var records: [UInt8] = []
        for (id, text) in sorted {
            let encoded = text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
            records += u16(3) + u16(1) + u16(0x0409) + u16(id) + u16(encoded.count) + u16(strings.count)
            strings += encoded
        }
        let name = u16(0) + u16(sorted.count) + u16(6 + records.count) + records + strings
        var os2 = [UInt8](repeating: 0, count: 78)
        for (index, byte) in vendor.utf8.prefix(4).enumerated() { os2[58 + index] = byte }
        let tables: [(String, [UInt8])] = [("OS/2", os2), ("name", name)]
        var header = u32(0x0001_0000) + u16(tables.count) + u16(0) + u16(0) + u16(0)
        var body: [UInt8] = []
        var offset = base + 12 + 16 * tables.count
        for (tag, data) in tables {
            header += Array(tag.utf8) + u32(0) + u32(offset) + u32(data.count)
            var padded = data
            while padded.count % 4 != 0 { padded.append(0) }
            body += padded
            offset += padded.count
        }
        return header + body
    }

    /// A `.ttc` holding the fonts, in order.
    static func collection(_ fonts: [[Int: String]]) -> [UInt8] {
        let headerSize = 12 + 4 * fonts.count
        var offsets: [Int] = []
        var body: [UInt8] = []
        for names in fonts {
            offsets.append(headerSize + body.count)
            body += font(names, base: headerSize + body.count)
        }
        return Array("ttcf".utf8) + u32(0x0001_0000) + u32(fonts.count) + offsets.flatMap { u32($0) } + body
    }

    static func u16(_ value: Int) -> [UInt8] { [UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)] }
    static func u32(_ value: Int) -> [UInt8] { [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)] }

    /// Writes the bytes, creating directories.
    static func write(_ bytes: [UInt8], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: url)
    }

    /// A font Apple designed, by its markers, under a neutral name.
    static let apple: [Int: String] = [
        copyright: "© 2015-2023 Apple Inc. All rights reserved.", family: "SF Pro", style: "Italic",
        fullName: "SF Pro Italic", postScript: "SFPro-Italic", manufacturer: "Apple Inc.",
    ]

    /// An ordinary font.
    static let plain: [Int: String] = [
        copyright: "Copyright 2024 Example Type", family: "Example Sans", style: "Bold",
        fullName: "Example Sans Bold", postScript: "ExampleSans-Bold",
    ]
}
