import Foundation
import Testing
@testable import Compliance

@Suite("Store listing review")
struct MetadataReviewTests {
    /// A store assets folder with every field the local review reads filled in.
    static func completeStore() throws -> TemporaryProject {
        let project = try TemporaryProject()
        try project.write("apple/metadata/review_notes.txt", "Sign in with the demo account below.")
        try project.write("apple/metadata/review_demo_account_name.txt", "demo@example.org")
        try project.write("apple/metadata/primary_category.txt", "PRODUCTIVITY")
        for locale in ["de-DE", "en-US"] {
            try project.write("apple/\(locale)/metadata/name.txt", "App")
            try project.write("apple/\(locale)/metadata/privacy_policy_url.txt", "https://example.org/privacy\n")
            try project.write("apple/\(locale)/metadata/support_url.txt", "https://example.org/support")
            try project.write("apple/\(locale)/iphone-67/01.png", "png")
        }
        return project
    }

    static func review(_ project: TemporaryProject, inputs: MetadataReview.Inputs, reachable: [String: Bool]? = nil) -> [RuleID: ArtifactReview.Status] {
        let files = project.index()
        let layout = Layout.detect(files: files, config: PrecheckConfig())
        let records = MetadataReview.run(layout: layout, files: files, inputs: inputs, reachable: reachable)
        #expect(records.map(\.check) == MetadataReview.checks)
        return Dictionary(uniqueKeysWithValues: records.map { ($0.check, $0.status) })
    }

    @Test("without a store assets folder nothing runs")
    func absentStore() throws {
        let statuses = Self.review(try TemporaryProject(), inputs: .init())
        #expect(statuses.values.allSatisfy { $0 == .notRun })
    }

    @Test("a complete folder: present fields need review, well-formed fields pass, App Store Connect checks do not run")
    func completeFolder() throws {
        let statuses = Self.review(try Self.completeStore(), inputs: .init(demoPasswordSet: true))
        #expect(statuses[.metaReviewNotes] == .needsReview)
        #expect(statuses[.metaDemoAccount] == .needsReview)
        #expect(statuses[.metaPrivacyURL] == .pass)
        #expect(statuses[.metaSupportURL] == .pass)
        #expect(statuses[.metaCategory] == .pass)
        #expect(statuses[.metaScreenshots] == .pass)
        for check in [RuleID.metaAgeRating, .metaIAPReviewNotes, .metaIAPScreenshot, .metaPrice, .metaStorefront] {
            #expect(statuses[check] == .notRun, "\(check.rawValue)")
        }
    }

    @Test("a missing URL in one locale, a missing category and no demo account need review or skip")
    func gaps() throws {
        let project = try TemporaryProject()
        try project.write("apple/metadata/review_notes.txt")
        try project.write("apple/en-US/metadata/support_url.txt", "https://example.org/support")
        try project.write("apple/de-DE/metadata/support_url.txt", "ftp://example.org")
        try project.directory("apple/en-US/iphone-67")
        let statuses = Self.review(project, inputs: .init())
        #expect(statuses[.metaReviewNotes] == .needsReview)
        #expect(statuses[.metaDemoAccount] == .skip)
        #expect(statuses[.metaSupportURL] == .needsReview)
        #expect(statuses[.metaPrivacyURL] == .needsReview)
        #expect(statuses[.metaCategory] == .needsReview)
        #expect(statuses[.metaScreenshots] == .needsReview)
    }

    @Test("a demo account marked required without a password needs review")
    func demoAccountRequired() throws {
        let project = try TemporaryProject()
        try project.write("apple/metadata/review_demo_account_required.txt", "true\n")
        try project.write("apple/metadata/review_demo_account_name.txt", "demo")
        #expect(Self.review(project, inputs: .init())[.metaDemoAccount] == .needsReview)
    }

    @Test("URL reachability results decide the URL checks when given")
    func reachability() throws {
        let project = try Self.completeStore()
        let files = project.index()
        let layout = Layout.detect(files: files, config: PrecheckConfig())
        #expect(MetadataReview.listingURLs(layout: layout, files: files).count == 4)
        let statuses = Self.review(project, inputs: .init(), reachable: [
            "https://example.org/privacy": true,
            "https://example.org/support": false,
        ])
        #expect(statuses[.metaPrivacyURL] == .pass)
        #expect(statuses[.metaSupportURL] == .needsReview)
    }

    @Test("only http and https URLs with a host and no credentials are valid")
    func validURLs() {
        #expect(MetadataReview.isValidURL("https://example.org/privacy"))
        #expect(MetadataReview.isValidURL(" http://example.org "))
        #expect(!MetadataReview.isValidURL("ftp://example.org"))
        #expect(!MetadataReview.isValidURL("https://"))
        #expect(!MetadataReview.isValidURL("https://user:secret@example.org"))
        #expect(!MetadataReview.isValidURL("example.org"))
    }

