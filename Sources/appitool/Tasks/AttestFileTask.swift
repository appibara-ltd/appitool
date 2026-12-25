import Foundation

/// Signs a `FileAttestation` for any file with an ECDSA P-256 private key and writes the Sigstore
/// bundle (`attestation sign`). The signature is timestamped and nothing is logged publicly.
struct AttestFileTask: Task, Sendable {
    struct Input: Sendable {
        let file: URL
        /// The name the attestation gives the file.
        let name: String
        /// Where the bundle is written.
        let bundleURL: URL
        let key: AttestationSigningKey
        let toolVersion: String
        let signer: AttestArtifactTask.KeySigner

        init(
            file: URL,
            name: String,
            bundleURL: URL,
            key: AttestationSigningKey,
            toolVersion: String,
            signer: @escaping AttestArtifactTask.KeySigner = AttestArtifactTask.publicGoodTimestampedKeySigner
        ) {
            self.file = file
            self.name = name
            self.bundleURL = bundleURL
            self.key = key
            self.toolVersion = toolVersion
            self.signer = signer
        }
    }

    init() {}

    /// Returns the sha256 that was signed.
    @discardableResult
    func run(_ input: Input) async throws -> String {
        let sha256 = try BuildProvenance.sha256(of: input.file)
        let attestation = FileAttestation(subject: .init(name: input.name, sha256: sha256), toolVersion: input.toolVersion)
        let bundle = try await input.signer(try attestation.statementJSON(), input.key)
        try bundle.write(to: input.bundleURL, options: .atomic)
        return sha256
    }
}
