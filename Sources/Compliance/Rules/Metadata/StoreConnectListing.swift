import Foundation

/// The store listing as App Store Connect holds it, for the store listing review.
///
/// The caller reads it (this target makes no network calls) and hands over plain values. Each
/// part is either what was read or why it could not be read, so one failed request turns only
/// its own checks into SKIP.
public struct StoreConnectListing: Sendable, Equatable {
    /// Why a part of the listing could not be read.
    public struct Unreadable: Error, Sendable, Equatable {
        public let reason: String

        public init(_ reason: String) {
            self.reason = reason
        }
    }

    public typealias Part<Value: Sendable & Equatable> = Result<Value, Unreadable>

    /// The App Review details of the selected version.
    public struct ReviewDetails: Sendable, Equatable {
        public var notes: String?
        public var demoAccountRequired: Bool
        public var demoAccountName: String?
        /// The password is never passed along, only whether one is set.
        public var demoAccountPasswordSet: Bool

        public init(notes: String? = nil, demoAccountRequired: Bool = false, demoAccountName: String? = nil, demoAccountPasswordSet: Bool = false) {
            self.notes = notes
            self.demoAccountRequired = demoAccountRequired
            self.demoAccountName = demoAccountName
            self.demoAccountPasswordSet = demoAccountPasswordSet
        }
    }

    /// One locale's value of a URL field.
    public struct LocalizedURL: Sendable, Equatable {
        public var locale: String
        public var url: String?

        public init(locale: String, url: String?) {
            self.locale = locale
            self.url = url
        }
    }

    /// An in-app purchase or subscription, with what App Review needs from it.
    public struct Product: Sendable, Equatable {
        public var productId: String
        public var reviewNoteSet: Bool
        public var reviewScreenshotSet: Bool

        public init(productId: String, reviewNoteSet: Bool, reviewScreenshotSet: Bool) {
            self.productId = productId
            self.reviewNoteSet = reviewNoteSet
            self.reviewScreenshotSet = reviewScreenshotSet
        }
    }

    /// The number of screenshots on one locale of the selected version.
    public struct LocaleScreenshots: Sendable, Equatable {
        public var locale: String
        public var count: Int

        public init(locale: String, count: Int) {
            self.locale = locale
            self.count = count
        }
    }

    /// One locale's listing text: name and subtitle from the app info, the rest from the version.
    public struct LocalizedText: Sendable, Equatable {
        public var locale: String
        public var name: String?
        public var subtitle: String?
        public var keywords: String?
        public var description: String?
        public var promotionalText: String?
        public var whatsNew: String?

        public init(
            locale: String, name: String? = nil, subtitle: String? = nil, keywords: String? = nil,
            description: String? = nil, promotionalText: String? = nil, whatsNew: String? = nil
        ) {
            self.locale = locale
            self.name = name
            self.subtitle = subtitle
            self.keywords = keywords
            self.description = description
            self.promotionalText = promotionalText
            self.whatsNew = whatsNew
        }
    }

    /// A review submission with unresolved issues.
    public struct Submission: Sendable, Equatable {
        public var id: String
        public var submittedDate: String?

        public init(id: String, submittedDate: String? = nil) {
            self.id = id
            self.submittedDate = submittedDate
        }
    }

    /// The version asked for (`--app-version`) is not in App Store Connect, so another one was read.
    public struct VersionFallback: Sendable, Equatable {
        public var requested: String
        /// The version read is live: its listing can't change without a new version.
        public var live: Bool

        public init(requested: String, live: Bool) {
            self.requested = requested
            self.live = live
        }
    }

    /// The version the listing was read from, as shown in evidence (e.g. `1.2.0`).
    public var version: String
    /// Set when `version` is not the one asked for.
    public var fallback: VersionFallback?
    /// Listing text of each locale.
    public var texts: Part<[LocalizedText]>
    /// A custom EULA is set (it replaces Apple's standard one).
    public var customEULA: Part<Bool>
    /// The app has at least one subscription group.
    public var hasSubscriptions: Part<Bool>
    /// Review submissions in "unresolved issues".
    public var unresolvedSubmissions: Part<[Submission]>
    /// At least one age rating question is answered.
    public var ageRatingAnswered: Part<Bool>
    /// nil when the version has no App Review details yet.
    public var reviewDetails: Part<ReviewDetails?>
    /// Privacy policy URL of each app info localization.
    public var privacyPolicyURLs: Part<[LocalizedURL]>
    /// Support URL of each version localization.
    public var supportURLs: Part<[LocalizedURL]>
    /// Primary category id, nil when unset.
    public var primaryCategory: Part<String?>
    /// In-app purchases and subscriptions.
    public var products: Part<[Product]>
    /// A price schedule with a base territory and a manual price exists.
    public var priceConfigured: Part<Bool>
    /// Number of territories the app is available in.
    public var availableTerritories: Part<Int>
    /// Screenshots per version localization.
    public var screenshots: Part<[LocaleScreenshots]>

