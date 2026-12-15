import Foundation

/// Stable rule ids. The first 127 cases are the catalogued checks, in report order; the rest are
/// gap records, which report a check that could not run.
public enum RuleID: String, Sendable, CaseIterable {
    // Repository checks
    case privacyManifestParity = "privacy-manifest-parity"
    case usageDescriptionCrosscheck = "usage-description-crosscheck"
    case attUsage = "att-usage"
    case competitorMentions = "competitor-mentions"
    case metadataCharLimits = "metadata-char-limits"
    case localeMetadataParity = "locale-metadata-parity"
    case screenshotsPerLocale = "screenshots-per-locale"
    case trialDisclosure = "trial-disclosure"
    case autorenewDisclosure = "autorenew-disclosure"
    case subscriptionLinksRestore = "subscription-links-restore"
    case privateAPI = "private-api"
    case minFunctionalityNav = "min-functionality-nav"
    case screentimeJustification = "screentime-justification"
    case siwaParity = "siwa-parity"
    case externalPurchaseLink = "external-purchase-link"
    case trackingSDKNoATT = "tracking-sdk-no-att"
    case exportCompliance = "export-compliance"
    case supportPrivacyURL = "support-privacy-url"
    case analyticsPrivacyInfoMismatch = "analytics-privacyinfo-mismatch"
    case placeholderMetadata = "placeholder-metadata"
    case thirdpartyPaymentSDK = "thirdparty-payment-sdk"
    case ugcNoModeration = "ugc-no-moderation"
    case atsArbitraryLoads = "ats-arbitrary-loads"
    case applepayRecurringDisclosure = "applepay-recurring-disclosure"
    case customReviewPrompt = "custom-review-prompt"
    case misleadingMarketing = "misleading-marketing"
    case kidsWording = "kids-wording"
    case keyboardFullAccess = "keyboard-full-access"
    case healthICloudSync = "health-icloud-sync"
    case vpnNetworkExtension = "vpn-networkextension"
    case demoAccount = "demo-account"
    case executableCodeDownload = "executable-code-download"
    case backgroundModesUnused = "background-modes-unused"
    case cryptoWalletMining = "crypto-wallet-mining"
    case webviewWrapper = "webview-wrapper"
    case remoteDesktop = "remote-desktop"
    case safariExtension = "safari-extension"
    case accountNoDelete = "account-no-delete"
    case kidsAdsAnalytics = "kids-ads-analytics"
    case realmoneyGambling = "realmoney-gambling"
    case mdm = "mdm"
    case screenshotDimensions = "screenshot-dimensions"
    case permissionPrimingCTA = "permission-priming-cta"
    case paywallTrialEmphasis = "paywall-trial-emphasis"
    case metadataPricingLanguage = "metadata-pricing-language"
    case genericPurposeString = "generic-purpose-string"
    case aiProviderConsent = "ai-provider-consent"
    case paywallUrgency = "paywall-urgency"
    case ratingSentimentFilter = "rating-sentiment-filter"
    case forcedLogin = "forced-login"
    case pushMarketingOptout = "push-marketing-optout"
    case xcodeSDKRequirement = "xcode-sdk-requirement"
    case subscriptionEULAMetadata = "subscription-eula-metadata"
    case saturatedCategory = "saturated-category"
    case ipv4Literal = "ipv4-literal"
    // Guideline checks over sources, resources and metadata
    case releaseNotesSpecificity = "release-notes-specificity"
    case deviceRestartInstructions = "device-restart-instructions"
    case browserEngine = "browser-engine"
    case intentHandlerParity = "intent-handler-parity"
    case callFilterControls = "call-filter-controls"
    case faceAuthentication = "face-authentication"
    case documentBrowserAccess = "document-browser-access"
    case extensionBundleParity = "extension-bundle-parity"
    case matterExtension = "matter-extension"
    case extensionAdvertising = "extension-advertising"
    case arIntegrationDepth = "ar-integration-depth"
    case companionAppRequired = "companion-app-required"
    case gameCenterIDSharing = "game-center-id-sharing"
    case metadataEmoji = "metadata-emoji"
    case miniappNativeBridge = "miniapp-native-bridge"
    case appleEndorsementClaims = "apple-endorsement-claims"
    case reviewMode = "review-mode"
    case sharedLocationDescriptor = "shared-location-descriptor"
    case datingAgeDescriptor = "dating-age-descriptor"
    case onDemandResources = "on-demand-resources"
    case requiredDeviceCapabilities = "required-device-capabilities"
    case reviewNotesCompleteness = "review-notes-completeness"
    // Built-app checks
    case artifactEntitlements = "artifact-entitlements"
    case artifactReasonAPI = "artifact-reason-api"
    case artifactPrivateAPI = "artifact-private-api"
    case artifactURLSchemes = "artifact-url-schemes"
    case artifactATS = "artifact-ats"
    case artifactSDK = "artifact-sdk"
    case artifactEmbeddedSDK = "artifact-embedded-sdk"
    case artifactExecutableLoading = "artifact-executable-loading"
    case artifactDebug = "artifact-debug"
    // Store listing review (`--metadata`)
    case metaAgeRating = "meta-age-rating"
    case metaReviewNotes = "meta-review-notes"
    case metaDemoAccount = "meta-demo-account"
    case metaIAPReviewNotes = "meta-iap-review-notes"
    case metaIAPScreenshot = "meta-iap-screenshot"
    case metaPrivacyURL = "meta-privacy-url"
    case metaSupportURL = "meta-support-url"
    case metaCategory = "meta-category"
    case metaPrice = "meta-price"
    case metaStorefront = "meta-storefront"
    case metaScreenshots = "meta-screenshots"
    // Built-app text checks (`--path`)
    case purposeStringEmpty = "purpose-string-empty"
    case bannedContentTerms = "banned-content-terms"
    case otaUpdatesEnabled = "ota-updates-enabled"
    case remoteFeatureSwitch = "remote-feature-switch"
    case debugMenuInProd = "debug-menu-in-prod"
    // Store listing text checks (`--metadata`)
    case eulaLinkMissing = "eula-link-missing"
    case thirdPartyAIBrandInMetadata = "third-party-ai-brand-in-metadata"
    case openIssueOnApp = "open-issue-on-app"
    // The code checker's own checks (`--code-rules`)
    case redeemCodeOutsideIAP = "redeem-code-outside-iap"
    case paywallCloseDelayed = "paywall-close-delayed"
    case purchaseWithoutDeliberateTap = "purchase-without-deliberate-tap"
    case ratingPageWithoutAction = "rating-page-without-action"
    case ratingPromptFirstSession = "rating-prompt-first-session"
    case credentialsToThirdParties = "credentials-to-third-parties"
    case paywallPriceProminence = "paywall-price-prominence"
    case purchasePromptAfterDecline = "purchase-prompt-after-decline"
    // The code checker's build-configuration checks (`--code-rules`); they
    // speak only when they find something
    case configPushDevelopment = "config-push-development"
    case configVersionMismatch = "config-version-mismatch"
    case configExpoDefaultPermissionText = "config-expo-default-permission-text"
    case configATSUnusedException = "config-ats-unused-exception"
    case configRemoteKeysUnread = "config-remote-keys-unread"
    case configAdAttribution = "config-ad-attribution"
    case configIPadNative = "config-ipad-native"
    case configAppleBrandingPurchase = "config-apple-branding-purchase"
    case configBackgroundAudioUnused = "config-background-audio-unused"
    // The repository's git history (`--gitleaks-report`)
    case credentialsInHistory = "credentials-in-history"
    // Frameworks committed to the repository
    case vendoredSDKPrivacy = "vendored-sdk-privacy"
    // SDKs on Apple's list of commonly used SDKs
    case commonlyUsedSDKPrivacy = "commonly-used-sdk-privacy"
    // Fonts Apple designs, bundled with the app (ITMS-91182)
    case appleFontBundled = "apple-font-bundled"
    case artifactAppleFont = "artifact-apple-font"
    // Gap records
    case storeListingNotAudited = "store-listing-not-audited"
    case frameworkNotAudited = "framework-not-audited"
    case modularChecksNotAudited = "modular-checks-not-audited"
    case sourceInputsNotAudited = "source-inputs-not-audited"
    case metadataEmojiIconNotAudited = "metadata-emoji-icon-not-audited"
    case runtimeNotAudited = "runtime-not-audited"
    case codeChecksNotAudited = "code-checks-not-audited"
    case codeBudgetNotAudited = "code-budget-not-audited"

