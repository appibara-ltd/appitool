import ArgumentParser
import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Sigstore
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
        #expect(try FlowCommand.resolveAttestation(false, key: nil, environment: [:]) == nil)
        let keyless = try #require(try FlowCommand.resolveAttestation(true, key: nil, environment: actionsEnvironment))
        #expect(keyless.environment.repository == "acme/myapp")
        #expect(keyless.key == nil)
        #expect(throws: CommandError.self) { try FlowCommand.resolveAttestation(true, key: nil, environment: [:]) }
    }

    @Test("--attest-key signs without the OIDC token but still needs the GitHub Actions run")
    func resolveAttestationWithKey() throws {
        let pem = P256.Signing.PrivateKey().pemRepresentation
        var withoutToken = actionsEnvironment
        withoutToken["ACTIONS_ID_TOKEN_REQUEST_URL"] = nil
        withoutToken["ACTIONS_ID_TOKEN_REQUEST_TOKEN"] = nil
        let resolved = try #require(try FlowCommand.resolveAttestation(true, key: pem, environment: withoutToken))
        #expect(resolved.key != nil)
        #expect(resolved.environment.tokenRequestURL == nil)

        var withoutRun = withoutToken
        withoutRun["GITHUB_SHA"] = nil
        #expect(throws: CommandError.self) { try FlowCommand.resolveAttestation(true, key: pem, environment: withoutRun) }
        #expect(throws: CommandError.self) { try FlowCommand.resolveAttestation(true, key: "not a key", environment: withoutToken) }
        // A key without --attest is ignored here; the commands reject an explicit --attest-key without --attest.
        #expect(try FlowCommand.resolveAttestation(false, key: pem, environment: withoutToken) == nil)
    }

    @Test("flow ios and flow android parse --attest and --attest-key, off by default")
    func parsesAttest() throws {
        #expect(try FlowIOSCommand.parse([]).attest == false)
        #expect(try FlowIOSCommand.parse(["--attest"]).attest == true)
        #expect(try FlowAndroidCommand.parse([]).attest == false)
        #expect(try FlowAndroidCommand.parse(["--attest"]).attest == true)
        #expect(try FlowIOSCommand.parse(["--attest", "--attest-key", "key.pem"]).attestKey == "key.pem")
        // An inline PEM starts with "-----BEGIN", which ArgumentParser reads as an option unless attached with "=".
        let pem = P256.Signing.PrivateKey().pemRepresentation
        #expect(try FlowIOSCommand.parse(["--attest", "--attest-key=\(pem)"]).attestKey == pem)
        #expect(try FlowAndroidCommand.parse(["--attest", "--attest-key", "key.pem"]).attestKey == "key.pem")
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
        #expect(dependencies.count == 2)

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

    @Test("Prebuilt libraries are listed with their SHA-256, and appitool verify still accepts the statement")
    func prebuiltLibraries() throws {
        let dir = try TestFiles.makeTempDir("appitool-attest-prebuilds")
        defer { try? FileManager.default.removeItem(at: dir) }
        var (context, ipa) = try iosContext(dir: dir)
        context.prebuiltFiles = [.init(name: "a-1.0.0-1f.zip", sha256: "aa"), .init(name: "b-2.0.0-2e.zip", sha256: "bb", uri: "https://x/b.zip")]
        let provenance = try AttestationPresetHelpers.makeProvenance(
            context: context, artifact: ipa, environment: environment, finishedOn: Date(), executableSHA256: nil)
        let statement = try statementObject(provenance)
        let definition = try #require((statement["predicate"] as? [String: Any])?["buildDefinition"] as? [String: Any])
        let dependencies = try #require(definition["resolvedDependencies"] as? [[String: Any]])
        #expect(dependencies.dropFirst(2).map { $0["name"] as? String } == ["a-1.0.0-1f.zip", "b-2.0.0-2e.zip"])
        #expect(dependencies.dropFirst(2).map { ($0["digest"] as? [String: String])?["sha256"] } == ["aa", "bb"])
        #expect(dependencies.dropFirst(2).map { $0["uri"] as? String } == [nil, "https://x/b.zip"])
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

@Suite("Attestation signing key", .serialized)
struct AttestationSigningKeyTests {
    @Test("Loads a P-256 key from PEM, Base64 PEM, Base64 DER, and a file")
    func loads() throws {
        let key = P256.Signing.PrivateKey()
        let spki = key.publicKey.derRepresentation
        let dir = try TestFiles.makeTempDir("appitool-attest-key")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("attest.pem")
        try key.pemRepresentation.write(to: file, atomically: true, encoding: .utf8)

        for material in [
            key.pemRepresentation,
            Data(key.pemRepresentation.utf8).base64EncodedString(),
            key.derRepresentation.base64EncodedString(),
            file.path,
        ] {
            let loaded = try AttestationSigningKey(material: material)
            #expect(loaded.privateKey.publicKey.derRepresentation == spki)
        }
    }

    @Test("Describes the key as sigstore-go's keypairs do and signs the SHA-256 digest")
    func signs() async throws {
        let key = try AttestationSigningKey(privateKey: P256.Signing.PrivateKey())
        let spki = key.privateKey.publicKey.derRepresentation
        #expect(key.signingAlgorithm == .pkixEcdsaP256Sha256)
        #expect(key.hashAlgorithm == .sha2256)
        #expect(key.keyAlgorithm == "ECDSA")
        #expect(key.hint == Data(Data(SHA256.hash(data: spki)).base64EncodedString().utf8))
        #expect(try key.publicKeyPem().hasPrefix("-----BEGIN PUBLIC KEY-----"))

        let message = Data("statement".utf8)
        let (signature, digest) = try await key.signData(message)
        #expect(digest == Data(SHA256.hash(data: message)))
        let parsed = try P256.Signing.ECDSASignature(derRepresentation: signature)
        #expect(key.privateKey.publicKey.isValidSignature(parsed, for: SHA256.hash(data: message)))
        #expect(!key.privateKey.publicKey.isValidSignature(parsed, for: SHA256.hash(data: Data("other".utf8))))
    }

    @Test("Rejects other curves, encrypted keys, and unreadable material without echoing it")
    func rejects() {
        #expect(throws: AttestationSigningKey.KeyError.notP256(what: "attestation private key")) {
            try AttestationSigningKey(material: P384.Signing.PrivateKey().pemRepresentation)
        }
        #expect(throws: AttestationSigningKey.KeyError.encrypted) {
            try AttestationSigningKey(material: "-----BEGIN ENCRYPTED PRIVATE KEY-----\nAAAA\n-----END ENCRYPTED PRIVATE KEY-----")
        }
        for material in ["", "   ", "not-base64-%%%", "/nonexistent/dir/"] {
            #expect(throws: AttestationSigningKey.KeyError.self, "\(material)") { try AttestationSigningKey(material: material) }
        }
        do {
            _ = try AttestationSigningKey(material: "c2VjcmV0LXZhbHVl")  // Base64 of a non-key secret
            Issue.record("expected KeyError")
        } catch {
            #expect(!error.localizedDescription.contains("c2VjcmV0LXZhbHVl"))
            #expect(!error.localizedDescription.contains("secret-value"))
        }
    }

    @Test("Reads verify --key public keys from PEM or Base64")
    func publicKeys() throws {
        let key = P256.Signing.PrivateKey()
        let spki = key.publicKey.derRepresentation
        #expect(try AttestationSigningKey.publicKeySPKI(material: key.publicKey.pemRepresentation) == spki)
        #expect(try AttestationSigningKey.publicKeySPKI(material: spki.base64EncodedString()) == spki)
        #expect(throws: AttestationSigningKey.KeyError.self) {
            try AttestationSigningKey.publicKeySPKI(material: P384.Signing.PrivateKey().publicKey.pemRepresentation)
        }
    }
}

