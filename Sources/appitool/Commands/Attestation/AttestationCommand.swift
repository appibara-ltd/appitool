import ArgumentParser
import Foundation

/// Attestation utilities: signing any file, verifying (also `flow --attest` provenance), and keys.
struct AttestationCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "attestation",
        abstract: "Sign files, verify attestations, and manage signing keys (also for flow --attest, --attest-key).",
        subcommands: [
            AttestationSignCommand.self,
            AttestationVerifyCommand.self,
            AttestationKeysCommand.self,
        ]
    )
}

struct AttestationKeysCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "keys",
        abstract: "Create signing keys for build provenance attestations.",
        subcommands: [
            AttestationCreateKeyCommand.self,
        ]
    )
}