    public init(
        version: String,
        ageRatingAnswered: Part<Bool>,
        reviewDetails: Part<ReviewDetails?>,
        privacyPolicyURLs: Part<[LocalizedURL]>,
        supportURLs: Part<[LocalizedURL]>,
        primaryCategory: Part<String?>,
        products: Part<[Product]>,
        priceConfigured: Part<Bool>,
        availableTerritories: Part<Int>,
        screenshots: Part<[LocaleScreenshots]>,
        texts: Part<[LocalizedText]> = .failure(Unreadable("not read")),
        customEULA: Part<Bool> = .failure(Unreadable("not read")),
        hasSubscriptions: Part<Bool> = .failure(Unreadable("not read")),
        unresolvedSubmissions: Part<[Submission]> = .failure(Unreadable("not read")),
        fallback: VersionFallback? = nil
    ) {
        self.version = version
        self.texts = texts
        self.customEULA = customEULA
        self.hasSubscriptions = hasSubscriptions
        self.unresolvedSubmissions = unresolvedSubmissions
        self.fallback = fallback
        self.ageRatingAnswered = ageRatingAnswered
        self.reviewDetails = reviewDetails
        self.privacyPolicyURLs = privacyPolicyURLs
        self.supportURLs = supportURLs
        self.primaryCategory = primaryCategory
        self.products = products
        self.priceConfigured = priceConfigured
        self.availableTerritories = availableTerritories
        self.screenshots = screenshots
    }

    /// Every part unreadable for the same reason (no credentials, the app was not found).
    public static func unreadable(_ reason: String, version: String = "") -> StoreConnectListing {
        let failure = Unreadable(reason)
        return StoreConnectListing(
            version: version,
            ageRatingAnswered: .failure(failure),
            reviewDetails: .failure(failure),
            privacyPolicyURLs: .failure(failure),
            supportURLs: .failure(failure),
            primaryCategory: .failure(failure),
            products: .failure(failure),
            priceConfigured: .failure(failure),
            availableTerritories: .failure(failure),
            screenshots: .failure(failure),
            texts: .failure(failure),
            customEULA: .failure(failure),
            hasSubscriptions: .failure(failure),
            unresolvedSubmissions: .failure(failure)
        )
    }

