import Crypto
import Foundation
import Testing
import X509
@testable import Compliance

/// Phase 4b: the CMS signature over the CodeDirectory, the chain to the anchors, the designated
/// requirement and the injected revocation lookup.
@Suite struct SignatureTrustTests {
    static func signedSpec(_ pki: TestPKI, requirement: Requirement? = TestPKI.xcodeRequirement(identifier: "com.example.app")) -> SyntheticBundle.Spec {
        var spec = ArtifactTests.cleanSpec()
        spec.requirement = requirement
        spec.cms = { pki.sign($0) }
        return spec
    }

    @Test func cmsSignedBundleSatisfiesItsRequirement() throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        let app = try SyntheticBundle.write(Self.signedSpec(pki), at: project.url.appendingPathComponent("App.app"))
        let result = CodeSignatureVerifier.verify(bundle: app, anchors: pki.anchors)
        #expect(result.status == .verified, "\(result.problems) \(result.note ?? "")")
        let trust = try #require(result.trust)
        #expect(trust.chain.count == 3)
        #expect(trust.chain.last == pki.root)
        #expect(trust.anchoredToApple)
        #expect(trust.signingTime != nil)
    }

    @Test func untrustedRootFailsAnchorAppleGeneric() throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        let app = try SyntheticBundle.write(Self.signedSpec(pki), at: project.url.appendingPathComponent("App.app"))
        // Against Apple's real roots, the test root is not Apple's.
        let result = CodeSignatureVerifier.verify(bundle: app)
        #expect(result.status == .invalid)
        #expect(result.problems == ["does not satisfy its designated Requirement"])
    }

    @Test func wrongTeamFailsTheRequirement() throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        let spec = Self.signedSpec(pki, requirement: TestPKI.xcodeRequirement(identifier: "com.example.app", team: "OTHER99"))
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("App.app"))
        #expect(CodeSignatureVerifier.verify(bundle: app, anchors: pki.anchors).problems == ["does not satisfy its designated Requirement"])
    }

    @Test func signatureFromAnotherKeyIsInvalid() throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        var spec = Self.signedSpec(pki)
        let stranger = P256.Signing.PrivateKey()
        spec.cms = { pki.sign($0, key: stranger) }
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("App.app"))
        let result = CodeSignatureVerifier.verify(bundle: app, anchors: pki.anchors)
        #expect(result.status == .invalid)
        #expect(result.problems == ["invalid signature (code or signature have been modified)"])
    }

    @Test func missingRequirementStillNeedsAnAppleChain() throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        let app = try SyntheticBundle.write(Self.signedSpec(pki, requirement: nil), at: project.url.appendingPathComponent("App.app"))
        #expect(CodeSignatureVerifier.verify(bundle: app, anchors: pki.anchors).status == .verified)
        #expect(CodeSignatureVerifier.verify(bundle: app).status == .invalid)
    }

    @Test func expiredLeafDoesNotChain() throws {
        let project = try TemporaryProject()
        let pki = try TestPKI(leafNotAfter: Date() - 3600)
        let app = try SyntheticBundle.write(Self.signedSpec(pki), at: project.url.appendingPathComponent("App.app"))
        let result = CodeSignatureVerifier.verify(bundle: app, anchors: pki.anchors)
        #expect(result.status == .invalid)
        #expect(result.trust?.chain.isEmpty == true)
    }

    @Test func unsupportedClauseIsNotPassed() throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        let requirement = Requirement.and(.anchorAppleGeneric, .or(.unsupported("notarized"), .constant(false)))
        let app = try SyntheticBundle.write(Self.signedSpec(pki, requirement: requirement), at: project.url.appendingPathComponent("App.app"))
        let result = CodeSignatureVerifier.verify(bundle: app, anchors: pki.anchors)
        #expect(result.status == .unavailable)
        #expect(result.note == "designated requirement could not be fully evaluated")

        let entitlements = ArtifactReview.run(path: app, anchors: pki.anchors).first { $0.check == .artifactEntitlements }
        #expect(entitlements?.status == .skip)
    }

    @Test func requirementBlobsRoundTrip() throws {
        let requirement = Requirement.and(
            TestPKI.xcodeRequirement(identifier: "com.example.app"),
            .or(
                .not(.entitlementField(key: "get-task-allow", match: .exists)),
                .infoKeyField(key: "CFBundleShortVersionString", match: .beginsWith("1."))
            )
        )
        let set = RequirementEncoder.designatedSet(requirement)
        #expect(try Requirement.designated(inSet: set) == requirement)
        #expect(RequirementEncoder.oidBytes(TestPKI.appleDeveloperOID) == Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x63, 0x64, 0x06, 0x01, 0x02]))
        #expect(throws: Requirement.ParseError.self) { try Requirement.parse(Data([0xFA, 0xDE, 0x0C, 0x00, 0, 0, 0, 16, 0, 0, 0, 1, 0, 0, 0, 99])) }
    }

    @Test func realAppleDevelopmentCertificateChainsToAppleRootCA() throws {
        let leafDER = Array(AppleCertificateFixtures.developmentLeaf)
        let wwdrDER = Array(AppleCertificateFixtures.wwdrG3)
        let leaf = try Certificate(derEncoded: leafDER)
        let wwdr = try Certificate(derEncoded: wwdrDER)
        // The leaf was valid from April 2021 to April 2022.
        let when = Date(timeIntervalSince1970: 1_623_000_000)
        let chain = CMSVerifier.chain(leaf: (leaf, leafDER), pool: [(wwdr, wwdrDER)], anchors: AppleRoots.all, at: when)
        #expect(chain.count == 3)
        #expect(chain.last?.0 == AppleRoots.appleRoot.first)
        #expect(CMSVerifier.chain(leaf: (leaf, leafDER), pool: [(wwdr, wwdrDER)], anchors: AppleRoots.all, at: Date()).isEmpty)

        let trust = SignatureTrust(
            chain: chain.map(\.0), chainDER: chain.map(\.1),
            anchoredToAppleRoot: true, anchoredToApple: true, signingTime: when
        )
        let context = Requirement.Context(identifier: "com.example.app", cdhashes: [], platform: 0, info: [:], entitlements: [:], trust: trust)
        #expect(TestPKI.xcodeRequirement(identifier: "com.example.app", team: "MK22MZP987").evaluate(context) == true)
        #expect(Requirement.certificateField(slot: 0, field: "subject.CN", match: .beginsWith("Apple Development:")).evaluate(context) == true)
        let rootHash = Data(Insecure.SHA1.hash(data: Array(AppleRoots.rootCADER)))
        #expect(Requirement.anchorHash(slot: -1, hash: rootHash).evaluate(context) == true)
        #expect(Requirement.certificateField(slot: 0, field: "subject.XYZ", match: .exists).evaluate(context) == nil)
    }

    @Test func appleRootsAreBundled() {
        #expect(AppleRoots.all.count == 3)
        #expect(AppleRoots.appleRoot.count == 1)
    }

    // MARK: Revocation

    @Test func revokedCertificateInvalidatesTheSignature() async throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        let app = try SyntheticBundle.write(Self.signedSpec(pki), at: project.url.appendingPathComponent("App.app"))
        let outcome = await ArtifactReview.review(path: app, anchors: pki.anchors) { _ in .revoked("test") }
        let entitlements = outcome.records.first { $0.check == .artifactEntitlements }
        #expect(entitlements?.status == .skip)
        #expect(outcome.notices.isEmpty)
    }

    @Test func undecidedRevocationBecomesANotice() async throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        let app = try SyntheticBundle.write(Self.signedSpec(pki), at: project.url.appendingPathComponent("App.app"))
        let calls = Counter()
        let outcome = await ArtifactReview.review(path: app, anchors: pki.anchors) { chain in
            calls.increment()
            #expect(chain.count == 3)
            return .unknown("responder offline")
        }
        #expect(outcome.records.first { $0.check == .artifactEntitlements }?.status == .pass)
        #expect(outcome.notices == ["Revocation of the signing certificate of the app was not confirmed: responder offline"])
        #expect(calls.value == 1)

        let result = await Precheck.run(.init(
            sourceRoot: nil,
            artifact: ArtifactInput(path: app),
            toolVersion: "t",
            trustAnchors: pki.anchors,
            revocation: { _ in .unknown("responder offline") }
        ))
        #expect(result.notices.contains("Revocation of the signing certificate of the app was not confirmed: responder offline"))
    }

    @Test func adHocSignaturesAreNotLookedUp() async throws {
        let project = try TemporaryProject()
        let app = try SyntheticBundle.write(ArtifactTests.cleanSpec(), at: project.url.appendingPathComponent("App.app"))
        let calls = Counter()
        let outcome = await ArtifactReview.review(path: app) { _ in
            calls.increment()
            return .revoked("should not be asked")
        }
        #expect(calls.value == 0)
        #expect(outcome.records.first { $0.check == .artifactEntitlements }?.status == .pass)
    }

    @Test func provisioningProfileCMSSignatureIsVerified() throws {
        let project = try TemporaryProject()
        let pki = try TestPKI()
        let plist = SyntheticBundle.plistData([
            "ExpirationDate": Date(timeIntervalSince1970: 2_000_000_000),
            "Entitlements": ArtifactTests.cleanEntitlements,
        ] as [String: Any])

        // Valid encapsulated CMS chaining to pki.anchors.
        let validURL = try project.write("valid.mobileprovision", "")
        try pki.signEncapsulated(plist).write(to: validURL)
        if case .verified(let decoded) = ArtifactBundle.verifyProfile(validURL, anchors: pki.anchors) {
            #expect(decoded["Entitlements"] != nil)
        } else {
            Issue.record("expected verified profile")
        }
        // Against Apple roots, the test root is untrusted.
        if case .untrusted(_, let reason) = ArtifactBundle.verifyProfile(validURL) {
            #expect(reason.contains("trusted Apple root"))
        } else {
            Issue.record("expected untrusted profile against Apple roots")
        }

        // Tampered / unsigned wrapper is flagged by ArtifactReview.
        var spec = ArtifactTests.cleanSpec()
        spec.profile = [
            "ExpirationDate": Date(timeIntervalSince1970: 2_000_000_000),
            "Entitlements": ArtifactTests.cleanEntitlements,
        ] as [String: Any]
        let unsignedProfileApp = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("UnsignedProfile.app"))
        let entitlements = ArtifactReview.run(path: unsignedProfileApp, anchors: pki.anchors)
            .first { $0.check == .artifactEntitlements }
        #expect(entitlements?.status == .needsReview)
        #expect(entitlements?.evidence.contains { $0.contains("Provisioning profile CMS signature is invalid or unreadable") } == true)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
