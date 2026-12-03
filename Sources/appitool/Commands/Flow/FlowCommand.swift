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

    static let versionCheckHelp: ArgumentHelp = "With -d appstore, stop before building when the version was already released on the store (--version-check / --no-version-check)."

    /// Trims an explicit `--app-version` / `--build-number` value; empty means not given.
    static func trimmedVersionOption(_ value: String?) -> String? {
        CLIValues.trimmedNonEmpty(value)
    }

    /// Validates iOS `--app-version` (CFBundleShortVersionString) and `--build-number` (CFBundleVersion):
    /// one to three period-separated integers, as App Store Connect requires.
    static func validateIOSVersionOptions(appVersion: String?, buildNumber: String?) throws {
        let pattern = #/^\d+(\.\d+){0,2}$/#
        if let appVersion = trimmedVersionOption(appVersion), appVersion.wholeMatch(of: pattern) == nil {
            throw ValidationError("--app-version must be one to three period-separated integers (e.g. 1.2.0), got '\(appVersion)'.")
        }
        if let buildNumber = trimmedVersionOption(buildNumber), buildNumber.wholeMatch(of: pattern) == nil {
            throw ValidationError("--build-number must be one to three period-separated integers (e.g. 42 or 1.0.42), got '\(buildNumber)'.")
        }
    }

    /// Google Play's largest allowed versionCode.
    static let maxAndroidVersionCode = 2_100_000_000

    /// Validates Android `--build-number` (versionCode): a positive integer up to Google Play's limit.
    static func validateAndroidVersionOptions(buildNumber: String?) throws {
        guard let buildNumber = trimmedVersionOption(buildNumber) else { return }
        guard let value = Int(buildNumber), value > 0, value <= maxAndroidVersionCode else {
            throw ValidationError("--build-number (versionCode) must be an integer from 1 to \(maxAndroidVersionCode), got '\(buildNumber)'.")
        }
    }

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
