import ArgumentParser
import Foundation

struct FlowCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "flow",
        abstract: "Executes the automated 7-stage release flow pipeline.",
        subcommands: [
            FlowIOSCommand.self,
            FlowAndroidCommand.self,
        ]
    )

    static let attestHelp: ArgumentHelp = "Sign SLSA build provenance for the built artifact with Sigstore and write <artifact>.sigstore.json (GitHub Actions only). Keyless by default: needs `permissions: id-token: write`, and the repository and workflow names become public in the Rekor log. With --attest-key, signs privately with that key instead."

    static let attestKeyHelp: ArgumentHelp = "ECDSA P-256 private key for --attest (file path, PEM given as --attest-key=<pem>, or Base64; defaults to APPITOOL_ATTEST_KEY). Signs with the key and a timestamp instead of the GitHub Actions identity, so nothing is logged publicly."

    /// Resolves `--attest`: the GitHub Actions run whose provenance is signed and, with a key
    /// (`--attest-key` or `APPITOOL_ATTEST_KEY`), the private key that signs it. Fails before the
    /// flow starts when the job cannot sign.
    static func resolveAttestation(
        _ attest: Bool,
        key keyMaterial: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> (environment: GitHubActionsAttestationEnvironment, key: AttestationSigningKey?)? {
        guard attest else {
            return nil
        }
        var key: AttestationSigningKey?
        if let keyMaterial = CLIValues.trimmedNonEmpty(keyMaterial) {
            do {
                key = try AttestationSigningKey(material: keyMaterial)
            } catch {
                throw CommandError(error.localizedDescription, hint: "Pass an ECDSA P-256 private key in PEM, e.g. one made by `appitool attestation keys create`.")
            }
        }
        do {
            return (try GitHubActionsAttestationEnvironment.resolve(environment: environment, requireIDToken: key == nil), key)
        } catch {
            throw CommandError(
                error.localizedDescription,
                hint: key == nil
                    ? "Run the flow in GitHub Actions and grant the job `permissions: id-token: write`, pass --attest-key, or drop --attest."
                    : "Run the flow in GitHub Actions, or drop --attest."
            )
        }
    }
}
