import AppleServices
import Foundation
import Testing
@testable import appitool

@Suite("App Store versions and their reviews")
struct AppleVersionsListTests {
    private static func version(_ id: String, _ version: String, _ state: String, build: String? = nil, day: Int) -> String {
        ASCStub.res("appStoreVersions", id, #"{"versionString":"\#(version)","appVersionState":"\#(state)","createdDate":"2026-12-0\#(day)T10:00:00Z"}"#,
                    rel: build.map { #"{"build":{"data":{"type":"builds","id":"\#($0)"}}}"# })
    }

    private static func submission(_ id: String, _ state: String, version: String?, day: Int?, items: [String]) -> String {
        let data = items.map { #"{"type":"reviewSubmissionItems","id":"\#($0)"}"# }.joined(separator: ",")
        let link = version.map { #","appStoreVersionForReview":{"data":{"type":"appStoreVersions","id":"\#($0)"}}"# } ?? ""
        return ASCStub.res("reviewSubmissions", id, #"{"state":"\#(state)"\#(day.map { #","submittedDate":"2026-12-0\#($0)T10:00:00Z""# } ?? "")}"#,
                           rel: #"{"items":{"data":[\#(data)]}\#(link)}"#)
    }

    private static func router() -> StubRouter {
        StubRouter()
            .on("GET", where: { $0.operationID == "apps_appStoreVersions_getToManyRelated" }, [.ok(ASCStub.list([
                version("v1", "1.0.0", "READY_FOR_DISTRIBUTION", build: "b1", day: 1), version("v3", "1.2.0", "PREPARE_FOR_SUBMISSION", day: 3),
                version("v2", "1.1.0", "METADATA_REJECTED", build: "b2", day: 2),
            ], included: [ASCStub.res("builds", "b1", #"{"version":"10"}"#), ASCStub.res("builds", "b2", #"{"version":"11"}"#)]))])
            .on("GET", where: { $0.operationID == "reviewSubmissions_getCollection" }, [.ok(ASCStub.list([
                submission("s1", "COMPLETE", version: "v1", day: 1, items: ["i1"]),
                submission("s2", "UNRESOLVED_ISSUES", version: "v2", day: 2, items: ["i1", "i2", "i3"]),
                submission("s3", "READY_FOR_REVIEW", version: nil, day: nil, items: []),
            ], included: [("i1", "APPROVED"), ("i2", "REJECTED"), ("i3", "APPROVED")].map {
                ASCStub.res("reviewSubmissionItems", $0.0, #"{"state":"\#($0.1)"}"#)
            }))])
    }

    @Test("Newest first, each with its build and its reviews")
    func list() async throws {
        let service = try ASCStub.service(Self.router())
        let versions = try await service.fetchStoreVersions(appId: "1")
        #expect(versions.map(\.version) == ["1.2.0", "1.1.0", "1.0.0"] && versions.map(\.buildNumber) == [nil, "11", "10"])
        let submissions = try await service.fetchReviewSubmissions(appId: "1")
        #expect(submissions.map(\.id) == ["s3", "s2", "s1"] && submissions.map(\.versionId) == [nil, "v2", "v1"])
        #expect(submissions.map(AppleListVersionsCommand.items) == ["", "1 rejected, 2 approved", "1 approved"])
        let rejected = versions.filter { version in
            AppleListVersionsCommand.isRejected(version, submissions: submissions.filter { $0.versionId == version.id })
        }
        #expect(rejected.map(\.version) == ["1.1.0"])
    }

    @Test("Filters by Apple's states")
    func filters() async throws {
        let versions = try await ASCStub.service(Self.router()).fetchStoreVersions(appId: "1")
        for (arguments, expected) in [(["--status", "metadata-rejected"], ["1.1.0"]), (["--status", "in-review"], []), (["-l", "2"], ["1.2.0", "1.1.0"])] {
            let command: AppleListVersionsCommand = try CmdStub.parse(["apple", "versions", "list"] + arguments)
            #expect(command.matching(versions).map(\.version) == expected)
        }
        #expect(throws: (any Error).self) { try appitool.parseAsRoot(["apple", "versions", "list", "--status", "x"]) }
        let router = Self.router()
        try await CmdStub.apple(router, ["apple", "versions", "list", "--app-id", "1", "--app-version", "1.1.0"], as: AppleListVersionsCommand.self)
        #expect(router.log.requests.contains { $0.query.removingPercentEncoding?.contains("filter[versionString]=1.1.0") == true })
    }
}
