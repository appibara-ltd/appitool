import ArgumentParser
import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import appitool

/// The environment GitHub Actions sets for a job with `permissions: id-token: write`.
private let actionsEnvironment: [String: String] = [
    "ACTIONS_ID_TOKEN_REQUEST_URL": "https://token.actions.test/token?api-version=2.0",
    "ACTIONS_ID_TOKEN_REQUEST_TOKEN": "request-token",
    "GITHUB_SERVER_URL": "https://github.com",
    "GITHUB_REPOSITORY": "acme/myapp",
    "GITHUB_REF": "refs/tags/v1.2.0",
    "GITHUB_SHA": "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678",
    "GITHUB_WORKFLOW_REF": "acme/myapp/.github/workflows/release.yml@refs/tags/v1.2.0",
    "GITHUB_RUN_ID": "123456789",
    "GITHUB_RUN_ATTEMPT": "1",
]

private func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func header(_ request: StubRequest, _ name: String) -> String? {
    request.headers.first { $0.key.lowercased() == name.lowercased() }?.value
}

/// The predicate of a statement, as JSON, for `ProvenanceExpectations`.
private func predicateJSON(_ statement: Data) throws -> Data {
    let object = try #require(try JSONSerialization.jsonObject(with: statement) as? [String: Any])
    return try JSONSerialization.data(withJSONObject: try #require(object["predicate"] as? [String: Any]))
}

private func statementObject(_ provenance: BuildProvenance) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: provenance.statementJSON()) as? [String: Any])
}

@Suite("GitHub Actions attestation environment")
struct GitHubActionsAttestationEnvironmentTests {
    @Test("Resolves the run and derives the builder, invocation, and source")
    func resolves() throws {
        let environment = try GitHubActionsAttestationEnvironment.resolve(environment: actionsEnvironment)
        #expect(environment.builderId == "https://github.com/acme/myapp/.github/workflows/release.yml@refs/tags/v1.2.0")
        #expect(environment.invocationId == "https://github.com/acme/myapp/actions/runs/123456789/attempts/1")
        #expect(environment.source == BuildProvenance.Source(
            repository: "https://github.com/acme/myapp", ref: "refs/tags/v1.2.0", commit: "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"))
    }

    @Test("Missing or blank variables are listed; a missing token request points at id-token: write")
    func missingVariables() {
        var withoutToken = actionsEnvironment
        withoutToken["ACTIONS_ID_TOKEN_REQUEST_URL"] = nil
        withoutToken["ACTIONS_ID_TOKEN_REQUEST_TOKEN"] = " "
        #expect(throws: GitHubActionsAttestationEnvironment.MissingVariablesError(
            missing: ["ACTIONS_ID_TOKEN_REQUEST_URL", "ACTIONS_ID_TOKEN_REQUEST_TOKEN"])) {
            try GitHubActionsAttestationEnvironment.resolve(environment: withoutToken)
        }
        do {
            _ = try GitHubActionsAttestationEnvironment.resolve(environment: withoutToken)
        } catch {
            #expect(error.localizedDescription.contains("id-token: write"))
        }

        do {
            _ = try GitHubActionsAttestationEnvironment.resolve(environment: [:])
            Issue.record("expected MissingVariablesError")
        } catch {
            #expect(error.missing == GitHubActionsAttestationEnvironment.variables)
        }
    }

    @Test("--attest is opt-in; without GitHub Actions it fails before the flow starts")
    func resolveAttestation() throws {
        #expect(try FlowCommand.resolveAttestation(false, environment: [:]) == nil)
        #expect(try FlowCommand.resolveAttestation(true, environment: actionsEnvironment)?.repository == "acme/myapp")
        #expect(throws: CommandError.self) { try FlowCommand.resolveAttestation(true, environment: [:]) }
    }

    @Test("flow ios and flow android parse --attest, off by default")
    func parsesAttest() throws {
        #expect(try FlowIOSCommand.parse([]).attest == false)
        #expect(try FlowIOSCommand.parse(["--attest"]).attest == true)
        #expect(try FlowAndroidCommand.parse([]).attest == false)
        #expect(try FlowAndroidCommand.parse(["--attest"]).attest == true)
    }
}

