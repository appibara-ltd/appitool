import Foundation
import Testing
@testable import Compliance

/// The built-app text checks and the store listing text checks.
@Suite("Built-app text and listing checks")
struct BuiltAppTextAndListingTests {
    // MARK: Word lists

    @Test("terms match whole words; spaces and hyphens inside a term match any run of them, or none")
    func terms() {
        let hits = TermMatcher.find("Try our Deep-Fake and deepfake tools, not deepfakes. Also NUDIFY.", terms: ["deep fake", "nudify"])
        #expect(hits.map(\.term) == ["deep fake", "deep fake", "nudify"])
        #expect(hits[0].excerpt == "Try our Deep-Fake and deepfake tools, not deepf")
        #expect(TermMatcher.find("x", terms: [" - "]).isEmpty)
        #expect(TermMatcher.key("Open AI") == TermMatcher.key("OpenAI"))
    }

    // MARK: Built app

    static func riskyApp(in project: TemporaryProject) throws -> URL {
        var spec = ArtifactTests.cleanSpec()
        spec.info["NSCameraUsageDescription"] = "TODO"
        spec.info["NSPhotoLibraryUsageDescription"] = "$(PRODUCT_NAME) saves your edits to Photos"
        spec.info["NSMicrophoneUsageDescription"] = "Records your voice for the notes you dictate"
        spec.info["CodePushDeploymentKey"] = "abc"
        spec.files["main.jsbundle"] = Data("""
        fetch("https://api.openai.com/v1/chat/completions"); const title = "Debug Menu"; const style = "nudify";
        """.utf8)
        spec.files["Expo.plist"] = SyntheticBundle.plistData(["EXUpdatesEnabled": true, "EXUpdatesURL": "https://u.expo.dev/x"])
        spec.files["Frameworks/JSPatch.framework/Info.plist"] = SyntheticBundle.plistData(["CFBundleIdentifier": "jspatch"])
        spec.files["Frameworks/LaunchDarkly.framework/Info.plist"] = SyntheticBundle.plistData(["CFBundleIdentifier": "ld"])
        spec.files["en.lproj/Login.strings"] = Data("\"forgot\" = \"Forgot your password?\";".utf8)
        return try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("Risky.app"))
    }

    func record(_ records: [ArtifactReview.Record], _ check: RuleID) throws -> ArtifactReview.Record {
        try #require(records.first { $0.check == check })
    }

    @Test("each built-app text check finds its signs, and hot patching is filed under executable loading")
    func builtAppFindings() throws {
        let project = try TemporaryProject()
        let outcome = ArtifactReview.outcome(path: try Self.riskyApp(in: project), terms: ["nudify"])
        #expect(outcome.textRecords.map(\.check) == BundleTextReview.checks)
        #expect(outcome.textRecords.allSatisfy { $0.status == .finding })

        let purpose = try record(outcome.textRecords, .purposeStringEmpty)
        #expect(purpose.evidence == [
            "Info.plist: NSCameraUsageDescription = \"TODO\"",
            "Info.plist: NSPhotoLibraryUsageDescription = \"$(PRODUCT_NAME) saves your edits to Photos\"",
        ])
        #expect(try record(outcome.textRecords, .bannedContentTerms).evidence.first?.hasPrefix("main.jsbundle: ") == true)
        #expect(try record(outcome.textRecords, .otaUpdatesEnabled).evidence == [
            "Expo.plist: EXUpdatesEnabled = true, EXUpdatesURL = https://u.expo.dev/x", "Info.plist: CodePushDeploymentKey",
        ])
        #expect(try record(outcome.textRecords, .remoteFeatureSwitch).evidence == ["Frameworks/LaunchDarkly.framework"])
        #expect(try record(outcome.textRecords, .debugMenuInProd).evidence == ["main.jsbundle: Debug Menu"])
        #expect(try record(outcome.textRecords, .aiProviderConsent).evidence == ["main.jsbundle: api.openai.com"])

        let loading = try record(outcome.records, .artifactExecutableLoading)
        #expect(loading.status == .needsReview)
        #expect(loading.evidence.first == "Frameworks/JSPatch.framework")

        #expect(outcome.login == BundleTextReview.LoginSignal(detected: true, strong: true, evidence: ["en.lproj/Login.strings: Forgot password"]))
    }

    @Test("a clean app passes; without a word list the banned-words check is skipped")
    func builtAppClean() throws {
        let project = try TemporaryProject()
        var spec = ArtifactTests.cleanSpec()
        spec.files["main.jsbundle"] = Data("fetch('https://api.openai.com/v1'); // We send your prompt to OpenAI when you tap Agree.".utf8)
        let app = try SyntheticBundle.write(spec, at: project.url.appendingPathComponent("Clean.app"))
        let outcome = ArtifactReview.outcome(path: app)
        for check in BundleTextReview.checks where check != .bannedContentTerms {
            #expect(try record(outcome.textRecords, check).status == .pass, "\(check.rawValue)")
        }
        #expect(try record(outcome.textRecords, .bannedContentTerms).status == .skip)
        #expect(outcome.login?.detected == false)
    }

    @Test("Hermes bytecode and binaries are read as printable strings")
    func printable() {
        let data = Data([0, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0, 0x41, 0x42, 0]) + Data("FLEXManager".utf8)
        #expect(BundleTextReview.printableStrings(data) == "ABCDEF\nFLEXManager")
    }

    static let purposeRule = """
    id: purpose-string-empty
    guideline: "5.1.1"
    title: Empty or placeholder permission text
    severity: block
    checks:
      - { by: ipa }
    fix: Write what the permission is for.
    """

    static let bannedRule = """
    id: banned-content-terms
    guideline: "1.1"
    title: Banned content words in the app or its listing
    severity: block
    terms: ["nudify", "deep fake"]
    checks:
      - { by: ipa, severity: warn }
      - { by: asc }
    fix: Remove the words.
    """

    static let eulaRule = """
    id: eula-link-missing
    guideline: "3.1.2"
    title: Subscription app without a Terms of Use link
    severity: block
    checks:
      - { by: asc }
    fix: Link the Terms of Use.
    """

    static func rulebook(in project: TemporaryProject) throws -> URL {
        try project.write("rules/purpose-string-empty.yaml", purposeRule)
        try project.write("rules/banned-content-terms.yaml", bannedRule)
        try project.write("rules/eula-link-missing.yaml", eulaRule)
        return project.url.appendingPathComponent("rules")
    }

    @Test("with a rulebook, a block rule makes the built-app finding a FAIL, unless its ipa check says warn")
    func builtAppWithRulebook() throws {
        let project = try TemporaryProject()
        let app = try Self.riskyApp(in: project)
        let result = Precheck.run(.init(sourceRoot: nil, artifact: ArtifactInput(path: app), toolVersion: "t", rulebookDirectory: try Self.rulebook(in: project)))
        let findings = result.report.findings
        let purpose = try #require(findings.first { $0.ruleID == "purpose-string-empty" })
        #expect(purpose.severity == .fail)
        #expect(purpose.message.hasPrefix("5.1.1 purpose-string-empty — 2 permission text(s) are empty or placeholders"))
        let banned = try #require(findings.first { $0.ruleID == "banned-content-terms" })
        #expect(banned.severity == .warn)
        #expect(banned.rulebook?.severity == .warn)
        // The words come from the rulebook: "deep fake" is not in the app, "nudify" is.
        #expect(banned.detail.first?.contains("nudify") == true)
        #expect(findings.first { $0.ruleID == "artifact-executable-loading" }?.severity == .warn)
    }

    // MARK: Listing

    static func listing(_ texts: [StoreConnectListing.LocalizedText]) -> StoreConnectListing {
        var listing = MetadataReviewTests.completeListing()
        listing.texts = .success(texts)
        listing.customEULA = .success(false)
        listing.hasSubscriptions = .success(true)
        listing.unresolvedSubmissions = .success([])
        return listing
    }

    static func records(_ listing: StoreConnectListing, inputs: MetadataReview.Inputs = .init()) throws -> [RuleID: ArtifactReview.Record] {
        var inputs = inputs
        inputs.storeConnect = listing
        let files = try TemporaryProject().index()
        let records = MetadataReview.run(layout: Layout.detect(files: files, config: PrecheckConfig()), files: files, inputs: inputs)
        #expect(records.map(\.check) == MetadataReview.checks)
        return Dictionary(uniqueKeysWithValues: records.map { ($0.check, $0) })
    }

    @Test("Terms of Use links: a phrase before a link, or a terms or legal page")
    func eulaLinks() {
        #expect(MetadataReview.hasEULALink("Terms of Use: https://example.org/tos"))
        #expect(MetadataReview.hasEULALink("Terms: exampleapp.co/t"))
        #expect(MetadataReview.hasEULALink("See www.apple.com/legal/internet-services/itunes/dev/stdeula/"))
        #expect(MetadataReview.hasEULALink("https://example.org/terms-of-use"))
        #expect(!MetadataReview.hasEULALink("Subscriptions renew automatically. See our terms in the app."))
        #expect(!MetadataReview.hasEULALink("https://example.org/privacy"))
    }

    @Test("the Terms of Use check: subscriptions without a link fail, a custom EULA or no subscriptions pass")
    func eulaCheck() throws {
        let noLink = Self.listing([.init(locale: "en-US", description: "Great app. Subscriptions renew.")])
        let missing = try #require(try Self.records(noLink)[.eulaLinkMissing])
        #expect(missing.status == .finding)
        #expect(missing.reason == "The app sells subscriptions but no description links the Terms of Use (EULA) and no custom EULA is set")

        var custom = noLink
        custom.customEULA = .success(true)
        #expect(try Self.records(custom)[.eulaLinkMissing]?.reason == "A custom EULA is set")
        var free = noLink
        free.hasSubscriptions = .success(false)
        #expect(try Self.records(free)[.eulaLinkMissing]?.status == .pass)
        let linked = Self.listing([.init(locale: "en-US", description: "Terms of Use: https://example.org/terms")])
        #expect(try Self.records(linked)[.eulaLinkMissing]?.status == .pass)
        var unreadable = noLink
        unreadable.hasSubscriptions = .failure(.init("HTTP 403"))
        #expect(try Self.records(unreadable)[.eulaLinkMissing]?.status == .skip)
    }

    @Test("word-list hits are grouped per field, en-US first, one name per spelling")
    func listingTerms() throws {
        let listing = Self.listing([
            .init(locale: "de-DE", subtitle: "Mit ChatGPT", description: "Powered by Open AI and OpenAI."),
            .init(locale: "en-US", description: "Powered by OpenAI, like ChatGPT."),
            .init(locale: "fr-FR", keywords: "chat,ai"),
        ])
        let records = try Self.records(listing, inputs: .init(aiBrandTerms: ["OpenAI", "Open AI", "ChatGPT"]))
        let brand = try #require(records[.thirdPartyAIBrandInMetadata])
        #expect(brand.status == .finding)
        #expect(brand.reason == "Third-party AI brand names in the App Store listing: subtitle in 1 locale, description in 2 locales")
        #expect(brand.evidence == [
            "subtitle (de-DE): ChatGPT — e.g. “Mit ChatGPT”",
            "description (en-US, de-DE): Open AI, ChatGPT — e.g. “Powered by OpenAI, like ChatGPT.”",
        ])
        #expect(records[.bannedContentTerms]?.status == .skip)
    }

    @Test("open App Review issues are reported; a fallback version is named, and a live one never blocks")
    func openIssuesAndFallback() throws {
        var listing = Self.listing([.init(locale: "en-US", description: "No link here.")])
        listing.unresolvedSubmissions = .success([.init(id: "sub-1", submittedDate: "2026-12-01")])
        listing.fallback = .init(requested: "1.3.0", live: true)
        let records = try Self.records(listing)
        #expect(records[.openIssueOnApp]?.evidence == ["review submission sub-1, submitted 2026-12-01"])
        #expect(records[.eulaLinkMissing]?.reason.hasSuffix("(checked against App Store version 1.2.0, live, because 1.3.0 isn't in App Store Connect)") == true)
        #expect(records[.openIssueOnApp]?.reason.contains("checked against") == false)

        let project = try TemporaryProject()
        let result = Precheck.run(.init(
            sourceRoot: nil, metadataReview: .init(storeConnect: listing), toolVersion: "t", rulebookDirectory: try Self.rulebook(in: project)
        ))
        let eula = try #require(result.report.findings.first { $0.ruleID == "eula-link-missing" })
        #expect(eula.severity == .warn)
        #expect(eula.rulebook?.highRisk == true)

        listing.fallback = .init(requested: "1.3.0", live: false)
        let notLive = Precheck.run(.init(
            sourceRoot: nil, metadataReview: .init(storeConnect: listing), toolVersion: "t", rulebookDirectory: try Self.rulebook(in: project)
        ))
        #expect(notLive.report.findings.first { $0.ruleID == "eula-link-missing" }?.severity == .fail)
    }

    @Test("banned words in the store assets folder answer to the rule's asc check")
    func folderTerms() throws {
        let project = try MetadataReviewTests.completeStore()
        try project.write("apple/en-US/metadata/description.txt", "Nudify any photo.")
        let result = Precheck.run(.init(
            sourceRoot: project.url, metadataReview: .init(), toolVersion: "t", rulebookDirectory: try Self.rulebook(in: project)
        ))
        let banned = try #require(result.report.findings.first { $0.ruleID == "banned-content-terms" })
        #expect(banned.severity == .fail)
        #expect(banned.detail.first == "description (en-US): nudify — e.g. “Nudify any photo.”")
        #expect(result.report.findings.first { $0.ruleID == "eula-link-missing" }?.severity == .skip)
    }

    // MARK: Demo account

    static func demo(_ details: StoreConnectListing.ReviewDetails?, inputs: MetadataReview.Inputs) throws -> ArtifactReview.Record {
        var listing = MetadataReviewTests.completeListing()
        listing.reviewDetails = .success(details)
        return try #require(try records(listing, inputs: inputs)[.metaDemoAccount])
    }

    @Test("login: required makes a missing demo account a failure; none and optional need none")
    func declaredLogin() throws {
        let empty = StoreConnectListing.ReviewDetails(notes: "Tap Start.")
        let required = try Self.demo(empty, inputs: .init(login: .required))
        #expect(required.status == .finding)
        #expect(required.reason == "The project declares login: required, but the demo account name or password is missing")
        #expect(try Self.demo(empty, inputs: .init(login: .noLogin)).status == .pass)
        #expect(try Self.demo(empty, inputs: .init(login: .optional)).reason == "The project declares login: optional, so no demo account is needed")

        let unticked = StoreConnectListing.ReviewDetails(demoAccountRequired: false, demoAccountName: "demo", demoAccountPasswordSet: true)
        #expect(try Self.demo(unticked, inputs: .init(login: .required)).reason.contains("\"Sign-in required\" is not ticked"))

        let explained = StoreConnectListing.ReviewDetails(notes: "The app works without an account.")
        #expect(try Self.demo(explained, inputs: .init(login: .required)).reason == "Review notes explain that no login is needed")

        let project = try TemporaryProject()
        try project.write(".compliance.json", #"{"login": "required"}"#)
        var listing = MetadataReviewTests.completeListing()
        listing.reviewDetails = .success(empty)
        let result = Precheck.run(.init(sourceRoot: project.url, metadataReview: .init(storeConnect: listing), toolVersion: "t"))
        #expect(result.report.findings.first { $0.ruleID == "meta-demo-account" }?.severity == .fail)

        try project.write(".compliance.json", #"{"login": "sometimes"}"#)
        let bad = Precheck.run(.init(sourceRoot: project.url, metadataReview: .init(storeConnect: listing), toolVersion: "t"))
        #expect(bad.notices.contains(".compliance.json: ignored login \"sometimes\"; expected required, optional or none"))
        #expect(bad.report.findings.first { $0.ruleID == "meta-demo-account" }?.severity == .skip)
    }

    @Test("a login the build suggests asks for a look, never a failure")
    func suggestedLogin() throws {
        let signal = BundleTextReview.LoginSignal(detected: true, strong: false, evidence: ["Frameworks/GoogleSignIn.framework"])
        let record = try Self.demo(.init(notes: "Tap Start."), inputs: .init(loginSignal: signal))
        #expect(record.status == .needsReview)
        #expect(record.reason.hasPrefix("The build suggests a login, but the demo account name or password is missing; the only sign is a sign-in SDK"))
        #expect(record.evidence.first == "Frameworks/GoogleSignIn.framework")
    }
}
