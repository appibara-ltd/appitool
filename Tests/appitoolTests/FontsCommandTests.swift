import Foundation
import Testing
@testable import appitool

@Suite("appitool fonts")
struct FontsCommandTests {
    /// A minimal TrueType file: a `name` table (Windows, English) and an `OS/2` table with the vendor id.
    static func font(_ names: [Int: String], vendor: String = "TEST") -> Data {
        func u16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { u16(v >> 16) + u16(v & 0xFFFF) }
        let sorted = names.sorted { $0.key < $1.key }
        var strings: [UInt8] = [], records: [UInt8] = []
        for (id, text) in sorted {
            let encoded = text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
            records += u16(3) + u16(1) + u16(0x0409) + u16(id) + u16(encoded.count) + u16(strings.count)
            strings += encoded
        }
        var name = u16(0) + u16(sorted.count) + u16(6 + records.count) + records + strings
        while name.count % 4 != 0 { name.append(0) }
        var os2 = [UInt8](repeating: 0, count: 80)
        for (index, byte) in vendor.utf8.prefix(4).enumerated() { os2[58 + index] = byte }
        let start = 12 + 16 * 2
        let header = u32(0x0001_0000) + u16(2) + u16(0) + u16(0) + u16(0)
            + Array("OS/2".utf8) + u32(0) + u32(start) + u32(78)
            + Array("name".utf8) + u32(0) + u32(start + os2.count) + u32(name.count)
        return Data(header + os2 + name)
    }

    @Test("lists fonts under a folder with their names, the React Native fontFamily and Apple's fonts")
    func reports() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("fonts-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("assets/fonts"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("node_modules/pkg"), withIntermediateDirectories: true)
        try Self.font([1: "Example Sans", 2: "Bold", 4: "Example Sans Bold", 6: "ExampleSans-Bold"])
            .write(to: root.appendingPathComponent("assets/fonts/example-bold.ttf"))
        try Self.font([0: "© 2023 Apple Inc.", 1: "SF Pro", 2: "Italic", 6: "SFPro-Italic"])
            .write(to: root.appendingPathComponent("assets/fonts/Brand.otf"))
        try Self.font([1: "Skipped", 6: "Skipped"]).write(to: root.appendingPathComponent("node_modules/pkg/Skipped.ttf"))

        let reports = try FontsCommand.reports(["."], base: root)
        #expect(reports.map(\.path) == ["assets/fonts/Brand.otf", "assets/fonts/example-bold.ttf"])
        let plain = try #require(reports.last?.faces.first)
        #expect(plain.family == "Example Sans")
        #expect(plain.style == "Bold")
        #expect(plain.reactNativeFontFamily == "ExampleSans-Bold")
        #expect(plain.appleFont == nil)
        #expect(reports.first?.faces.first?.appleFont?.hasPrefix("copyright:") == true)

        let text = FontsCommand.lines(reports).joined(separator: "\n")
        #expect(text.contains("rename the file to ExampleSans-Bold.ttf"))
        #expect(text.contains("ITMS-91182"))

        // A folder named on purpose is read, even one a search skips.
        #expect(try FontsCommand.reports(["node_modules/pkg"], base: root).map(\.path) == ["node_modules/pkg/Skipped.ttf"])
        #expect(throws: CommandError.self) { _ = try FontsCommand.reports(["missing"], base: root) }
    }

    @Test("with Apple's system fonts list, each face shows its iOS, macOS and tvOS availability")
    func applePlatforms() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("fonts-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("rules"), withIntermediateDirectories: true)
        try "fonts:\n  - { name: \"Chalkboard\", iOS: downloadable, macOS: system }\n"
            .write(to: root.appendingPathComponent("rules/apple-fonts.yaml"), atomically: true, encoding: .utf8)
        try Self.font([1: "Chalkboard", 2: "Regular", 4: "Chalkboard", 6: "Chalkboard"], vendor: "APPL")
            .write(to: root.appendingPathComponent("Chalkboard.ttf"))
        try Self.font([1: "Example Sans", 2: "Bold", 4: "Example Sans Bold", 6: "ExampleSans-Bold"])
            .write(to: root.appendingPathComponent("ExampleSans-Bold.ttf"))

        let list = try await FontsCommand.appleFonts("rules", named: true, base: root)
        let reports = try FontsCommand.reports(["."], base: root, list: list)
        #expect(reports.map { $0.faces.first?.applePlatforms } == [["iOS": "downloadable", "macOS": "system"], [:]])
        let text = FontsCommand.lines(reports).joined(separator: "\n")
        #expect(text.contains("Apple platforms:"))
        #expect(text.contains("not on Apple's system fonts list"))
        #expect(try FontsCommand.reports(["."], base: root).allSatisfy { $0.faces.allSatisfy { $0.applePlatforms == nil } })

        // A folder named with --code-rules must hold the list; one from the environment may not.
        #expect(try await FontsCommand.appleFonts(".", named: false, base: root) == nil)
        await #expect(throws: CommandError.self) { _ = try await FontsCommand.appleFonts(".", named: true, base: root) }
        #expect(try await FontsCommand.appleFonts(nil, named: false, base: root) == nil)
    }

    @Test("paths are given with -f, --file, repeatable; a bare path is refused")
    func options() throws {
        #expect(try FontsCommand.parse(["-f", "a.ttf", "--file", "fonts"]).file == ["a.ttf", "fonts"])
        #expect(try FontsCommand.parse([]).file.isEmpty)
        #expect(throws: (any Error).self) { _ = try FontsCommand.parse(["a.ttf"]) }
    }
}
