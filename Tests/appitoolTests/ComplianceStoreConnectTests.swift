import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import appitool
import AppleServices
import AppStoreConnectAPI
import Compliance

@Suite("Compliance App Store Connect listing")
struct ComplianceStoreConnectTests {
    static let links = #""links":{"self":"\#(ASCStub.base)/v1/x"}"#

    @Test("the age rating counts as answered only when a question has a value")
    func ageRating() async throws {
        func router(_ attributes: String) -> StubRouter {
            StubRouter().on("GET", "apps_appInfos_getToManyRelated", .ok(ASCStub.list(
                [ASCStub.res("appInfos", "info1", rel: #"{"ageRatingDeclaration":{"data":{"type":"ageRatingDeclarations","id":"age1"}}}"#)],
                included: [ASCStub.res("ageRatingDeclarations", "age1", attributes)]
            )))
        }
        #expect(try await ASCStub.service(router(#"{"gambling":false}"#)).fetchAgeRatingAnswered(appId: "1", appInfoId: "info1"))
        #expect(try await !ASCStub.service(router("{}")).fetchAgeRatingAnswered(appId: "1", appInfoId: "info1"))
        #expect(try await !ASCStub.service(router(#"{"gambling":false}"#)).fetchAgeRatingAnswered(appId: "1", appInfoId: "other"))
    }

    @Test("in-app purchases and subscriptions report their review note and screenshot")
    func products() async throws {
        let screenshot = #"{"appStoreReviewScreenshot":{"data":{"type":"inAppPurchaseAppStoreReviewScreenshots","id":"s1"}}}"#
        let subscriptionScreenshot = #"{"appStoreReviewScreenshot":{"data":{"type":"subscriptionAppStoreReviewScreenshots","id":"s2"}}}"#
        let router = StubRouter()
            .on("GET", "apps_inAppPurchasesV2_getToManyRelated", .ok(ASCStub.list([
                ASCStub.res("inAppPurchases", "p1", #"{"productId":"coins","reviewNote":"Tap Buy."}"#, rel: screenshot),
                ASCStub.res("inAppPurchases", "p2", #"{"productId":"gems","reviewNote":"  "}"#),
            ])))
            .on("GET", "apps_subscriptionGroups_getToManyRelated", .ok(ASCStub.list([ASCStub.res("subscriptionGroups", "g1")])))
            .on("GET", "subscriptionGroups_subscriptions_getToManyRelated", .ok(ASCStub.list([
                ASCStub.res("subscriptions", "s1", #"{"productId":"pro","reviewNote":"Monthly."}"#, rel: subscriptionScreenshot),
            ])))
        let statuses = try await ASCStub.service(router).fetchReviewProductStatuses(appId: "1")
        #expect(statuses == [
            ReviewProductStatus(productId: "coins", reviewNoteSet: true, reviewScreenshotSet: true),
            ReviewProductStatus(productId: "gems", reviewNoteSet: false, reviewScreenshotSet: false),
            ReviewProductStatus(productId: "pro", reviewNoteSet: true, reviewScreenshotSet: true),
        ])
        let include = router.log.first { $0.url.absoluteString.contains("inAppPurchasesV2") }?.query ?? ""
        #expect(include.contains("appStoreReviewScreenshot"))
    }

    @Test("price needs a base territory and a manual price")
    func price() async throws {
        let configured = StubRouter().on("GET", "apps_appPriceSchedule_getToOneRelated", .ok(
            #"{"data":{"type":"appPriceSchedules","id":"ps","relationships":{"baseTerritory":{"data":{"type":"territories","id":"USA"}},"manualPrices":{"data":[{"type":"appPrices","id":"m1"}]}}},\#(Self.links)}"#
        ))
        #expect(try await ASCStub.service(configured).fetchPriceConfigured(appId: "1"))

        let bare = StubRouter().on("GET", "apps_appPriceSchedule_getToOneRelated", .ok(
            #"{"data":{"type":"appPriceSchedules","id":"ps","relationships":{"manualPrices":{"data":[]}}},\#(Self.links)}"#
        ))
        #expect(try await !ASCStub.service(bare).fetchPriceConfigured(appId: "1"))

        let missing = StubRouter().on("GET", "apps_appPriceSchedule_getToOneRelated", .status(404, ASCStub.errors(404)))
        #expect(try await !ASCStub.service(missing).fetchPriceConfigured(appId: "1"))
    }

    @Test("only territories marked available are counted")
    func territories() async throws {
        let router = StubRouter()
            .on("GET", "apps_appAvailabilityV2_getToOneRelated", .ok(#"{"data":{"type":"appAvailabilities","id":"av"},\#(Self.links)}"#))
            .on("GET", "appAvailabilitiesV2_territoryAvailabilities_getToManyRelated", .ok(ASCStub.list([
                ASCStub.res("territoryAvailabilities", "t1", #"{"available":true}"#),
                ASCStub.res("territoryAvailabilities", "t2", #"{"available":false}"#),
                ASCStub.res("territoryAvailabilities", "t3"),
            ])))
        #expect(try await ASCStub.service(router).fetchAvailableTerritoryCount(appId: "1") == 1)

        let never = StubRouter().on("GET", "apps_appAvailabilityV2_getToOneRelated", .status(404, ASCStub.errors(404)))
        #expect(try await ASCStub.service(never).fetchAvailableTerritoryCount(appId: "1") == 0)
    }

    @Test("when the version cannot be read every part of the listing carries the reason")
    func versionUnreadable() async throws {
        let router = StubRouter().on("GET", "apps_appStoreVersions_getToManyRelated", .status(403, ASCStub.errors(403, title: "Forbidden", detail: "No access")))
        let service = try ASCStub.service(router)
        let listing = await ComplianceStoreConnect(service: service, appId: "1", platform: .IOS, versionString: nil).read()
        guard case .failure(let error) = listing.ageRatingAnswered else {
            Issue.record("expected an unreadable listing")
            return
        }
        #expect(error.reason.contains("No access"))
        #expect(listing == .unreadable(error.reason))
    }

    @Test("the listing checks' lookups: custom EULA, subscription groups, unresolved review submissions")
    func listingLookups() async throws {
        let eula = StubRouter().on("GET", "apps_endUserLicenseAgreement_getToOneRelated", .ok(#"{"data":{"type":"endUserLicenseAgreements","id":"e1"},\#(Self.links)}"#))
        #expect(try await ASCStub.service(eula).fetchHasCustomEULA(appId: "1"))
        let null = StubRouter().on("GET", "apps_endUserLicenseAgreement_getToOneRelated", .ok(#"{"data":null,\#(Self.links)}"#))
        #expect(try await !ASCStub.service(null).fetchHasCustomEULA(appId: "1"))
        let missing = StubRouter().on("GET", "apps_endUserLicenseAgreement_getToOneRelated", .status(404, ASCStub.errors(404)))
        #expect(try await !ASCStub.service(missing).fetchHasCustomEULA(appId: "1"))

        let groups = StubRouter().on("GET", "apps_subscriptionGroups_getToManyRelated", .ok(ASCStub.list([ASCStub.res("subscriptionGroups", "g1")])))
        #expect(try await ASCStub.service(groups).fetchHasSubscriptionGroups(appId: "1"))
        let noGroups = StubRouter().on("GET", "apps_subscriptionGroups_getToManyRelated", .ok(ASCStub.list([])))
        #expect(try await !ASCStub.service(noGroups).fetchHasSubscriptionGroups(appId: "1"))

        let submissions = StubRouter().on("GET", "reviewSubmissions_getCollection", .ok(ASCStub.list([
            ASCStub.res("reviewSubmissions", "s1", #"{"submittedDate":"2026-12-01T10:00:00Z"}"#),
        ])))
        let open = try await ASCStub.service(submissions).fetchUnresolvedReviewSubmissions(appId: "1")
        #expect(open.map(\.id) == ["s1"])
        let request = submissions.log.first { $0.operationID == "reviewSubmissions_getCollection" }
        #expect(request?.url.absoluteString.contains("UNRESOLVED_ISSUES") == true)
    }

    @Test("an --app-version App Store Connect lacks falls back to the version it would pick, and says so")
    func versionFallback() async throws {
        let router = StubRouter().on("GET", "apps_appStoreVersions_getToManyRelated", .ok(ASCStub.list([
            ASCStub.res("appStoreVersions", "v1", #"{"versionString":"1.2.0","appVersionState":"READY_FOR_DISTRIBUTION","platform":"IOS"}"#),
        ])))
        let listing = await ComplianceStoreConnect(service: try ASCStub.service(router), appId: "1", platform: .IOS, versionString: "1.3.0").read()
        #expect(listing.version == "1.2.0")
        #expect(listing.fallback == .init(requested: "1.3.0", live: true))
        let exact = await ComplianceStoreConnect(service: try ASCStub.service(router), appId: "1", platform: .IOS, versionString: "1.2.0").read()
        #expect(exact.fallback == nil)
    }

    @Test("--app-store-connect parses with the app and version options")
    func flags() throws {
        let command = try #require(try appitool.parseAsRoot([
            "compliance", "check", "--app-store-connect", "--app-id", "123", "--app-version", "1.2.0",
        ]) as? ComplianceCheckCommand)
        #expect(command.appStoreConnect)
        #expect(!command.metadata)
        #expect(command.appId == "123")
        #expect(command.appVersion == "1.2.0")
    }
}
