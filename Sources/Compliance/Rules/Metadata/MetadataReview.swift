import Foundation

/// The store listing review (`--metadata`): fifteen checks that the parts App Review looks at
/// before opening the app are filled in. They read the store assets folder that
/// `appitool apple metadata download` and `appitool apple assets download` write.
///
/// Presence is all they establish: a filled-in field is "present, unverified", because only a
/// person can tell whether the notes are useful or the demo account works. Seven checks need data
/// that only App Store Connect holds (age rating, in-app purchase review notes and screenshots,
/// price, storefronts, the Terms of Use link, open App Review issues); they are reported as not run unless the caller passes the listing read
/// from App Store Connect (`Inputs.storeConnect`), which then replaces the folder for every check.
public enum MetadataReview {
    public typealias Record = ArtifactReview.Record

    /// Checks whether a listing URL answers a HEAD request. Supplied by the caller, so this
    /// target makes no network calls of its own.
    public typealias URLCheck = @Sendable (_ url: String) async -> Bool

    /// What the caller knows beyond the store assets folder.
    public struct Inputs: Sendable, Equatable {
        /// A demo account password is configured (`APPLE_REVIEW_DEMO_PASSWORD`); the password
        /// itself is never stored in the store assets folder.
        public var demoPasswordSet: Bool
        /// The app needs a login, so a demo account is required.
        public var loginRequired: Bool
        /// The listing read from App Store Connect; when set, the checks read it instead of the
        /// store assets folder.
        public var storeConnect: StoreConnectListing?
        /// The rulebook's `banned-content-terms` words; nil skips that check.
        public var bannedTerms: [String]?
        /// The rulebook's `third-party-ai-brand-in-metadata` words; nil skips that check.
        public var aiBrandTerms: [String]?
        /// The project's `login` setting.
        public var login: Login?
        /// Signs of a login in the built app (`--path`).
        public var loginSignal: BundleTextReview.LoginSignal?

        public init(
            demoPasswordSet: Bool = false,
            loginRequired: Bool = false,
            storeConnect: StoreConnectListing? = nil,
            bannedTerms: [String]? = nil,
            aiBrandTerms: [String]? = nil,
            login: Login? = nil,
            loginSignal: BundleTextReview.LoginSignal? = nil
        ) {
            self.demoPasswordSet = demoPasswordSet
            self.loginRequired = loginRequired
            self.storeConnect = storeConnect
            self.bannedTerms = bannedTerms
            self.aiBrandTerms = aiBrandTerms
            self.login = login
            self.loginSignal = loginSignal
        }
    }

    /// The checks, in report order.
    public static let checks: [RuleID] = [
        .metaAgeRating, .metaReviewNotes, .metaDemoAccount, .metaIAPReviewNotes, .metaIAPScreenshot,
        .metaPrivacyURL, .metaSupportURL, .metaCategory, .metaPrice, .metaStorefront, .metaScreenshots,
        .eulaLinkMissing, .bannedContentTerms, .thirdPartyAIBrandInMetadata, .openIssueOnApp,
    ]

    /// Text files larger than this are not read.
    static let textLimit = 64 * 1024

    /// The listing URLs the URL checks look at, `(check, url)` in locale order, for the caller to
    /// probe ahead of the run.
    public static func listingURLs(layout: Layout, files: FileIndex, inputs: Inputs = Inputs()) -> [(check: RuleID, url: String)] {
        if let listing = inputs.storeConnect { return listing.listingURLs }
        guard files.isDirectory(layout.storeAssetsDirectory) else { return [] }
        var urls: [(RuleID, String)] = []
        for (check, name) in [(RuleID.metaPrivacyURL, "privacy_policy_url"), (RuleID.metaSupportURL, "support_url")] {
            for locale in layout.locales {
                if let value = text(files, "\(layout.localeMetadataDirectory(locale))/\(name).txt"), isValidURL(value) {
                    urls.append((check, value))
                }
            }
        }
        return urls
    }

