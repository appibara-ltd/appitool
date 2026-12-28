import ArgumentParser
import Foundation
import Testing
@testable import appitool
import AppStoreConnectAPI
@testable import AppleServices

enum PageStub {
    static func page(_ id: String = "p1", name: String = "Winter") -> String {
        ASCStub.res("appCustomProductPages", id, #"{"name":"\#(name)","url":"https://apps.apple.com/x?ppid=\#(id)","visible":true}"#)
    }

    static func version(_ id: String = "v1", _ number: String = "1", state: String = "PREPARE_FOR_SUBMISSION", deepLink: String? = nil) -> String {
        let link = deepLink.map { #","deepLink":"\#($0)""# } ?? ""
        return ASCStub.res("appCustomProductPageVersions", id, #"{"version":"\#(number)","state":"\#(state)"\#(link)}"#)
    }

    static func localization(_ locale: String, text: String?) -> String {
        let value = text.map { #","promotionalText":"\#($0)""# } ?? ""
        return ASCStub.res("appCustomProductPageLocalizations", "loc-\(locale)", #"{"locale":"\#(locale)"\#(value)}"#)
    }

    /// Pages of app `123`; `versions` answers every version request in order, the last one repeating.
    static func router(pages: [String] = [page()], versions: [[String]] = [[version()]]) -> StubRouter {
        StubRouter()
            .on("GET", "/v1/apps/123/appCustomProductPages", .ok(ASCStub.list(pages)))
            .on("GET", "/v1/apps/123", .ok(ASCStub.single(AppleJSON.app())))
            .on("GET", where: { $0.url.absoluteString.contains("/appCustomProductPageVersions") && !$0.url.absoluteString.contains("Localizations") }, versions.map { .ok(ASCStub.list($0)) })
            .on("GET", "/v1/appCustomProductPages/unknown", ASCStub.notFound)
            .on("GET", "/v1/appCustomProductPages/", .ok(ASCStub.single(pages.first ?? page())))
            .on("POST", "/v1/appCustomProductPageVersions", ASCStub.created(ASCStub.single(version("v2", "2"))))
            .on("POST", "/v1/appCustomProductPages", ASCStub.created(ASCStub.single(page())))
            .on("PATCH", "/v1/appCustomProductPageVersions/", .ok(ASCStub.single(version())))
            .on("PATCH", "/v1/appCustomProductPages/", .ok(ASCStub.single(page())))
            .on("DELETE", "/v1/appCustomProductPages/", ASCStub.noContent)
    }

    static func changes(_ router: StubRouter) -> [StubRequest] { router.log.requests.filter { $0.method != "GET" } }

    /// Paths of the changing requests; the stub transport joins the base URL and path with a double slash.
    static func changedPaths(_ router: StubRouter) -> [String] { changes(router).map { $0.path.replacingOccurrences(of: "//", with: "/") } }
}

@Suite("Custom Product Pages", .serialized)
struct ProductPagesTests {
    private let app = ["--app-id", "123"]

    private func check(_ router: StubRouter, _ args: [String] = []) async throws {
        try await CmdStub.apple(router, ["apple", "product-pages", "check"] + app + args, as: AppleProductPagesCheckCommand.self)
    }

    private func create(_ router: StubRouter, _ args: [String] = []) async throws {
        try await CmdStub.apple(router, ["apple", "product-pages", "create"] + app + args, as: AppleProductPagesCreateCommand.self)
    }

    private func update(_ router: StubRouter, _ args: [String]) async throws {
        try await CmdStub.apple(router, ["apple", "product-pages", "update", "--id", "p1"] + args, as: AppleProductPagesUpdateCommand.self)
    }

    // MARK: - Versions and status

    @Test("The newest version is found by comparing numbers, not text")
    func newestVersion() throws {
        func sorted(_ numbers: [String?]) throws -> [String?] {
            try ProductPageVersionInfo.newestFirst(numbers.map { .init(id: $0 ?? "none", number: $0, state: nil) }).map(\.number)
        }
        #expect(try sorted(["9", "10", "1"]) == ["10", "9", "1"])
        #expect(try sorted(["1.9", "1.10", "1"]) == ["1.10", "1.9", "1"])
        #expect(try sorted(["draft"]) == ["draft"])
        for bad in ["draft", "", "1.", "-1", nil] as [String?] {
            #expect(throws: AppStoreServiceError.self) { _ = try sorted(["1", bad]) }
        }
    }

    @Test("Every version state maps to one status", arguments: [
        ("PREPARE_FOR_SUBMISSION", ProductPageStatus.editable), ("REJECTED", .editable),
        ("APPROVED", .approved), ("REPLACED_WITH_NEW_VERSION", .approved),
        ("READY_FOR_REVIEW", .locked), ("WAITING_FOR_REVIEW", .locked), ("IN_REVIEW", .locked), ("ACCEPTED", .locked),
    ])
    func statusOfState(state: String, status: ProductPageStatus) async throws {
        let versions = [[PageStub.version(state: state)]]
        try await check(PageStub.router(versions: versions), ["-n", "Winter", "--status", status.rawValue])
        let other = status == .locked ? "editable" : "locked"
        await #expect(throws: ExitCode.failure) {
            try await check(PageStub.router(versions: versions), ["-n", "Winter", "--status", other])
        }
        let router = PageStub.router(versions: versions)
        if status == .approved {
            try await create(router, ["-n", "Winter"])
            #expect(PageStub.changedPaths(router) == ["/v1/appCustomProductPageVersions"])
        } else {
            await #expect(throws: CommandError.self) { try await create(router, ["-n", "Winter"]) }
            #expect(PageStub.changes(router).isEmpty)
        }
    }

    @Test("A page without a version is approved: the next version can be created")
    func noVersion() {
        #expect(ProductPageInfo(id: "p", name: nil, versions: []).status == .approved)
        #expect(ProductPageInfo(id: "p", name: nil, versions: [.init(id: "v", number: "1", state: nil)]).status == .locked)
    }

    @Test("Included versions are used when complete, and pages beyond the first response are read")
    func listPagination() async throws {
        let rel = #"{"appCustomProductPageVersions":{"data":[{"type":"appCustomProductPageVersions","id":"v1"}]}}"#
        let first = ASCStub.res("appCustomProductPages", "p1", #"{"name":"One"}"#, rel: rel)
        let router = StubRouter()
            .on("GET", "cursor=2", .ok(ASCStub.list([PageStub.page("p2", name: "Two")])))
            .on("GET", "/v1/apps/123/appCustomProductPages", .ok(ASCStub.list([first], next: "\(ASCStub.base)/v1/apps/123/appCustomProductPages?cursor=2", included: [PageStub.version()])))
            .on("GET", "/v1/appCustomProductPages/p2/appCustomProductPageVersions", .ok(ASCStub.list([PageStub.version("v9", "9"), PageStub.version("v10", "10")])))
        let pages = try await DefaultNetworkStub.with(router) { session in
            try await ASCStub.service(router, session: session).fetchProductPages(appId: "123")
        }
        #expect(pages.map(\.id) == ["p1", "p2"])
        #expect(pages[0].newestVersion?.id == "v1")
        #expect(pages[1].versions.map(\.id) == ["v10", "v9"])
        #expect(!CmdStub.has(router, "GET", "/appCustomProductPages/p1/"))
    }

    // MARK: - Choosing a page

    @Test("Name, ID, default name, unknown ID, and duplicate names")
    func selection() async throws {
        let default1 = PageStub.router(pages: [PageStub.page("p0", name: "Appitool")])
        try await check(default1, ["--status", "editable"])
        try await check(PageStub.router(), ["--status", "missing"])
        try await check(PageStub.router(), ["--product-page", "p1", "--status", "editable"])

        for command in [check, create] {
            let unknown = PageStub.router()
            await #expect(throws: CommandError.self) { try await command(unknown, ["--product-page", "nope"]) }
            #expect(PageStub.changes(unknown).isEmpty)
            let twice = PageStub.router(pages: [PageStub.page("p1"), PageStub.page("p2")])
            let error = await #expect(throws: CommandError.self) { try await command(twice, ["-n", "Winter"]) }
            #expect(error?.message.contains("p1, p2") == true)
        }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["apple", "product-pages", "check", "-n", "A", "--product-page", "p1"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["apple", "product-pages", "check", "--status", "bogus"]) }
    }

    @Test("list shows all pages, one page, and fails for an unknown one")
    func list() async throws {
        let base = ["apple", "product-pages", "list"] + app
        try await CmdStub.apple(PageStub.router(), base + ["--versions"], as: AppleProductPagesListCommand.self)
        try await CmdStub.apple(PageStub.router(), base + ["--product-page", "Winter", "--json"], as: AppleProductPagesListCommand.self)
        try await CmdStub.apple(PageStub.router(pages: []), base, as: AppleProductPagesListCommand.self)
        await #expect(throws: CommandError.self) {
            try await CmdStub.apple(PageStub.router(), base + ["--product-page", "Summer"], as: AppleProductPagesListCommand.self)
        }
    }

    // MARK: - create

    @Test("A new page is sent with its first version and the app's primary language")
    func createPage() async throws {
        let router = PageStub.router(pages: [])
        try await create(router, ["--deep-link", "myapp://winter"])
        #expect(PageStub.changedPaths(router) == ["/v1/appCustomProductPages"])
        let body = try #require(PageStub.changes(router).first).json()
        let data = try #require(body["data"] as? [String: Any])
        #expect((data["attributes"] as? [String: Any])?["name"] as? String == "Appitool")
        let included = try #require(body["included"] as? [[String: Any]])
        let version = try #require(included.first { $0["type"] as? String == "appCustomProductPageVersions" })
        let language = try #require(included.first { $0["type"] as? String == "appCustomProductPageLocalizations" })
        #expect((version["attributes"] as? [String: Any])?["deepLink"] as? String == "myapp://winter")
        #expect((language["attributes"] as? [String: Any])?["locale"] as? String == "en-US")

        // The page points to the version and the version to the language, by their placeholder IDs.
        func linkedId(_ resource: [String: Any], _ name: String) -> String? {
            let relationship = (resource["relationships"] as? [String: Any])?[name] as? [String: Any]
            return (relationship?["data"] as? [[String: Any]])?.first?["id"] as? String
        }
        #expect(linkedId(data, "appCustomProductPageVersions") == version["id"] as? String)
        #expect(linkedId(version, "appCustomProductPageLocalizations") == language["id"] as? String)
    }

    @Test("A page App Store Connect refuses is reported with its reason")
    func createRefused() async throws {
        let router = StubRouter()
            .on("GET", "/v1/apps/123/appCustomProductPages", .ok(ASCStub.list([])))
            .on("GET", "/v1/apps/123", .ok(ASCStub.single(AppleJSON.app())))
            .on("POST", "/v1/appCustomProductPages", .status(409, ASCStub.errors(409)))
        let error = await #expect(throws: CommandError.self) { try await create(router) }
        #expect(error?.message.contains("Something failed") == true)
    }

    @Test("create --dry-run sends no changing request, and can't print JSON")
    func createDryRun() async throws {
        for pages in [[], [PageStub.page()]] {
            let router = PageStub.router(pages: pages, versions: [[PageStub.version(state: "APPROVED")]])
            try await create(router, ["-n", "Winter", "--dry-run"])
            #expect(PageStub.changes(router).isEmpty)
        }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["apple", "product-pages", "create", "--dry-run", "--json"]) }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["apple", "product-pages", "create", "--deep-link", ""]) }
    }

    @Test("A next version is compared with the previous one, whose promotional texts may be lost")
    func createNextVersion() async throws {
        let old = PageStub.version("v1", "1", state: "APPROVED", deepLink: "myapp://winter")
        let router = PageStub.router(versions: [[old], [old, PageStub.version("v2", "2")]])
            .on("GET", "/v1/appCustomProductPageVersions/v1/", .ok(ASCStub.list([PageStub.localization("en-US", text: "Hi")])))
            .on("GET", "/v1/appCustomProductPageVersions/v2/", .ok(ASCStub.list([])))
        try await create(router, ["-n", "Winter", "--json"])
        #expect(CmdStub.has(router, "GET", "/appCustomProductPageVersions/v1/appCustomProductPageLocalizations"))
        #expect(CmdStub.has(router, "GET", "/appCustomProductPageVersions/v2/appCustomProductPageLocalizations"))

        func texts(_ values: [String: String?]) -> [ProductPageLocalizationInfo] {
            values.map { .init(id: $0.key, locale: $0.key, promotionalText: $0.value) }
        }
        let lost = AppleProductPageSupport.localesWithLostPromotionalText
        #expect(lost(texts(["tr": "a", "en-US": "b", "de-DE": nil]), texts(["en-US": " "])) == ["en-US", "tr"])
        #expect(lost(texts(["tr": "a"]), texts(["tr": "a"])) == [])
    }

    // MARK: - update

    @Test("--no-deep-link sends null; an update without a deep link option doesn't touch the version")
    func updateDeepLink() async throws {
        let linked = [[PageStub.version(deepLink: "myapp://winter")]]
        let removal = PageStub.router(versions: linked)
        try await update(removal, ["--no-deep-link"])
        let request = try #require(PageStub.changes(removal).first)
        #expect(request.path == "/v1/appCustomProductPageVersions/v1")
        if urlProtocolSeesUploadBodies {
            let attributes = (request.json()["data"] as? [String: Any])?["attributes"] as? [String: Any]
            #expect(attributes?["deepLink"] is NSNull)
        }

        let rename = PageStub.router(versions: linked)
        try await update(rename, ["-n", "Sale", "--no-visible"])
        #expect(PageStub.changedPaths(rename) == ["/v1/appCustomProductPages/p1"])
        #expect(!PageStub.changes(rename)[0].bodyString.contains("deepLink"))

        let onlyName = PageStub.router()
        try await update(onlyName, ["-n", "Sale"])
        #expect(!PageStub.changes(onlyName)[0].bodyString.contains("visible"))

        let nothing = PageStub.router()
        try await update(nothing, ["--no-deep-link"])
        #expect(PageStub.changes(nothing).isEmpty)
    }

    @Test("A deep link needs an editable version; nothing is changed without one")
    func updateLocked() async throws {
        for state in ["IN_REVIEW", "APPROVED"] {
            let router = PageStub.router(versions: [[PageStub.version(state: state)]])
            await #expect(throws: CommandError.self) { try await update(router, ["-n", "Sale", "--deep-link", "myapp://x"]) }
            #expect(PageStub.changes(router).isEmpty)
        }
        let dry = PageStub.router()
        try await update(dry, ["-n", "Sale", "--deep-link", "myapp://x", "--dry-run"])
        #expect(PageStub.changes(dry).isEmpty)
        for args in [[], ["--deep-link", ""], ["--deep-link", "a://b", "--no-deep-link"], ["-n", " "]] {
            #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["apple", "product-pages", "update", "--id", "p1"] + args) }
        }
    }

    // MARK: - delete

    @Test("delete removes the page, supports dry runs, and is guarded in CI")
    func delete() async throws {
        let base = ["apple", "product-pages", "delete"]
        let router = PageStub.router()
        try await CmdStub.apple(router, base + ["--id", "p1", "--dry-run"], as: AppleProductPagesDeleteCommand.self)
        #expect(PageStub.changes(router).isEmpty)
        try await CmdStub.apple(router, base + ["--id", "p1"], as: AppleProductPagesDeleteCommand.self)
        #expect(PageStub.changes(router).map(\.method) == ["DELETE"])
        await #expect(throws: AppStoreServiceError.self) {
            try await CmdStub.apple(PageStub.router(), base + ["--id", "unknown"], as: AppleProductPagesDeleteCommand.self)
        }
        let guarded: AppleProductPagesDeleteCommand = try CmdStub.parse(base + ["--id", "p1", "--ci"])
        #expect(guarded.ciSkipResolution(environment: [:]) != nil)
    }

    // MARK: - JSON and folders

    @Test("The JSON has fixed names and writes empty values as null")
    func json() throws {
        func object(_ value: AppleProductPageJSON) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(try AppleProductPageJSON.string(value).utf8)) as? [String: Any])
        }
        let missing = try object(.init(page: nil))
        #expect(missing["status"] as? String == "missing")
        #expect(missing["page"] is NSNull)

        let info = ProductPageInfo(id: "p1", name: nil, versions: [.init(id: "v1", number: "1", state: "APPROVED")])
        let page = try #require(try object(.init(page: info))["page"] as? [String: Any])
        #expect(Set(page.keys) == ["id", "name", "url", "visible", "version"])
        #expect(page["name"] is NSNull && page["url"] is NSNull && page["visible"] is NSNull)
        let version = try #require(page["version"] as? [String: Any])
        #expect(Set(version.keys) == ["id", "number", "state", "deepLink"])
        #expect(version["deepLink"] is NSNull)

        let full = try #require(try object(.init(page: info, includesVersions: true))["page"] as? [String: Any])
        #expect((full["versions"] as? [Any])?.count == 1)
        let empty = try #require(try object(.init(page: .init(id: "p", name: "A", versions: []), includesVersions: true))["page"] as? [String: Any])
        #expect(empty["version"] is NSNull && (empty["versions"] as? [Any])?.isEmpty == true)
    }

    @Test("With --json, messages go to standard error")
    func jsonLogging() throws {
        for action in ["list", "check", "create"] {
            let json = try #require(try appitool.parseAsRoot(["apple", "product-pages", action, "--json"]) as? any BaseCommand)
            #expect(json.logsToStandardError)
            let text = try #require(try appitool.parseAsRoot(["apple", "product-pages", action]) as? any BaseCommand)
            #expect(!text.logsToStandardError)
        }
    }

    @Test("Page folders use the ID, next to 'apple', and count as iOS assets")
    func folders() {
        let root = URL(fileURLWithPath: "/tmp/store")
        #expect(AppitoolPaths.productPageAssetsDirectory(project: "com.a", pageId: "p1", customRoot: root).path == "/tmp/store/apple-product-pages/p1")
        #expect(AppitoolPaths.productPageAssetsDirectory(project: "com.a", pageId: "p1", customRoot: nil).path.hasSuffix("/assets/com.a/apple-product-pages/p1"))
        #expect(CleanCommand.assetStores(platform: "ios") == ["apple", "apple-product-pages"])
        #expect(CleanCommand.assetStores(platform: "android") == ["google", "google-product-pages"])
        #expect(CleanCommand.assetStores(platform: "all").isEmpty)
    }

    @Test("Product page limits: a maximum, no maximum, and not listed")
    func limits() {
        let feature = "CUSTOM_PRODUCT_PAGES"
        let reference = AssetLibraryReference(
            specs: [], groups: [], groupSpecs: [],
            limits: [
                .init(feature: "APP_STORE_VERSIONS", placementType: .APP_SCREENSHOT, groupIds: ["B"], maxCount: 5),
                .init(feature: feature, placementType: .APP_SCREENSHOT, groupIds: ["A"], maxCount: 10),
            ],
            featurePlacementTypes: [feature: [.APP_SCREENSHOT, .PRODUCT_PAGE_HEADER_ASSET]]
        )
        #expect(reference.productPageLimit(type: .APP_SCREENSHOT, groupId: "A") == "max 10")
        #expect(reference.productPageLimit(type: .APP_SCREENSHOT, groupId: "B") == "not listed by Apple")
        #expect(reference.productPageLimit(type: .PRODUCT_PAGE_HEADER_ASSET, groupId: nil) == "listed, without a maximum")
        #expect(reference.productPageLimit(type: .APP_STORE_SEARCH_RESULTS_ASSET, groupId: nil) == "not listed by Apple")
    }
}