@Suite("Attest with a private key", .serialized)
struct AttestWithKeyTests {
    private var keyRunEnvironment: GitHubActionsAttestationEnvironment {
        var environment = actionsEnvironment
        environment["ACTIONS_ID_TOKEN_REQUEST_URL"] = nil
        environment["ACTIONS_ID_TOKEN_REQUEST_TOKEN"] = nil
        return try! GitHubActionsAttestationEnvironment.resolve(environment: environment, requireIDToken: false)
    }

    @Test("--attest-key signs with the key and never requests an OIDC token")
    func signsWithKey() async throws {
        let dir = try TestFiles.makeTempDir("appitool-attest-keyflow")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ipa = dir.appendingPathComponent("MyApp.ipa")
        try Data("ipa bytes".utf8).write(to: ipa)
        let key = try AttestationSigningKey(privateKey: P256.Signing.PrivateKey())
        var context = FlowContext(
            platform: .ios, distribution: .adhoc, bundleId: "com.acme.myapp", scheme: "MyApp",
            attestation: keyRunEnvironment, attestationKey: key)
        context.version = "1.2.0"
        context.buildNumber = "7"
        context.metadata["export_method"] = "release-testing"

        let recorded = SignedStatements()
        let router = StubRouter()
        try await HTTPStub.withSession(router) { session in
            try await AttestationPresetHelpers.attest(
                context: &context, artifact: ipa, urlSession: session,
                signer: { statement, token in
                    recorded.append(statement, "keyless:\(token)")
                    return Data()
                },
                keySigner: { statement, signingKey in
                    recorded.append(statement, "key:\(signingKey.hint.count)")
                    return Data("{}".utf8)
                })
        }

        #expect(router.log.requests.isEmpty)
        let (statement, how) = try #require(recorded.all.first)
        #expect(recorded.all.count == 1)
        #expect(how.hasPrefix("key:"))
        #expect(context.metadata["attestation_path"] == dir.appendingPathComponent("MyApp.ipa.sigstore.json").path)
        let expected = try #require(try ProvenanceExpectations.resolve(
            buildType: nil, bundleId: "com.acme.myapp", packageName: nil, distribution: "adhoc"))
        #expect(expected.mismatch(predicateJSON: try predicateJSON(statement)) == nil)
    }

    @Test("Keyless signing without the OIDC token request fails")
    func keylessNeedsToken() async throws {
        let dir = try TestFiles.makeTempDir("appitool-attest-notoken")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ipa = dir.appendingPathComponent("MyApp.ipa")
        try Data("ipa bytes".utf8).write(to: ipa)
        var context = FlowContext(
            platform: .ios, distribution: .adhoc, bundleId: "com.acme.myapp", scheme: "MyApp", attestation: keyRunEnvironment)
        context.version = "1.2.0"
        context.buildNumber = "7"
        context.metadata["export_method"] = "release-testing"
        await #expect(throws: FlowArtifactError.self) {
            try await AttestationPresetHelpers.attest(context: &context, artifact: ipa, signer: { _, _ in Data() })
        }
    }
}

