import Foundation

/// The in-toto statement `appitool attestation sign` signs: the holder of the key vouches for a file
/// under a name (https://appitool.appibara.com/attestations/file/v1). It says nothing about how the
/// file was built, so it is not SLSA provenance.
struct FileAttestation: Sendable, Equatable {
    static let predicateType = "https://appitool.appibara.com/attestations/file/v1"

    /// The file's name and sha256.
    let subject: BuildProvenance.Subject
    /// The appitool version that signs.
    let toolVersion: String

    /// The statement as JSON (keys sorted), ready to be signed as a DSSE payload.
    func statementJSON() throws -> Data {
        let statement: [String: Any] = [
            "_type": BuildProvenance.statementType,
            "subject": [["name": subject.name, "digest": ["sha256": subject.sha256]]],
            "predicateType": Self.predicateType,
            "predicate": ["tool": ["name": "appitool", "version": toolVersion]],
        ]
        return try JSONSerialization.data(withJSONObject: statement, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
