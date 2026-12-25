import ArgumentParser
import Foundation
import Rainbow

/// Signs any file with an ECDSA P-256 private key, on any computer (no GitHub Actions needed), and
/// writes a Sigstore bundle that `attestation verify --key` checks.
struct AttestationSignCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "sign",
        abstract: "Sign any file with your private key and write a Sigstore bundle for attestation verify --key."
    )

    @Option(name: [.short, .long], help: "Path to the file to sign.")
    var file: String

    @Option(name: .long, help: "ECDSA P-256 private key (file path, PEM given as --attest-key=<pem>, or Base64; defaults to APPITOOL_ATTEST_KEY), as made by `attestation keys create`.")
    var attestKey: String?

    @Option(name: [.short, .long], help: "Name the attestation gives the file, which `attestation verify --name` checks. Defaults to the file name.")
    var name: String?

    @Option(name: [.short, .long], help: "Path of the Sigstore bundle to write (replaced if it exists). Defaults to <file>.sigstore.json.")
    var output: String?

    func validate() throws {
        if let name, CLIValues.trimmedNonEmpty(name) == nil {
            throw ValidationError("--name must not be empty.")
        }
        if let output, CLIValues.trimmedNonEmpty(output) == nil {
            throw ValidationError("--output must not be empty.")
        }
    }

    /// The file to sign and the bundle to write.
    var files: (artifact: URL, bundle: URL) {
        let artifact = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
        let bundle = output.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        return (artifact, bundle ?? artifact.appendingPathExtension("sigstore.json"))
    }

    func execute() async throws {
        let (artifact, bundleURL) = files
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: artifact.path, isDirectory: &isDirectory) else {
            throw CommandError("File not found: '\(artifact.path)'.")
        }
        guard !isDirectory.boolValue else {
            throw CommandError("'\(artifact.path)' is a folder; only files can be signed.")
        }
        guard bundleURL.standardizedFileURL.resolvingSymlinksInPath() != artifact.standardizedFileURL.resolvingSymlinksInPath() else {
            throw CommandError("--output is the file to sign; the bundle would replace it.")
        }
        guard let material = CLIValues.trimmedNonEmpty(attestKey ?? EnvLoader.value(for: "APPITOOL_ATTEST_KEY")) else {
            throw CommandError(
                "No private key to sign with.",
                hint: "Pass --attest-key or set APPITOOL_ATTEST_KEY. `appitool attestation keys create` makes a key pair.")
        }
        let key: AttestationSigningKey
        do {
            key = try AttestationSigningKey(material: material)
        } catch {
            throw CommandError(
                error.localizedDescription,
                hint: "Pass an ECDSA P-256 private key in PEM, e.g. one made by `appitool attestation keys create`.")
        }

        let subjectName = CLIValues.trimmedNonEmpty(name) ?? artifact.lastPathComponent
        Log("🔏 Signing \(artifact.lastPathComponent) as '\(subjectName)'...")
        let sha256: String
        do {
            sha256 = try await AttestFileTask().run(.init(
                file: artifact, name: subjectName, bundleURL: bundleURL, key: key,
                toolVersion: appitool.configuration.version))
        } catch {
            throw CommandError("Could not sign '\(artifact.path)': \(error.localizedDescription)")
        }

        Log("🟢 Wrote \(bundleURL.path)".green)
        Log("   sha256:   \(sha256)")
        Log("   Key hint: \(key.hintString)")
        Log("   Verify: appitool attestation verify -f '\(artifact.lastPathComponent)' --bundle '\(bundleURL.lastPathComponent)' --key <public key> --predicate-type \(FileAttestation.predicateType) --name '\(subjectName)'".dim)
    }
}