@Suite("Verify with a key", .serialized)
struct VerifyWithKeyTests {
    private static let loader: ReleaseAttestationVerifier.TrustedRootLoader = { _ in
        guard let url = Foundation.Bundle.module.url(forResource: "trusted_root", withExtension: "json", subdirectory: "Fixtures") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try TrustedRoot(json: try Data(contentsOf: url))
    }

    /// A key-signed provenance bundle without a timestamp (`bundle()` with no timestamp authority).
    private func signedBundle(_ key: AttestationSigningKey, artifact: Data) async throws -> Data {
        let statement = try JSONSerialization.data(withJSONObject: [
            "_type": "https://in-toto.io/Statement/v1",
            "subject": [["name": "MyApp.ipa", "digest": ["sha256": hex(artifact)]]],
            "predicateType": "https://slsa.dev/provenance/v1",
            "predicate": ["buildDefinition": ["buildType": ProvenanceExpectations.appitoolIOSBuildType]],
        ])
        let signed = try await SigstoreSign.bundle(
            DSSEData(data: statement, payloadType: BuildProvenance.payloadType), keypair: key)
        return try SigstoreBundle.Bundle(signed).marshalJSON()
    }

    private func verify(_ bundle: Data, artifact: Data, keySPKI: Data) async throws {
        let verifier = ReleaseAttestationVerifier(publicKeySPKI: keySPKI, ghPath: nil, loadTrustedRoot: Self.loader)
        _ = try await verifier.verify(
            artifact: URL(fileURLWithPath: "/nonexistent/MyApp.ipa"), sha256: hex(artifact),
            workDirectory: FileManager.default.temporaryDirectory, bundles: [bundle])
    }

