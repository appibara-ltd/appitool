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

    static let attestHelp: ArgumentHelp = "Sign SLSA build provenance for the built artifact with Sigstore (public-good) and write <artifact>.sigstore.json. Needs GitHub Actions with `permissions: id-token: write`; the repository and workflow names become public in the Rekor log."

    /// Resolves `--attest` to the GitHub Actions run that signs the build provenance, failing
    /// before the flow starts when the job cannot sign.
    static func resolveAttestation(
        _ attest: Bool,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> GitHubActionsAttestationEnvironment? {
        guard attest else {
            return nil
        }
        do {
            return try GitHubActionsAttestationEnvironment.resolve(environment: environment)
        } catch {
            throw CommandError(
                error.localizedDescription,
                hint: "Run the flow in GitHub Actions and grant the job `permissions: id-token: write`, or drop --attest."
            )
        }
    }
}
