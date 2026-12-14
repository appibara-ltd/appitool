import Foundation
import Testing
@testable import appitool

@Suite("Compliance URL check")
struct ComplianceURLCheckTests {
    @Test("private, local and reserved addresses are refused")
    func addressClasses() {
        let refused: [[UInt8]] = [
            [127, 0, 0, 1], [10, 1, 2, 3], [172, 16, 0, 1], [172, 31, 255, 255], [192, 168, 1, 1],
            [169, 254, 169, 254], [100, 64, 0, 1], [0, 0, 0, 0], [224, 0, 0, 1], [255, 255, 255, 255],
            [192, 0, 2, 10], [198, 51, 100, 1], [203, 0, 113, 1], [198, 18, 0, 1],
            Array(repeating: 0, count: 15) + [1],                                              // ::1
            [0xFE, 0x80] + Array(repeating: 0, count: 14),                                     // fe80::
            [0xFD, 0x00] + Array(repeating: 0, count: 14),                                     // fd00::
            Array(repeating: 0, count: 10) + [0xFF, 0xFF, 10, 0, 0, 1],                         // ::ffff:10.0.0.1
            [0x00, 0x64, 0xFF, 0x9B] + Array(repeating: 0, count: 8) + [8, 8, 8, 8],            // 64:ff9b::8.8.8.8
        ]
        for address in refused {
            #expect(!ComplianceURLCheck.isPublicAddress(address), "\(address)")
        }
        let allowed: [[UInt8]] = [
            [8, 8, 8, 8], [1, 1, 1, 1], [172, 32, 0, 1], [100, 128, 0, 1],
            [0x26, 0x06, 0x47, 0x00] + Array(repeating: 0, count: 11) + [0x11],                // 2606:4700::11
            Array(repeating: 0, count: 10) + [0xFF, 0xFF, 8, 8, 8, 8],                          // ::ffff:8.8.8.8
        ]
        for address in allowed {
            #expect(ComplianceURLCheck.isPublicAddress(address), "\(address)")
        }
    }

    @Test("a URL whose host is a private literal is never requested")
    func literalHosts() async {
        let check = ComplianceURLCheck()
        #expect(await !check.reachable("http://127.0.0.1/privacy"))
        #expect(await !check.reachable("http://[::1]/privacy"))
        #expect(await !check.reachable("https://user:pass@example.org"))
        #expect(await !check.reachable("ftp://example.org"))
    }

    @Test("--check-urls implies the store listing review")
    func flags() throws {
        let command = try #require(try appitool.parseAsRoot(["compliance", "check", "--check-urls", "--store-assets", "store/apple"]) as? ComplianceCheckCommand)
        #expect(command.checkUrls)
        #expect(!command.metadata)
        #expect(command.storeAssets == "store/apple")
    }
}