    /// The well-formed listing URLs, `(check, url)`, for the caller to probe ahead of the run.
    var listingURLs: [(check: RuleID, url: String)] {
        var urls: [(RuleID, String)] = []
        for (check, part) in [(RuleID.metaPrivacyURL, privacyPolicyURLs), (RuleID.metaSupportURL, supportURLs)] {
            guard case .success(let values) = part else { continue }
            for value in values {
                if let url = value.url, MetadataReview.isValidURL(url) {
                    urls.append((check, url.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
        }
        return urls
    }

    /// The fifteen checks over this listing. It replaces the store assets folder entirely: what
    /// App Store Connect holds is what App Review sees.
    func review(inputs: MetadataReview.Inputs, reachable: [String: Bool]?) -> [MetadataReview.Record] {
        typealias Record = MetadataReview.Record
        var records: [Record] = []
        let source = version.isEmpty ? "App Store Connect" : "App Store Connect version \(version)"

        // Age rating.
        switch ageRatingAnswered {
        case .failure(let error):
            records.append(Record(.metaAgeRating, .skip, "Age rating declaration could not be read from App Store Connect: \(error.reason)"))
        case .success(true):
            records.append(Record(.metaAgeRating, .needsReview, "Age rating declaration responses are present; present, unverified"))
        case .success(false):
            records.append(Record(.metaAgeRating, .needsReview, "Age rating declaration is absent or empty"))
        }

        // App Review notes and demo account.
        switch reviewDetails {
        case .failure(let error):
            records.append(Record(.metaReviewNotes, .skip, "App Review details could not be read: \(error.reason)"))
            records.append(Record(.metaDemoAccount, .skip, "Demo account fields could not be read: \(error.reason)"))
        case .success(let details):
            let notes = details?.notes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            records.append(notes.isEmpty
                ? Record(.metaReviewNotes, .needsReview, "App Review notes are empty or absent", ["\(source): App Review notes"])
                : Record(.metaReviewNotes, .needsReview, "App Review notes are present; present, unverified"))

            let user = details?.demoAccountName.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            let missing = user == nil ? "demo account name" : "demo account password"
            records.append(MetadataReview.demoAccountRecord(.init(
                declared: inputs.login,
                loginRequired: inputs.loginRequired,
                ticked: details?.demoAccountRequired == true,
                user: user,
                passwordSet: details?.demoAccountPasswordSet == true,
                notes: notes,
                signal: inputs.loginSignal,
                missing: "\(source): \(missing) is not set",
                unknownStatus: .skip
            )))
        }

        // In-app purchase review notes and screenshots.
        switch products {
        case .failure(let error):
            records.append(Record(.metaIAPReviewNotes, .skip, "In-app purchase resources could not be read: \(error.reason)"))
            records.append(Record(.metaIAPScreenshot, .skip, "In-app purchase resources could not be read: \(error.reason)"))
        case .success(let items) where items.isEmpty:
            records.append(Record(.metaIAPReviewNotes, .skip, "No in-app purchases were returned; applicability not established"))
            records.append(Record(.metaIAPScreenshot, .skip, "No in-app purchases were returned; applicability not established"))
        case .success(let items):
            let withoutNotes = items.filter { !$0.reviewNoteSet }.map(\.productId)
            records.append(withoutNotes.isEmpty
                ? Record(.metaIAPReviewNotes, .needsReview, "Review notes are present for returned purchases; present, unverified")
                : Record(.metaIAPReviewNotes, .needsReview, "At least one purchase lacks review notes", withoutNotes))
            let withoutScreenshot = items.filter { !$0.reviewScreenshotSet }.map(\.productId)
            records.append(withoutScreenshot.isEmpty
                ? Record(.metaIAPScreenshot, .needsReview, "Review screenshots are present for returned purchases; present, unverified")
                : Record(.metaIAPScreenshot, .needsReview, "At least one purchase lacks a review screenshot", withoutScreenshot))
        }

        // Privacy policy and support URLs.
        for (check, part, field) in [
            (RuleID.metaPrivacyURL, privacyPolicyURLs, "privacy policy URL"),
            (RuleID.metaSupportURL, supportURLs, "support URL"),
        ] {
            switch part {
            case .failure(let error):
                records.append(Record(check, .skip, "Store URL fields could not be read: \(error.reason)"))
            case .success(let values) where values.isEmpty:
                records.append(Record(check, .needsReview, "A required localized URL is absent or invalid", ["\(source): no localizations"]))
            case .success(let values):
                let invalid = values.filter { value in !(value.url.map { MetadataReview.isValidURL($0) } ?? false) }
                let urls = values.compactMap { $0.url?.trimmingCharacters(in: .whitespacesAndNewlines) }
                if !invalid.isEmpty {
                    records.append(Record(check, .needsReview, "A required localized URL is absent or invalid",
                                          invalid.map { "\(source): \($0.locale) \(field)" }))
                } else if let reachable {
                    let unreachable = urls.filter { reachable[$0] != true }
                    records.append(unreachable.isEmpty
                        ? Record(check, .pass, "Localized URL fields are present and well-formed; HEAD reachability confirmed")
                        : Record(check, .needsReview, "A HEAD request did not confirm URL reachability", unreachable))
                } else {
                    records.append(Record(check, .pass, "Localized URL fields are present and well-formed; reachability not checked"))
                }
            }
        }

        // Primary category.
        switch primaryCategory {
        case .failure(let error):
            records.append(Record(.metaCategory, .skip, "Primary category could not be read: \(error.reason)"))
        case .success(let category?) where !category.isEmpty:
            records.append(Record(.metaCategory, .pass, "Primary category is set"))
        case .success:
            records.append(Record(.metaCategory, .needsReview, "Primary category is absent", ["\(source): primary category"]))
        }

        // Price and storefronts.
        switch priceConfigured {
        case .failure(let error):
            records.append(Record(.metaPrice, .skip, "Store pricing could not be read: \(error.reason)"))
        case .success(true):
            records.append(Record(.metaPrice, .pass, "Price schedule, base territory, and manual price are configured"))
        case .success(false):
            records.append(Record(.metaPrice, .needsReview, "Price schedule or base price configuration is absent"))
        }
        switch availableTerritories {
        case .failure(let error):
            records.append(Record(.metaStorefront, .skip, "Territory availability could not be read: \(error.reason)"))
        case .success(let count) where count > 0:
            records.append(Record(.metaStorefront, .pass, "At least one storefront is marked available (\(count))"))
        case .success:
            records.append(Record(.metaStorefront, .needsReview, "No available storefront was confirmed"))
        }

        // Screenshots.
        switch screenshots {
        case .failure(let error):
            records.append(Record(.metaScreenshots, .skip, "Store screenshots could not be read: \(error.reason)"))
        case .success(let locales) where locales.contains(where: { $0.count > 0 }):
            records.append(Record(.metaScreenshots, .pass, "Store screenshots are present"))
        case .success(let locales) where !locales.isEmpty:
            records.append(Record(.metaScreenshots, .needsReview, "Store screenshot sets contain no images",
                                  locales.map { "\(source): \($0.locale)" }))
        case .success:
            records.append(Record(.metaScreenshots, .needsReview, "Store screenshots are absent from returned localizations"))
        }

        records += agentChecks(inputs: inputs, source: source)
        guard let fallback else { return records }
        // Say which version's listing the version checks read instead.
        let note = " (checked against App Store version \(version), \(fallback.live ? "live" : "not yet released"), because \(fallback.requested) isn't in App Store Connect)"
        return records.map { record in
            guard MetadataReview.versionChecks.contains(record.check), record.status == .finding || record.status == .needsReview else { return record }
            return Record(record.check, record.status, record.reason + note, record.evidence)
        }
    }

    /// The Terms of Use link, the two word lists and open App Review issues.
    func agentChecks(inputs: MetadataReview.Inputs, source: String) -> [MetadataReview.Record] {
        typealias Record = MetadataReview.Record
        var records: [Record] = []

        // Terms of Use (EULA) link, for an app that sells subscriptions without a custom EULA.
        switch (hasSubscriptions, customEULA, texts) {
        case (.failure(let error), _, _):
            records.append(Record(.eulaLinkMissing, .skip, "Subscription groups could not be read: \(error.reason)"))
        case (.success(false), _, _):
            records.append(Record(.eulaLinkMissing, .pass, "No subscriptions"))
        case (_, .failure(let error), _):
            records.append(Record(.eulaLinkMissing, .skip, "The custom EULA could not be read: \(error.reason)"))
        case (_, .success(true), _):
            records.append(Record(.eulaLinkMissing, .pass, "A custom EULA is set"))
        case (_, _, .failure(let error)):
            records.append(Record(.eulaLinkMissing, .skip, "The listing text could not be read: \(error.reason)"))
        case (_, _, .success(let localized)):
            records.append(localized.contains { MetadataReview.hasEULALink($0.description ?? "") }
                ? Record(.eulaLinkMissing, .pass, "The description links the Terms of Use")
                : Record(.eulaLinkMissing, .finding,
                         "The app sells subscriptions but no description links the Terms of Use (EULA) and no custom EULA is set",
                         ["\(source): no Terms of Use link in any description"]))
        }

        // Word lists over the listing text.
        switch texts {
        case .failure(let error):
            records.append(Record(.bannedContentTerms, .skip, "The listing text could not be read: \(error.reason)"))
            records.append(Record(.thirdPartyAIBrandInMetadata, .skip, "The listing text could not be read: \(error.reason)"))
        case .success(let localized):
            records.append(MetadataReview.termRecord(.bannedContentTerms, label: "Banned words", texts: localized, terms: inputs.bannedTerms))
            records.append(MetadataReview.termRecord(.thirdPartyAIBrandInMetadata, label: "Third-party AI brand names", texts: localized, terms: inputs.aiBrandTerms))
        }

        // Submissions App Review already sent back.
        switch unresolvedSubmissions {
        case .failure(let error):
            records.append(Record(.openIssueOnApp, .skip, "Review submissions could not be read: \(error.reason)"))
        case .success(let open) where open.isEmpty:
            records.append(Record(.openIssueOnApp, .pass, "Nothing open with App Review for this app"))
        case .success(let open):
            records.append(Record(.openIssueOnApp, .finding,
                                  "\(open.count) submission(s) for this app have unresolved issues in App Store Connect",
                                  open.map { "review submission \($0.id), submitted \($0.submittedDate ?? "(date unknown)")" }))
        }
        return records
    }
}