// MARK: - apple assets --product-page

@Suite("Custom Product Page Assets", .serialized)
struct ProductPageAssetsTests {
    private let args = ["--app-id", "123", "--product-page", "Winter"]

    /// Page `p1` (one version) with languages `loc-<locale>`, and the Asset Library upload routes.
    private func router(state: String = "PREPARE_FOR_SUBMISSION", placements: [String] = [], locales: [String] = ["en-US"], upload: StubResponse? = nil) -> StubRouter {
        let router = StubRouter()
        if let upload { router.on("POST", "/v1/appAssetLibraryImages", upload) }
        router
            .on("GET", "/v1/appCustomProductPageVersions/v1/", .ok(ASCStub.list(locales.map { PageStub.localization($0, text: nil) })))
            .on("GET", "/v1/appCustomProductPages/p1/", .ok(ASCStub.list([PageStub.version(state: state)])))
            .on("GET", "/v1/apps/123/appCustomProductPages", .ok(ASCStub.list([PageStub.page()])))
            .on("GET", "/assetLibrary", .ok(ASCStub.single(ASCStub.res("appAssetLibraries", "lib1"))))
            .on("GET", where: { request in
                // Requests for one slot: the slots the tests upload to are empty.
                request.url.absoluteString.contains("/placements") && (request.query.contains("placementGroup%5D") || request.query.contains("placementGroup]"))
            }, [.ok(ASCStub.list([]))])
            .on("GET", "/placements", .ok(ASCStub.list(placements)))
            .on("POST", "/v1/appCustomProductPageLocalizations", ASCStub.created(ASCStub.single(PageStub.localization("tr", text: nil))))
        return AssetStub.uploads(router)
    }

