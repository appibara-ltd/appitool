import Foundation
import Testing
@testable import appitool
#if canImport(Security)
import Security
#endif

@Suite("Android keystore generator")
struct AndroidKeystoreGeneratorTests {
    private func options(password: String = "secret123", alias: String = "upload") -> AndroidKeystoreGenerator.Options {
        AndroidKeystoreGenerator.Options(
            alias: alias,
            password: password,
            commonName: "com.example.app",
            organization: "Example",
            country: "TR"
        )
    }

    @Test("DER writer encodes integers, OIDs, lengths, and sorted sets")
    func derWriter() {
        #expect(DERWriter.integer(0) == [0x02, 0x01, 0x00])
        #expect(DERWriter.integer(128) == [0x02, 0x02, 0x00, 0x80])
        #expect(DERWriter.integer(10_000) == [0x02, 0x02, 0x27, 0x10])
        // id-sha256
        #expect(DERWriter.oid("2.16.840.1.101.3.4.2.1") == [0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01])
        #expect(DERWriter.null() == [0x05, 0x00])
        #expect(DERWriter.bmpString("ab") == [0x1E, 0x04, 0x00, 0x61, 0x00, 0x62])

        let long = DERWriter.octetString([UInt8](repeating: 1, count: 300))
        #expect(Array(long.prefix(4)) == [0x04, 0x82, 0x01, 0x2C])

        #expect(DERWriter.set([0x04, 0x01, 0x02], [0x02, 0x01, 0x01]) == [0x31, 0x06, 0x02, 0x01, 0x01, 0x04, 0x01, 0x02])
    }

    @Test("PKCS#12 KDF is deterministic and depends on every input")
    func pkcs12KDF() {
        let salt = [UInt8](repeating: 7, count: 20)
        let key = PKCS12Writer.pkcs12KDF(password: "secret123", salt: salt, id: 3, iterations: 10, length: 32)
        #expect(key.count == 32)
        #expect(key == PKCS12Writer.pkcs12KDF(password: "secret123", salt: salt, id: 3, iterations: 10, length: 32))
        #expect(key != PKCS12Writer.pkcs12KDF(password: "secret124", salt: salt, id: 3, iterations: 10, length: 32))
        #expect(key != PKCS12Writer.pkcs12KDF(password: "secret123", salt: salt, id: 1, iterations: 10, length: 32))
        #expect(key != PKCS12Writer.pkcs12KDF(password: "secret123", salt: salt, id: 3, iterations: 11, length: 32))
        #expect(PKCS12Writer.pkcs12KDF(password: "secret123", salt: salt, id: 3, iterations: 10, length: 48).prefix(32).elementsEqual(key))
    }

    @Test("Options are validated before generating")
    func validation() {
        #expect(throws: AndroidKeystoreGenerator.GeneratorError.passwordTooShort) {
            try AndroidKeystoreGenerator.validate(options(password: "12345"))
        }
        #expect(throws: AndroidKeystoreGenerator.GeneratorError.emptyAlias) {
            try AndroidKeystoreGenerator.validate(options(alias: " "))
        }
        var invalid = options()
        invalid.keySize = 1024
        #expect(throws: AndroidKeystoreGenerator.GeneratorError.unsupportedKeySize(1024)) {
            try AndroidKeystoreGenerator.validate(invalid)
        }
        invalid = options()
        invalid.country = "TUR"
        #expect(throws: AndroidKeystoreGenerator.GeneratorError.invalidCountry("TUR")) {
            try AndroidKeystoreGenerator.validate(invalid)
        }
        invalid = options()
        invalid.validityDays = 0
        #expect(throws: AndroidKeystoreGenerator.GeneratorError.invalidValidity) {
            try AndroidKeystoreGenerator.validate(invalid)
        }

        let random = AndroidKeystoreGenerator.randomPassword()
        #expect(random.count == 32)
        #expect(random != AndroidKeystoreGenerator.randomPassword())
    }

    #if canImport(Security)
    @Test("Generated keystore opens with Apple's PKCS#12 reader using the password, and not without it")
    func importsWithSecurityFramework() throws {
        let data = try AndroidKeystoreGenerator.generate(options())
        #expect(data.first == 0x30)

        var items: CFArray?
        let status = SecPKCS12Import(
            data as CFData,
            [kSecImportExportPassphrase as String: "secret123", kSecImportToMemoryOnly as String: true] as CFDictionary,
            &items
        )
        #expect(status == errSecSuccess)
        let entries = try #require(items as? [[String: Any]])
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry[kSecImportItemIdentity as String] != nil)
        // Memory-only imports return no label, so check the alias (friendlyName) in the key bag's
        // unencrypted attributes instead.
        let friendlyName = DERWriter.sequence(
            DERWriter.oid(PKCS12Writer.OID.friendlyName), DERWriter.set(DERWriter.bmpString("upload"))
        )
        #expect(data.range(of: Data(friendlyName)) != nil)

        var wrongItems: CFArray?
        let wrongStatus = SecPKCS12Import(
            data as CFData,
            [kSecImportExportPassphrase as String: "wrong-password", kSecImportToMemoryOnly as String: true] as CFDictionary,
            &wrongItems
        )
        #expect(wrongStatus == errSecAuthFailed)
    }
    #endif

    @Test("match android create parses its options; plain match android still syncs")
    func createCommandParsing() throws {
        let create = try #require(
            try appitool.parseAsRoot([
                "match", "android", "create", "--package-name", "com.example.app", "-c", "debug",
                "--alias", "release", "--country", "TR", "--validity-days", "9000", "--key-size", "4096", "-o", "out.keystore",
            ]) as? MatchAndroidCreateCommand
        )
        #expect(create.packageName == "com.example.app")
        #expect(create.configuration == "debug")
        #expect(create.alias == "release")
        #expect(create.country == "TR")
        #expect(create.validityDays == 9000)
        #expect(create.keySize == 4096)
        #expect(create.output == "out.keystore")
        #expect(create.silent)

        let defaults = try MatchAndroidCreateCommand.parse([])
        #expect(defaults.validityDays == 10_000 && defaults.keySize == 2048 && defaults.configuration == "release")

        #expect(try appitool.parseAsRoot(["match", "android"]) is MatchAndroidSyncCommand)
        #expect(try appitool.parseAsRoot(["match", "android", "sync", "-k", "a.keystore"]) is MatchAndroidSyncCommand)
        #expect(throws: (any Error).self) {
            _ = try appitool.parseAsRoot(["match", "android", "create", "-k", "a.keystore"])
        }
    }

    @Test("Keystore already in Match has a descriptive error")
    func alreadyExistsError() {
        let message = MatchError.keystoreAlreadyExists(
            packageName: "com.example.app", buildType: "release", path: "android/release/com.example.app.keystore"
        ).errorDescription ?? ""
        #expect(message.contains("com.example.app") && message.contains("never overwritten"))
    }
}
