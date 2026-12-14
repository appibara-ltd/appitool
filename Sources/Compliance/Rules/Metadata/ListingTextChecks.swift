import Foundation

/// Checks on the store listing text (`--metadata`; a rulebook names them `{ by: asc }`): the Terms of Use link, banned words and
/// third-party AI brand names in the listing text, unresolved App Review issues, and a demo
/// account the project's `login` setting asks for.
extension MetadataReview {
    /// The project's `login` setting in `.compliance.json`.
    public enum Login: String, Sendable, Equatable {
        /// The app needs a login: a missing demo account is a failure.
        case required
        /// A login is offered but not needed.
        case optional
        /// The app has no login.
        case noLogin = "none"
    }

    /// The checks that read the selected version's listing: when that version is a fallback, their
    /// findings say so, and a live fallback never blocks.
    static let versionChecks: Set<RuleID> = [.eulaLinkMissing, .bannedContentTerms, .thirdPartyAIBrandInMetadata, .metaDemoAccount]

    /// The text fields the term checks read, in report order.
    static var textFields: [(name: String, value: KeyPath<StoreConnectListing.LocalizedText, String?>)] { [
        ("name", \.name), ("subtitle", \.subtitle), ("keywords", \.keywords),
        ("description", \.description), ("promotional text", \.promotionalText), ("what's new", \.whatsNew),
    ] }

    /// The store assets folder's listing text, one entry per locale.
    static func folderTexts(layout: Layout, files: FileIndex) -> [StoreConnectListing.LocalizedText] {
        layout.locales.map { locale in
            let directory = layout.localeMetadataDirectory(locale)
            func read(_ name: String) -> String? { text(files, "\(directory)/\(name).txt") }
            return StoreConnectListing.LocalizedText(
                locale: locale, name: read("name"), subtitle: read("subtitle"), keywords: read("keywords"),
                description: read("description"), promotionalText: read("promotional_text"), whatsNew: read("whats_new")
            )
        }
    }

    // MARK: Terms

    /// Word-list hits per field: which terms, in which locales (en-US first), with one example.
    static func termRecord(_ check: RuleID, label: String, texts: [StoreConnectListing.LocalizedText], terms: [String]?) -> Record {
        guard let terms, !terms.isEmpty else {
            return Record(check, .skip, "No word list: a rulebook with a \(check.rawValue) rule and its terms is needed (--rulebook)")
        }
        struct Group {
            var locales: [String] = []
            var counts: [String: Int] = [:]
            var names: [String: String] = [:]
            var order: [String] = []
            var example = ""
            var exampleLocale = ""
        }
        var groups: [String: Group] = [:]
        for localized in texts {
            for field in textFields {
                guard let value = localized[keyPath: field.value], !value.isEmpty else { continue }
                let hits = TermMatcher.find(value, terms: terms)
                guard let first = hits.first else { continue }
                var group = groups[field.name] ?? Group(example: first.excerpt, exampleLocale: localized.locale)
                group.locales.append(localized.locale)
                for hit in hits {
                    // "OpenAI" and "Open AI" match the same text: one term.
                    let key = TermMatcher.key(hit.term)
                    if group.names[key] == nil { group.names[key] = hit.term; group.order.append(key) }
                    group.counts[key, default: 0] += 1
                }
                if localized.locale == "en-US", group.exampleLocale != "en-US" {
                    group.example = first.excerpt
                    group.exampleLocale = "en-US"
                }
                groups[field.name] = group
            }
        }
        let found = textFields.compactMap { field in groups[field.name].map { (field.name, $0) } }
        guard !found.isEmpty else { return Record(check, .pass, "No \(label.lowercased()) in the listing") }
        func localeCount(_ count: Int) -> String { count == 1 ? "1 locale" : "\(count) locales" }
        let reason = "\(label) in the App Store listing: " + found.map { "\($0.0) in \(localeCount($0.1.locales.count))" }.joined(separator: ", ")
        let evidence = found.map { name, group -> String in
            let locales = group.locales.sorted { ($0 == "en-US" ? 0 : 1, $0) < ($1 == "en-US" ? 0 : 1, $1) }
            let shown = locales.count <= 3
                ? locales.joined(separator: ", ")
                : "\(locales.count) locales: \(locales.prefix(3).joined(separator: ", ")) and \(locales.count - 3) more"
            let byCount = group.order.enumerated().sorted { (group.counts[$0.element] ?? 0, -$0.offset) > (group.counts[$1.element] ?? 0, -$1.offset) }
            let names = byCount.compactMap { group.names[$0.element] }
            return "\(name) (\(shown)): \(names.joined(separator: ", ")) — e.g. “\(group.example)”"
        }
        return Record(check, .finding, reason, evidence)
    }