    private func upload(_ router: StubRouter, _ root: URL, _ extra: [String]) async throws {
        try await CmdStub.apple(router, ["apple", "assets", "upload", "--no-wait-processing", "-f", root.path] + args + extra, as: AppleAssetsUploadCommand.self)
    }

    private func withTree(_ folders: [(locale: String, type: String)] = [("en-US", "iphone-67")], _ body: (URL) async throws -> Void) async throws {
        let root = try TestFiles.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in folders { _ = try AssetStub.tree(root, locale: folder.locale, type: folder.type, files: ["1.png": "a"]) }
        try await body(root)
    }

    private static let ipad = AssetStub.placement("ipad-1", group: "IPAD_13_PROFILE")

    @Test("An upload places images and their order on the page's language, never on an app version's")
    func uploadParent() async throws {
        try await withTree([("en-US", "iphone-67"), ("en-US", "header"), ("tr", "iphone-67")]) { root in
            let router = router()
            try await upload(router, root, ["--replace"])
            let placed = PageStub.changes(router).filter { $0.path.hasSuffix("/appAssetLibraryPlacements") }
            #expect(placed.count == 3)
            #expect(placed.allSatisfy { $0.bodyString.contains("appCustomProductPageLocalizations") && !$0.bodyString.contains("appStoreVersionLocalizations") })
            // The missing language was added to the page version.
            let language = try #require(PageStub.changes(router).first { $0.path.hasSuffix("/appCustomProductPageLocalizations") })
            #expect(language.bodyString.contains("\"tr\"") && language.bodyString.contains("\"v1\""))
            #expect(!CmdStub.has(router, "GET", "/appStoreVersions"))
            let manifest = try #require(try ScreenshotManifest.load(from: root.appendingPathComponent("en-US/iphone-67")))
            #expect(manifest.versionId == "v1")
        }
    }

