import ArgumentParser
import Foundation

/// Build provenance attestation utilities (`flow --attest`, `verify`).
struct AttestationCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "attestation",
        abstract: "Manage keys for build provenance attestations (flow --attest --attest-key, verify --key).",
        subcommands: [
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