    // MARK: Terms of Use

    /// A link starts with a scheme, `www.`, or a domain followed by a path ("example.com/terms").
    static let linkStart = #"(?:https?:\/\/|www\.|[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}\/)"#
    static let eulaPhraseThenLink = try? NSRegularExpression(
        pattern: #"\b(terms|eula|user agreement|licen[cs]e agreement)\b[\s\S]{0,120}?"# + linkStart + #"\S*"#,
        options: [.caseInsensitive]
    )
    static let eulaLink = try? NSRegularExpression(pattern: linkStart + #"\S*(terms|eula|legal|agreement)"#, options: [.caseInsensitive])

    /// A Terms of Use phrase shortly before a link, or a link that is itself a terms or legal page.
    public static func hasEULALink(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return [eulaPhraseThenLink, eulaLink].contains { $0?.firstMatch(in: text, range: range) != nil }
    }

    // MARK: Demo account

    /// What the demo account check knows.
    struct DemoAccount {
        var declared: Login?
        /// The caller says the app needs a login.
        var loginRequired: Bool
        /// "Sign-in required" is ticked in App Review Information.
        var ticked: Bool
        var user: String?
        var passwordSet: Bool
        var notes: String
        var signal: BundleTextReview.LoginSignal?
        /// What is missing, for the evidence line.
        var missing: String
        var presentEvidence: [String] = []
        /// The status when nothing says whether the app has a login.
        var unknownStatus: ArtifactReview.Status
    }

    static var noLoginNote: Regex<(Substring, Substring, Substring?, Substring?, Substring?, Substring?)> { #/(?i)(no (login|account)|login (is )?(not required|optional)|without (an )?account)/# }

    /// Only `login: required` makes a missing demo account a failure; signs of a login in the build
    /// only ask for a look.
    static func demoAccountRecord(_ state: DemoAccount) -> Record {
        if let declared = state.declared, declared != .required, !state.ticked {
            return Record(.metaDemoAccount, .pass, "The project declares login: \(declared.rawValue), so no demo account is needed")
        }
        let suggested = state.declared == nil && state.signal?.detected == true
        let needed = state.declared == .required || state.loginRequired || state.ticked || suggested
        if !needed, state.user == nil, !state.passwordSet {
            return Record(.metaDemoAccount, state.unknownStatus, "Login requirement unknown; demo account applicability needs review")
        }
        if state.user != nil, state.passwordSet {
            if state.declared == .required, !state.ticked {
                return Record(.metaDemoAccount, .finding,
                              "The project declares login: required, and a demo account is filled in, but \"Sign-in required\" is not ticked in App Review Information, so reviewers won't be given it",
                              state.presentEvidence)
            }
            return Record(.metaDemoAccount, .needsReview, "Demo account name and password are both set; present, unverified", state.presentEvidence)
        }
        if state.notes.firstMatch(of: noLoginNote) != nil {
            return Record(.metaDemoAccount, .pass, "Review notes explain that no login is needed")
        }
        if state.declared == .required {
            return Record(.metaDemoAccount, .finding, "The project declares login: required, but the demo account name or password is missing", [state.missing])
        }
        if suggested, !state.loginRequired, !state.ticked, let signal = state.signal {
            let why = signal.strong
                ? "the build contains a \"Forgot password\" text, which also ships in apps without a login"
                : "the only sign is a sign-in SDK, which some apps use for other things"
            return Record(.metaDemoAccount, .needsReview,
                          "The build suggests a login, but the demo account name or password is missing; \(why). Declare login: required, optional or none in \(PrecheckConfig.defaultFileName); only login: required makes this a failure",
                          signal.evidence + [state.missing])
        }
        return Record(.metaDemoAccount, .needsReview, "Demo account name or password is missing", [state.missing])
    }
}
