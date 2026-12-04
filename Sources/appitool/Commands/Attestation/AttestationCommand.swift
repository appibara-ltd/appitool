import ArgumentParser
import Foundation

/// Build provenance attestation utilities (`flow --attest`, `attestation verify`).
struct AttestationCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "attestation",
        abstract: "Verify build provenance attestations and manage their signing keys (flow --attest, --attest-key).",
        subcommands: [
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