    /// The number of catalogued checks.
    public static let catalogueCount = 127

    /// Catalogued rules in order, optionally up to a position (1-based).
    public static func catalogue(through lastSection: Int? = nil) -> [RuleID] {
        let limit = min(lastSection ?? catalogueCount, catalogueCount)
        return Array(allCases.prefix(max(0, limit)))
    }

    /// Position in the catalogue (1–127), or nil for a gap record.
    public var section: Int? {
        guard let index = Self.allCases.firstIndex(of: self), index < Self.catalogueCount else { return nil }
        return index + 1
    }

    /// An id ending in `-not-audited` names a gap, not a check.
    public static func isGapRecord(_ id: String) -> Bool {
        id.hasSuffix("-not-audited")
    }

    /// Ids accepted in `.compliance-ignore`: any catalogued rule or gap record.
    public static func isSuppressible(_ id: String) -> Bool {
        if isGapRecord(id) { return true }
        guard let rule = RuleID(rawValue: id) else { return false }
        return rule.section != nil
    }

    /// The input the rule reads. Nil for gap records.
    public var evidence: EvidenceClass? {
        if section == nil { return nil }
        switch self {
        case .releaseNotesSpecificity, .appleEndorsementClaims, .datingAgeDescriptor, .reviewNotesCompleteness,
             .competitorMentions, .metadataCharLimits, .localeMetadataParity,
             .subscriptionEULAMetadata, .supportPrivacyURL, .placeholderMetadata,
             .misleadingMarketing, .kidsWording, .kidsAdsAnalytics, .realmoneyGambling,
             .metadataPricingLanguage, .saturatedCategory,
             .metaAgeRating, .metaReviewNotes, .metaDemoAccount, .metaIAPReviewNotes, .metaIAPScreenshot,
             .metaPrivacyURL, .metaSupportURL, .metaCategory, .metaPrice, .metaStorefront, .metaScreenshots,
             .eulaLinkMissing, .thirdPartyAIBrandInMetadata, .openIssueOnApp:
            return .metadata
        case .requiredDeviceCapabilities, .screentimeJustification, .exportCompliance, .atsArbitraryLoads,
             .keyboardFullAccess, .backgroundModesUnused, .safariExtension, .genericPurposeString:
            return .manifest
        case .metadataEmoji, .screenshotsPerLocale, .screenshotDimensions, .trialDisclosure, .autorenewDisclosure,
             .appleFontBundled:
            return .resource
        case .xcodeSDKRequirement:
            return .buildSetting
        case .artifactEntitlements, .artifactReasonAPI, .artifactPrivateAPI, .artifactURLSchemes, .artifactATS,
             .artifactSDK, .artifactEmbeddedSDK, .artifactExecutableLoading, .artifactDebug, .artifactAppleFont,
             .purposeStringEmpty, .bannedContentTerms, .otaUpdatesEnabled, .remoteFeatureSwitch, .debugMenuInProd:
            return .artifact
        default:
            return .source
        }
    }

