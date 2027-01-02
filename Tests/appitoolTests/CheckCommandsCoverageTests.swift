import ArgumentParser
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import AppleServices
import GoogleServices
import SwiftProtobuf
import Testing
@testable import appitool

// MARK: - Shared JSON

private enum CheckJSON {
    static let iosAppId = "1:1234567890:ios:abcdef"
    static let androidAppId = "1:1234567890:android:abcdef"

    static let iosApp = #"{"name":"projects/p/iosApps/x","appId":"1:1234567890:ios:abcdef","bundleId":"com.example.ios","displayName":"iOS App","projectId":"p","appStoreId":"123","teamId":"TEAM","state":"ACTIVE"}"#
    static let androidApp = #"{"name":"projects/p/androidApps/x","appId":"1:1234567890:android:abcdef","packageName":"com.example.android","displayName":"Android App","projectId":"p","state":"ACTIVE"}"#
    static let releases = #"{"releases":[{"name":"projects/1/apps/x/releases/r1","displayVersion":"4.5.6","buildVersion":"77"}]}"#

    static func build(_ id: String = "b1", version: String = "42", minOs: String? = nil) -> String {
        var attrs = #""version":"\#(version)""#
        if let minOs { attrs += #","minOsVersion":"\#(minOs)""# }
        return ASCStub.res("builds", id, "{\(attrs)}")
    }

    static let preRelease = ASCStub.res("preReleaseVersions", "p1", #"{"version":"2.1.0","platform":"IOS"}"#)

    static let tracks = """
    {"tracks":[
      {"track":"production","releases":[{"name":"1.2","versionCodes":["10","x"]},{"name":"no-codes"}]},
      {"track":"internal","releases":[{"name":"","versionCodes":["20"]},{"name":"2.0","versionCodes":["15"]}]},
      {"track":"beta"}
    ]}
    """
}

private func playService(_ router: StubRouter, session: URLSession) throws -> GooglePlayService {
    try GooglePlayService(key: TestCredentials.serviceAccountJSON(), transport: StubTransport(router), urlSession: session)
}

// MARK: - GetLatestBuildNumberTask

@Suite("GetLatestBuildNumberTask Coverage", .serialized)
struct GetLatestBuildNumberTaskCoverageTests {

    @Test("Error descriptions are human readable")
    func errorDescriptions() {
        let errors: [GetLatestBuildNumberError] = [
            .appNotFound(identifier: "x"), .apiError("m"), .unauthorized("m"), .developmentNotSupported, .missingConfiguration("m"),
        ]
        for error in errors { #expect(error.errorDescription?.isEmpty == false) }
        #expect(LatestBuildInfo(version: "1", buildNumber: "2") == LatestBuildInfo(version: "1", buildNumber: "2"))
    }

    @Test("Missing configuration and development distribution are rejected")
    func configurationErrors() async throws {
        let task = GetLatestBuildNumberTask()
        let firebase = try FirebaseService(key: TestCredentials.serviceAccountJSON(), transport: StubTransport())
        let inputs: [GetLatestBuildNumberTask.Input] = [
            .init(target: .ios(), distribution: .development),
            .init(target: .ios(bundleId: ""), distribution: .appstore),
            .init(target: .ios(bundleId: "com.a"), distribution: .appstore),
            .init(target: .android(packageName: ""), distribution: .appstore),
            .init(target: .android(packageName: "com.a"), distribution: .appstore),
            .init(target: .ios(firebaseAppId: ""), distribution: .adhoc),
            .init(target: .ios(firebaseAppId: "1:1:ios:a"), distribution: .adhoc),
            .init(target: .android(firebaseAppId: ""), distribution: .adhoc),
            .init(target: .android(firebaseAppId: "1:1:android:a"), distribution: .adhoc),
        ]
        for input in inputs {
            await #expect(throws: GetLatestBuildNumberError.self) { try await task.run(input) }
        }
        _ = firebase
    }

    @Test("TestFlight: resolves marketing version from the included pre-release version")
    func testFlightWithPreRelease() async throws {
        let router = StubRouter()
            .on("GET", "apps_getCollection", .ok(ASCStub.list([AppleJSON.app("app-1", bundleId: "com.a")])))
            .on("GET", "builds_getCollection", .ok(ASCStub.list([CheckJSON.build(minOs: "15.0")], included: [CheckJSON.preRelease])))
        let info = try await GetLatestBuildNumberTask().run(.init(target: .ios(bundleId: "com.a", service: try ASCStub.service(router))))
        #expect(info == LatestBuildInfo(version: "2.1.0", buildNumber: "42"))
        let builds = try #require(router.log.first { $0.operationID == "builds_getCollection" })
        #expect(builds.query.contains("app-1"))
        #expect(builds.query.contains("-uploadedDate"))
    }

    @Test("TestFlight: falls back to minOsVersion, defaults with no builds, and reports missing apps")
    func testFlightFallbacks() async throws {
        let router = StubRouter()
            .on("GET", "apps_getCollection",
                .ok(ASCStub.list([AppleJSON.app("app-1")])),
                .ok(ASCStub.list([AppleJSON.app("app-1")])),
                .ok(ASCStub.list([AppleJSON.app("app-1")])),
                .ok(ASCStub.list([])),
                ASCStub.undocumented)
            .on("GET", "builds_getCollection",
                .ok(ASCStub.list([CheckJSON.build(version: "9", minOs: "16.0")])),
                .ok(ASCStub.list([])),
                ASCStub.undocumented)
        let service = try ASCStub.service(router)
        let task = GetLatestBuildNumberTask()
        let input = GetLatestBuildNumberTask.Input(target: .ios(bundleId: "com.a", service: service))
        #expect(try await task.run(input) == LatestBuildInfo(version: "16.0", buildNumber: "9"))
        #expect(try await task.run(input) == LatestBuildInfo(version: "1.0.0", buildNumber: "0"))
        do {
            try await task.run(input)
            Issue.record("expected apiError for builds")
        } catch GetLatestBuildNumberError.apiError(let message) {
            #expect(message.contains("builds"))
        }
        do {
            try await task.run(input)
            Issue.record("expected appNotFound")
        } catch GetLatestBuildNumberError.appNotFound(let identifier) {
            #expect(identifier == "com.a")
        }
        do {
            try await task.run(input)
            Issue.record("expected apiError for apps")
        } catch GetLatestBuildNumberError.apiError(let message) {
            #expect(message.contains("app details"))
        }
    }

    @Test("Google Play: picks the highest version code, honoring the track filter")
    func googlePlayTracks() async throws {
        let router = StubRouter()
            .on("POST", where: { $0.path.hasSuffix("/edits") }, [.ok(#"{"id":"e1"}"#)])
            .on("GET", where: { $0.path.hasSuffix("/edits/e1/tracks") }, [.ok(CheckJSON.tracks)])
            .on("DELETE", where: { $0.path.hasSuffix("/edits/e1") }, [PlayStub.noContent])
        HTTPStub.googleTokenRoute(router)
        try await HTTPStub.withSession(router) { session in
            let service = try playService(router, session: session)
            let task = GetLatestBuildNumberTask()
            let all = try await task.run(.init(target: .android(packageName: "com.a", service: service)))
            #expect(all == LatestBuildInfo(version: "1.2", buildNumber: "20"))
            let production = try await task.run(.init(target: .android(packageName: "com.a", service: service, track: "PRODUCTION")))
            #expect(production == LatestBuildInfo(version: "1.2", buildNumber: "10"))
            let beta = try await task.run(.init(target: .android(packageName: "com.a", service: service, track: "beta")))
            #expect(beta == LatestBuildInfo(version: "1.0.0", buildNumber: "0"))
        }
    }

    @Test("Google Play: edit and track failures become apiError")
    func googlePlayFailures() async throws {
        let router = StubRouter()
            .on("POST", where: { $0.path.hasSuffix("/edits") }, [.ok("{}"), .ok(#"{"id":"e1"}"#)])
            .on("GET", where: { $0.path.hasSuffix("/tracks") }, [.status(404, "{}")])
        HTTPStub.googleTokenRoute(router)
        try await HTTPStub.withSession(router) { session in
            let service = try playService(router, session: session)
            let input = GetLatestBuildNumberTask.Input(target: .android(packageName: "com.a", service: service))
            do {
                try await GetLatestBuildNumberTask().run(input)
                Issue.record("expected edit failure")
            } catch GetLatestBuildNumberError.apiError(let message) {
                #expect(message.contains("edit session"))
            }
            do {
                try await GetLatestBuildNumberTask().run(input)
                Issue.record("expected tracks failure")
            } catch GetLatestBuildNumberError.apiError(let message) {
                #expect(message.contains("release tracks"))
            }
        }
    }

    @Test("Firebase App Distribution: latest release or defaults for both platforms")
    func firebaseReleases() async throws {
        let router = StubRouter().on("GET", "/releases",
            .ok(CheckJSON.releases),
            .ok(#"{"releases":[{"name":"projects/1/apps/x/releases/r2"}]}"#),
            .ok("{}"))
        try await DefaultNetworkStub.firebase(router) { service in
            let task = GetLatestBuildNumberTask()
            let ios = try await task.run(.init(target: .ios(firebaseAppId: CheckJSON.iosAppId, firebaseService: service), distribution: .adhoc))
            #expect(ios == LatestBuildInfo(version: "4.5.6", buildNumber: "77"))
            let partial = try await task.run(.init(target: .android(firebaseAppId: CheckJSON.androidAppId, firebaseService: service), distribution: .adhoc))
            #expect(partial == LatestBuildInfo(version: "1.0.0", buildNumber: "0"))
            let empty = try await task.run(.init(target: .android(firebaseAppId: CheckJSON.androidAppId, firebaseService: service), distribution: .adhoc))
            #expect(empty == LatestBuildInfo(version: "1.0.0", buildNumber: "0"))
        }
        #expect(router.log.requests.contains { $0.query.contains("pageSize=1") })
    }
}

// MARK: - GetFirebaseAppInfoTask

@Suite("GetFirebaseAppInfoTask Coverage", .serialized)
struct GetFirebaseAppInfoTaskCoverageTests {

    @Test("Error descriptions are human readable")
    func errorDescriptions() {
        let errors: [GetFirebaseAppInfoError] = [.missingAppId(platform: "iOS"), .unauthorized("m"), .appNotFound(identifier: "x"), .apiError("m")]
        for error in errors { #expect(error.errorDescription?.isEmpty == false) }
    }

    @Test("Fetches iOS and Android apps using the project number from the app ID")
    func fetchesApps() async throws {
        let router = StubRouter()
            .on("GET", "firebase.projects.iosApps.get", .ok(CheckJSON.iosApp))
            .on("GET", "firebase.projects.androidApps.get", .ok(CheckJSON.androidApp))
        try await DefaultNetworkStub.firebase(router) { service in
            guard case .ios(let ios) = try await GetFirebaseAppInfoTask().run(.init(platform: .ios, firebaseAppId: CheckJSON.iosAppId, service: service)) else {
                Issue.record("expected iOS output"); return
            }
            #expect(ios.bundleId == "com.example.ios")
            guard case .android(let android) = try await GetFirebaseAppInfoTask().run(.init(platform: .android, firebaseAppId: "plain", service: service)) else {
                Issue.record("expected Android output"); return
            }
            #expect(android.packageName == "com.example.android")
        }
        let ios = try #require(router.log.first { $0.operationID == "firebase.projects.iosApps.get" })
        #expect(ios.path.contains("projects/1234567890/iosApps/"))
        let android = try #require(router.log.first { $0.operationID == "firebase.projects.androidApps.get" })
        #expect(android.path.contains("projects/-/androidApps/plain"))
    }

    @Test("Missing IDs, 404s, and other statuses map to dedicated errors")
    func failures() async throws {
        let router = StubRouter()
            .on("GET", "firebase.projects.iosApps.get", .status(404, "{}"), .status(500, "{}"))
            .on("GET", "firebase.projects.androidApps.get", .status(404, "{}"), .status(403, "{}"))
        try await DefaultNetworkStub.firebase(router) { service in
            let task = GetFirebaseAppInfoTask()
            for platform in [GetFirebaseAppInfoTask.Platform.ios, .android] {
                do {
                    try await task.run(.init(platform: platform, firebaseAppId: "", service: service))
                    Issue.record("expected missingAppId")
                } catch GetFirebaseAppInfoError.missingAppId {}
                do {
                    try await task.run(.init(platform: platform, firebaseAppId: "1:1:x:y", service: service))
                    Issue.record("expected appNotFound")
                } catch GetFirebaseAppInfoError.appNotFound(let identifier) {
                    #expect(identifier == "1:1:x:y")
                }
                do {
                    try await task.run(.init(platform: platform, firebaseAppId: "1:1:x:y", service: service))
                    Issue.record("expected apiError")
                } catch GetFirebaseAppInfoError.apiError(let message) {
                    #expect(message.contains("HTTP"))
                }
            }
        }
    }
}

// MARK: - check ios / check android

@Suite("Check Commands Coverage", .serialized)
struct CheckCommandsCoverageTests {
    private func run<T: BaseCommand>(_ router: StubRouter, _ args: [String], as _: T.Type) async throws {
        HTTPStub.googleTokenRoute(router)
        let cmd: T = try CmdStub.parse(args)
        try await DefaultNetworkStub.with(router) { _ in try await cmd.execute() }
    }

    @Test("check ios adhoc prints Firebase app info and the latest release")
    func iosAdhoc() async throws {
        let router = StubRouter()
            .on("GET", "/iosApps/", .ok(CheckJSON.iosApp))
            .on("GET", "/releases", .ok(CheckJSON.releases))
        try await run(router, ["check", "ios", "-b", "com.example.ios", "--firebase-app-id", CheckJSON.iosAppId] + CmdStub.googleCreds(), as: CheckIOSCommand.self)
        #expect(CmdStub.has(router, "GET", "/iosApps/"))
        #expect(CmdStub.has(router, "GET", "/releases"))
    }

    @Test("check ios adhoc tolerates release lookup failures and surfaces app lookup failures")
    func iosAdhocFailures() async throws {
        let tolerant = StubRouter()
            .on("GET", "/iosApps/", .ok(#"{"name":"x"}"#))
            .on("GET", "/releases", .status(500, "err"))
        try await run(tolerant, ["check", "ios", "-d", "adhoc", "-b", "com.a", "--firebase-app-id", CheckJSON.iosAppId] + CmdStub.googleCreds(), as: CheckIOSCommand.self)

        let missing = StubRouter().on("GET", "/iosApps/", .status(404, "{}"))
        await #expect(throws: GetFirebaseAppInfoError.self) {
            try await run(missing, ["check", "ios", "-b", "com.a", "--firebase-app-id", CheckJSON.iosAppId] + CmdStub.googleCreds(), as: CheckIOSCommand.self)
        }
    }

    @Test("check ios appstore prints the latest TestFlight build; development is a no-op")
    func iosAppStore() async throws {
        let router = StubRouter()
            .on("GET", "/v1/apps", .ok(ASCStub.list([AppleJSON.app("app-1", bundleId: "com.a")])))
            .on("GET", "/v1/builds", .ok(ASCStub.list([CheckJSON.build()], included: [CheckJSON.preRelease])))
        try await run(router, ["check", "ios", "-d", "appstore", "-b", "com.a"] + CmdStub.appleCreds(), as: CheckIOSCommand.self)
        #expect(CmdStub.has(router, "GET", "/v1/builds"))

        let none = StubRouter()
        try await run(none, ["check", "ios", "-d", "development", "-b", "com.a"], as: CheckIOSCommand.self)
        #expect(none.log.count == 0)
    }

    @Test("check android adhoc prints Firebase app info and the latest release")
    func androidAdhoc() async throws {
        let router = StubRouter()
            .on("GET", "/androidApps/", .ok(CheckJSON.androidApp))
            .on("GET", "/releases", .ok(CheckJSON.releases))
        try await run(router, ["check", "android", "--package-name", "com.example.android", "--firebase-app-id", CheckJSON.androidAppId] + CmdStub.googleCreds(), as: CheckAndroidCommand.self)
        #expect(CmdStub.has(router, "GET", "/androidApps/"))
        #expect(CmdStub.has(router, "GET", "/releases"))

        let missing = StubRouter().on("GET", "/androidApps/", .status(404, "{}"))
        await #expect(throws: GetFirebaseAppInfoError.self) {
            try await run(missing, ["check", "android", "--package-name", "com.a", "--firebase-app-id", CheckJSON.androidAppId] + CmdStub.googleCreds(), as: CheckAndroidCommand.self)
        }
    }

    @Test("check android appstore prints the latest Play build; development is a no-op")
    func androidAppStore() async throws {
        let router = StubRouter()
            .on("POST", where: { $0.path.hasSuffix("/edits") }, [.ok(#"{"id":"e1"}"#)])
            .on("GET", where: { $0.path.hasSuffix("/tracks") }, [.ok(CheckJSON.tracks)])
            .on("DELETE", where: { $0.path.hasSuffix("/edits/e1") }, [PlayStub.noContent])
        HTTPStub.googleTokenRoute(router)
        let cmd: CheckAndroidCommand = try CmdStub.parse(["check", "android", "-d", "appstore", "--package-name", "com.a"] + CmdStub.googleCreds())
        try await DefaultNetworkStub.with(router) { _ in
            try await cmd.execute()
        }
        #expect(router.log.requests.contains { $0.path.hasSuffix("/tracks") })
        #expect(router.log.requests.contains { $0.method == "DELETE" })

        let none = StubRouter()
        try await run(none, ["check", "android", "-d", "development", "--package-name", "com.a"], as: CheckAndroidCommand.self)
        #expect(none.log.requests.allSatisfy { !$0.path.contains("androidpublisher") })
    }
}

// MARK: - kokono

@Suite("Kokono Command Coverage", .serialized)
struct KokonoCommandCoverageTests {
    private func run(_ router: StubRouter, _ args: [String]) async throws {
        let cmd: KokonoCommand = try CmdStub.parse(["kokono"] + args)
        try await DefaultNetworkStub.with(router) { _ in try await cmd.execute() }
    }

    @Test("--format json sends plaintext and E2E-encrypted notifications to the explicit URL")
    func sends() async throws {
        let router = StubRouter().on("POST", "kokono.test/notify", .ok(#"{"success":true}"#))
        try await run(router, ["-m", "Hello", "--title", "T", "--url", "https://kokono.test/notify?token=tok", "--format", "json"])
        let plain = try #require(router.log.requests.first)
        #expect(plain.json()["token"] as? String == "tok")
        #expect(plain.json()["message"] as? String == "Hello")
        #expect(plain.json()["title"] as? String == "T")
        #expect(plain.query.isEmpty)

        let publicKey = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        try await run(router, ["-m", "Secret", "--url", "https://kokono.test/notify?token=tok", "--e2e", publicKey, "--format", "json"])
        let encrypted = try #require(router.log.requests.last)
        #expect(encrypted.json()["encrypted"] as? Int == 1)
        #expect((encrypted.json()["message"] as? [String: Any])?["ciphertext"] != nil)
    }

    @Test("Sends plain and encrypted messages as protobuf by default")
    func protobuf() async throws {
        let router = StubRouter().on("POST", "kokono.test", .protobuf(200, try KokonoPushResponse.with { $0.success = true }.serializedData()))
        let url = "https://kokono.test?token=tok"
        try await run(router, ["-m", "Hello", "--title", "T", "--url", url])
        let plain = try KokonoPushRequest(serializedBytes: try #require(router.log.requests.first?.body))
        #expect(plain.token == "tok" && plain.encrypted == 0)
        #expect(plain.titlePayload == .titleString("T") && plain.messagePayload == .messageString("Hello"))

        let recipient = Curve25519.KeyAgreement.PrivateKey()
        let publicKey = recipient.publicKey.rawRepresentation.base64EncodedString()
        try await run(router, ["-m", "Secret", "--title", "T", "--url", url, "--e2e", publicKey])
        let encrypted = try KokonoPushRequest(serializedBytes: try #require(router.log.requests.last?.body))
        #expect(encrypted.token == "tok" && encrypted.encrypted == 1)
        #expect(try decrypt(encrypted.titleEncrypted, with: recipient) == "T")
        #expect(try decrypt(encrypted.messageEncrypted, with: recipient) == "Secret")
    }

    @Test("--token sends to KokoNo's own address, with the token only in the body")
    func token() async throws {
        let answer = try KokonoPushResponse.with { $0.success = true }.serializedData()
        let router = StubRouter().on("POST", "notify.kokono.me", .protobuf(200, answer))
        try await run(router, ["-m", "Hello", "--token", "tok"])
        let request = try #require(router.log.requests.first)
        #expect(request.url.absoluteString == "https://notify.kokono.me")
        #expect(try KokonoPushRequest(serializedBytes: try #require(request.body)).token == "tok")
        await #expect(throws: ValidationError.self) {
            try await run(router, ["-m", "x", "--token", "tok", "--url", "https://kokono.test?token=tok"])
        }
        #expect(router.log.count == 1)
    }

    @Test("--critical is sent in every format, and left out otherwise")
    func critical() async throws {
        let answer = try KokonoPushResponse.with { $0.success = true }.serializedData()
        let router = StubRouter().on("POST", "json.test", .ok(#"{"success":true}"#)).on("POST", "protobuf.test", .protobuf(200, answer))
        let publicKey = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        for encryption in [[], ["--e2e", publicKey]] {
            let json = ["-m", "x", "--url", "https://json.test?token=tok", "--format", "json"] + encryption
            try await run(router, json)
            #expect(try #require(router.log.requests.last).json()["critical"] == nil)
            try await run(router, json + ["--critical"])
            #expect(try #require(router.log.requests.last).json()["critical"] as? Int == 1)

            let protobuf = ["-m", "x", "--url", "https://protobuf.test?token=tok"] + encryption
            try await run(router, protobuf)
            #expect(try !KokonoPushRequest(serializedBytes: try #require(router.log.requests.last?.body)).critical)
            try await run(router, protobuf + ["--critical"])
            #expect(try KokonoPushRequest(serializedBytes: try #require(router.log.requests.last?.body)).critical)
        }
        // The server reads field 8.
        let body = try #require(router.log.requests.last?.body)
        #expect(body.suffix(2) == Data([8 << 3, 1]))
    }

    @Test("--markdown is sent in every format, and left out otherwise")
    func markdown() async throws {
        let answer = try KokonoPushResponse.with { $0.success = true }.serializedData()
        let router = StubRouter().on("POST", "json.test", .ok(#"{"success":true}"#)).on("POST", "protobuf.test", .protobuf(200, answer))
        for encryption in [[], ["--e2e", devices().publicKeys[0]], ["--e2e", devices().publicKeys.joined(separator: ",")]] {
            let json = ["-m", "**x**", "--url", "https://json.test?token=tok", "--format", "json"] + encryption
            try await run(router, json)
            #expect(try #require(router.log.requests.last).json()["markdown"] == nil)
            try await run(router, json + ["--markdown"])
            #expect(try #require(router.log.requests.last).json()["markdown"] as? Int == 1)

            let protobuf = ["-m", "**x**", "--url", "https://protobuf.test?token=tok"] + encryption
            try await run(router, protobuf)
            #expect(try !KokonoPushRequest(serializedBytes: try #require(router.log.requests.last?.body)).markdown)
            try await run(router, protobuf + ["--markdown"])
            #expect(try KokonoPushRequest(serializedBytes: try #require(router.log.requests.last?.body)).markdown)

            try await withFile(Self.gif) { try await run(router, json + ["--markdown", "--image", $0]) }
            let field = try formParts(try #require(router.log.requests.last)).first { $0.name == "markdown" }
            #expect(field?.value == Data("1".utf8))
        }
        // The server reads field 11.
        try await run(router, ["-m", "x", "--url", "https://protobuf.test?token=tok", "--markdown"])
        let body = try #require(router.log.requests.last?.body)
        #expect(body.suffix(2) == Data([11 << 3, 1]))
    }

    @Test("--tag is sent in every format, readable also with encryption, and left out otherwise")
    func tag() async throws {
        let answer = try KokonoPushResponse.with { $0.success = true }.serializedData()
        let router = StubRouter().on("POST", "json.test", .ok(#"{"success":true}"#)).on("POST", "protobuf.test", .protobuf(200, answer))
        for encryption in [[], ["--e2e", devices().publicKeys[0]], ["--e2e", devices().publicKeys.joined(separator: ",")]] {
            let json = ["-m", "x", "--url", "https://json.test?token=tok", "--format", "json"] + encryption
            for none in [[], ["--tag", ""]] {
                try await run(router, json + none)
                #expect(try #require(router.log.requests.last).json()["tag"] == nil)
            }
            try await run(router, json + ["--tag", "b128"])
            #expect(try #require(router.log.requests.last).json()["tag"] as? String == "b128")

            let protobuf = ["-m", "x", "--url", "https://protobuf.test?token=tok"] + encryption
            try await run(router, protobuf)
            #expect(try KokonoPushRequest(serializedBytes: try #require(router.log.requests.last?.body)).tag.isEmpty)
            try await run(router, protobuf + ["--tag", "b128"])
            #expect(try KokonoPushRequest(serializedBytes: try #require(router.log.requests.last?.body)).tag == "b128")

            try await withFile(Self.gif) { try await run(router, json + ["--tag", "b128", "--image", $0]) }
            let field = try formParts(try #require(router.log.requests.last)).first { $0.name == "tag" }
            #expect(field?.value == Data("b128".utf8))
        }
        // The server reads field 13.
        try await run(router, ["-m", "x", "--url", "https://protobuf.test?token=tok", "--tag", "b128"])
        let body = try #require(router.log.requests.last?.body)
        #expect(body.suffix(6) == Data([13 << 3 | 2, 4]) + Data("b128".utf8))
    }

    @Test("Reads the warning of both formats")
    func warnings() throws {
        let json = Data(#"{"success":true,"warning":"Needs Pro"}"#.utf8)
        #expect(NotifyTask.kokonoWarning(json, format: .json) == "Needs Pro")
        #expect(NotifyTask.kokonoWarning(Data(#"{"success":true}"#.utf8), format: .json) == nil)
        let protobuf = KokonoPushResponse.with { $0.success = true; $0.warning = "Needs Pro" }
        #expect(NotifyTask.kokonoWarning(try protobuf.serializedData(), format: .protobuf) == "Needs Pro")
        #expect(NotifyTask.kokonoWarning(try KokonoPushResponse.with { $0.success = true }.serializedData(), format: .protobuf) == nil)
    }

    /// Passes as a GIF, which is sent as it is, with bytes that are not text.
    private static let gif = Data("GIF89a".utf8) + Data([0x00, 0xFF, 0x0D, 0x0A, 0x2D, 0x2D])

    private func withFile(_ data: Data, _ body: (String) async throws -> Void) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("kokono-\(UUID().uuidString)")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await body(file.path)
    }

    /// The parts of a `multipart/form-data` body in order.
    private func formParts(_ request: StubRequest) throws -> [(name: String, headers: String, value: Data)] {
        let type = try #require(request.headers.first { $0.key.lowercased() == "content-type" }?.value)
        let boundary = try #require(type.components(separatedBy: "multipart/form-data; boundary=").last)
        var rest = try #require(request.body)
        #expect(rest.starts(with: Data("--\(boundary)\r\n".utf8)))
        rest = Data("\r\n".utf8) + rest
        var parts: [(name: String, headers: String, value: Data)] = []
        let delimiter = Data("\r\n--\(boundary)".utf8)
        while let start = rest.range(of: delimiter), let end = rest.range(of: delimiter, in: start.upperBound..<rest.endIndex) {
            let part = rest[start.upperBound..<end.lowerBound]
            let separator = try #require(part.range(of: Data("\r\n\r\n".utf8)))
            let headers = String(decoding: part[part.startIndex..<separator.lowerBound], as: UTF8.self)
            let name = try #require(headers.components(separatedBy: "; name=\"").last?.components(separatedBy: "\"").first)
            parts.append((name, headers, Data(part[separator.upperBound...])))
            rest = Data(rest[end.lowerBound...])
        }
        #expect(rest == delimiter + Data("--\r\n".utf8))
        return parts
    }

    @Test("--image sends a file as the last field of a form, also with --format protobuf", arguments: ["json", "protobuf"])
    func imageFile(format: String) async throws {
        let router = StubRouter().on("POST", "kokono.test", .ok(#"{"success":true,"warning":"Sent without the photo"}"#))
        try await withFile(Self.gif) { path in
            try await run(router, ["-m", "Hello ğ", "--title", "T", "--url", "https://kokono.test?token=tok", "--format", format, "--image", path])
        }
        let parts = try formParts(try #require(router.log.requests.first))
        #expect(parts.map(\.name) == ["token", "title", "message", "image"])
        #expect(parts.map(\.value) == [Data("tok".utf8), Data("T".utf8), Data("Hello ğ".utf8), Self.gif])
        #expect(parts.last?.headers.contains("filename=\"photo\"") == true)
    }

    @Test("--image with --e2e encrypts the photo, its key and the text")
    func encryptedImage() async throws {
        let router = StubRouter().on("POST", "kokono.test", .ok(#"{"success":true}"#))
        let recipient = Curve25519.KeyAgreement.PrivateKey()
        let publicKey = recipient.publicKey.rawRepresentation.base64EncodedString()
        // The longest text, in letters that take the most bytes.
        let message = String(repeating: "あ", count: 2048)
        try await withFile(Self.gif) { path in
            try await run(router, ["-m", message, "--title", String(repeating: "あ", count: 100), "--url", "https://kokono.test?token=\(String(repeating: "t", count: 43))", "--e2e", publicKey, "--image", path, "--critical", "--link", "https://a.test/" + String(repeating: "x", count: 480)])
        }
        let request = try #require(router.log.requests.first)
        let parts = try formParts(request)
        #expect(parts.map(\.name) == ["token", "critical", "encrypted", "title", "message", "image_key", "image_proof", "image"])
        let values = Dictionary(uniqueKeysWithValues: parts.map { ($0.name, $0.value) })
        func opened(_ name: String) throws -> String? {
            let fields = try JSONDecoder().decode([String: String].self, from: try #require(values[name]))
            return try decrypt(.with {
                $0.key = fields["key"] ?? ""
                $0.iv = fields["iv"] ?? ""
                $0.ciphertext = fields["ciphertext"] ?? ""
                $0.tag = fields["tag"] ?? ""
            }, with: recipient)
        }
        #expect(values["encrypted"] == Data("1".utf8) && values["critical"] == Data("1".utf8))
        #expect(try opened("message") == message)

        let keyText = try #require(try opened("image_key"))
        let key = SymmetricKey(data: try #require(Data(base64Encoded: keyText)))
        let file = try #require(values["image"])
        #expect(try AES.GCM.open(AES.GCM.SealedBox(combined: file), using: key) == Self.gif)
        let proof = Data(HMAC<SHA256>.authenticationCode(for: Data("kokono photo".utf8), using: key))
        #expect(values["image_proof"] == Data(proof.base64EncodedString().utf8))
        // The server takes at most this much besides an encrypted photo.
        let body = try #require(request.body)
        #expect(body.count - file.count <= 10_000)
    }

    /// Two devices, and their public keys as the option takes them.
    private func devices() -> (keys: [Curve25519.KeyAgreement.PrivateKey], publicKeys: [String]) {
        let keys = [Curve25519.KeyAgreement.PrivateKey(), Curve25519.KeyAgreement.PrivateKey()]
        return (keys, keys.map { $0.publicKey.rawRepresentation.base64EncodedString() })
    }

    private func payload(_ fields: Any?) throws -> KokonoEncryptedPayload {
        let fields = try #require(fields as? [String: String])
        return .with {
            $0.key = fields["key"] ?? ""
            $0.iv = fields["iv"] ?? ""
            $0.ciphertext = fields["ciphertext"] ?? ""
            $0.tag = fields["tag"] ?? ""
        }
    }

    @Test("--link is sent in every format, encrypted like the message", arguments: ["json", "protobuf", "image"])
    func link(format: String) async throws {
        let answer = try KokonoPushResponse.with { $0.success = true }.serializedData()
        let router = StubRouter().on("POST", "kokono.test", format == "protobuf" ? .protobuf(200, answer) : .ok(#"{"success":true}"#))
        let link = "https://ci.example.com/7?a=1&b=2"
        let (keys, publicKeys) = devices()

        func send(_ link: String, to publicKeys: [String]) async throws -> StubRequest {
            let arguments = ["-m", "Hi", "--url", "https://kokono.test?token=tok", "--link", link]
                + (publicKeys.isEmpty ? [] : ["--e2e", publicKeys.joined(separator: ",")])
            if format == "image" {
                try await withFile(Self.gif) { try await run(router, arguments + ["--image", $0]) }
            } else {
                try await run(router, arguments + ["--format", format])
            }
            return try #require(router.log.requests.last)
        }
        /// The fields that are not Protobuf, with JSON texts parsed.
        func fields(_ request: StubRequest) throws -> [String: Any] {
            guard format == "image" else { return request.json() }
            return Dictionary(uniqueKeysWithValues: try formParts(request).map { part in
                (part.name, (try? JSONSerialization.jsonObject(with: part.value)) ?? String(decoding: part.value, as: UTF8.self))
            })
        }

        let plain = try await send(link, to: [])
        let single = try await send(link, to: [publicKeys[0]])
        let several = try await send(link, to: publicKeys)
        // Sent without a link that cannot be opened.
        var others: [StubRequest] = []
        for wrong in ["kokono://x", "ci.example.com", "", "https://a.test/" + String(repeating: "x", count: 500)] {
            others.append(try await send(wrong, to: []))
        }
        if format == "protobuf" {
            func read(_ request: StubRequest) throws -> KokonoPushRequest { try .init(serializedBytes: try #require(request.body)) }
            #expect(try read(plain).urlPayload == .urlString(link))
            #expect(try decrypt(read(single).urlEncrypted, with: keys[0]) == link)
            for (copy, key) in zip(try read(several).copies, keys) { #expect(try decrypt(copy.url, with: key) == link) }
            for other in others { #expect(try read(other).urlPayload == nil && read(other).messageString == "Hi") }
        } else {
            #expect(try fields(plain)["url"] as? String == link)
            #expect(try decrypt(payload(fields(single)["url"]), with: keys[0]) == link)
            let copies = try #require(try fields(several)["copies"] as? [[String: Any]])
            #expect(copies.count == 2)
            for (copy, key) in zip(copies, keys) { #expect(try decrypt(payload(copy["url"]), with: key) == link) }
            for other in others { #expect(try fields(other)["url"] == nil && fields(other)["message"] as? String == "Hi") }
        }
    }

    @Test("Several public keys give each device its own copy, in every format")
    func copies() async throws {
        let answer = try KokonoPushResponse.with { $0.success = true }.serializedData()
        let router = StubRouter().on("POST", "json.test", .ok(#"{"success":true}"#)).on("POST", "protobuf.test", .protobuf(200, answer))
        let (keys, publicKeys) = devices()
        // Spaces, line breaks, empty parts and repeated keys do not matter.
        let option = " \(publicKeys[0]) ,\n\(publicKeys[1]),,\(publicKeys[0]),"

        try await run(router, ["-m", "Secret", "--title", "T", "--url", "https://protobuf.test?token=tok", "--e2e", option, "--critical"])
        let request = try KokonoPushRequest(serializedBytes: try #require(router.log.requests.last?.body))
        #expect(request.token == "tok" && request.critical)
        #expect(request.encrypted == 0 && request.titlePayload == nil && request.messagePayload == nil)
        #expect(request.copies.map(\.to) == publicKeys)
        for (copy, key) in zip(request.copies, keys) {
            #expect(try decrypt(copy.title, with: key) == "T")
            #expect(try decrypt(copy.message, with: key) == "Secret")
        }
        #expect(throws: (any Error).self) { try decrypt(request.copies[0].message, with: keys[1]) }

        try await run(router, ["-m", "Secret", "--title", "T", "--url", "https://json.test?token=tok", "--e2e", option, "--format", "json"])
        let json = try #require(router.log.requests.last).json()
        #expect(Set(json.keys) == ["token", "copies"])
        let copies = try #require(json["copies"] as? [[String: Any]])
        #expect(copies.map { $0["to"] as? String } == publicKeys)
        for (copy, key) in zip(copies, keys) {
            #expect(try decrypt(payload(copy["title"]), with: key) == "T")
            #expect(try decrypt(payload(copy["message"]), with: key) == "Secret")
        }
    }

    @Test("--image with several public keys sends one photo, whose key is in every copy")
    func copiesWithImage() async throws {
        let router = StubRouter().on("POST", "kokono.test", .ok(#"{"success":true}"#))
        let (keys, publicKeys) = devices()
        try await withFile(Self.gif) { path in
            try await run(router, ["-m", "Secret", "--url", "https://kokono.test?token=tok", "--e2e", publicKeys.joined(separator: ","), "--image", path])
        }
        let parts = try formParts(try #require(router.log.requests.first))
        #expect(parts.map(\.name) == ["token", "copies", "image_proof", "image"])
        let copies = try #require(try JSONSerialization.jsonObject(with: parts[1].value) as? [[String: Any]])
        #expect(copies.map { $0["to"] as? String } == publicKeys)
        for (copy, key) in zip(copies, keys) {
            #expect(try decrypt(payload(copy["message"]), with: key) == "Secret")
            let photoKey = try #require(Data(base64Encoded: try decrypt(payload(copy["image_key"]), with: key) ?? ""))
            #expect(try AES.GCM.open(AES.GCM.SealedBox(combined: parts[3].value), using: SymmetricKey(data: photoKey)) == Self.gif)
        }
    }

    @Test("Copies that are too large for one request are split, and every device gets one", arguments: ["json", "protobuf", "image"])
    func splitCopies(format: String) async throws {
        let publicKeys = (0..<150).map { _ in Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString() }
        func answer(_ warning: String) throws -> StubResponse {
            guard format == "protobuf" else { return .ok(#"{"success":true,"warning":"\#(warning)"}"#) }
            return .protobuf(200, try KokonoPushResponse.with { $0.success = true; $0.warning = warning }.serializedData())
        }
        func noCopy() throws -> StubResponse {
            guard format == "protobuf" else { return .status(409, #"{"error":"No copy"}"#) }
            return .protobuf(409, try KokonoPushResponse.with { $0.error = "No copy" }.serializedData())
        }
        let arguments = ["-m", String(repeating: "x", count: 2048), "--url", "https://kokono.test?token=tok", "--critical", "--e2e", publicKeys.joined(separator: ",")]
            + (format == "protobuf" ? [] : ["--format", "json"])
        func send(_ router: StubRouter) async throws {
            guard format == "image" else { return try await run(router, arguments) }
            try await withFile(Self.gif) { try await run(router, arguments + ["--image", $0]) }
        }
        func recipients(_ request: StubRequest) throws -> [String] {
            let body = try #require(request.body)
            #expect(body.count <= 300_000)
            switch format {
            case "protobuf":
                let message = try KokonoPushRequest(serializedBytes: body)
                #expect(message.token == "tok" && message.critical)
                return message.copies.map(\.to)
            case "json":
                #expect(request.json()["critical"] as? Int == 1)
                return try #require(request.json()["copies"] as? [[String: Any]]).compactMap { $0["to"] as? String }
            default:
                let parts = try formParts(request)
                #expect(parts.last?.name == "image")
                let copies = try #require(parts.first { $0.name == "copies" }).value
                return try #require(try JSONSerialization.jsonObject(with: copies) as? [[String: Any]]).compactMap { $0["to"] as? String }
            }
        }

        let router = StubRouter().on("POST", "kokono.test", try answer("Not sent to devices without a copy: get the keys before each message"))
        try await send(router)
        #expect(router.log.requests.count > 1)
        #expect(try router.log.requests.flatMap(recipients) == publicKeys)

        // Keys that are no longer in use do not matter if others are.
        try await send(StubRouter().on("POST", "kokono.test", try noCopy(), try answer("")))
        let none = await #expect(throws: (any Error).self) {
            try await send(StubRouter().on("POST", "kokono.test", try noCopy()))
        }
        #expect(none?.localizedDescription.contains("409") == true)

        // The others still get it.
        let partly = StubRouter().on("POST", "kokono.test", .status(500, "Down"), try answer(""))
        let error = await #expect(throws: (any Error).self) { try await send(partly) }
        #expect(partly.log.requests.count == router.log.requests.count)
        #expect(error?.localizedDescription.contains("1 of \(router.log.requests.count) requests failed") == true)
    }

    @Test("One key with a comma is still one key, and wrong keys stop the notification")
    func publicKeyList() async throws {
        let (_, publicKeys) = devices()
        #expect(try NotifyTask.kokonoPublicKeys(nil).isEmpty)
        #expect(try NotifyTask.kokonoPublicKeys("").isEmpty)
        #expect(try NotifyTask.kokonoPublicKeys("\(publicKeys[0]), ") == [publicKeys[0]])
        // Must not be sent readable.
        let router = StubRouter()
        for (option, reason) in [(" , ", "no key"), ("\(publicKeys[0]),wrong!", "Key 2 of 2")] {
            let error = await #expect(throws: CommandError.self) {
                try await run(router, ["-m", "x", "--url", "https://kokono.test?token=tok", "--e2e", option])
            }
            #expect(error?.localizedDescription.contains(reason) == true)
        }
        #expect(router.log.count == 0)
    }

    @Test("--image sends a link as text")
    func imageLink() async throws {
        let router = StubRouter().on("POST", "kokono.test", .ok(#"{"success":true}"#))
        let link = "https://example.com/a.png?x=1"
        try await run(router, ["-m", "Hello", "--url", "https://kokono.test?token=tok", "--image", link])
        let request = try #require(router.log.requests.first)
        let image = try #require(try formParts(request).last)
        #expect(image.name == "image" && image.value == Data(link.utf8))
        #expect(!image.headers.contains("filename"))
    }

    @Test("--image with --e2e downloads a link and encrypts the photo, so the server never sees the link")
    func encryptedImageLink() async throws {
        let router = StubRouter()
            .on("GET", "example.com/a.gif", StubResponse(200, Self.gif, headers: ["Content-Type": "image/gif"]))
            .on("POST", "kokono.test", .ok(#"{"success":true}"#))
        let recipient = Curve25519.KeyAgreement.PrivateKey()
        let publicKey = recipient.publicKey.rawRepresentation.base64EncodedString()
        try await run(router, ["-m", "Hello", "--url", "https://kokono.test?token=tok", "--e2e", publicKey, "--image", "https://example.com/a.gif"])
        #expect(router.log.requests.map(\.method) == ["GET", "POST"])

        let request = try #require(router.log.requests.last)
        let parts = try formParts(request)
        let encryptedKey = try #require(parts.first { $0.name == "image_key" }?.value)
        let fields = try JSONDecoder().decode([String: String].self, from: encryptedKey)
        let keyText = try #require(try decrypt(.with {
            $0.key = fields["key"] ?? ""
            $0.iv = fields["iv"] ?? ""
            $0.ciphertext = fields["ciphertext"] ?? ""
            $0.tag = fields["tag"] ?? ""
        }, with: recipient))
        let key = SymmetricKey(data: try #require(Data(base64Encoded: keyText)))
        let file = try #require(parts.last { $0.name == "image" }?.value)
        let box = try AES.GCM.SealedBox(combined: file)
        #expect(try AES.GCM.open(box, using: key) == Self.gif)
        let body = try #require(request.body)
        #expect(body.range(of: Data("example.com".utf8)) == nil)
    }

    @Test("--image refuses what the server would refuse, before sending")
    func invalidImages() async throws {
        let router = StubRouter()
        let url = "https://kokono.test?token=tok"
        let publicKey = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        func refuses(_ image: String, _ reason: String, _ more: [String] = []) async {
            let error = await #expect(throws: CommandError.self) {
                try await run(router, ["-m", "x", "--url", url, "--image", image] + more)
            }
            #expect(error?.localizedDescription.contains(reason) == true)
        }
        await refuses("/nonexistent/photo.png", "Cannot read the photo")
        await refuses("http://example.com/a.png", "https link")
        #expect(router.log.count == 0)
        // Downloaded here with E2E. The message is not sent without its photo.
        router.on("GET", "example.com/missing", .status(404)).on("GET", "example.com/page", .ok("<html>"))
        await refuses("https://example.com/missing.png", "HTTP 404", ["--e2e", publicKey])
        await refuses("https://example.com/page", "JPEG, PNG, WebP or GIF", ["--e2e", publicKey])
        try await withFile(Data("<svg/>".utf8)) { await refuses($0, "JPEG, PNG, WebP or GIF") }
        #expect(!router.log.requests.contains { $0.method == "POST" })
    }

    private func decrypt(_ payload: KokonoEncryptedPayload, with recipient: Curve25519.KeyAgreement.PrivateKey) throws -> String? {
        func bytes(_ text: String) throws -> Data { try #require(Data(base64Encoded: text)) }
        let ephemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes(payload.key))
        let key = try recipient.sharedSecretFromKeyAgreement(with: ephemeral).hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data("kokono-salt-v1".utf8), sharedInfo: Data("kokono-info-v1".utf8), outputByteCount: 32
        )
        let box = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: bytes(payload.iv)), ciphertext: bytes(payload.ciphertext), tag: bytes(payload.tag)
        )
        return String(data: try AES.GCM.open(box, using: key), encoding: .utf8)
    }

    @Test("Failures are wrapped in a CommandError")
    func failures() async throws {
        let failing = StubRouter().on("POST", "kokono.test/notify", .status(500, "boom"))
        await #expect(throws: CommandError.self) {
            try await run(failing, ["-m", "x", "--url", "https://kokono.test/notify?token=tok"])
        }
        let none = StubRouter()
        await #expect(throws: CommandError.self) {
            try await run(none, ["-m", "x", "--url", "https://kokono.test/notify"])
        }
        await #expect(throws: CommandError.self) {
            try await run(none, ["-m", "x", "--url", "https://kokono.test/notify?token=t", "--e2e", "not base64!"])
        }
        await #expect(throws: CommandError.self) {
            try await run(none, ["-m", "x", "--url", "https://kokono.test/notify?token=t", "--e2e", Data("short".utf8).base64EncodedString()])
        }
        #expect(none.log.count == 0)
    }
}

// MARK: - slack

@Suite("Slack Command Coverage", .serialized)
struct SlackCommandCoverageTests {
    private func run(_ router: StubRouter, _ args: [String]) async throws {
        let cmd: SlackCommand = try CmdStub.parse(["slack"] + args)
        try await DefaultNetworkStub.with(router) { _ in try await cmd.execute() }
    }

    @Test("Webhook delivery posts the attachment payload to the explicit URL")
    func webhook() async throws {
        let router = StubRouter().on("POST", "hooks.slack.test", .ok())
        try await run(router, ["-m", "Hello", "--title", "T", "--status", "failure", "--url", "https://hooks.slack.test/services/T/B/X"])
        let request = try #require(router.log.requests.first)
        let attachment = try #require((request.json()["attachments"] as? [[String: Any]])?.first)
        #expect(request.json()["text"] as? String == "*T*\nHello")
        #expect(attachment["color"] as? String == "#E01E5A")
        #expect(attachment["footer"] as? String == "appitool")
        #expect(request.json()["channel"] == nil)
    }

    @Test("Bot token delivery calls chat.postMessage with channel, thread and bearer auth")
    func bot() async throws {
        let router = StubRouter().on("POST", "slack.com/api/chat.postMessage", .ok(#"{"ok":true,"channel":"C123","ts":"1700000000.000100"}"#))
        try await run(router, ["-m", "<@U123> <!here> Reply", "--token", "xoxb-test", "--channel", "C123", "--thread-ts", "1700000000.000001"])
        let request = try #require(router.log.requests.first)
        #expect(request.headers["Authorization"] == "Bearer xoxb-test")
        #expect(request.json()["channel"] as? String == "C123")
        #expect(request.json()["thread_ts"] as? String == "1700000000.000001")
        #expect(request.json()["text"] as? String == "*appitool*\n<@U123> <!here> Reply")
        #expect(request.json()["attachments"] != nil)
    }

    @Test("Slack API errors and invalid option combinations throw CommandError")
    func failures() async throws {
        let failing = StubRouter().on("POST", "slack.com/api/chat.postMessage", .ok(#"{"ok":false,"error":"channel_not_found"}"#), .status(429, "slow down"))
        await #expect(throws: CommandError.self) {
            try await run(failing, ["-m", "x", "--token", "xoxb-test", "--channel", "C404"])
        }
        await #expect(throws: CommandError.self) {
            try await run(failing, ["-m", "x", "--token", "xoxb-test", "--channel", "C404"])
        }

        let none = StubRouter()
        await #expect(throws: CommandError.self) {
            try await run(none, ["-m", "x", "--url", "https://hooks.slack.test/x", "--token", "xoxb-test"])
        }
        await #expect(throws: CommandError.self) {
            try await run(none, ["-m", "x", "--url", "https://hooks.slack.test/x", "--channel", "C123"])
        }
        await #expect(throws: CommandError.self) {
            try await run(none, ["-m", "x", "--url", "https://hooks.slack.test/x", "--thread-ts", "1.2"])
        }
        #expect(none.log.count == 0)
    }

    @Test("Explicit --url never falls back to a bot token")
    func resolution() throws {
        let cmd: SlackCommand = try CmdStub.parse(["slack", "-m", "x", "--url", "https://hooks.slack.test/x"])
        #expect(try cmd.resolveDestination() == .webhook(url: "https://hooks.slack.test/x"))
        let bot: SlackCommand = try CmdStub.parse(["slack", "-m", "x", "--token", "xoxb-t", "--channel", "#releases"])
        #expect(try bot.resolveDestination() == .bot(token: "xoxb-t", channel: "#releases"))
    }
}

// MARK: - self-update (release metadata & checksum paths only; never reaches binary replacement)

@Suite("SelfUpdate Command Coverage", .serialized)
struct SelfUpdateCommandCoverageTests {
    private func release(_ tag: String, assets: [String] = []) -> String {
        let list = assets.map {
            #"{"name":"\#($0)","url":"https://downloads.test/api/\#($0)","browser_download_url":"https://downloads.test/dl/\#($0)"}"#
        }
        return #"{"tag_name":"\#(tag)","name":"r","body":"b","assets":[\#(list.joined(separator: ","))]}"#
    }

    private var tarballName: String {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        #if os(macOS)
        return "appitool-darwin-\(arch).tar.gz"
        #else
        return "appitool-linux-\(arch).tar.gz"
        #endif
    }

    private func run(_ router: StubRouter, _ args: [String] = []) async throws {
        let cmd: SelfUpdateCommand = try CmdStub.parse(["self-update"] + args)
        try await DefaultNetworkStub.with(router) { _ in try await cmd.execute() }
    }

    @Test("--check reports newer, equal, and older releases without downloading")
    func check() async throws {
        let router = StubRouter().on("GET", "api.github.com/repos", .ok(release("v999.0.0")), .ok(release("v0.0.1")), .ok(release("v0.0.1")), .ok(release("nightly")))
        try await run(router, ["--check"])
        try await run(router, ["--check"])
        try await run(router, ["--check", "--force"])
        try await run(router, ["--check"])
        #expect(router.log.requests.allSatisfy { $0.url.host == "api.github.com" })
        #expect(router.log.requests.first?.headers["Accept"] == "application/vnd.github.v3+json")
    }

    @Test("Release lookup HTTP failures exit with failure")
    func fetchFailures() async throws {
        let router = StubRouter().on("GET", "api.github.com/repos", .status(404), .status(403), .status(500, "oops"))
        for _ in 0..<3 {
            await #expect(throws: ExitCode.self) { try await run(router, ["--check"]) }
        }
    }

    @Test("Missing artifacts, missing checksums, download failures, and checksum mismatches abort before installing")
    func abortsBeforeInstall() async throws {
        // No compatible artifact.
        let noArtifact = StubRouter().on("GET", "api.github.com/repos", .ok(release("v999.0.0", assets: ["appitool-plan9-mips.tar.gz"])), .ok(release("v999.0.0")))
        await #expect(throws: ExitCode.self) { try await run(noArtifact) }
        await #expect(throws: ExitCode.self) { try await run(noArtifact) }

        // Artifact without checksums file.
        let noChecksums = StubRouter().on("GET", "api.github.com/repos", .ok(release("v999.0.0", assets: [tarballName])))
        await #expect(throws: CommandError.self) { try await run(noChecksums) }

        // Download failure.
        let downloadFail = StubRouter()
            .on("GET", "api.github.com/repos", .ok(release("v999.0.0", assets: [tarballName, "checksums.txt"])))
            .on("GET", "downloads.test", .status(404))
        await #expect(throws: CommandError.self) { try await run(downloadFail) }

        // Checksum file lacks the artifact entry.
        let noEntry = StubRouter()
            .on("GET", "api.github.com/repos", .ok(release("v999.0.0", assets: [tarballName, "checksums.txt"])))
            .on("GET", "checksums.txt", StubResponse(200, Data("abc  other-file.tar.gz\n".utf8), headers: [:]))
            .on("GET", tarballName, StubResponse(200, Data("tarball".utf8), headers: [:]))
        await #expect(throws: CommandError.self) { try await run(noEntry) }

        // Checksum mismatch.
        let mismatch = StubRouter()
            .on("GET", "api.github.com/repos", .ok(release("v999.0.0", assets: [tarballName, "checksums.txt"])))
            .on("GET", "checksums.txt", StubResponse(200, Data("\(String(repeating: "0", count: 64))  \(tarballName)\n".utf8), headers: [:]))
            .on("GET", tarballName, StubResponse(200, Data("tarball".utf8), headers: [:]))
        await #expect(throws: ExitCode.self) { try await run(mismatch) }
    }
}

// MARK: - inspect (explicit temp project dirs; no gradlew/xcodebuild available)

@Suite("Inspect Command Coverage", .serialized)
struct InspectCommandCoverageTests {
    private func androidProject(gradle: String) throws -> URL {
        let root = try TestFiles.makeTempDir("appitool-inspect-tests")
        let app = root.appendingPathComponent("android/app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try gradle.write(to: app.appendingPathComponent("build.gradle"), atomically: true, encoding: .utf8)
        return root
    }

    private let gradle = """
    android {
        namespace "com.example.inspect"
        defaultConfig {
            applicationId "com.example.inspect.app"
            versionName "1.5.0"
            versionCode 12
        }
        productFlavors {
            staging {
                applicationIdSuffix ".staging"
                versionNameSuffix "-staging"
                versionCode 13
            }
            prod {
                applicationId "com.example.prod"
            }
        }
    }
    """

    private func run(_ args: [String]) async throws {
        let cmd: InspectCommand = try CmdStub.parse(["inspect"] + args)
        try await cmd.execute()
    }

    @Test("Inspects an Android project as text and JSON, with and without flavor filters")
    func android() async throws {
        let root = try androidProject(gradle: gradle)
        defer { try? FileManager.default.removeItem(at: root) }
        try await run(["--project-dir", root.path])
        try await run(["-p", "android", "--project-dir", root.path, "--flavor", "staging"])
        try await run(["-p", "android", "--project-dir", root.path, "--json"])
        try await run(["-p", "all", "--project-dir", root.path, "--flavor", "missing"])

        let minimal = try androidProject(gradle: "android {\n    defaultConfig {\n        versionCode 3\n    }\n}\n")
        defer { try? FileManager.default.removeItem(at: minimal) }
        try await run(["-p", "android", "--project-dir", minimal.path])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("android/gradlew").path))
    }

    @Test("Missing platform projects raise validation errors")
    func missingProjects() async throws {
        let empty = try TestFiles.makeTempDir("appitool-inspect-tests")
        defer { try? FileManager.default.removeItem(at: empty) }
        await #expect(throws: ValidationError.self) { try await run(["-p", "ios", "--project-dir", empty.path]) }
        await #expect(throws: ValidationError.self) { try await run(["-p", "android", "--project-dir", empty.path]) }
        await #expect(throws: ValidationError.self) { try await run(["--project-dir", empty.path]) }
    }
}
