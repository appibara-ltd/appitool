import ArgumentParser
import Testing
@testable import appitool

@Suite("Command Structure Tests")
struct CommandStructureTests {
    /// Resources are nouns and actions are verbs: `apple users list`, never `apple list-users`.
    @Test("apple, google, firebase, and attestation use <resource> <action> without dashed action names")
    func resourceActionStructure() {
        let multiWordResources: Set<String> = ["signing-certs", "product-pages"]
        // `attestation sign` and `attestation verify` act on a file, not on a resource, so they are direct actions.
        let directActions: Set<String> = ["sign", "verify"]
        for root in [AppleCommand.self, GoogleCommand.self, FirebaseCommand.self, AttestationCommand.self] as [any ParsableCommand.Type] {
            for resource in root.configuration.subcommands {
                let resourceName = resource._commandName
                if root == AttestationCommand.self, directActions.contains(resourceName) {
                    #expect(resource.configuration.subcommands.isEmpty, "\(resourceName) is an action, not a resource")
                    continue
                }
                #expect(!resourceName.contains("-") || multiWordResources.contains(resourceName), "\(resourceName) looks like a dashed action")
                #expect(!resource.configuration.subcommands.isEmpty, "\(resourceName) must group actions as subcommands")
                for action in resource.configuration.subcommands {
                    #expect(!action._commandName.contains("-"), "\(resourceName) \(action._commandName) should be a single verb")
                }
            }
        }
    }

    @Test("Apple and Google invitations share the same command structure")
    func invitationsStructure() throws {
        _ = try appitool.parseAsRoot(["apple", "invitations", "list"])
        _ = try appitool.parseAsRoot(["google", "invitations", "list", "--account-id", "123"])
        #expect(try appitool.parseAsRoot(["apple", "invitations", "cancel", "--id", "inv-1"]) is AppleCancelInvitationCommand)
        #expect(try appitool.parseAsRoot(["google", "invitations", "cancel", "-e", "a@b.com"]) is GoogleCancelInvitationCommand)
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["apple", "list-users"]) }
    }

    @Test("Apple and Google locales share the same command structure")
    func localesStructure() throws {
        #expect(try appitool.parseAsRoot(["apple", "locales", "list"]) is AppleLocalesListCommand)
        #expect(try appitool.parseAsRoot(["apple", "locales", "create", "--locale", "tr"]) is AppleLocalesCreateCommand)
        #expect(try appitool.parseAsRoot(["apple", "locales", "delete", "--locale", "tr"]) is AppleLocalesDeleteCommand)
        #expect(try appitool.parseAsRoot(["google", "locales", "list"]) is GoogleLocalesListCommand)
        #expect(try appitool.parseAsRoot(["google", "locales", "create", "--locale", "tr-TR"]) is GoogleLocalesCreateCommand)
        #expect(try appitool.parseAsRoot(["google", "locales", "delete", "--locale", "tr-TR"]) is GoogleLocalesDeleteCommand)
    }
}
