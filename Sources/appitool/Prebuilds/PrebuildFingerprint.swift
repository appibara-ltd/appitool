import Crypto
import Foundation

enum PrebuildPlatform: String, Codable, CaseIterable, Sendable {
    case ios
    case android
}

/// One thing a library is compiled from. The label names it in messages, the digest changes with it.
struct FingerprintInput: Codable, Equatable, Hashable, Sendable {
    let label: String
    let digest: String
    /// Shown when the input is a package and its version changed.
    var version: String? = nil

    static let configuration = "configuration"
    static let flavor = "flavor"
}

/// A native library that is either prebuilt or compiled with the app.
struct PrebuildUnit: Equatable, Sendable {
    /// Name of its package, e.g. `@scope/name`.
    let name: String
    let version: String
    /// Everything it is compiled from, including what all libraries of the platform share.
    let inputs: [FingerprintInput]
    /// Set when the library is always compiled with the app.
    let skipReason: String?

    /// Safe in file names, and the name of its Gradle project: without `@`, and `_` for `/`.
    var id: String { PrebuildFingerprint.id(ofPackage: name) }

    /// File name without extension: `<id>-<version>-<fingerprint>`.
    var fileName: String {
        "\(id)-\(version.replacingOccurrences(of: "/", with: "_"))-\(PrebuildFingerprint.hash(inputs))"
    }
}

enum PrebuildFingerprint {
    /// Raise it when the meaning of the inputs changes. Every library is compiled again then.
    static let schemaVersion = 1

    static func id(ofPackage name: String) -> String {
        name.replacingOccurrences(of: "@", with: "").replacingOccurrences(of: "/", with: "_")
    }

    /// First 16 hex digits of the SHA-256 of all inputs, whatever their order.
    static func hash(_ inputs: [FingerprintInput]) -> String {
        var hasher = DigestBuilder()
        hasher.add("schema \(schemaVersion)")
        for input in Set(inputs).sorted(by: { ($0.label, $0.digest) < ($1.label, $1.digest) }) {
            hasher.add(input.label)
            hasher.add(input.digest)
        }
        return String(hasher.finish().prefix(16))
    }
}

/// SHA-256 of a list of values. Each one is preceded by its length, so `["ab", "c"]` and `["a", "bc"]` differ.
struct DigestBuilder {
    private var hasher = SHA256()

    mutating func add(_ text: String) { add(Data(text.utf8)) }

    mutating func add(_ data: Data) {
        hasher.update(data: Data("\(data.count):".utf8))
        hasher.update(data: data)
    }

    func finish() -> String {
        hasher.finalize().map { byte in
            let hex = String(byte, radix: 16)
            return byte < 16 ? "0" + hex : hex
        }.joined()
    }

    static func digest(_ values: String...) -> String {
        var builder = DigestBuilder()
        values.forEach { builder.add($0) }
        return builder.finish()
    }
}