    @Test("A key-signed bundle without a signed timestamp, or signed by another key, is rejected")
    func rejects() async throws {
        let artifact = Data("ipa bytes".utf8)
        let key = try AttestationSigningKey(privateKey: P256.Signing.PrivateKey())
        let bundle = try await signedBundle(key, artifact: artifact)
        let ownSPKI = key.privateKey.publicKey.derRepresentation
        let otherSPKI = P256.Signing.PrivateKey().publicKey.derRepresentation

        // Untimestamped: --key requires a signed timestamp.
        await #expect(throws: ReleaseAttestationVerifier.VerificationError.self) {
            try await verify(bundle, artifact: artifact, keySPKI: ownSPKI)
        }
        await #expect(throws: ReleaseAttestationVerifier.VerificationError.self) {
            try await verify(bundle, artifact: artifact, keySPKI: otherSPKI)
        }
        await #expect(throws: ReleaseAttestationVerifier.VerificationError.self) {
            try await verify(bundle, artifact: Data("other bytes".utf8), keySPKI: ownSPKI)
        }
    }

    @Test("attestation verify --key needs --bundle, excludes --signer-workflow, and rejects unreadable keys")
    func options() async throws {
        let pem = P256.Signing.PrivateKey().publicKey.pemRepresentation
        #expect(throws: (any Error).self) { try CmdStub.parse(["attestation", "verify", "-f", "a.ipa", "--key=\(pem)"], as: AttestationVerifyCommand.self) }
        #expect(throws: (any Error).self) {
            try CmdStub.parse(["attestation", "verify", "-f", "a.ipa", "--key=\(pem)", "--bundle", "b.json",
                               "--signer-workflow", "o/r/.github/workflows/release.yml"], as: AttestationVerifyCommand.self)
        }
        let cmd: AttestationVerifyCommand = try CmdStub.parse(["attestation", "verify", "-f", "a.ipa", "--key=\(pem)", "--bundle", "b.json", "-b", "com.acme.myapp"])
        #expect(cmd.key == pem)

        let dir = try TestFiles.makeTempDir("appitool-verify-key")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.ipa")
        try Data("ipa".utf8).write(to: file)
        let bad: AttestationVerifyCommand = try CmdStub.parse(["attestation", "verify", "-f", file.path, "--key", "not a key", "--bundle", file.path])
        await #expect(throws: CommandError.self) { try await bad.execute() }
    }
}

@Suite("attestation keys create", .serialized)
struct AttestationCreateKeyCommandTests {
    private func permissions(_ url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    @Test("Writes a P-256 key pair that --attest-key and verify --key read, with a private 0600 key")
    func createsKeyPair() async throws {
        let dir = try TestFiles.makeTempDir("appitool-keys-create").appendingPathComponent("nested")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let cmd: AttestationCreateKeyCommand = try CmdStub.parse(["attestation", "keys", "create", "-o", dir.path, "-n", "release"])
        try await cmd.execute()

        let privateKey = dir.appendingPathComponent("release.pem")
        let publicKey = dir.appendingPathComponent("release.pub.pem")
        #expect(try permissions(privateKey) == 0o600)
        #expect(try String(contentsOf: privateKey, encoding: .utf8).hasPrefix("-----BEGIN PRIVATE KEY-----"))
        let loaded = try AttestationSigningKey(material: privateKey.path)
        #expect(try AttestationSigningKey.publicKeySPKI(material: publicKey.path) == loaded.privateKey.publicKey.derRepresentation)
    }

    @Test("Refuses to overwrite key files without --force, and replaces them with it")
    func overwrite() async throws {
        let dir = try TestFiles.makeTempDir("appitool-keys-force")
        defer { try? FileManager.default.removeItem(at: dir) }
        let args = ["attestation", "keys", "create", "-o", dir.path]
        try await (try CmdStub.parse(args, as: AttestationCreateKeyCommand.self)).execute()
        let privateKey = dir.appendingPathComponent("attest-key.pem")
        let first = try Data(contentsOf: privateKey)

        await #expect(throws: CommandError.self) {
            try await (try CmdStub.parse(args, as: AttestationCreateKeyCommand.self)).execute()
        }
        #expect(try Data(contentsOf: privateKey) == first)

        try await (try CmdStub.parse(args + ["--force"], as: AttestationCreateKeyCommand.self)).execute()
        #expect(try Data(contentsOf: privateKey) != first)
        #expect(try permissions(privateKey) == 0o600)
    }

    @Test("Rejects file names with path separators")
    func rejectsBadNames() {
        for name in ["a/b", "", ".", ".."] {
            #expect(throws: (any Error).self, "\(name)") {
                try CmdStub.parse(["attestation", "keys", "create", "-n", name], as: AttestationCreateKeyCommand.self)
            }
        }
    }
}

