import Crypto
import Foundation

/// The SLSA provenance v1 in-toto statement `appitool flow --attest` signs, as specified by the
/// appitool build types (https://appitool.appibara.com/buildtypes/ios/v1 and …/android/v1).
struct BuildProvenance: Sendable, Equatable {
    static let statementType = "https://in-toto.io/Statement/v1"
    static let payloadType = "application/vnd.in-toto+json"

    /// A file the statement is about.
    struct Subject: Sendable, Equatable {
        let name: String
        let sha256: String
    }

    /// The source that was built.
    struct Source: Sendable, Equatable {
        /// Repository URL, e.g. `https://github.com/acme/myapp`.
        let repository: String
        /// Git ref, e.g. `refs/tags/v1.2.0`.
        let ref: String?
        /// Full commit SHA.
        let commit: String
    }

    /// The appitool that ran the build.
    struct Tool: Sendable, Equatable {
        let version: String
        /// SHA-256 of the appitool executable, when it could be read.
        let executableSHA256: String?
    }

    /// A library that was compiled before this build (`--prebuilds`).
    struct PrebuiltFile: Sendable, Equatable {
        let name: String
        let sha256: String
        /// Where it was downloaded from, for a file of rnrepo's server.
        var uri: String?
    }

    /// Who ran the build (`runDetails`).
    struct Run: Sendable, Equatable {
        /// `runDetails.builder.id`, e.g. the GitHub Actions workflow URI.
        let builderId: String
        let invocationId: String?
        let startedOn: Date
        let finishedOn: Date
    }

    let buildType: String
    let subjects: [Subject]
    /// String-valued external parameters except `source`, which `source` provides.
    let externalParameters: [String: String]
    let internalParameters: [String: String]
    let source: Source
    let tool: Tool
    var prebuiltFiles: [PrebuiltFile] = []
    let run: Run

    /// The statement as JSON (keys sorted), ready to be signed as a DSSE payload.
    func statementJSON() throws -> Data {
        var external: [String: Any] = externalParameters
        var sourceObject: [String: Any] = ["repository": source.repository]
        if let ref = source.ref { sourceObject["ref"] = ref }
        external["source"] = sourceObject

        let sourceURI = "git+\(source.repository)" + (source.ref.map { "@\($0)" } ?? "")
        var appitool: [String: Any] = [
            "name": "appitool",
            "uri": "https://github.com/appibara-ltd/appitool/releases/tag/v\(tool.version)",
        ]
        if let digest = tool.executableSHA256 { appitool["digest"] = ["sha256": digest] }

        var metadata: [String: Any] = [
            "startedOn": Self.timestamp(run.startedOn),
            "finishedOn": Self.timestamp(run.finishedOn),
        ]
        if let invocationId = run.invocationId { metadata["invocationId"] = invocationId }

        let statement: [String: Any] = [
            "_type": Self.statementType,
            "subject": subjects.map { ["name": $0.name, "digest": ["sha256": $0.sha256]] },
            "predicateType": ReleaseAttestationVerifier.slsaProvenanceV1,
            "predicate": [
                "buildDefinition": [
                    "buildType": buildType,
                    "externalParameters": external,
                    "internalParameters": internalParameters,
                    "resolvedDependencies": [
                        ["uri": sourceURI, "digest": ["gitCommit": source.commit]],
                        appitool,
                    ] + prebuiltFiles.map { file in
                        var entry: [String: Any] = ["name": file.name, "digest": ["sha256": file.sha256]]
                        entry["uri"] = file.uri
                        return entry
                    },
                ],
                "runDetails": [
                    "builder": ["id": run.builderId],
                    "metadata": metadata,
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: statement, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// RFC 3339 UTC timestamp without fractional seconds, as in the spec's examples.
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    /// SHA-256 of the file at `url` as lowercase hex, read in chunks so large IPAs and AABs are not
    /// loaded into memory at once.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