@Suite("Build provenance", .serialized)
struct BuildProvenanceTests {
    private let environment = try! GitHubActionsAttestationEnvironment.resolve(environment: actionsEnvironment)

    private func iosContext(dir: URL) throws -> (FlowContext, URL) {
        let ipa = dir.appendingPathComponent("MyApp.ipa")
        try Data("ipa bytes".utf8).write(to: ipa)
        let dsym = dir.appendingPathComponent("MyApp.app.dSYM.zip")
        try Data("dsym bytes".utf8).write(to: dsym)
        var context = FlowContext(
            platform: .ios, distribution: .appstore, bundleId: "com.acme.myapp", scheme: "MyApp",
            configuration: "Release", teamId: "ABCDE12345", attestation: environment
        )
        context.version = "1.2.0"
        context.buildNumber = "42"
        context.metadata["export_method"] = "app-store-connect"
        context.artifactPaths = [ipa, dsym]
        return (context, ipa)
    }

    @Test("iOS provenance follows the appitool iOS build type and passes appitool verify's checks")
    func iosProvenance() throws {
        let dir = try TestFiles.makeTempDir("appitool-attest-ios")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (context, ipa) = try iosContext(dir: dir)
        let finished = Date(timeIntervalSince1970: 1_800_000_000)

        let provenance = try AttestationPresetHelpers.makeProvenance(
            context: context, artifact: ipa, environment: environment, finishedOn: finished, executableSHA256: "7e41")
        let statement = try statementObject(provenance)

        #expect(statement["_type"] as? String == "https://in-toto.io/Statement/v1")
        #expect(statement["predicateType"] as? String == "https://slsa.dev/provenance/v1")
        let subjects = try #require(statement["subject"] as? [[String: Any]])
        #expect(subjects.map { $0["name"] as? String } == ["MyApp.ipa", "MyApp.app.dSYM.zip"])
        #expect((subjects[0]["digest"] as? [String: String])?["sha256"] == hex(Data("ipa bytes".utf8)))

        let predicate = try #require(statement["predicate"] as? [String: Any])
        let definition = try #require(predicate["buildDefinition"] as? [String: Any])
        #expect(definition["buildType"] as? String == "https://appitool.appibara.com/buildtypes/ios/v1")
        let external = try #require(definition["externalParameters"] as? [String: Any])
        #expect(external["command"] as? String == "flow ios")
        #expect(external["bundleId"] as? String == "com.acme.myapp")
        #expect(external["scheme"] as? String == "MyApp")
        #expect(external["configuration"] as? String == "Release")
        #expect(external["distribution"] as? String == "appstore")
        #expect(external["source"] as? [String: String] == ["repository": "https://github.com/acme/myapp", "ref": "refs/tags/v1.2.0"])
        #expect(definition["internalParameters"] as? [String: String] == [
            "version": "1.2.0", "buildNumber": "42", "exportMethod": "app-store-connect", "teamId": "ABCDE12345",
            "releaseTag": "🍏_1.2.0_42",
        ])
        let dependencies = try #require(definition["resolvedDependencies"] as? [[String: Any]])
        #expect(dependencies[0]["uri"] as? String == "git+https://github.com/acme/myapp@refs/tags/v1.2.0")
        #expect((dependencies[0]["digest"] as? [String: String])?["gitCommit"] == "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678")
        #expect(dependencies[1]["name"] as? String == "appitool")
        #expect(dependencies[1]["uri"] as? String == "https://github.com/appibara-ltd/appitool/releases/tag/v\(appitool.configuration.version)")
        #expect((dependencies[1]["digest"] as? [String: String])?["sha256"] == "7e41")

        let run = try #require(predicate["runDetails"] as? [String: Any])
        #expect((run["builder"] as? [String: String])?["id"] == environment.builderId)
        let metadata = try #require(run["metadata"] as? [String: String])
        #expect(metadata["invocationId"] == environment.invocationId)
        #expect(metadata["finishedOn"] == "2027-01-15T08:00:00Z")

        // What `appitool verify -b com.acme.myapp -d appstore` checks.
        let expected = try #require(try ProvenanceExpectations.resolve(
            buildType: nil, bundleId: "com.acme.myapp", packageName: nil, distribution: "appstore"))
        #expect(expected.mismatch(predicateJSON: try predicateJSON(provenance.statementJSON())) == nil)
    }

    @Test("Android provenance follows the appitool Android build type and passes appitool verify's checks")
    func androidProvenance() throws {
        let dir = try TestFiles.makeTempDir("appitool-attest-android")
        defer { try? FileManager.default.removeItem(at: dir) }
        let aab = dir.appendingPathComponent("MyApp_production_release.aab")
        try Data("aab bytes".utf8).write(to: aab)
        var context = FlowContext(
            platform: .android, distribution: .appstore, bundleId: "com.acme.myapp", androidFlavor: "production",
            attestation: environment
        )
        context.version = "1.2.0"
        context.buildNumber = "42"
        context.metadata["gradle_task"] = "bundleProductionRelease"
        context.metadata["gradle_build_type"] = "release"
        context.artifactPaths = [aab]

        let provenance = try AttestationPresetHelpers.makeProvenance(
            context: context, artifact: aab, environment: environment, finishedOn: Date(), executableSHA256: nil)
        let statement = try statementObject(provenance)
        let definition = try #require((statement["predicate"] as? [String: Any])?["buildDefinition"] as? [String: Any])
        #expect(definition["buildType"] as? String == "https://appitool.appibara.com/buildtypes/android/v1")
        let external = try #require(definition["externalParameters"] as? [String: Any])
        #expect(external["command"] as? String == "flow android")
        #expect(external["packageName"] as? String == "com.acme.myapp")
        #expect(external["format"] as? String == "aab")
        #expect(external["flavor"] as? String == "production")
        #expect(definition["internalParameters"] as? [String: String] == [
            "versionName": "1.2.0", "versionCode": "42", "buildType": "release", "gradleTask": "bundleProductionRelease",
            "signing": "gradle", "releaseTag": "🤖_1.2.0_42",
        ])
        let appitoolDependency = try #require((definition["resolvedDependencies"] as? [[String: Any]])?.last)
        #expect(appitoolDependency["digest"] == nil)

        let expected = try #require(try ProvenanceExpectations.resolve(
            buildType: nil, bundleId: nil, packageName: "com.acme.myapp", distribution: "appstore"))
        #expect(expected.mismatch(predicateJSON: try predicateJSON(provenance.statementJSON())) == nil)
    }

    @Test("A field the build type requires but the flow did not resolve fails the attestation")
    func missingField() throws {
        let dir = try TestFiles.makeTempDir("appitool-attest-missing")
        defer { try? FileManager.default.removeItem(at: dir) }
        var (context, ipa) = try iosContext(dir: dir)
        context.scheme = nil
        #expect(throws: FlowArtifactError.self) {
            try AttestationPresetHelpers.makeProvenance(
                context: context, artifact: ipa, environment: environment, finishedOn: Date(), executableSHA256: nil)
        }
        context.scheme = "MyApp"
        context.metadata["export_method"] = nil
        #expect(throws: FlowArtifactError.self) {
            try AttestationPresetHelpers.makeProvenance(
                context: context, artifact: ipa, environment: environment, finishedOn: Date(), executableSHA256: nil)
        }
    }

    @Test("Hashes large files in chunks")
    func hashesFiles() throws {
        let dir = try TestFiles.makeTempDir("appitool-attest-hash")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("big.bin")
        let bytes = Data((0..<(3 << 20)).map { UInt8($0 & 0xff) })
        try bytes.write(to: file)
        #expect(try BuildProvenance.sha256(of: file) == hex(bytes))
    }
}