    /// Runs the fifteen checks over the App Store Connect listing when given, else over the store
    /// assets folder.
    /// - Parameter reachable: HEAD results by URL when `--check-urls` ran, else nil.
    public static func run(layout: Layout, files: FileIndex, inputs: Inputs, reachable: [String: Bool]? = nil) -> [Record] {
        if let listing = inputs.storeConnect {
            return listing.review(inputs: inputs, reachable: reachable)
        }
        let store = layout.storeAssetsDirectory
        let local = !store.isEmpty && files.isDirectory(store)
        let appMetadata = layout.appMetadataDirectory
        var records: [Record] = []
        let needsConnect = "needs App Store Connect data, which the store assets folder does not hold"

        records.append(Record(.metaAgeRating, .notRun, "Age rating declaration " + needsConnect))

        // App Review notes.
        let notesFile = "\(appMetadata)/review_notes.txt"
        if !local {
            records.append(Record(.metaReviewNotes, .notRun, "No store assets folder with App Review details"))
        } else if let notes = text(files, notesFile), !notes.isEmpty {
            records.append(Record(.metaReviewNotes, .needsReview, "App Review notes are present; present, unverified", [notesFile]))
        } else {
            records.append(Record(.metaReviewNotes, .needsReview, "App Review notes are empty or absent", [notesFile]))
        }

        // Demo account.
        let requiredFile = "\(appMetadata)/review_demo_account_required.txt"
        let nameFile = "\(appMetadata)/review_demo_account_name.txt"
        let user = text(files, nameFile).flatMap { $0.isEmpty ? nil : $0 }
        records.append(demoAccountRecord(DemoAccount(
            declared: inputs.login,
            loginRequired: inputs.loginRequired,
            ticked: text(files, requiredFile)?.lowercased() == "true",
            user: user,
            passwordSet: inputs.demoPasswordSet,
            notes: text(files, notesFile) ?? "",
            signal: inputs.loginSignal,
            missing: (user == nil ? "Demo account name (\(nameFile))" : "Demo account password (APPLE_REVIEW_DEMO_PASSWORD)") + " is not set",
            presentEvidence: [nameFile],
            unknownStatus: local ? .skip : .notRun
        )))

        records.append(Record(.metaIAPReviewNotes, .notRun, "In-app purchase review notes " + needsConnect))
        records.append(Record(.metaIAPScreenshot, .notRun, "In-app purchase review screenshots " + needsConnect))

        // Privacy policy and support URLs, one per locale.
        for (check, name) in [(RuleID.metaPrivacyURL, "privacy_policy_url"), (RuleID.metaSupportURL, "support_url")] {
            guard local, !layout.locales.isEmpty else {
                records.append(Record(check, .notRun, "Store URL fields unavailable"))
                continue
            }
            var invalid: [String] = []
            var values: [String] = []
            for locale in layout.locales {
                let file = "\(layout.localeMetadataDirectory(locale))/\(name).txt"
                if let value = text(files, file), isValidURL(value) {
                    values.append(value)
                } else {
                    invalid.append(file)
                }
            }
            if !invalid.isEmpty {
                records.append(Record(check, .needsReview, "A required localized URL is absent or invalid", invalid))
            } else if let reachable {
                let unreachable = values.filter { reachable[$0] != true }
                if unreachable.isEmpty {
                    records.append(Record(check, .pass, "Localized URL fields are present and well-formed; HEAD reachability confirmed"))
                } else {
                    records.append(Record(check, .needsReview, "A HEAD request did not confirm URL reachability", unreachable))
                }
            } else {
                records.append(Record(check, .pass, "Localized URL fields are present and well-formed; reachability not checked"))
            }
        }

        // Primary category.
        let categoryFile = "\(appMetadata)/primary_category.txt"
        if !local {
            records.append(Record(.metaCategory, .notRun, "Primary category metadata unavailable"))
        } else if let category = text(files, categoryFile), !category.isEmpty {
            records.append(Record(.metaCategory, .pass, "Primary category is set"))
        } else {
            records.append(Record(.metaCategory, .needsReview, "Primary category is absent", [categoryFile]))
        }

        records.append(Record(.metaPrice, .notRun, "Price schedule " + needsConnect))
        records.append(Record(.metaStorefront, .notRun, "Storefront availability " + needsConnect))

        // Screenshots: images in any `<locale>/<display type>/` folder.
        let folders = local ? layout.locales.flatMap { screenshotFolders(files, store: store, locale: $0) } : []
        let images = folders.flatMap { ScreenshotsPerLocale.images(in: $0, maxDepth: 1, files: files) }
        if !images.isEmpty {
            records.append(Record(.metaScreenshots, .pass, "Store screenshots are present"))
        } else if !folders.isEmpty {
            records.append(Record(.metaScreenshots, .needsReview, "Store screenshot folders have no images", folders))
        } else {
            records.append(Record(.metaScreenshots, .notRun, "No readable store screenshot source"))
        }

        // The listing checks that need App Store Connect, and the word lists over the folder's text.
        records.append(Record(.eulaLinkMissing, .notRun, "Whether the app sells subscriptions or has a custom EULA " + needsConnect))
        if local, !layout.locales.isEmpty {
            let texts = folderTexts(layout: layout, files: files)
            records.append(termRecord(.bannedContentTerms, label: "Banned words", texts: texts, terms: inputs.bannedTerms))
            records.append(termRecord(.thirdPartyAIBrandInMetadata, label: "Third-party AI brand names", texts: texts, terms: inputs.aiBrandTerms))
        } else {
            records.append(Record(.bannedContentTerms, .notRun, "No store assets folder with listing text"))
            records.append(Record(.thirdPartyAIBrandInMetadata, .notRun, "No store assets folder with listing text"))
        }
        records.append(Record(.openIssueOnApp, .notRun, "Open App Review submissions " + needsConnect))
        return records
    }