    @Test("Without an editable version, or with an unknown page, nothing is changed, also in a dry run")
    func notEditable() async throws {
        try await withTree { root in
            for state in ["APPROVED", "IN_REVIEW"] {
                for extra in [["--replace"], ["--sync"], ["--dry-run"]] {
                    let router = router(state: state)
                    await #expect(throws: CommandError.self) { try await upload(router, root, extra) }
                    #expect(PageStub.changes(router).isEmpty)
                }
            }
            let unknown = router()
            await #expect(throws: CommandError.self) {
                try await CmdStub.apple(unknown, ["apple", "assets", "upload", "--app-id", "123", "--product-page", "nope", "--dry-run", "-f", root.path], as: AppleAssetsUploadCommand.self)
            }
            #expect(PageStub.changes(unknown).isEmpty)
        }
    }

    @Test("A dry run reads the page and changes nothing, even with a missing language")
    func dryRun() async throws {
        try await withTree([("en-US", "iphone-67"), ("tr", "iphone-67")]) { root in
            let router = router(placements: [Self.ipad])
            try await upload(router, root, ["--replace", "--prune", "--dry-run"])
            #expect(PageStub.changes(router).isEmpty)
            #expect(CmdStub.has(router, "GET", "/placements"))
        }
    }

    @Test("Types a page can't have are refused before any change")
    func refusedTypes() async throws {
        for type in ["watch-10", "mac", "apple-tv", "vision-pro", "imessage-iphone-67"] {
            try await withTree([("en-US", "iphone-67"), ("en-US", type)]) { root in
                let router = router()
                let error = await #expect(throws: CommandError.self) { try await upload(router, root, ["--replace"]) }
                #expect(error?.message.contains("1.png") == true)
                #expect(PageStub.changes(router).isEmpty)
            }
        }
        for type in ["iphone-67", "iphone-duo", "ipad-pro-129", "header", "search"] {
            #expect(try AppleAssetSlot.parse(type).isAllowedOnProductPages)
        }
    }

    @Test("Screenshots outside the folder stay without --prune, and are removed last with it")
    func prune() async throws {
        try await withTree { root in
            let kept = router(placements: [Self.ipad])
            try await upload(kept, root, ["--replace"])
            #expect(!CmdStub.has(kept, "DELETE", "ipad-1"))

            let pruned = router(placements: [Self.ipad, AssetStub.placement("odd", group: "UNKNOWN_PROFILE")])
            try await upload(pruned, root, ["--replace", "--prune"])
            #expect(PageStub.changes(pruned).last?.path.hasSuffix("ipad-1") == true)
            #expect(CmdStub.count(pruned, "DELETE", "ipad-1") == 1)

            let failing = router(placements: [Self.ipad], upload: .status(500, ASCStub.errors(500)))
            await #expect(throws: (any Error).self) { try await upload(failing, root, ["--replace", "--prune"]) }
            #expect(!CmdStub.has(failing, "DELETE", "ipad-1"))
        }
    }

    @Test("Options that can't be combined are refused")
    func options() {
        func fails(_ action: String, _ extra: [String]) {
            #expect(throws: (any Error).self, "\(action) \(extra)") { _ = try appitool.parseAsRoot(["apple", "assets", action] + extra) }
        }
        let page = ["--product-page", "p1"]
        for action in ["list", "upload", "download", "delete"] {
            fails(action, page + ["--app-version", "1.0"])
            fails(action, page + ["-p", "macos"])
            fails(action, ["--product-page", ""])
        }
        fails("upload", page + ["--all-locales", "-t", "header", "-f", "a.png"])
        fails("upload", ["--prune", "--replace"])
        fails("upload", page + ["--prune"])
        fails("upload", page + ["--prune", "--sync"])
        fails("upload", page + ["--prune", "--replace", "--locale", "tr"])
        fails("upload", page + ["--prune", "--replace", "-t", "iphone-67"])
        fails("list", ["--page-version", "1"])
        fails("upload", page + ["--page-version", "1"])
        fails("delete", page + ["--id", "x"])
    }

    @Test("list, download and delete use the page; --page-version picks a version to read")
    func readAndDelete() async throws {
        let reading = router(placements: [Self.ipad])
        try await CmdStub.apple(reading, ["apple", "assets", "list", "--page-version", "1"] + args, as: AppleAssetsListCommand.self)
        #expect(CmdStub.has(reading, "GET", "/appCustomProductPageLocalizations/loc-en-US/placements"))
        await #expect(throws: CommandError.self) {
            try await CmdStub.apple(router(), ["apple", "assets", "list", "--page-version", "7"] + args, as: AppleAssetsListCommand.self)
        }
        try await CmdStub.apple(router(placements: [Self.ipad]), ["apple", "assets", "download", "--dry-run"] + args, as: AppleAssetsDownloadCommand.self)

        let deletion = ["apple", "assets", "delete", "--all", "--locale", "en-US", "-t", "header"] + args
        let locked = router(state: "IN_REVIEW")
        await #expect(throws: CommandError.self) { try await CmdStub.apple(locked, deletion, as: AppleAssetsDeleteCommand.self) }
        let editable = router(placements: [AssetStub.placement("h1", type: "PRODUCT_PAGE_HEADER_ASSET", group: nil)])
        try await CmdStub.apple(editable, deletion, as: AppleAssetsDeleteCommand.self)
        #expect(CmdStub.has(editable, "DELETE", "/v1/appAssetLibraryPlacements/h1"))
    }
}

