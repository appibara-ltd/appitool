import ArgumentParser
import Crypto
import Foundation
import Rainbow

/// Verifies a file's GitHub artifact attestation with sigstore-swift, using the checks `self-update`
/// runs before installing (`ReleaseAttestationVerifier`) but without its `gh` cross-check. `--repo`,
/// `--signer-workflow`, and `--predicate-type` default to appitool's release attestations.
/// `--build-type`, `--bundle-id`, `--package-name`, and `--distribution` also check what the SLSA
/// provenance says (`ProvenanceExpectations`), e.g. that an IPA was built by appitool.
struct AttestationVerifyCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "verify",
        abstract: "Verify a file's GitHub artifact attestation (repository, workflow, and predicate type default to appitool's releases)."
    )

    @Option(name: [.short, .long], help: "Path to the file to verify (e.g. appitool-darwin-arm64.tar.gz).")
    var file: String

    @Option(name: .long, help: "Sigstore bundle file (JSON or JSON Lines) to verify instead of fetching the file's attestations from GitHub.")
    var bundle: String?

    @Option(name: .long, help: "Repository (owner/name) the file must have been built from; attestations are fetched from it.")
    var repo: String = ReleaseAttestationVerifier.defaultRepo

    @Option(name: .long, help: "Workflow that must have signed the attestation (owner/repo/.github/workflows/<file>.yml). Defaults to <repo>/.github/workflows/release.yml.")
    var signerWorkflow: String?

    @Option(name: .long, help: "In-toto predicate type the attestation must have.")
    var predicateType: String = ReleaseAttestationVerifier.slsaProvenanceV1

    @Option(name: .long, help: "Build type the SLSA provenance must have (e.g. \(ProvenanceExpectations.appitoolIOSBuildType)). Implied by --bundle-id and --package-name.")
    var buildType: String?

    @Option(name: [.short, .long], help: "Bundle ID the provenance must name (appitool iOS build type).")
    var bundleId: String?

    @Option(name: .long, help: "Package name the provenance must name (appitool Android build type).")
    var packageName: String?

    @Option(name: [.short, .long], help: "Distribution the provenance must name: adhoc, development, or appstore (appitool build types).")
    var distribution: BuildCommand.Distribution?

    @Option(name: .long, help: "ECDSA P-256 public key (file path, PEM given as --key=<pem>, or Base64) the attestation must be signed with, as made by `flow --attest --attest-key` or `attestation sign`. Needs --bundle; --repo and --signer-workflow are not checked.")
    var key: String?

    @Option(name: [.short, .long], help: "Name the attestation must give the file, so another file signed by the same signer is rejected. Not checked by default.")
    var name: String?

    func validate() throws {
        if let name, CLIValues.trimmedNonEmpty(name) == nil {
            throw ValidationError("--name must not be empty.")
        }
        guard ReleaseAttestationVerifier.isValidRepo(repo) else {
            throw ValidationError("--repo must be an owner/name repository, got '\(repo)'.")
        }
        if let signerWorkflow, ReleaseAttestationVerifier.normalizeSignerWorkflow(signerWorkflow) == nil {
            throw ValidationError("--signer-workflow must be owner/repo/.github/workflows/<file>.yml, got '\(signerWorkflow)'.")
        }
        guard !predicateType.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ValidationError("--predicate-type must not be empty.")
        }
        if key != nil {
            guard bundle != nil else {
                throw ValidationError("--key needs --bundle: key-signed attestations are not stored on GitHub.")
            }
            guard signerWorkflow == nil else {
                throw ValidationError("--key and --signer-workflow cannot be combined: a key-signed attestation has no workflow certificate.")
            }
        }
        if try provenanceExpectations() != nil, predicateType != ReleaseAttestationVerifier.slsaProvenanceV1 {
            throw ValidationError("--build-type, --bundle-id, --package-name, and --distribution check SLSA provenance; --predicate-type must be \(ReleaseAttestationVerifier.slsaProvenanceV1).")
        }
    }

    /// The provenance checks the options ask for, or `nil` when none is set.
    func provenanceExpectations() throws -> ProvenanceExpectations? {
        do {
            return try ProvenanceExpectations.resolve(
                buildType: buildType, bundleId: bundleId, packageName: packageName, distribution: distribution?.rawValue
            )
        } catch {
            throw ValidationError(error.localizedDescription)
        }
    }

    func execute() async throws {
        let artifact = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: artifact.path) else {
            throw CommandError("File not found: '\(artifact.path)'.")
        }
        let sha256 = SHA256.hash(data: try Data(contentsOf: artifact)).map { String(format: "%02x", $0) }.joined()

        var bundles: [Data]?
        if let bundle {
            let bundleURL = URL(fileURLWithPath: (bundle as NSString).expandingTildeInPath)
            do {
                bundles = try ReleaseAttestationVerifier.bundles(fromFile: bundleURL)
            } catch let error as ReleaseAttestationVerifier.VerificationError {
                throw CommandError(error.localizedDescription)
            } catch {
                throw CommandError("Could not read bundle file '\(bundleURL.path)': \(error.localizedDescription)")
            }
        }

        var publicKeySPKI: Data?
        if let key {
            do {
                publicKeySPKI = try AttestationSigningKey.publicKeySPKI(material: key)
            } catch {
                throw CommandError(error.localizedDescription)
            }
        }

        let verifier = ReleaseAttestationVerifier(
            repo: repo,
            signerWorkflow: signerWorkflow.flatMap(ReleaseAttestationVerifier.normalizeSignerWorkflow),
            predicateType: predicateType,
            provenance: try provenanceExpectations(),
            publicKeySPKI: publicKeySPKI,
            subjectName: CLIValues.trimmedNonEmpty(name),
            ghPath: nil,
            token: githubToken
        )
        Log("🔄 Verifying \(artifact.lastPathComponent) (sha256:\(sha256))")
        let source = bundle.map { " (bundle: \($0))" } ?? ""
        let origin = publicKeySPKI == nil ? "from \(verifier.repo)" : "signed with the --key public key"
        Log("   Checking the \(verifier.predicateType) attestation \(origin)\(source)...")
        if let subjectName = verifier.subjectName {
            Log("   Expecting the name '\(subjectName)'")
        }
        if let provenance = verifier.provenance {
            let parameters = provenance.externalParameters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            Log("   Expecting build type \(provenance.buildType)\(parameters.isEmpty ? "" : " with \(parameters.joined(separator: ", "))")")
        }

        do {
            // Without gh, `attestation verify` never writes to the work directory.
            _ = try await verifier.verify(artifact: artifact, sha256: sha256, workDirectory: FileManager.default.temporaryDirectory, bundles: bundles)
        } catch {
            throw CommandError(error.localizedDescription)
        }
        let built = verifier.provenance.map { ", built as \($0.buildType)" } ?? ""
        let signer = publicKeySPKI == nil ? verifier.signerWorkflow : "the --key public key"
        Log("🟢 Attestation verified (signed by \(signer)\(built)).".green)
    }

    private var githubToken: String? {
        EnvLoader.value(for: "GITHUB_TOKEN") ?? EnvLoader.value(for: "GH_TOKEN")
    }
}