    /// How deterministic the rule is. Nil for gap records.
    public var confidence: Confidence? {
        guard let section else { return nil }
        if (56...77).contains(section) { return .judgmentCall }
        switch self {
        case .artifactPrivateAPI:
            return .reviewRisk
        case .artifactEntitlements, .artifactReasonAPI, .artifactURLSchemes, .artifactATS,
             .artifactSDK, .artifactEmbeddedSDK, .artifactExecutableLoading, .artifactDebug:
            return .judgmentCall
        case .usageDescriptionCrosscheck, .privacyManifestParity, .attUsage, .privateAPI,
             .metadataCharLimits, .localeMetadataParity, .screenshotsPerLocale,
             .screenshotDimensions, .supportPrivacyURL, .xcodeSDKRequirement, .purposeStringEmpty,
             .appleFontBundled, .artifactAppleFont:
            return .validatorBlocking
        case .competitorMentions, .subscriptionLinksRestore, .subscriptionEULAMetadata,
             .screentimeJustification, .siwaParity, .externalPurchaseLink, .trackingSDKNoATT,
             .analyticsPrivacyInfoMismatch, .placeholderMetadata, .thirdpartyPaymentSDK,
             .ugcNoModeration, .atsArbitraryLoads, .applepayRecurringDisclosure,
             .customReviewPrompt, .misleadingMarketing, .kidsWording, .keyboardFullAccess,
             .healthICloudSync, .vpnNetworkExtension, .demoAccount, .executableCodeDownload,
             .backgroundModesUnused, .safariExtension, .accountNoDelete,
             .kidsAdsAnalytics, .realmoneyGambling, .trialDisclosure, .autorenewDisclosure,
             .ipv4Literal, .bannedContentTerms, .otaUpdatesEnabled, .eulaLinkMissing,
             .thirdPartyAIBrandInMetadata, .openIssueOnApp:
            return .reviewRisk
        default:
            return .judgmentCall
        }
    }

    /// Catalogued rules in one evidence class, in order.
    public static func rules(withEvidence evidence: EvidenceClass, through lastSection: Int? = nil) -> [RuleID] {
        catalogue(through: lastSection).filter { $0.evidence == evidence }
    }
}