    @Test("the review runs only when asked, and files meta-* findings")
    func onlyWhenAsked() throws {
        let project = try Self.completeStore()
        let plain = Precheck.run(.init(sourceRoot: project.url, toolVersion: "t"))
        #expect(!plain.report.findings.contains { $0.ruleID.hasPrefix("meta-") })
        let reviewed = Precheck.run(.init(sourceRoot: project.url, metadataReview: .init(), toolVersion: "t"))
        let meta = reviewed.report.findings.filter { $0.ruleID.hasPrefix("meta-") }
        #expect(Set(meta.map(\.ruleID)) == Set(MetadataReview.checks.map(\.rawValue).filter { $0.hasPrefix("meta-") }))
        let ids = Set(reviewed.report.findings.map(\.ruleID))
        #expect(ids.isSuperset(of: ["eula-link-missing", "banned-content-terms", "third-party-ai-brand-in-metadata", "open-issue-on-app"]))
        #expect(!meta.contains { $0.severity == .fail })
        #expect(meta.first { $0.ruleID == "meta-review-notes" }?.severity == .warn)
    }

    /// A listing with every part App Review looks at filled in.
    static func completeListing() -> StoreConnectListing {
        StoreConnectListing(
            version: "1.2.0",
            ageRatingAnswered: .success(true),
            reviewDetails: .success(.init(notes: "Use the demo account.", demoAccountRequired: true, demoAccountName: "demo", demoAccountPasswordSet: true)),
            privacyPolicyURLs: .success([.init(locale: "en-US", url: "https://example.org/privacy")]),
            supportURLs: .success([.init(locale: "en-US", url: "https://example.org/support")]),
            primaryCategory: .success("PRODUCTIVITY"),
            products: .success([.init(productId: "pro", reviewNoteSet: true, reviewScreenshotSet: true)]),
            priceConfigured: .success(true),
            availableTerritories: .success(175),
            screenshots: .success([.init(locale: "en-US", count: 5)])
        )
    }

    @Test("an App Store Connect listing replaces the store assets folder and runs every check")
    func storeConnectComplete() throws {
        let statuses = Self.review(try TemporaryProject(), inputs: .init(storeConnect: Self.completeListing()))
        for check in [RuleID.metaPrivacyURL, .metaSupportURL, .metaCategory, .metaPrice, .metaStorefront, .metaScreenshots] {
            #expect(statuses[check] == .pass, "\(check.rawValue)")
        }
        for check in [RuleID.metaAgeRating, .metaReviewNotes, .metaDemoAccount, .metaIAPReviewNotes, .metaIAPScreenshot] {
            #expect(statuses[check] == .needsReview, "\(check.rawValue)")
        }
    }

    @Test("gaps in the App Store Connect listing need review and name what is missing")
    func storeConnectGaps() throws {
        var listing = Self.completeListing()
        listing.ageRatingAnswered = .success(false)
        listing.reviewDetails = .success(nil)
        listing.privacyPolicyURLs = .success([.init(locale: "de-DE", url: nil), .init(locale: "en-US", url: "https://example.org/privacy")])
        listing.primaryCategory = .success(nil)
        listing.products = .success([.init(productId: "coins", reviewNoteSet: false, reviewScreenshotSet: true)])
        listing.priceConfigured = .success(false)
        listing.availableTerritories = .success(0)
        listing.screenshots = .success([.init(locale: "en-US", count: 0)])
        let files = try TemporaryProject().index()
        let layout = Layout.detect(files: files, config: PrecheckConfig())
        let records = MetadataReview.run(layout: layout, files: files, inputs: .init(storeConnect: listing))
        let byCheck = Dictionary(uniqueKeysWithValues: records.map { ($0.check, $0) })
        #expect(byCheck[.metaDemoAccount]?.status == .skip)
        #expect(byCheck[.metaPrivacyURL]?.evidence == ["App Store Connect version 1.2.0: de-DE privacy policy URL"])
        #expect(byCheck[.metaIAPReviewNotes]?.evidence == ["coins"])
        #expect(byCheck[.metaIAPScreenshot]?.reason.contains("present, unverified") == true)
        for check in [RuleID.metaAgeRating, .metaReviewNotes, .metaPrivacyURL, .metaCategory, .metaPrice, .metaStorefront, .metaScreenshots] {
            #expect(byCheck[check]?.status == .needsReview, "\(check.rawValue)")
        }
    }

    @Test("an unreadable part skips only its own checks; no purchases skips the purchase checks")
    func storeConnectUnreadable() throws {
        var listing = Self.completeListing()
        listing.priceConfigured = .failure(.init("HTTP 403"))
        listing.products = .success([])
        let statuses = Self.review(try TemporaryProject(), inputs: .init(storeConnect: listing))
        #expect(statuses[.metaPrice] == .skip)
        #expect(statuses[.metaIAPReviewNotes] == .skip)
        #expect(statuses[.metaIAPScreenshot] == .skip)
        #expect(statuses[.metaStorefront] == .pass)
        let all = Self.review(try TemporaryProject(), inputs: .init(storeConnect: .unreadable("no credentials")))
        #expect(all.values.allSatisfy { $0 == .skip })
    }

    @Test("the URLs to probe come from the App Store Connect listing when given")
    func storeConnectURLs() throws {
        let project = try Self.completeStore()
        let files = project.index()
        let layout = Layout.detect(files: files, config: PrecheckConfig())
        let urls = MetadataReview.listingURLs(layout: layout, files: files, inputs: .init(storeConnect: Self.completeListing()))
        #expect(urls.map(\.url) == ["https://example.org/privacy", "https://example.org/support"])
        let statuses = Self.review(project, inputs: .init(storeConnect: Self.completeListing()), reachable: ["https://example.org/privacy": true])
        #expect(statuses[.metaPrivacyURL] == .pass)
        #expect(statuses[.metaSupportURL] == .needsReview)
    }
}
