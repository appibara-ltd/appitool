import ArgumentParser
import Foundation
import Rainbow

/// Creates an ECDSA P-256 key pair for `flow --attest --attest-key` and `attestation verify --key`, with
/// swift-crypto (no OpenSSL): `<name>.pem` (private, mode 0600) and `<name>.pub.pem` (public).
struct AttestationCreateKeyCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "create",
        abstract: "Create an ECDSA P-256 key pair for flow --attest --attest-key (private key) and attestation verify --key (public key)."
    )

    @Option(name: .shortAndLong, help: "Directory to write the key files to (created if missing). Defaults to the current directory.")
    var output: String = "."

    @Option(name: .shortAndLong, help: "Base name of the key files: <name>.pem (private) and <name>.pub.pem (public).")
    var name: String = "attest-key"

    @Flag(name: .long, help: "Overwrite existing key files.")
    var force: Bool = false

    func validate() throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != ".", trimmed != ".." else {
            throw ValidationError("--name must be a file name without '/', got '\(name)'.")
        }
    }

    /// The private and public key file locations.
    var keyFiles: (privateKey: URL, publicKey: URL) {
        let directory = URL(fileURLWithPath: (output as NSString).expandingTildeInPath, isDirectory: true)
        return (directory.appendingPathComponent("\(name).pem"), directory.appendingPathComponent("\(name).pub.pem"))
    }

    func execute() async throws {
        let files = keyFiles
        let fileManager = FileManager.default
        if !force {
            for file in [files.privateKey, files.publicKey] where fileManager.fileExists(atPath: file.path) {
                throw CommandError("\(file.path) already exists.", hint: "Pass --force to overwrite it, or choose another --name or --output.")
            }
        }
        try fileManager.createDirectory(at: files.privateKey.deletingLastPathComponent(), withIntermediateDirectories: true)

        let key = try AttestationSigningKey.generate()
        let publicPEM = try key.publicKeyPem()
        try Self.write(Data(key.privateKeyPEM.utf8), to: files.privateKey, permissions: 0o600)
        try Self.write(Data(publicPEM.utf8), to: files.publicKey, permissions: 0o644)

        Log("🔑 Created an ECDSA P-256 key pair for build provenance attestations.".green)
        Log("   Private key: \(files.privateKey.path) (keep it secret; mode 600)")
        Log("   Public key:  \(files.publicKey.path)")
        Log("   Key hint:    \(key.hintString)")
        Log("")
        Log(publicPEM)
        Log("Next steps:".bold)
        Log("   • Store the private key as a CI secret, e.g. gh secret set APPITOOL_ATTEST_KEY < \(files.privateKey.path)".dim)
        Log("   • Sign: give the workflow step `env: APPITOOL_ATTEST_KEY: ${{ secrets.APPITOOL_ATTEST_KEY }}` and run appitool flow ios --attest".dim)
        Log("   • Verify: appitool attestation verify -f <artifact> --bundle <artifact>.sigstore.json --key \(files.publicKey.path)".dim)
    }

    /// Writes `data` with `permissions`, replacing any existing file, so the private key is never
    /// readable by others, not even briefly.
    static func write(_ data: Data, to url: URL, permissions: Int) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        guard fileManager.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: permissions]) else {
            throw CommandError("Could not write \(url.path).")
        }
    }
}
