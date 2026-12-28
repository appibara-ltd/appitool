import ArgumentParser
import Foundation
import Testing
@testable import appitool
import GoogleServices

private let package = ["--package-name", "com.example.app"]

/// A temporary store assets folder; commands inside `body` use it as `STORE_ASSETS_PATH`.
func withStore(_ body: (URL) async throws -> Void) async throws {
    let root = try TestFiles.makeTempDir("google-product-pages")
    defer { try? FileManager.default.removeItem(at: root) }
    try await AppitoolPaths.$testStoreAssetsRoot.withValue(root) { try await body(root) }
}

enum LocalPage {
    /// Header of a PNG: enough for the size checks, which don't decode images.
    static func png(_ width: Int, _ height: Int, alpha: Bool = false) -> Data {
        func bytes(_ value: Int) -> [UInt8] { [UInt8(value >> 24 & 255), UInt8(value >> 16 & 255), UInt8(value >> 8 & 255), UInt8(value & 255)] }
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8) + bytes(width) + bytes(height) + [8, alpha ? 6 : 2, 0, 0, 0])
    }

    static func jpeg(_ width: Int, _ height: Int) -> Data {
        Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 1, 2, 0xFF, 0xC4, 0, 3, 9, 0xFF, 0xFF, 0xC2, 0, 11, 8,
              UInt8(height >> 8), UInt8(height & 255), UInt8(width >> 8), UInt8(width & 255), 3, 0, 0, 0])
    }

    static func write(_ data: Data, _ root: URL, _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    static func texts(_ page: URL, _ locale: String, title: String = "Title") throws {
        for (key, value) in ["title": title, "short_description": "Short", "full_description": "Full"] {
            try write(Data(value.utf8), page, "\(locale)/metadata/\(key).txt")
        }
    }

    /// A page without problems: `google-product-pages/<id>/` with one language.
    @discardableResult
    static func complete(_ root: URL, id: String = "winter", name: String = "Winter") throws -> URL {
        let page = root.appendingPathComponent("google-product-pages/\(id)")
        try texts(page, "en-US")
        try write(png(512, 512, alpha: true), page, "en-US/icon/01.png")
        try write(jpeg(1024, 500), page, "en-US/feature-graphic/01.jpg")
        for index in 1...2 { try write(png(1080, 1920), page, "en-US/phone/0\(index).png") }
        try GoogleProductPageFile(name: name, defaultLanguage: "en-US").write(to: page)
        return page
    }

    static func load(_ root: URL, _ id: String = "winter") throws -> GoogleProductPage {
        try #require(try GoogleProductPage.load(
            id: id, root: root.appendingPathComponent("google-product-pages"), defaultStoreRoot: root.appendingPathComponent("google")
        ))
    }
}

@Suite("Google Product Pages")
struct GoogleProductPagesTests {
    private func run<T: BaseCommand>(_ type: T.Type, _ action: String, _ args: [String] = []) async throws {
        try await CmdStub.parse(["google", "product-pages", action] + package + args, as: type).execute()
    }

    private func create(_ args: [String]) async throws { try await run(GoogleProductPagesCreateCommand.self, "create", args) }
    private func check(_ args: [String]) async throws { try await run(GoogleProductPagesCheckCommand.self, "check", args) }

    // MARK: - IDs and image headers

    @Test("IDs are made from names", arguments: [
        ("Winter Sale", "winter-sale"), ("Kış İndirimi", "kis-indirimi"), ("  Été -- 2027! ", "ete-2027"),
        ("Straße", "strasse"), ("Appitool", "appitool"), ("冬", ""),
    ])
    func idFromName(name: String, id: String) {
        #expect(GoogleProductPageID.make(from: name) == id)
    }