// MARK: - apple metadata upload --product-page

@Suite("Custom Product Page Metadata", .serialized)
struct ProductPageMetadataTests {
    private func router(state: String = "PREPARE_FOR_SUBMISSION", text: String? = "Old") -> StubRouter {
        StubRouter()
            .on("GET", "/v1/appCustomProductPageVersions/v1/", .ok(ASCStub.list([PageStub.localization("en-US", text: text)])))
            .on("GET", "/v1/appCustomProductPages/p1/", .ok(ASCStub.list([PageStub.version(state: state)])))
            .on("GET", "/v1/apps/123/appCustomProductPages", .ok(ASCStub.list([PageStub.page()])))
            .on("PATCH", "/v1/appCustomProductPageLocalizations/", .ok(ASCStub.single(PageStub.localization("en-US", text: "New"))))
            .on("POST", "/v1/appCustomProductPageLocalizations", ASCStub.created(ASCStub.single(PageStub.localization("tr", text: "Yeni"))))
    }

    private func upload(_ router: StubRouter, files: [String: String], _ extra: [String] = []) async throws {
        let root = try TestFiles.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, content) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        try await CmdStub.apple(
            router, ["apple", "metadata", "upload", "--app-id", "123", "--product-page", "Winter", "-f", root.path] + extra,
            as: AppleMetadataUploadCommand.self
        )
    }

    private let english = "en-US/metadata/promotional_text.txt"

    @Test("Changed texts are sent to the page's languages, and a missing language is added with its text")
    func sends() async throws {
        let router = router()
        try await upload(router, files: [english: "New\n", "tr/metadata/promotional_text.txt": "Yeni"])
        #expect(PageStub.changedPaths(router) == ["/v1/appCustomProductPageLocalizations/loc-en-US", "/v1/appCustomProductPageLocalizations"])
        let bodies = PageStub.changes(router).map(\.bodyString)
        #expect(bodies[0].contains("\"New\""))
        #expect(bodies[1].contains("\"tr\"") && bodies[1].contains("\"Yeni\"") && bodies[1].contains("\"v1\""))
        #expect(!CmdStub.has(router, "GET", "/appStoreVersions"))
    }

    @Test("Equal texts, dry runs, and other languages with --locale send nothing")
    func sendsNothing() async throws {
        let same = router()
        try await upload(same, files: [english: "Old"])
        let dry = router()
        try await upload(dry, files: [english: "New", "tr/metadata/promotional_text.txt": "Yeni"], ["--dry-run"])
        let filtered = router()
        try await upload(filtered, files: [english: "Old", "tr/metadata/promotional_text.txt": "Yeni"], ["--locale", "en-US"])
        #expect((PageStub.changes(same) + PageStub.changes(dry) + PageStub.changes(filtered)).isEmpty)
    }

    @Test("Other fields, long texts, no text, and a page that can't be edited are errors before any change")
    func errors() async throws {
        let bad: [[String: String]] = [
            [english: "New", "en-US/metadata/description.txt": "x"],
            [english: "New", "metadata/copyright.txt": "x"],
            [english: String(repeating: "a", count: 171)],
            [english: "  "],
            [:],
        ]
        for files in bad {
            let router = router()
            await #expect(throws: CommandError.self) { try await upload(router, files: files) }
            #expect(PageStub.changes(router).isEmpty)
        }
        let limit = router()
        try await upload(limit, files: [english: String(repeating: "a", count: 170)])
        #expect(PageStub.changes(limit).count == 1)
        for state in ["APPROVED", "IN_REVIEW"] {
            let router = router(state: state)
            await #expect(throws: CommandError.self) { try await upload(router, files: [english: "New"]) }
            #expect(PageStub.changes(router).isEmpty)
        }
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["apple", "metadata", "upload", "--product-page", "p1", "--app-version", "1.0"]) }
    }
}
