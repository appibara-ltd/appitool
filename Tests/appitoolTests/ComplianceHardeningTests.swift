import Foundation
import Testing
@testable import appitool

@Suite("Compliance hardening")
struct ComplianceHardeningTests {
    @Test("git clone ends its options before an untrusted URL")
    func cloneArguments() {
        let destination = URL(fileURLWithPath: "/tmp/clone")
        #expect(ComplianceCheckTask.cloneArguments(source: "https://github.com/example/app.git", destination: destination)
            == ["clone", "--quiet", "--", "https://github.com/example/app.git", "/tmp/clone"])
    }

    @Test("a --source URL that starts with a dash is refused before git runs")
    func dashSource() async {
        await #expect(throws: CommandError.self) {
            try await ComplianceCheckTask().run(.init(
                source: "--upload-pack=touch /tmp/pwned@host:repo",
                workingDirectory: FileManager.default.temporaryDirectory,
                toolVersion: "t"
            ))
        }
    }

    @Test("OCSP requests only go to Apple's responders")
    func appleResponders() {
        #expect(ComplianceRevocation.isAppleResponder(URL(string: "http://ocsp.apple.com/ocsp03-wwdrg305")!))
        #expect(ComplianceRevocation.isAppleResponder(URL(string: "https://ocsp2.apple.com/ocsp")!))
        #expect(!ComplianceRevocation.isAppleResponder(URL(string: "http://169.254.169.254/latest/meta-data")!))
        #expect(!ComplianceRevocation.isAppleResponder(URL(string: "http://ocsp.apple.com.evil.example/")!))
        #expect(!ComplianceRevocation.isAppleResponder(URL(string: "http://evilapple.com/")!))
        #expect(!ComplianceRevocation.isAppleResponder(URL(string: "file:///etc/passwd")!))
        #expect(!ComplianceRevocation.isAppleResponder(URL(string: "http://user:pw@ocsp.apple.com/")!))
        #expect(ComplianceRevocation.responderTimeout <= 10)
    }
}