    /// `<store>/<locale>/<display type>/` folders, skipping `metadata`, `header` and `search`.
    static func screenshotFolders(_ files: FileIndex, store: String, locale: String) -> [String] {
        files.walk(from: "\(store)/\(locale)")
            .filter { $0.depth == 1 && $0.entry.isDirectory && !Layout.nonScreenshotFolders.contains(String($0.entry.name)) }
            .map(\.printed)
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// A small UTF-8 text file, trimmed; nil when absent, too large or unreadable.
    static func text(_ files: FileIndex, _ path: String) -> String? {
        let url = files.url(for: path)
        guard files.isFile(path),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber,
              size.intValue <= textLimit,
              let data = FileManager.default.contents(atPath: url.path),
              let value = String(data: data, encoding: .utf8)
        else { return nil }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An `http` or `https` URL with a host and no user name or password.
    public static func isValidURL(_ value: String) -> Bool {
        guard let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty
        else { return false }
        return components.user == nil && components.password == nil
    }
}

/// Files the store listing review's records as findings. Like the built-app checks, NEEDS_REVIEW
/// becomes WARN and never FAIL: the review says "look at this", a person decides.
struct MetadataChecks: PrecheckRule {
    static let id = RuleID.metaAgeRating
    static let scope = RuleScope.metadata

    /// The guideline each check is filed under.
    static let guidelines: [RuleID: String] = [
        .metaAgeRating: "2.3.6",
        .metaReviewNotes: "2.1",
        .metaDemoAccount: "2.1",
        .metaIAPReviewNotes: "2.1",
        .metaIAPScreenshot: "2.1",
        .metaPrivacyURL: "5.1.1",
        .metaSupportURL: "1.5",
        .metaCategory: "2.3.5",
        .metaPrice: "3.1.1",
        .metaStorefront: "2.1",
        .metaScreenshots: "2.3.3",
        .eulaLinkMissing: "3.1.2",
        .bannedContentTerms: "1.1",
        .thirdPartyAIBrandInMetadata: "4.1",
        .openIssueOnApp: "2.1",
    ]

    func evaluate(_ context: ScanContext) -> [Finding] {
        guard let inputs = context.metadataReview else { return [] }
        let records = context.metadataRecords
            ?? MetadataReview.run(layout: context.layout, files: context.files, inputs: inputs)
        let liveFallback = inputs.storeConnect?.fallback?.live == true
        var out = RuleOutput(rule: Self.id.rawValue, context: context)
        for check in MetadataReview.checks {
            out.setRule(check.rawValue)
            let guideline = Self.guidelines[check] ?? "2.1"
            guard let record = records.first(where: { $0.check == check }) else {
                out.skip("\(guideline) \(check.rawValue) — the store listing review returned no result")
                continue
            }
            switch record.status {
            case .pass:
                out.pass("\(guideline) \(check.rawValue) — \(record.reason)")
            case .finding where check == .metaDemoAccount && !(liveFallback && MetadataReview.versionChecks.contains(check)):
                // Only login: required in the config makes a missing demo account a failure.
                out.fail("\(guideline) \(check.rawValue) — \(record.reason)")
                if !record.evidence.isEmpty { out.detail(record.evidence.prefix(10).joined(separator: "\n")) }
            case .finding, .needsReview:
                out.warn("\(guideline) \(check.rawValue) — \(record.reason)")
                if !record.evidence.isEmpty { out.detail(record.evidence.prefix(10).joined(separator: "\n")) }
            case .skip, .notRun:
                out.skip("\(guideline) \(check.rawValue) — \(record.reason)")
            }
        }
        return out.findings.map { finding in
            var finding = finding
            finding.checker = .asc
            if liveFallback, let rule = RuleID(rawValue: finding.ruleID), MetadataReview.versionChecks.contains(rule) {
                finding.neverBlocks = true
            }
            return finding
        }
    }
}
