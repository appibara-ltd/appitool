import Foundation

// Subscription checks (run only when the app sells in-app purchases), then API, navigation,
// sign-in, tracking, encryption and listing checks.

/// The in-app purchase detection and the checks behind it: trial disclosure, auto-renew disclosure,
/// paywall links, and the EULA link in the description. They share that detection, so they run as one rule.
struct SubscriptionChecks: PrecheckRule {
    static let id = RuleID.trialDisclosure
    static let scope = RuleScope.source

    static var iapSignals: some SearchPattern { #/SKPaymentQueue|SKProduct|SKMutablePayment|Product\.products|Product\(for:|Product\(id:|\.purchase\(|Transaction\.currentEntitlements|Transaction\.updates|RevenueCat|Purchases\.(shared|configure|logIn|getProducts)|Adapty|Glassfy|import Qonversion/# }

    /// Auto-renewable subscription signals: StoreKit 2 subscription types and views, StoreKit 1
    /// subscription periods, and subscription paywall SDKs. A bare `.purchase(` call, `Product`
    /// lookups or a payment queue also serve consumables and one-time unlocks, so they do not count.
    static var subscriptionSignals: some SearchPattern { #/\.autoRenewable\b|SubscriptionInfo|\bRenewalInfo\b|subscriptionGroupIdentifier|\bsubscriptionGroupID\b|SubscriptionStoreView|SubscriptionOfferView|\.subscriptionStatus\b|SKProductSubscriptionPeriod|\bsubscriptionPeriod\b|\bintroductoryPrice\b|\bintroductoryOffer\b|isEligibleForIntroOffer|manageSubscriptionsSheet|showManageSubscriptions|RevenueCatUI|presentPaywall|paywallFooter|\.entitlements\.(active|all)\b|AdaptyUI|import SuperwallKit|Superwall\.shared/# }

    /// True when the app sells auto-renewable subscriptions: a subscription API or SDK in the
    /// app sources, a subscription group in a StoreKit configuration file, or a paywall /
    /// subscription view (a plain `*PurchaseView` is not enough).
    static func subscriptionDetected(_ context: ScanContext) -> Bool {
        if context.appSourcesContain(subscriptionSignals) { return true }
        let storeKitFiles = context.files.find(from: ".", type: .file, name: "*.storekit")
        if storeKitFiles.contains(where: { storeKitHasSubscriptionGroup($0, files: context.files) }) {
            return true
        }
        return context.layout.paywallFiles.contains { path in
            let name = ScanContext.basename(path).lowercased()
            return name.contains("paywall") || name.contains("subscription")
        }
    }

    /// A `.storekit` file whose `subscriptionGroups` array is not empty (the array may span lines).
    static func storeKitHasSubscriptionGroup(_ path: String, files: FileIndex) -> Bool {
        guard let data = files.rawData(path), let json = try? JSONValue.parse(data),
              let groups = json["subscriptionGroups"]?.arrayValue else { return false }
        return !groups.isEmpty
    }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.appSourcesContain(Self.iapSignals) || !context.layout.subscriptionView.isEmpty else {
            out.setRule("")
            out.pass("3.1.2 IAP — no in-app purchase / subscription signals detected, skipping paywall checks")
            return out.findings
        }
        guard Self.subscriptionDetected(context) else {
            out.setRule("")
            out.pass("3.1.2 IAP — in-app purchases detected but no auto-renewable subscription signal (subscription API, StoreKit subscription group or paywall view), skipping subscription checks")
            return out.findings
        }
        trialDisclosure(context, &out)
        autoRenewDisclosure(context, &out)
        paywallLinks(context, &out)
        eulaInDescription(context, &out)
        return out.findings
    }

    func trialDisclosure(_ context: ScanContext, _ out: inout RuleOutput) {
        out.setRule(RuleID.trialDisclosure.rawValue)
        let strings = context.layout.xcstrings
        let key = context.layout.trialDisclosureKey
        let trial = #/free\s?trial|trial\s?period|ücretsiz\s?dene|kostenlos\s?test|essai\s?gratuit|prueba\s?grat|無料.*トライアル|무료\s?체험/#
        if !strings.isEmpty, !SourceSearch.isBinary(context.files, strings), SourceSearch.fileContains(trial, file: strings, files: context.files) {
            if SourceSearch.fileContains(SourceSearch.pattern(key), file: strings, files: context.files) {
                out.pass("3.1.2 Free trial offered + trial disclosure key '\(key)' present")
            } else {
                out.warn("3.1.2 Trial wording detected but disclosure key '\(key)' not found — ensure trial→paid auto-renew terms (length, price, cancel) are shown near the CTA")
            }
        } else {
            out.pass("3.1.2 Trial — no trial wording detected, disclosure check skipped")
        }
    }

    func autoRenewDisclosure(_ context: ScanContext, _ out: inout RuleOutput) {
        out.setRule(RuleID.autorenewDisclosure.rawValue)
        let path = context.layout.xcstrings
        guard !path.isEmpty else { return }
        let key = context.layout.subscriptionDisclosureKey
        let catalog = StringCatalog.load(path, files: context.files)
        if let catalog, catalog.hasKey(key) {
            out.pass("3.1.2 subscription disclosure key '\(key)' present")
            for locale in context.layout.locales {
                var short = String(locale.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                if short == "no" { short = "nb" }
                if !catalog.hasLocalization(key: key, locales: [locale, short]) {
                    out.warn("3.1.2 subscription disclosure — translation missing for '\(locale)' (key '\(key)')")
                }
            }
        } else if !SourceSearch.isBinary(context.files, path),
                  SourceSearch.fileContains(#/auto.?renew|renews automatically|otomatik.*yenilen|automatisch.*verläng|se renueva/#, file: path, files: context.files, ignoreCase: true) {
            out.warn("3.1.2 auto-renew language found but not under key '\(key)' — verify disclosure key naming or set .disclosureKeys.subscription")
        } else {
            out.warn("3.1.2 No auto-renewal disclosure string detected — Apple requires it for auto-renewable subscriptions; verify manually")
        }
    }

    func paywallLinks(_ context: ScanContext, _ out: inout RuleOutput) {
        out.setRule(RuleID.subscriptionLinksRestore.rawValue)
        let paywalls = context.layout.paywallFiles
        guard !paywalls.isEmpty else {
            out.skip("3.1.2 IAP detected but no paywall/subscription view found — the Restore/Terms/Privacy link checks did not run; set .paywallGlobs so they can")
            return
        }
        let remote = context.appSourcesContain(#/RevenueCatUI|presentPaywall|paywallFooter|AdaptyUI/#)
        let view = context.layout.subscriptionView
        func require(_ label: String, _ pattern: any SearchPattern, _ passSuffix: String = "— present") {
            if paywalls.contains(where: { SourceSearch.fileContains(pattern, file: $0, files: context.files, ignoreCase: true, codeOnly: true) }) {
                out.pass("3.1.2 \(label) \(passSuffix)")
            } else if remote {
                out.warn("3.1.2 \(label) — not in app source, but a remote-configured paywall (RevenueCatUI / presentPaywall) was detected; verify the dashboard-configured paywall shows it before submitting")
            } else {
                out.fail("3.1.2 \(label) — not found in the paywall views (e.g. \(view))")
            }
        }
        require("Restore Purchases", #/restore|AppStore\.sync/#, "— present in \(ScanContext.basename(view))")
        require("Terms of Use (EULA) link", #/terms[ _]?of[ _]?(use|service)|termsURL|subscription_terms|EULA|/terms|/tos\b|/eula/#)
        require("Privacy Policy link", #/privacy[ _]?policy|privacyURL|subscription_privacy|/privacy|datenschutz|gizlilik/#)
    }

    func eulaInDescription(_ context: ScanContext, _ out: inout RuleOutput) {
        out.setRule(RuleID.subscriptionEULAMetadata.rawValue)
        guard context.hasStoreAssets else { return }
        let pattern = #/apple\.com/legal/internet-services/itunes/dev/stdeula|https?://\S*(terms|eula|tos|conditions|nutzungsbedingungen)/#
        var missing: [String] = []
        for locale in context.layout.locales {
            let file = "\(context.layout.localeMetadataDirectory(locale))/description.txt"
            guard context.files.isFile(file) else { continue }
            if !SourceSearch.fileContains(pattern, file: file, files: context.files, ignoreCase: true) { missing.append(locale) }
        }
        if missing.isEmpty {
            out.pass("3.1.2 Terms of Use (EULA) link present in every locale's App Store description")
        } else {
            out.fail("3.1.2 Terms of Use (EULA) link missing from App Store description for: \(missing.joined(separator: " ")) — auto-renewable subscriptions require a functional EULA link in the app metadata (add it to description.txt, or set a custom EULA in App Store Connect)")
        }
    }
}

/// 2.5.1 private or deprecated API.
struct PrivateAPI: PrecheckRule {
    static let id = RuleID.privateAPI
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let pattern = #/UIWebView|setSelectionIndicatorImage|_UIBackdropView|NSURLConnection[^a-zA-Z]|UIAlertView[^Q]|UIActionSheet[^Q]/#
        let hits = Array(SourceSearch.hits(pattern, in: context.appSources(), files: context.files, skipBinary: true, codeOnly: true).prefix(5))
        if let first = hits.first {
            out.fail("2.5.1 Private/Deprecated API:", file: first.file, line: first.line)
            out.detail(hits.map(\.formatted).joined(separator: "\n"))
        } else {
            out.pass("2.5.1 Private API — clean")
        }
        return out.findings
    }
}

/// 4.2 minimum functionality: at least one navigation hub.
struct MinFunctionalityNav: PrecheckRule {
    static let id = RuleID.minFunctionalityNav
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let pattern = #/TabView|NavigationStack|NavigationSplitView|NavigationView|UITabBarController|UINavigationController|createBottomTabNavigator|createStackNavigator|createNativeStackNavigator/#
        let sources = context.repoSources(includes: ["*.swift", "*.m", "*.js", "*.jsx", "*.ts", "*.tsx"])
        let count = sources.reduce(0) { $0 + SourceSearch.lineCount(pattern, file: $1, files: context.files, codeOnly: true) }
        if count < 1 {
            out.warn("4.2 Minimum functionality — no TabView/NavigationStack found (heuristic, may be a false positive)")
        } else {
            out.pass("4.2 Minimum functionality — \(count) navigation hub(s) found")
        }
        return out.findings
    }
}

/// Screen Time API justification in the review notes (opt-in).
struct ScreentimeJustification: PrecheckRule {
    static let id = RuleID.screentimeJustification
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.layout.checkFamilyControls, context.infoPlistDeclares("NSFamilyControlsUsageDescription") else { return [] }
        let notes = context.layout.reviewPrepNotes
        if !notes.isEmpty, context.files.isFile(notes),
           SourceSearch.fileContains(#/family|screen\s?time/#, file: notes, files: context.files, ignoreCase: true) {
            out.pass("review-preparation Screen Time API — reviewer-prep justification note present")
        } else {
            out.warn("review-preparation Screen Time API in use — add a justification in your ASC App Review notes (point .reviewPrepNotes at the file). This is preparation advice; it is not a Location Services requirement.")
        }
        return out.findings
    }
}

/// 4.8 Sign in with Apple alongside third-party social login.
struct SIWAParity: PrecheckRule {
    static let id = RuleID.siwaParity
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory,
              let social = context.firstAppSource(matching: #/GIDSignIn|import GoogleSignIn|FBSDKLoginKit|FBSDKLoginManager|FacebookLogin|import Auth0|LineSDK|VKSdkAuthorization/#)
        else { return [] }
        if context.appSourcesContain(#/ASAuthorizationAppleID|SignInWithAppleButton|AppleIDProvider/#) {
            out.pass("4.8 Sign in with Apple — present alongside third-party login")
        } else {
            out.warn("4.8 Sign in with Apple — third-party social login detected (e.g. \(ScanContext.basename(social))) but no Sign in with Apple found; Apple requires an equivalent option (4.8). Some account systems are exempt — verify.")
        }
        return out.findings
    }
}

/// 3.1.1(a) external purchase links.
struct ExternalPurchaseLink: PrecheckRule {
    static let id = RuleID.externalPurchaseLink
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let start = context.hasIOSDirectory ? context.iosDirectory : "."
        let sources = context.files.grepFiles(from: [start], includes: ScanContext.sourceIncludes, includeExtraRoots: true)
        let entitlements = context.files.grepFiles(from: [start], includes: ["*.entitlements"], includeExtraRoots: true)
        let found = sources.contains { SourceSearch.fileContains(#/ExternalPurchase|ExternalPurchaseLink|ExternalPurchaseCustomLink/#, file: $0, files: context.files, codeOnly: true) }
            || entitlements.contains { SourceSearch.fileContains(#/external-purchase/#, file: $0, files: context.files) }
        if found {
            out.warn("3.1.1(a) External purchase link detected — the link may only lead to a permitted destination for that storefront (approved destinations vary by region), under a StoreKit External Purchase Link or, where permitted, Music Streaming Services entitlement; review the offering, storefront, distribution and applicable agreement before checking entitlement, disclosure and reporting duties. United States storefront links do not require these entitlements under 3.1.1(a); SDK presence alone is not a violation.")
        }
        return out.findings
    }
}

/// 5.1.2 tracking SDK without an ATT prompt (the reverse of the ATT usage check).
struct TrackingSDKNoATT: PrecheckRule {
    static let id = RuleID.trackingSDKNoATT
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard let tracking = context.firstAppSource(matching: TrackingSignals.trackingSDK) else { return [] }
        let attPresent = context.appSourcesContain(TrackingSignals.att) || context.infoPlistDeclares("NSUserTrackingUsageDescription")
        if attPresent {
            out.pass("5.1.2 Tracking SDK — present alongside an ATT prompt")
        } else {
            out.warn("5.1.2 Tracking SDK — IDFA/tracking signals detected (e.g. \(ScanContext.basename(tracking))) but no ATT prompt found; apps that track must request permission via AppTrackingTransparency (5.1.2)")
        }
        return out.findings
    }
}

/// ITSAppUsesNonExemptEncryption in Info.plist.
struct ExportCompliance: PrecheckRule {
    static let id = RuleID.exportCompliance
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let plist = context.effectiveInfoPlist
        guard plist.isAvailable else { return [] }
        if plist.has("ITSAppUsesNonExemptEncryption") {
            let source = plist.buildSettingKeys.contains("ITSAppUsesNonExemptEncryption") ? "as INFOPLIST_KEY_ITSAppUsesNonExemptEncryption" : "in Info.plist"
            out.pass("export-compliance — ITSAppUsesNonExemptEncryption set \(source)")
        } else {
            out.warn("export-compliance — Info.plist has no ITSAppUsesNonExemptEncryption; set it (true/false) to skip the App Store Connect encryption-export prompt every submission", file: context.infoPlist)
        }
        return out.findings
    }
}

/// support and privacy URLs in the listing.
struct SupportPrivacyURL: PrecheckRule {
    static let id = RuleID.supportPrivacyURL
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasStoreAssets else { return [] }
        let layout = context.layout
        let locales = layout.locales
        let support = locales.contains { LocaleMetadataParity.hasContent(context.files.url(for: "\(layout.localeMetadataDirectory($0))/support_url.txt")) }
        let privacy = locales.contains { LocaleMetadataParity.hasContent(context.files.url(for: "\(layout.localeMetadataDirectory($0))/privacy_policy_url.txt")) }
        if !locales.isEmpty {
            if !support {
                out.warn("2.3 Support URL — no non-empty support_url.txt in any locale's metadata folder; Apple requires a working support URL with developer contact info (1.5 / 2.3)")
            }
            if !privacy {
                out.warn("2.3 Privacy URL — no non-empty privacy_policy_url.txt in any locale's metadata folder; a privacy policy link is required for every app, and especially apps with accounts or in-app purchases (5.1.1(i))")
            }
        }
        let urlFiles = context.allMetadataFiles().filter { globMatch("*_url.txt", ScanContext.basename($0)) }
        let hits = Array(SourceSearch.hits(#/example\.com|localhost|\bTODO\b|\bchangeme\b/#, in: urlFiles, files: context.files, skipBinary: true).prefix(10))
        if let first = hits.first {
            out.warn("2.3 Metadata URL — placeholder URL in the store metadata (replace before submitting):", file: first.file)
            out.detail(hits.map(\.formatted).joined(separator: "\n"))
        }
        return out.findings
    }
}

/// analytics SDK with a privacy manifest that declares no collected data.
struct AnalyticsPrivacyInfoMismatch: PrecheckRule {
    static let id = RuleID.analyticsPrivacyInfoMismatch
    static let scope = RuleScope.source

    static var analyticsSDK: some SearchPattern { #/FirebaseAnalytics|import Firebase|import Amplitude|Amplitude\(|import Mixpanel|Mixpanel\.|import Sentry|SentrySDK|import Segment|SEGAnalytics|Analytics\.shared\(|import Bugsnag|Bugsnag\.|AppCenterAnalytics|import Datadog|DatadogCore|import PostHog|PostHogSDK|import Heap|HeapSwiftCore|Heap\.track|import Countly|Countly\.sharedInstance|MatomoTracker|import Smartlook|SmartlookAnalytics|import Instabug|Instabug\.start|import NewRelic|NewRelic\.start|import EmbraceIO|Embrace\.client|Embrace\.setup/# }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard let sdk = context.firstAppSource(matching: Self.analyticsSDK) else { return [] }
        let privacy = context.layout.privacyManifest
        var declared = false
        if !privacy.isEmpty, context.files.isFile(privacy) {
            if let manifest = PlistText.dictionary(privacy, files: context.files) {
                let collected = manifest["NSPrivacyCollectedDataTypes"] as? [Any] ?? []
                let domains = manifest["NSPrivacyTrackingDomains"] as? [Any] ?? []
                declared = !collected.isEmpty || domains.contains { !(($0 as? String) ?? "").isEmpty }
            } else {
                declared = SourceSearch.fileContains(#/NSPrivacyCollectedDataType</key>/#, file: privacy, files: context.files)
                    || SourceSearch.fileContains(#/NSPrivacyTrackingDomains</key>\s*<array>\s*<string>/#, file: privacy, files: context.files)
            }
        }
        if declared {
            out.pass("5.1.1 Privacy manifest — analytics SDK present and PrivacyInfo declares collected data")
        } else {
            let manifest = privacy.isEmpty ? "the app has no PrivacyInfo.xcprivacy of its own to declare collected data types or tracking domains" : "PrivacyInfo declares no collected data types or tracking domains"
            out.warn("5.1.1 Privacy manifest — analytics SDK detected (e.g. \(ScanContext.basename(sdk))) but \(manifest); verify your privacy manifest and App Privacy nutrition labels", file: privacy.isEmpty ? nil : privacy)
        }
        return out.findings
    }
}

/// placeholder text in the store listing.
struct PlaceholderMetadata: PrecheckRule {
    static let id = RuleID.placeholderMetadata
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasStoreAssets else { return [] }
        let pattern = #/lorem ipsum|Lorem ipsum|\bTODO\b|\bFIXME\b|example\.com|placeholder|insert .* here|\bchangeme\b/#
        let hits = Array(SourceSearch.hits(pattern, in: context.allMetadataFiles(), files: context.files, skipBinary: true).prefix(20))
        if let first = hits.first {
            out.warn("2.1 Metadata content — placeholder/dummy text in store metadata (looks unfinished; rejected under 2.1):", file: first.file)
            out.detail(hits.map(\.formatted).joined(separator: "\n"))
        }
        return out.findings
    }
}