@Suite("attestation sign", .serialized)
struct AttestationSignTests {
    @Test("Signs a file attestation, not SLSA provenance, for the file's sha256 and name, and writes the bundle")
    func signsFile() async throws {
        let dir = try TestFiles.makeTempDir("appitool-attestation-sign")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sdk.zip")
        try Data("zip bytes".utf8).write(to: file)
        let bundleURL = dir.appendingPathComponent("sdk.zip.sigstore.json")
        let key = try AttestationSigningKey.generate()
        let recorded = SignedStatements()

        let sha256 = try await AttestFileTask().run(.init(
            file: file, name: "sdk-1.2.0.zip", bundleURL: bundleURL, key: key, toolVersion: "9.9.9",
            signer: { statement, signingKey in
                recorded.append(statement, signingKey.hintString)
                return Data("{}".utf8)
            }))

        #expect(sha256 == hex(Data("zip bytes".utf8)))
        #expect(try Data(contentsOf: bundleURL) == Data("{}".utf8))
        let (statement, hint) = try #require(recorded.all.first)
        #expect(recorded.all.count == 1)
        #expect(hint == key.hintString)
        let object = try #require(try JSONSerialization.jsonObject(with: statement) as? [String: Any])
        #expect(object["_type"] as? String == "https://in-toto.io/Statement/v1")
        #expect(object["predicateType"] as? String == "https://appitool.appibara.com/attestations/file/v1")
        let subjects = try #require(object["subject"] as? [[String: Any]])
        #expect(subjects.count == 1)
        #expect(subjects[0]["name"] as? String == "sdk-1.2.0.zip")
        #expect(subjects[0]["digest"] as? [String: String] == ["sha256": sha256])
        let predicate = try #require(object["predicate"] as? [String: Any])
        #expect(predicate["tool"] as? [String: String] == ["name": "appitool", "version": "9.9.9"])
    }

    @Test("A failed signature leaves no bundle")
    func failedSignature() async throws {
        struct Offline: Error {}
        let dir = try TestFiles.makeTempDir("appitool-attestation-sign-fail")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sdk.zip")
        try Data("zip bytes".utf8).write(to: file)
        let bundleURL = dir.appendingPathComponent("sdk.zip.sigstore.json")
        let key = try AttestationSigningKey.generate()
        await #expect(throws: Offline.self) {
            try await AttestFileTask().run(.init(
                file: file, name: "sdk.zip", bundleURL: bundleURL, key: key, toolVersion: "9.9.9",
                signer: { _, _ in throw Offline() }))
        }
        #expect(!FileManager.default.fileExists(atPath: bundleURL.path))
    }

    @Test("The bundle goes next to the file unless --output is given; empty names and paths are rejected")
    func options() throws {
        let plain: AttestationSignCommand = try CmdStub.parse(["attestation", "sign", "-f", "/tmp/sdk.zip"])
        #expect(plain.files.bundle.path == "/tmp/sdk.zip.sigstore.json")
        let custom: AttestationSignCommand = try CmdStub.parse(["attestation", "sign", "-f", "/tmp/sdk.zip", "-o", "/tmp/out.json", "-n", "sdk-1.2.0.zip"])
        #expect(custom.files.bundle.path == "/tmp/out.json")
        #expect(custom.name == "sdk-1.2.0.zip")
        for option in ["--name", "--output"] {
            #expect(throws: (any Error).self, "\(option)") {
                try CmdStub.parse(["attestation", "sign", "-f", "a.zip", option, " "], as: AttestationSignCommand.self)
            }
        }
        #expect(throws: (any Error).self) {
            try CmdStub.parse(["attestation", "verify", "-f", "a.zip", "--name", " "], as: AttestationVerifyCommand.self)
        }
    }

    @Test("Missing files, folders, an output over the file, and bad keys fail before signing")
    func rejects() async throws {
        let dir = try TestFiles.makeTempDir("appitool-attestation-sign-rejects")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sdk.zip")
        try Data("zip bytes".utf8).write(to: file)
        let keyFile = dir.appendingPathComponent("key.pem")
        try AttestationSigningKey.generate().privateKeyPEM.write(to: keyFile, atomically: true, encoding: .utf8)

        for arguments in [
            ["-f", dir.appendingPathComponent("missing.zip").path, "--attest-key", keyFile.path],
            ["-f", dir.path, "--attest-key", keyFile.path],
            ["-f", file.path, "-o", file.path, "--attest-key", keyFile.path],
            ["-f", file.path, "--attest-key", "not a key"],
        ] {
            let command: AttestationSignCommand = try CmdStub.parse(["attestation", "sign"] + arguments)
            await #expect(throws: CommandError.self, "\(arguments)") { try await command.execute() }
        }
        #expect(try Data(contentsOf: file) == Data("zip bytes".utf8))
        #expect(!FileManager.default.fileExists(atPath: file.path + ".sigstore.json"))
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
