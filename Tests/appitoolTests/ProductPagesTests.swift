import ArgumentParser
import Foundation
import Testing
@testable import appitool
import AppStoreConnectAPI
@testable import AppleServices

private enum PageStub {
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

    @Test("A new page gets a first version only when App Store Connect didn't add one")
    func createPage() async throws {
        let empty = PageStub.router(pages: [], versions: [[], [PageStub.version()]])
        try await create(empty, ["-n", "Winter", "--deep-link", "myapp://winter"])
        #expect(PageStub.changedPaths(empty) == ["/v1/appCustomProductPages", "/v1/appCustomProductPageVersions"])
        #expect(PageStub.changes(empty)[1].bodyString.contains("winter"))

        let added = PageStub.router(pages: [], versions: [[PageStub.version()]])
        try await create(added, ["--deep-link", "myapp://winter"])
        #expect(PageStub.changes(added).map(\.method) == ["POST", "PATCH"])
        #expect(PageStub.changes(added)[0].bodyString.contains("Appitool"))
    }

    @Test("When the first version fails, the error names the ID of the page that now exists")
    func createPartialFailure() async throws {
        let router = StubRouter()
            .on("GET", "/v1/apps/123/appCustomProductPages", .ok(ASCStub.list([])))
            .on("GET", "/appCustomProductPageVersions", .ok(ASCStub.list([])))
            .on("POST", "/v1/appCustomProductPageVersions", .status(409, ASCStub.errors(409)))
            .on("POST", "/v1/appCustomProductPages", ASCStub.created(ASCStub.single(PageStub.page())))
        let error = await #expect(throws: CommandError.self) { try await create(router) }
        #expect(error?.message.contains("p1") == true)
        #expect(error?.hint?.contains("create --product-page p1") == true)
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
        let lost = AppleProductPagesCreateCommand.localesWithLostPromotionalText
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
        #expect(CleanCommand.assetStores(platform: "android") == ["google"])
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