@Suite("Attest artifact", .serialized)
struct AttestArtifactTaskTests {
    private let environment = try! GitHubActionsAttestationEnvironment.resolve(environment: actionsEnvironment)

    @Test("Requests the OIDC token with audience sigstore and the bearer token")
    func requestsToken() async throws {
        let router = StubRouter().on("GET", "/token", .ok(#"{"value":"eyJ.jwt"}"#))
        let token = try await HTTPStub.withSession(router) { session in
            try await AttestArtifactTask.requestIdentityToken(
                url: "https://token.actions.test/token?api-version=2.0", bearer: "request-token", session: session)
        }
        #expect(token == "eyJ.jwt")
        let request = try #require(router.log.requests.first)
        #expect(request.url.absoluteString == "https://token.actions.test/token?api-version=2.0&audience=sigstore")
        #expect(header(request, "Authorization") == "bearer request-token")
    }

    @Test("Rejects failed or malformed token responses and non-HTTPS request URLs")
    func tokenFailures() async throws {
        for (response, expected) in [
            (StubResponse.status(403), AttestArtifactTask.AttestationError.tokenRequestFailed(statusCode: 403)),
            (StubResponse.ok(#"{"value":""}"#), .invalidTokenResponse),
            (StubResponse.ok(#"{"count":1}"#), .invalidTokenResponse),
        ] {
            let router = StubRouter().on("GET", "/token", response)
            await #expect(throws: expected) {
                try await HTTPStub.withSession(router) { session in
                    try await AttestArtifactTask.requestIdentityToken(url: "https://token.actions.test/token", bearer: "t", session: session)
                }
            }
        }
        await #expect(throws: AttestArtifactTask.AttestationError.invalidTokenRequestURL) {
            try await AttestArtifactTask.requestIdentityToken(url: "http://token.actions.test/token", bearer: "t", session: .shared)
        }
    }

    @Test("--attest signs the statement as the job and writes <artifact>.sigstore.json")
    func attestsArtifact() async throws {
        let dir = try TestFiles.makeTempDir("appitool-attest-run")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ipa = dir.appendingPathComponent("MyApp.ipa")
        try Data("ipa bytes".utf8).write(to: ipa)
        var context = FlowContext(
            platform: .ios, distribution: .adhoc, bundleId: "com.acme.myapp", scheme: "MyApp", attestation: environment)
        context.version = "1.2.0"
        context.buildNumber = "7"
        context.metadata["export_method"] = "release-testing"

        let recorded = SignedStatements()
        let router = StubRouter().on("GET", "/token", .ok(#"{"value":"eyJ.jwt"}"#))
        try await HTTPStub.withSession(router) { session in
            try await AttestationPresetHelpers.attest(context: &context, artifact: ipa, urlSession: session) { statement, token in
                recorded.append(statement, token)
                return Data(#"{"mediaType":"application/vnd.dev.sigstore.bundle.v0.3+json"}"#.utf8)
            }
        }

        let bundleURL = dir.appendingPathComponent("MyApp.ipa.sigstore.json")
        #expect(context.metadata["attestation_path"] == bundleURL.path)
        #expect(try Data(contentsOf: bundleURL) == Data(#"{"mediaType":"application/vnd.dev.sigstore.bundle.v0.3+json"}"#.utf8))
        let (statement, token) = try #require(recorded.all.first)
        #expect(token == "eyJ.jwt")
        let expected = try #require(try ProvenanceExpectations.resolve(
            buildType: nil, bundleId: "com.acme.myapp", packageName: nil, distribution: "adhoc"))
        #expect(expected.mismatch(predicateJSON: try predicateJSON(statement)) == nil)
    }

    @Test("Without --attest, or in dry-run mode, nothing is signed or written")
    func skips() async throws {
        let dir = try TestFiles.makeTempDir("appitool-attest-skip")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ipa = dir.appendingPathComponent("MyApp.ipa")
        try Data("ipa bytes".utf8).write(to: ipa)
        let recorded = SignedStatements()
        let signer: AttestArtifactTask.Signer = { statement, token in
            recorded.append(statement, token)
            return Data()
        }

        var plain = FlowContext(platform: .ios, distribution: .adhoc, bundleId: "com.acme.myapp", scheme: "MyApp")
        try await AttestationPresetHelpers.attest(context: &plain, artifact: ipa, signer: signer)
        var dryRun = FlowContext(platform: .ios, distribution: .adhoc, isDryRun: true, bundleId: "com.acme.myapp", attestation: environment)
        try await AttestationPresetHelpers.attest(context: &dryRun, artifact: ipa, signer: signer)

        #expect(recorded.all.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("MyApp.ipa.sigstore.json").path))
        #expect(plain.metadata["attestation_path"] == nil && dryRun.metadata["attestation_path"] == nil)
    }
}

/// Statements a test signer received.
private final class SignedStatements: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(Data, String)] = []

    func append(_ statement: Data, _ token: String) {
        lock.withLock { entries.append((statement, token)) }
    }

    var all: [(Data, String)] { lock.withLock { entries } }
}
