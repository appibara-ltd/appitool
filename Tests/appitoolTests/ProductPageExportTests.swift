import Foundation
import Testing
@testable import appitool
import AppleServices

@Suite("CSV")
struct CSVTests {
    private func rows(_ text: String) throws -> [[String]] { try CSV.rows(Data(text.utf8)) }

    @Test("Cells are quoted only when needed")
    func escape() {
        #expect(CSV.line(["a", "b;c", "d,e", "f\"g", "h\ni", "j\r\nk", ""]) == "a,b;c,\"d,e\",\"f\"\"g\",\"h\ni\",\"j\r\nk\",")
    }

    @Test("Quotes, separators, line breaks, a BOM, and every line ending are read")
    func read() throws {
        let expected = [["language", "title"], ["en", "a, \"b\"\nc; d"], ["tr", ""]]
        #expect(try rows("language,title\nen,\"a, \"\"b\"\"\nc; d\"\ntr,\n") == expected)
        #expect(try rows("\u{FEFF}language;title\r\nen;\"a, \"\"b\"\"\nc; d\"\r\ntr;") == expected)
        #expect(try rows("language,title\ren,\"a, \"\"b\"\"\nc; d\"\rtr,\"\"") == expected)
        #expect(try rows("a,b\n\n1,2") == [["a", "b"], [""], ["1", "2"]])
        #expect(try rows("a,b\n\"\",") == [["a", "b"], ["", ""]])
        #expect(try rows("a,b\nx\"y,z\n") == [["a", "b"], ["x\"y", "z"]])
        #expect(try rows("") == [])
    }

    @Test("Damaged files and other encodings are errors")
    func damaged() throws {
        for text in ["a\n\"open", "a\n\"x\"y"] {
            let error = #expect(throws: CSV.ParseError.self) { try rows(text) }
            #expect(error?.message.hasPrefix("Row 2") == true)
        }
        #expect(throws: CSV.ParseError.self) { try CSV.rows(#require("a,ş".data(using: .windowsCP1254))) }
        #expect(throws: CSV.ParseError.self) { try CSV.rows(#require("a,b".data(using: .utf16))) }
    }

    @Test("Everything written is read back the same")
    func roundTrip() throws {
        let parts = ["a", ",", ";", "\"", "\n", "\r\n", " ", "ş", "👩‍👩‍👧", "-", "="]
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let table = [["h1", "h2", "h3"]] + (0..<3).map { _ in
                (0..<3).map { _ in (0..<Int.random(in: 0...6, using: &generator)).map { _ in parts.randomElement(using: &generator)! }.joined() }
            }
            let text = table.map(CSV.line).joined(separator: "\n") + "\n"
            #expect(try rows(text) == table, "\(text.debugDescription)")
        }
    }
}

@Suite("Product Page Export and Import")
struct ProductPageExportTests {
    private let fields = GoogleProductPage.textFields.map(\.field)

