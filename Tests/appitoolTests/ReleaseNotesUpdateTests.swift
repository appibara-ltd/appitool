import AppleServices
import ArgumentParser
import Foundation
import GooglePlayStoreAPI
import GoogleServices
import Testing
@testable import appitool

// MARK: - Apple

@Suite("TestFlight notes of uploaded builds")
struct UpdateBuildNotesTests {
    private static func build(_ id: String, _ number: String, version: String = "v1", state: String = "VALID", day: Int) -> String {
        ASCStub.res("builds", id, #"{"version":"\#(number)","processingState":"\#(state)","uploadedDate":"2026-12-0\#(day)T10:00:00Z"}"#,
                    rel: #"{"preReleaseVersion":{"data":{"type":"preReleaseVersions","id":"\#(version)"}}}"#)
    }

    private static func upload(_ number: String, version: String = "1.2.0", state: String, build: String? = nil, day: Int) -> String {
        ASCStub.res("buildUploads", "u\(number)", """
        {"cfBundleShortVersionString":"\(version)","cfBundleVersion":"\(number)","uploadedDate":"2026-12-0\(day)T09:00:00Z",
        "state":{"state":"\(state)","errors":[{"code":"E1","description":"Bad"}]}}
        """, rel: build.map { #"{"build":{"data":{"type":"builds","id":"\#($0)"}}}"# })
    }

    private static func builds(_ items: String...) -> StubResponse {
        .ok(ASCStub.list(items, included: [
            ASCStub.res("preReleaseVersions", "v1", #"{"version":"1.2.0"}"#), ASCStub.res("preReleaseVersions", "v2", #"{"version":"1.3.0"}"#),
        ]))
    }

    private static func uploads(_ items: String...) -> StubResponse { .ok(ASCStub.list(items)) }

    private static func router(builds: [StubResponse], uploads: [StubResponse], notes: String = "Old") -> StubRouter {
        StubRouter()
            .on("GET", where: { $0.operationID == "builds_getCollection" }, builds)
            .on("GET", where: { $0.operationID == "apps_buildUploads_getToManyRelated" }, uploads)
            .on("GET", "builds_betaBuildLocalizations_getToManyRelated", .ok(ASCStub.list([
                ASCStub.res("betaBuildLocalizations", "en", #"{"locale":"en-US","whatsNew":"\#(notes)"}"#),
                ASCStub.res("betaBuildLocalizations", "tr", #"{"locale":"tr"}"#),
            ])))
            .on("PATCH", "betaBuildLocalizations_updateInstance", .ok(ASCStub.single(ASCStub.res("betaBuildLocalizations", "en"))))
    }

    private static func run(_ router: StubRouter, _ configure: (inout UpdateBuildNotesTask.Input) -> Void = { _ in }) async throws -> UpdateBuildNotesTask.Output {
        var input = UpdateBuildNotesTask.Input(service: try ASCStub.service(router), appId: "1", notes: " New\n")
        input.pollInterval = 0.01
        configure(&input)
        return try await UpdateBuildNotesTask().run(input)
    }

    private static func changed(_ router: StubRouter) -> Bool { router.log.requests.contains { $0.method != "GET" } }

    @Test("Processed builds and unfinished uploads are one list, latest first")
    func list() async throws {
        let router = Self.router(
            builds: [Self.builds(Self.build("b42", "42", day: 3), Self.build("b40", "40", state: "INVALID", day: 1))],
            uploads: [Self.uploads(Self.upload("43", state: "PROCESSING", day: 4), Self.upload("42", state: "COMPLETE", build: "b42", day: 3),
                                   Self.upload("41", state: "FAILED", day: 2), Self.upload("40", state: "COMPLETE", build: "b40", day: 1))]
        )
        let builds = try await ASCStub.service(router).fetchStoreBuilds(appId: "1")
        #expect(builds.map(\.name) == ["1.2.0 (43)", "1.2.0 (42)", "1.2.0 (41)", "1.2.0 (40)"])
        #expect(builds.map(\.state) == [.processing, .ready, .failed, .failed])
        #expect(builds.map(\.id) == [nil, "b42", nil, "b40"])
        // A processed build has its reasons in the upload.
        #expect(builds[2].errors == ["E1: Bad"] && builds[3].errors == ["E1: Bad"] && builds[1].errors.isEmpty)
        #expect(builds.map(AppleListBuildsCommand.detail) == ["", "", " (failed)", " (invalid)"])
        let query = try #require(router.log.first { $0.operationID == "apps_buildUploads_getToManyRelated" }?.query.removingPercentEncoding)
        #expect(query.contains("PROCESSING,FAILED,COMPLETE") && query.contains("include=build"))
    }

    @Test("The list is filtered by status and build number, and the limit counts what is left")
    func filters() async throws {
        let expired = Self.build("b40", "40", day: 1).replacingOccurrences(of: #""processingState""#, with: #""expired":true,"processingState""#)
        let router = Self.router(
            builds: [Self.builds(Self.build("b42", "42", day: 3), Self.build("b39", "39", day: 1), expired)],
            uploads: [Self.uploads(Self.upload("43", state: "PROCESSING", day: 4), Self.upload("41", state: "FAILED", day: 2))]
        )
        let builds = try await ASCStub.service(router).fetchStoreBuilds(appId: "1", limit: 200)
        for (status, number) in [("processing", "43"), ("ready", "42"), ("rejected", "41"), ("expired", "40")] {
            let command: AppleListBuildsCommand = try CmdStub.parse(["apple", "builds", "list", "--status", status, "-l", "1"])
            #expect(command.matching(builds).map(\.buildNumber) == [number])
        }
        for (arguments, limit) in [(["--build-number", "42"], "10"), (["--build-number", "42", "--status", "ready", "-l", "1"], "200")] {
            let before = router.log.requests.count
            try await CmdStub.apple(router, ["apple", "builds", "list", "--app-id", "1"] + arguments, as: AppleListBuildsCommand.self)
            let queries = router.log.requests.dropFirst(before).compactMap(\.query.removingPercentEncoding)
            #expect(queries.contains { $0.contains("filter[version]=42") && $0.contains("limit=\(limit)") })
            #expect(queries.contains { $0.contains("filter[cfBundleVersion]=42") && $0.contains("limit=\(limit)") })
        }
        #expect(throws: (any Error).self) { try appitool.parseAsRoot(["apple", "builds", "list", "--status", "x"]) }
    }

    @Test("The latest build gets the text, in one language only")
    func latest() async throws {
        let router = Self.router(builds: [Self.builds(Self.build("b42", "42", day: 3))], uploads: [Self.uploads(Self.upload("43", state: "FAILED", day: 4))])
        let output = try await Self.run(router)
        #expect(output.build.name == "1.2.0 (42)" && output.previous == "Old" && output.changed)
        let writes = router.log.requests.filter { $0.method != "GET" }
        #expect(writes.count == 1)
        #expect(writes.first?.path.hasSuffix("/betaBuildLocalizations/en") == true)
        #expect(ASCStub.dataAttrs(writes.first)["whatsNew"] as? String == "New")
    }

    @Test("A dry run and an unchanged text change nothing")
    func nothingToChange() async throws {
        let dry = Self.router(builds: [Self.builds(Self.build("b42", "42", day: 3))], uploads: [Self.uploads()])
        #expect(try await Self.run(dry) { $0.isDryRun = true }.changed)
        #expect(!Self.changed(dry))
        let same = Self.router(builds: [Self.builds(Self.build("b42", "42", day: 3))], uploads: [Self.uploads()], notes: "New")
        #expect(try await !Self.run(same).changed)
        #expect(!Self.changed(same))
    }

    @Test("Refuses what it can't decide or do")
    func refusals() async throws {
        let one = Self.build("b42", "42", day: 3)
        let several = Self.router(builds: [Self.builds(one, Self.build("c42", "42", version: "v2", day: 4))], uploads: [Self.uploads()])
        await #expect(throws: UpdateBuildNotesTask.Failure.severalBuilds(["1.3.0 (42)", "1.2.0 (42)"])) {
            try await Self.run(several) { $0.buildNumber = "42" }
        }
        let missing = Self.router(builds: [Self.builds(), Self.builds(one)], uploads: [Self.uploads()])
        await #expect(throws: UpdateBuildNotesTask.Failure.notFound(wanted: "1.2.0 (9)", latest: ["1.2.0 (42)"])) {
            try await Self.run(missing) { $0.buildNumber = "9"; $0.version = "1.2.0" }
        }
        let processing = Self.router(builds: [Self.builds(one)], uploads: [Self.uploads(Self.upload("43", state: "PROCESSING", day: 4))])
        await #expect(throws: UpdateBuildNotesTask.Failure.stillProcessing("1.2.0 (43)")) { try await Self.run(processing) }
        let rejected = Self.router(builds: [Self.builds()], uploads: [Self.uploads(Self.upload("43", state: "FAILED", day: 4))])
        await #expect(throws: UpdateBuildNotesTask.Failure.rejected("1.2.0 (43)", errors: ["E1: Bad"])) {
            try await Self.run(rejected) { $0.buildNumber = "43" }
        }
        let empty = Self.router(builds: [Self.builds(one)], uploads: [Self.uploads()])
        await #expect(throws: UpdateBuildNotesTask.Failure.emptyNotes) {
            try await UpdateBuildNotesTask().run(.init(service: try ASCStub.service(empty), appId: "1", notes: " \n"))
        }
        for router in [several, missing, processing, rejected, empty] { #expect(!Self.changed(router)) }
    }

    @Test("Waits for the build when asked, over a failed request too")
    func waiting() async throws {
        let processing = Self.uploads(Self.upload("43", state: "PROCESSING", day: 4))
        let router = Self.router(
            builds: [Self.builds(), Self.builds(), ASCStub.serverError, Self.builds(Self.build("b43", "43", day: 4))], uploads: [processing]
        )
        #expect(try await Self.run(router) { $0.waitForProcessing = true }.build.id == "b43")
        #expect(Self.changed(router))

        let slow = Self.router(builds: [Self.builds()], uploads: [processing])
        await #expect(throws: UpdateBuildNotesTask.Failure.timedOut("1.2.0 (43)")) {
            try await Self.run(slow) { $0.waitForProcessing = true; $0.processingTimeout = 0.05 }
        }
    }

    @Test("The command printed by the flow is one that appitool accepts")
    func command() throws {
        let command = UpdateBuildNotesTask.command(bundleId: "com.example.app", version: "1.2.0", buildNumber: "42", locale: "tr")
        #expect(command == "appitool apple builds update -b com.example.app --app-version 1.2.0 --build-number 42 --notes-locale tr --release-notes \"…\"")
        let parsed = try #require(try appitool.parseAsRoot(command.split(separator: " ").dropFirst().map(String.init)) as? AppleUpdateBuildCommand)
        #expect(parsed.app.bundleId == "com.example.app" && parsed.appVersion == "1.2.0" && parsed.buildNumber == "42" && parsed.notesLocale == "tr")
        #expect(!parsed.waitProcessing)
        for arguments in [["--release-notes", " "], ["--release-notes", "x", "--processing-timeout", "0"], []] {
            #expect(throws: (any Error).self) { try appitool.parseAsRoot(["apple", "builds", "update"] + arguments) }
        }
    }
}

// MARK: - Google

@Suite("Release notes on Google Play", .serialized)
struct UpdatePlayReleaseNotesTests {
    private static let tracks = """
    {"tracks":[{"track":"production","releases":[
      {"name":"1.1.0","versionCodes":["41"],"status":"completed","releaseNotes":[{"language":"en-US","text":"Older"}]},
      {"name":"1.2.0","versionCodes":["42","1042"],"status":"inProgress","userFraction":0.25,"inAppUpdatePriority":3,
       "countryTargeting":{"countries":["TR"],"includeRestOfWorld":false},
       "releaseNotes":[{"language":"en-US","text":"Old"},{"language":"tr-TR","text":"Eski"}]}]},
     {"track":"beta"}]}
    """

    private static let summaries = """
    {"releases":[{"releaseName":"1.2.0","activeArtifacts":[{"versionCode":42}],"releaseLifecycleState":"RELEASE_LIFECYCLE_STATE_NOT_APPROVED"},
     {"activeArtifacts":[{"versionCode":41}],"releaseLifecycleState":"RELEASE_LIFECYCLE_STATE_BRAND_NEW"}]}
    """

    private static func router() -> StubRouter {
        PlayStub.edits()
            .on("GET", where: { $0.path.hasSuffix("/tracks") }, [.ok(tracks)])
            .on("GET", where: { $0.path.hasSuffix("/tracks/production/releases") }, [.ok(summaries)])
            .on("PUT", "/tracks/", .ok(#"{"track":"production"}"#))
    }

    private static func update(_ router: StubRouter, _ arguments: String...) async throws {
        try await CmdStub.google(router, ["google", "releases", "update"] + PlayStub.pkg + arguments, as: GoogleUpdateReleaseCommand.self)
    }

    @Test("Only one text of one release changes, the rest of the track is sent back as it was")
    func keepsTheTrack() async throws {
        let router = Self.router()
        try await Self.update(router, "--track", "production", "--release-notes", "New", "--changes-not-sent-for-review")
        let sent = try #require(router.log.first { $0.method == "PUT" }?.json()["releases"] as? [[String: Any]])
        let all = try #require(JSONSerialization.jsonObject(with: Data(Self.tracks.utf8)) as? [String: Any])
        var expected = try #require((all["tracks"] as? [[String: Any]])?.first?["releases"] as? [[String: Any]])
        expected[1]["releaseNotes"] = [["language": "en-US", "text": "New"], ["language": "tr-TR", "text": "Eski"]]
        #expect(sent as NSArray == expected as NSArray)
        #expect(router.log.first { $0.path.hasSuffix(":commit") }?.query.contains("changesNotSentForReview=true") == true)
    }

    @Test("A release is chosen by its version code, and a new language is added")
    func versionCode() async throws {
        let router = Self.router()
        try await Self.update(router, "--track", "production", "--version-code", "41", "--notes-locale", "de-DE", "--release-notes", "Neu")
        let sent = try #require(router.log.first { $0.method == "PUT" }?.json()["releases"] as? [[String: Any]])
        #expect((sent[0]["releaseNotes"] as? [[String: String]])?.map { $0["text"] } == ["Older", "Neu"])
        #expect((sent[1]["releaseNotes"] as? [[String: String]])?.map { $0["text"] } == ["Old", "Eski"])
    }

    @Test("Nothing is committed for a dry run, a check, the same text or a refusal")
    func noCommit() async throws {
        let router = Self.router()
        try await Self.update(router, "--track", "production", "--release-notes", "New", "--dry-run")
        try await Self.update(router, "--track", "production", "--release-notes", "Old")
        await #expect(throws: UpdatePlayReleaseNotesTask.Failure.noTrack("internal", tracks: ["production", "beta"])) {
            try await Self.update(router, "--release-notes", "New")
        }
        await #expect(throws: UpdatePlayReleaseNotesTask.Failure.noRelease(track: "beta")) {
            try await Self.update(router, "--track", "beta", "--release-notes", "New")
        }
        await #expect(throws: UpdatePlayReleaseNotesTask.Failure.notFound(versionCode: "7", track: "production", releases: ["1.1.0 (41)", "1.2.0 (42, 1042)"])) {
            try await Self.update(router, "--track", "production", "--version-code", "7", "--release-notes", "New")
        }
        #expect(!router.log.requests.contains { $0.method == "PUT" })
        try await Self.update(router, "--track", "production", "--release-notes", "New", "--validate-only")
        #expect(router.log.requests.contains { $0.path.hasSuffix(":validate") })
        #expect(!router.log.requests.contains { $0.path.hasSuffix(":commit") })
        #expect(router.log.requests.filter { $0.method == "DELETE" }.count == 6)
    }

    @Test("Google's reason for refusing a text is shown")
    func reason() async throws {
        let router = PlayStub.edits()
            .on("GET", where: { $0.path.hasSuffix("/tracks") }, [.ok(Self.tracks)])
            .on("PUT", "/tracks/", .status(400, #"{"error":{"code":400,"message":"The text is too long."}}"#))
        do {
            try await Self.update(router, "--track", "production", "--release-notes", "New")
            Issue.record("expected an error")
        } catch {
            #expect(error.localizedDescription.contains("The text is too long."))
        }
        #expect(!router.log.requests.contains { $0.path.hasSuffix(":commit") })
    }

    @Test("Lists all tracks or one")
    func list() async throws {
        let router = Self.router()
        try await CmdStub.google(router, ["google", "releases", "list"] + PlayStub.pkg, as: GoogleListReleasesCommand.self)
        try await CmdStub.google(router, ["google", "releases", "list", "--track", "beta"] + PlayStub.pkg, as: GoogleListReleasesCommand.self)
        await #expect(throws: (any Error).self) {
            try await CmdStub.google(router, ["google", "releases", "list", "--track", "x"] + PlayStub.pkg, as: GoogleListReleasesCommand.self)
        }
        let tracks = try JSONDecoder().decode(Components.Schemas.TracksListResponse.self, from: Data(Self.tracks.utf8)).tracks ?? []
        for (arguments, names) in [
            (["--version-code", "1042"], ["1.2.0"]), (["--status", "completed"], ["1.1.0"]), (["--status", "inProgress"], ["1.2.0"]),
            (["--status", "completed", "--version-code", "42"], []), (["--track", "beta"], []), ([], ["1.1.0", "1.2.0"]),
        ] {
            let command: GoogleListReleasesCommand = try CmdStub.parse(["google", "releases", "list"] + arguments)
            #expect(try command.matching(tracks).flatMap { $0.releases ?? [] }.compactMap(\.name) == names, "\(arguments)")
        }
        #expect(!router.log.requests.contains { $0.path.hasSuffix(":commit") })
        #expect(UpdatePlayReleaseNotesTask.name(.init(name: "1.2.0 (42)", versionCodes: ["42"])) == "1.2.0 (42)")
        #expect(UpdatePlayReleaseNotesTask.name(.init(name: "42 (1.2.0)", versionCodes: ["42"])) == "42 (1.2.0)")
        #expect(UpdatePlayReleaseNotesTask.name(.init(name: "1.42.0", versionCodes: ["42"])) == "1.42.0 (42)")
        #expect(UpdatePlayReleaseNotesTask.name(.init(name: "42", versionCodes: ["42"])) == "42")
        #expect(UpdatePlayReleaseNotesTask.name(.init()) == "draft")
    }
    @Test("Each release has the review state of its version code")
    func review() async throws {
        let summaries = try JSONDecoder().decode(Components.Schemas.ListReleaseSummariesResponse.self, from: Data(Self.summaries.utf8)).releases ?? []
        func state(_ codes: String...) -> String? { GoogleListReleasesCommand.review(of: .init(versionCodes: codes), in: summaries) }
        #expect(state("42", "1042") == "not-approved" && state("41") == "brand-new" && state("7") == nil && state() == nil)
        #expect(PlayReviewStatus.allCases.map(\.rawValue).contains("not-approved"))

        // Without the states the list still works, but it can't be filtered by them.
        let router = PlayStub.edits().on("GET", where: { $0.path.hasSuffix("/tracks") }, [.ok(Self.tracks)])
            .on("GET", "/releases", .status(403, #"{"error":{"code":403,"message":"No access."}}"#))
        let list = ["google", "releases", "list"] + PlayStub.pkg
        try await CmdStub.google(router, list, as: GoogleListReleasesCommand.self)
        #expect(router.log.requests.filter { $0.path.hasSuffix("/releases") }.count == 1)
        do {
            try await CmdStub.google(router, list + ["--review", "in-review"], as: GoogleListReleasesCommand.self)
            Issue.record("expected an error")
        } catch {
            #expect(error.localizedDescription.contains("No access."))
        }
    }
}