    @Test("Only IDs a store link and a folder can have are accepted")
    func idRules() {
        for id in ["winter", "a.b-c_d~1", "2027"] { #expect(GoogleProductPageID.problem(id) == nil) }
        for id in ["", "Winter", "a b", "kış", "a/b", ".", "..", ".hidden", "a..b", "playintegrity"] {
            #expect(GoogleProductPageID.problem(id) != nil, "\(id)")
        }
    }

    @Test("Image size and alpha are read from the header; damaged files are refused")
    func imageHeader() throws {
        let png = try #require(StoreImageHeader(LocalPage.png(1080, 1920, alpha: true)))
        #expect(png.width == 1080 && png.height == 1920 && png.hasAlpha)
        #expect(StoreImageHeader(LocalPage.png(10, 20))?.hasAlpha == false)
        let jpeg = try #require(StoreImageHeader(LocalPage.jpeg(1024, 500)))
        #expect(jpeg.width == 1024 && jpeg.height == 500 && !jpeg.hasAlpha)
        #expect(StoreImageHeader((Data([1, 2]) + LocalPage.png(10, 20)).dropFirst(2))?.width == 10)
        for bad in [Data(), Data("text".utf8), LocalPage.png(0, 5), LocalPage.jpeg(9, 9).prefix(12), Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0, 0, 0, 0, 0, 0])] {
            #expect(StoreImageHeader(bad) == nil)
        }
    }

    // MARK: - Checks

    @Test("A complete page is ready, exported after an export, and ready again after a change")
    func statuses() async throws {
        try await withStore { root in
            let folder = try LocalPage.complete(root)
            var page = try LocalPage.load(root)
            #expect(page.problems == [] && page.warnings == [] && page.status == .ready && page.imageCount == 4)

            var file = page.file
            file.lastExport = .init(
                date: Date(timeIntervalSince1970: 1_800_000_000), name: page.name, defaultLanguage: "en-US",
                files: try GoogleProductPage.fingerprints(folder: folder, texts: page.texts, slots: page.slots)
            )
            #expect(file.lastExport?.files.count == 7)
            try file.write(to: folder)
            #expect(try GoogleProductPageFile.load(from: folder) == file)
            #expect(try LocalPage.load(root).status == .exported)

            try LocalPage.texts(folder, "en-US", title: "Changed")
            #expect(try LocalPage.load(root).status == .ready)
            try LocalPage.texts(folder, "en-US")
            try FileManager.default.moveItem(at: folder.appendingPathComponent("en-US/phone/02.png"), to: folder.appendingPathComponent("en-US/phone/03.png"))
            #expect(try LocalPage.load(root).status == .ready)
            try FileManager.default.moveItem(at: folder.appendingPathComponent("en-US/phone/03.png"), to: folder.appendingPathComponent("en-US/phone/02.png"))
            file.name = "Other"
            try file.write(to: folder)
            page = try LocalPage.load(root)
            #expect(page.status == .ready && page.name == "Other")
        }
    }

    @Test("Every problem is found and named with its language and file")
    func problems() async throws {
        try await withStore { root in
            let folder = try LocalPage.complete(root)
            try LocalPage.write(Data(String(repeating: "x", count: 31).utf8), folder, "tr-TR/metadata/title.txt")
            try LocalPage.write(LocalPage.png(100, 100), folder, "tr-TR/phone/01.png")
            try LocalPage.write(LocalPage.png(1000, 2001), folder, "tr-TR/tablet7/01.png")
            try LocalPage.write(LocalPage.png(400, 500), folder, "tr-TR/wear/01.png")
            try LocalPage.write(LocalPage.jpeg(512, 512), folder, "tr-TR/icon/01.jpg")
            try LocalPage.write(Data("no image".utf8), folder, "tr-TR/feature-graphic/01.png")
            try LocalPage.write(LocalPage.png(1080, 1920), folder, "tr-TR/banana/01.png")
            try LocalPage.write(LocalPage.png(1080, 1920), folder, "en-US/phone-screenshots/01.png")
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("images"), withIntermediateDirectories: true)
            let page = try LocalPage.load(root)
            #expect(page.status == .invalid)
            for part in [
                "Title is 31 characters", "[tr-TR] Short Description is missing", "phone/01.png: is 100 x 100", "phone/ has 1 image(s)",
                "tablet7/01.png: is 1000 x 2001", "wear/01.png: is 400 x 500; it must be square", "icon/01.jpg: must be png",
                "feature-graphic/01.png: is not a readable", "The folder 'banana' is not an image type", "More than one folder holds phone",
                "The folder 'images' is not a language code",
            ] {
                #expect(page.problems.contains { $0.contains(part) }, "\(part)")
            }
        }
    }

    @Test("Only the default language needs all images; it must have a folder")
    func requiredImages() async throws {
        try await withStore { root in
            let folder = try LocalPage.complete(root)
            try LocalPage.texts(folder, "tr-TR")
            #expect(try LocalPage.load(root).problems == [])
            try FileManager.default.removeItem(at: folder.appendingPathComponent("en-US/icon"))
            #expect(try LocalPage.load(root).problems == ["[en-US] App icon missing: icon/"])
            try GoogleProductPageFile(name: "Winter", defaultLanguage: "de-DE").write(to: folder)
            #expect(try LocalPage.load(root).problems == ["The default language 'de-DE' has no folder."])
        }
    }

    @Test("Missing languages of the default listing and transparent images are warnings, not problems")
    func warnings() async throws {
        try await withStore { root in
            let folder = try LocalPage.complete(root)
            try LocalPage.texts(root.appendingPathComponent("google"), "en-us")
            try LocalPage.texts(root.appendingPathComponent("google"), "fr-FR")
            try LocalPage.write(LocalPage.png(1080, 1920, alpha: true), folder, "en-US/phone/02.png")
            let page = try LocalPage.load(root)
            #expect(page.status == .ready && page.warnings.count == 2)
            #expect(page.warnings.contains { $0.contains("also has fr-FR.") })
            #expect(page.warnings.contains { $0.contains("phone/02.png") })
        }
        #expect(GoogleProductPageSupport.countWarning(50) == nil && GoogleProductPageSupport.countWarning(51) != nil)
    }

    // MARK: - Commands

    @Test("check --status compares the status by name and by ID; an unknown page is missing")
    func checkCommand() async throws {
        try await withStore { root in
            try await check(["--status", "missing"])
            try await check(["--product-page", "../google", "--status", "missing"])
            try LocalPage.complete(root)
            try await check(["-n", "Winter", "--status", "ready"])
            try await check(["--product-page", "winter", "--status", "ready", "--json"])
            await #expect(throws: ExitCode.failure) { try await check(["-n", "Winter", "--status", "exported"]) }
            try LocalPage.complete(root, id: "winter-2")
            await #expect(throws: CommandError.self) { try await check(["-n", "Winter"]) }
        }
        #expect(throws: (any Error).self) { try appitool.parseAsRoot(["google", "product-pages", "check", "-n", "a", "--product-page", "b"]) }
    }

    @Test("create makes a page once, keeps rendered images, and refuses a second one")
    func createEmpty() async throws {
        try await withStore { root in
            let pages = root.appendingPathComponent("google-product-pages")
            await #expect(throws: CommandError.self) { try await create([]) }
            try await create(["--locale", "tr-TR", "--dry-run"])
            #expect(!FileManager.default.fileExists(atPath: pages.path))

            try LocalPage.write(Data("tr-TR\n".utf8), root, "google/metadata/default_language.txt")
            try LocalPage.write(LocalPage.png(1080, 1920), pages, "winter-sale/tr-TR/phone/01.png")
            try await create(["-n", "Winter Sale"])
            let page = try LocalPage.load(root, "winter-sale")
            #expect(page.name == "Winter Sale" && page.file.defaultLanguage == "tr-TR" && page.imageCount == 1)
            await #expect(throws: CommandError.self) { try await create(["-n", "Winter Sale"]) }
            await #expect(throws: CommandError.self) { try await create(["-n", "Winter Sale", "--id", "other"]) }
            await #expect(throws: CommandError.self) { try await create(["-n", "冬"]) }
            try await create(["-n", "冬", "--id", "winter-ja", "--json"])
            #expect(try GoogleProductPage.scan(root: pages).ids == ["winter-ja", "winter-sale"])
        }
        for args in [["--id", "Winter"], ["--id", ".."], ["-n", " "], ["--locale", "english!"], ["--dry-run", "--json"]] {
            #expect(throws: (any Error).self) { try appitool.parseAsRoot(["google", "product-pages", "create"] + args) }
        }
    }

    private func defaultListing(download: StubResponse) -> StubRouter {
        PlayStub.listings(PlayStub.phoneImages(PlayStub.edits(), [.ok(#"{"images":[\#(PlayStub.image("i1", sha: "a")),\#(PlayStub.image("i2", sha: "b"))]}"#)]))
            .on("GET", where: { $0.path.hasSuffix("/details") }, [.ok(#"{"defaultLanguage":"en-US"}"#)])
            .on("GET", where: { $0.url.host == "lh3.googleusercontent.com" }, [download])
    }

    @Test("create --copy-default copies texts and images and changes nothing on Google Play")
    func createCopy() async throws {
        try await withStore { root in
            let pages = root.appendingPathComponent("google-product-pages")
            let args = ["google", "product-pages", "create", "-n", "Winter", "--copy-default"] + package

            let failing = defaultListing(download: .status(500))
            await #expect(throws: (any Error).self) { try await CmdStub.google(failing, args, as: GoogleProductPagesCreateCommand.self) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: pages.path) == [])

            let router = defaultListing(download: StubResponse(200, LocalPage.png(1080, 1920), headers: ["Content-Type": "image/png"]))
            try await CmdStub.google(router, args + ["--dry-run"], as: GoogleProductPagesCreateCommand.self)
            #expect(try FileManager.default.contentsOfDirectory(atPath: pages.path) == [])
            try await CmdStub.google(router, args, as: GoogleProductPagesCreateCommand.self)
            let page = try LocalPage.load(root)
            #expect(page.texts["en-US"] == ["title": "T", "short_description": "S", "full_description": "F"])
            #expect(page.slots.map { $0.files.map(\.lastPathComponent) } == [["01.png", "02.png"]])
            #expect(!CmdStub.has(router, "POST", ":commit"))
            #expect(try FileManager.default.contentsOfDirectory(atPath: pages.path) == ["winter"])

            try LocalPage.write(LocalPage.png(1, 1), pages, "summer/en-US/phone/01.png")
            await #expect(throws: CommandError.self) { try await create(["-n", "Summer", "--copy-default"]) }
        }
    }

    @Test("list, update, and delete change only the local page")
    func listUpdateDelete() async throws {
        try await withStore { root in
            try await run(GoogleProductPagesListCommand.self, "list")
            let folder = try LocalPage.complete(root)
            try LocalPage.write(LocalPage.png(1, 1), root, "google-product-pages/rendered/en-US/phone/01.png")
            let scanned = try GoogleProductPage.scan(root: root.appendingPathComponent("google-product-pages"))
            #expect(scanned.ids == ["winter"] && scanned.unregistered == ["rendered"])
            try await run(GoogleProductPagesListCommand.self, "list")
            try await run(GoogleProductPagesListCommand.self, "list", ["--product-page", "Winter", "--json"])
            await #expect(throws: CommandError.self) { try await run(GoogleProductPagesListCommand.self, "list", ["--product-page", "x"]) }

            try await run(GoogleProductPagesUpdateCommand.self, "update", ["--id", "winter", "-n", "New", "--dry-run"])
            #expect(try LocalPage.load(root).name == "Winter")
            try await run(GoogleProductPagesUpdateCommand.self, "update", ["--id", "winter", "-n", "New"])
            #expect(try LocalPage.load(root).name == "New")

            // An ID can never reach outside the pages folder.
            for id in ["..", "../google", "missing"] {
                await #expect(throws: CommandError.self) { try await run(GoogleProductPagesDeleteCommand.self, "delete", ["--id", id]) }
            }
            try await run(GoogleProductPagesDeleteCommand.self, "delete", ["--id", "winter", "--dry-run"])
            #expect(FileManager.default.fileExists(atPath: folder.path))
            try await run(GoogleProductPagesDeleteCommand.self, "delete", ["--id", "winter"])
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
    }

    @Test("A damaged page.json is an error that names the file")
    func damagedFile() async throws {
        try await withStore { root in
            try LocalPage.write(Data("{".utf8), root, "google-product-pages/winter/page.json")
            let error = await #expect(throws: CommandError.self) { try await check(["--product-page", "winter"]) }
            #expect(error?.message.contains("winter/page.json") == true)
        }
    }

    @Test("JSON has the status and always the same keys")
    func json() async throws {
        try await withStore { root in
            try LocalPage.complete(root)
            func object(_ page: GoogleProductPage?) throws -> [String: Any] {
                let text = try AppleProductPageJSON.string(GoogleProductPageJSON(page: page, packageName: "com.a"))
                return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            }
            let missing = try object(nil)
            #expect(missing["status"] as? String == "missing" && missing["page"] is NSNull)
            let page = try #require(try object(try LocalPage.load(root))["page"] as? [String: Any])
            #expect(page["url"] as? String == "https://play.google.com/store/apps/details?id=com.a&listing=winter")
            #expect(Set(page.keys) == ["id", "name", "url", "defaultLanguage", "languages", "images", "folder", "problems", "warnings"])
        }
    }
}