    private func google<T: BaseCommand>(_ type: T.Type, _ action: String, _ args: [String]) async throws {
        try await CmdStub.parse(["google", "product-pages", action, "--package-name", "com.example.app", "--product-page", "winter"] + args, as: type).execute()
    }
    private func export(_ out: URL, _ args: [String] = []) async throws {
        try await google(GoogleProductPagesExportCommand.self, "export", ["-o", out.path] + args)
    }
    private func importFile(_ file: URL, _ args: [String] = []) async throws {
        try await google(GoogleProductPagesImportCommand.self, "import", ["-f", file.path] + args)
    }
    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    /// Every file below a folder with its content, to prove that nothing changed.
    private func snapshot(_ folder: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            result[path] = try? Data(contentsOf: folder.appendingPathComponent(path))
        }
        return result
    }

    @Test("A Google page is exported in store order with all texts, and then counts as exported")
    func googleExport() async throws {
        try await withStore { root in
            let page = try LocalPage.complete(root)
            try LocalPage.texts(page, "tr-TR", title: "Kış, \"indirim\"")
            try LocalPage.write(LocalPage.png(1080, 1920), page, "en-US/phone/10-last.png")
            let partial = root.appendingPathComponent("partial")
            let out = root.appendingPathComponent("out")

            try await export(out, ["--dry-run"])
            #expect(!FileManager.default.fileExists(atPath: out.path))
            #expect(try LocalPage.load(root).status == .ready)
            try await export(partial, ["--locale", "tr-tr"])
            #expect(try LocalPage.load(root).status == .ready)
            #expect(try !text(partial.appendingPathComponent("listing.csv")).contains("en-US"))

            try await export(out)
            #expect(try LocalPage.load(root).status == .exported)
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("en-US/phone").path).sorted() == ["01.png", "02.png", "03_last.png"])
            let csv = try Data(contentsOf: out.appendingPathComponent("listing.csv"))
            #expect(csv.starts(with: [0xEF, 0xBB, 0xBF]))
            #expect(String(decoding: csv.dropFirst(3), as: UTF8.self) == "language,title,short_description,full_description\nen-US,Title,Short,Full\ntr-TR,\"Kış, \"\"indirim\"\"\",Short,Full\n")
            // Nothing else is written; tr-TR has no images, so no folder.
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted() == ["en-US", "listing.csv"])
            let exported = try LocalPage.load(root)
            #expect(GoogleProductPagesExportCommand.changes(of: exported, files: exported.file.lastExport?.files ?? [:]) == [])

            try LocalPage.texts(page, "en-US", title: "New")
            try FileManager.default.removeItem(at: page.appendingPathComponent("en-US/phone/10-last.png"))
            let page2 = try LocalPage.load(root)
            let files = try GoogleProductPage.fingerprints(folder: page, texts: page2.texts, slots: page2.slots)
            #expect(GoogleProductPagesExportCommand.changes(of: page2, files: files) == ["Changed: en-US/metadata/title.txt", "Removed: en-US/phone/10-last.png"])
            // A folder with files is never replaced, not even an earlier export.
            let before = try snapshot(out)
            await #expect(throws: CommandError.self) { try await export(out) }
            #expect(try snapshot(out) == before)
        }
    }

    @Test("Invalid pages, unknown languages, and folders with other files are refused without a change")
    func refusedExports() async throws {
        try await withStore { root in
            let page = try LocalPage.complete(root)
            let out = root.appendingPathComponent("out")
            await #expect(throws: CommandError.self) { try await export(out, ["--locale", "de-DE"]) }
            await #expect(throws: CommandError.self) { try await export(page) }
            await #expect(throws: CommandError.self) { try await export(page.appendingPathComponent("out")) }

            try LocalPage.write(Data("mine".utf8), out, "notes.txt")
            let before = try snapshot(out)
            await #expect(throws: CommandError.self) { try await export(out) }
            await #expect(throws: CommandError.self) { try await export(out, ["--dry-run"]) }
            #expect(try snapshot(out) == before)
            await #expect(throws: CommandError.self) { try await export(out.appendingPathComponent("notes.txt")) }

            try FileManager.default.removeItem(at: page.appendingPathComponent("en-US/metadata/title.txt"))
            await #expect(throws: CommandError.self) { try await export(root.appendingPathComponent("other")) }
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("other").path))
        }
    }

    @Test("A listing.csv saved by Excel with semicolons is imported; a dry run changes nothing")
    func editedExport() async throws {
        try await withStore { root in
            let page = try LocalPage.complete(root)
            let out = root.appendingPathComponent("out")
            try await export(out)
            let csv = out.appendingPathComponent("listing.csv")
            // As Excel saves it where the comma is the decimal separator.
            try Data("\u{FEFF}language;title;short_description;full_description\r\nen-US;Edited;Short;\"One\nTwo\"\r\n".utf8).write(to: csv)
            let before = try snapshot(page)
            try await importFile(csv, ["--dry-run"])
            #expect(try snapshot(page) == before)
            try await importFile(csv)
            #expect(try LocalPage.load(root).texts["en-US"] == ["title": "Edited", "short_description": "Short", "full_description": "One\nTwo"])
        }
    }

    @Test("Export followed by import changes nothing")
    func roundTrip() async throws {
        try await withStore { root in
            let page = try LocalPage.complete(root)
            try LocalPage.write(Data("- a, \"b\"; c\r\n\r\n= d 👩‍👩‍👧 ş\n".utf8), page, "en-US/metadata/full_description.txt")
            let out = root.appendingPathComponent("out")
            try await export(out)
            let before = try snapshot(page)
            try await importFile(out.appendingPathComponent("listing.csv"))
            #expect(try snapshot(page) == before)
        }
    }

    @Test("Import changes only filled cells, keeps folder names, and adds languages")
    func importRules() async throws {
        try await withStore { root in
            let page = try LocalPage.complete(root)
            let csv = root.appendingPathComponent("edited.csv")
            // Columns in another order, one left out, an empty column at the end, an empty row, and an empty cell.
            try Data("Title,LANGUAGE,full_description,\n,en-us,New full,\n,,,\nBaşlık,tr-TR,,\nTitel,de-DE,,\n".utf8).write(to: csv)
            await #expect(throws: CommandError.self) { try await importFile(csv, ["--locale", "fr-FR"]) }
            try await importFile(csv, ["--locale", "tr-tr"])
            #expect(try ProductPageTexts.languageFolders(of: page) == ["en-US", "tr-TR"])
            try await importFile(csv)
            #expect(try ProductPageTexts.languageFolders(of: page) == ["de-DE", "en-US", "tr-TR"])
            let texts = try LocalPage.load(root).texts
            #expect(texts["en-US"] == ["title": "Title", "short_description": "Short", "full_description": "New full"])
            #expect(texts["tr-TR"] == ["title": "Başlık"])
        }
    }

    @Test("Import names every problem with its row and column and writes nothing", arguments: [
        ("language,title\nen-US,\(String(repeating: "x", count: 31))", "Row 2, title: the text has 31 characters (limit 30)"),
        ("language,title\n\nen-US,#NAME?", "Row 3, title: '#NAME?' is a formula error"),
        ("language,title\nen-US,a\nEN-us,b", "Row 3: the language 'EN-us' is already in row 2"),
        ("language,title\n../x,a", "Row 2: '../x' is not a language code"),
        ("language,title\n,a", "Row 2: the language is missing"),
        ("language,name\nen-US,a", "Row 1: unknown column 'name'"),
        ("language,title,title\nen-US,a,b", "Row 1: the column 'title' is there more than once"),
        ("language,title\nen-US,a,b", "Row 2: a text is in a column without a name"),
        ("\"language,title\"\n\"en-US,a\"", "has no 'language' column"),
        ("", "has no 'language' column"),
        ("language,title\nen-US,\"a", "Row 2: a quoted cell has no closing quote"),
    ])
    func importProblems(csv: String, problem: String) async throws {
        try await withStore { root in
            let page = try LocalPage.complete(root)
            let before = try snapshot(page)
            let file = root.appendingPathComponent("bad.csv")
            // A good row first or last must not be written either.
            try Data((csv + (csv.hasSuffix("\"a") || csv.isEmpty ? "" : "\nfr-FR,Bon")).utf8).write(to: file)
            let error = await #expect(throws: CommandError.self) { try await importFile(file) }
            #expect(error?.message.contains(problem) == true, "\(error?.message ?? "")")
            #expect(try snapshot(page) == before)
        }
    }

    @Test("Apple pages export and import the promotional text with the same files, and change nothing in the store")
    func apple() async throws {
        try await withStore { root in
            let page = root.appendingPathComponent("apple-product-pages/p1")
            let out = root.appendingPathComponent("out")
            let router = PageStub.router()
            func run<T: BaseCommand>(_ type: T.Type, _ action: String, _ args: [String]) async throws {
                try await CmdStub.apple(router, ["apple", "product-pages", action, "--app-id", "123", "--product-page", "Winter"] + args, as: type)
            }
            await #expect(throws: CommandError.self) { try await run(AppleProductPagesExportCommand.self, "export", ["-o", out.path]) }

            try LocalPage.write(Data("Hello\n".utf8), page, "en-US/metadata/promotional_text.txt")
            try LocalPage.write(LocalPage.png(1320, 2868), page, "en-US/iphone-67/b.png")
            try LocalPage.write(LocalPage.png(1320, 2868), page, "en-US/iphone-67/a.png")
            try LocalPage.write(LocalPage.png(1320, 2868), page, "tr/APP_IPHONE_67/01.png")
            try await run(AppleProductPagesExportCommand.self, "export", ["-o", out.path])
            #expect(try text(out.appendingPathComponent("listing.csv")).hasSuffix("language,promotional_text\nen-US,Hello\ntr,\n"))
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("en-US/iphone-67").path).sorted() == ["01_a.png", "02_b.png"])
            #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("tr/iphone-67/01.png").path))

            let csv = root.appendingPathComponent("edited.csv")
            try Data("language,promotional_text\ntr,Merhaba\n".utf8).write(to: csv)
            try await run(AppleProductPagesImportCommand.self, "import", ["-f", csv.path])
            #expect(try text(page.appendingPathComponent("tr/metadata/promotional_text.txt")) == "Merhaba\n")
            #expect(PageStub.changes(router).isEmpty)

            try LocalPage.write(Data("x".utf8), page, "en-US/metadata/name.txt")
            try LocalPage.write(LocalPage.png(1, 1), page, "en-US/mac/01.png")
            try LocalPage.write(Data("no".utf8), page, "en-US/header/01.png")
            try LocalPage.write(LocalPage.png(1, 1), page, "en-US/header/02.png")
            let error = await #expect(throws: CommandError.self) {
                try await run(AppleProductPagesExportCommand.self, "export", ["-o", root.appendingPathComponent("other").path])
            }
            for part in ["name.txt can't be set", "mac/ is not an image type", "header/01.png is not a readable", "header/ has 2 images"] {
                #expect(error?.message.contains(part) == true, "\(part)")
            }
        }
    }
}
