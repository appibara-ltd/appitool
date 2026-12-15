import Foundation

/// Which input a rule reads.
public enum RuleScope: String, Sendable {
    /// The repository (`--source`).
    case source
    /// A built `.ipa`, `.app` or `.xcarchive` (`--path`).
    case artifact
    /// The store listing review (`--metadata`).
    case metadata
}

/// Everything a rule may read, built once per run and shared by every rule.
public struct ScanContext: Sendable {
    public let files: FileIndex
    public let config: PrecheckConfig
    public let layout: Layout
    public let framework: FrameworkDetection
    public let suppressor: Suppressor
    /// Runtime provenance, set only by the runtime tier.
    public let runtimeTarget: String?
    public let buildConfig: String?
    /// Checks that could not run and have no finding of their own; read into `coverage_sections`.
    public let coverage: CoverageGaps
    /// The built `.ipa`, `.app` or `.xcarchive` to inspect (`--path`), if any.
    public let artifact: ArtifactInput?
    /// The time checks compare dates with (provisioning profile expiry).
    public let now: Date
    /// The artifact checks' records, when the caller ran them ahead (with revocation lookups).
    public let artifactRecords: [ArtifactReview.Record]?
    /// The built-app text checks' records, when the caller ran them ahead.
    public let artifactTextRecords: [ArtifactReview.Record]?
    /// The store listing review's inputs (`--metadata`); nil skips the review.
    public let metadataReview: MetadataReview.Inputs?
    /// The store listing review's records, when the caller ran it ahead (with URL checks).
    public let metadataRecords: [MetadataReview.Record]?
    /// Apple's commonly used SDKs, from the code rules; empty when none were given.
    public let commonlyUsedSDKs: CommonlyUsedSDKs
    /// Apple's system fonts list, from the code rules; empty when none was given.
    public let appleFonts: AppleSystemFonts

    public init(
        files: FileIndex,
        config: PrecheckConfig,
        layout: Layout,
        framework: FrameworkDetection,
        suppressor: Suppressor,
        runtimeTarget: String? = nil,
        buildConfig: String? = nil,
        coverage: CoverageGaps = CoverageGaps(),
        artifact: ArtifactInput? = nil,
        now: Date = Date(),
        artifactRecords: [ArtifactReview.Record]? = nil,
        artifactTextRecords: [ArtifactReview.Record]? = nil,
        metadataReview: MetadataReview.Inputs? = nil,
        metadataRecords: [MetadataReview.Record]? = nil,
        commonlyUsedSDKs: CommonlyUsedSDKs = CommonlyUsedSDKs(),
        appleFonts: AppleSystemFonts = AppleSystemFonts()
    ) {
        self.commonlyUsedSDKs = commonlyUsedSDKs
        self.appleFonts = appleFonts
        self.files = files
        self.config = config
        self.layout = layout
        self.framework = framework
        self.suppressor = suppressor
        self.runtimeTarget = runtimeTarget
        self.buildConfig = buildConfig
        self.coverage = coverage
        self.artifact = artifact
        self.now = now
        self.artifactRecords = artifactRecords
        self.artifactTextRecords = artifactTextRecords
        self.metadataReview = metadataReview
        self.metadataRecords = metadataRecords
    }
}

/// One check. A rule reads the shared context and returns its findings in the order it made them.
public protocol PrecheckRule: Sendable {
    static var id: RuleID { get }
    static var scope: RuleScope { get }
    func evaluate(_ context: ScanContext) -> [Finding]
}

extension PrecheckRule {
    public static var section: Int? { id.section }
    public static var evidence: EvidenceClass? { id.evidence }
    public static var confidence: Confidence? { id.confidence }

    /// A fresh output bound to this rule.
    public func output(_ context: ScanContext) -> RuleOutput {
        RuleOutput(rule: Self.id.rawValue, context: context)
    }
}

/// Collects one rule's findings: `fail`, `warn`, `pass` and `skip` add a finding, `detail` adds
/// evidence lines to the last one, and the overrides change how the next findings are classified.
public struct RuleOutput {
    public private(set) var rule: String
    public let context: ScanContext
    public private(set) var findings: [Finding] = []
    /// Overrides the rule's evidence class for the next findings.
    public var evidenceOverride: EvidenceClass?
    /// Overrides the rule's confidence for the next findings.
    public var confidenceOverride: Confidence?

    public init(rule: String, context: ScanContext) {
        self.rule = rule
        self.context = context
    }

    /// Switches the rule id and clears both overrides.
    public mutating func setRule(_ id: String) {
        rule = id
        evidenceOverride = nil
        confidenceOverride = nil
    }

    public mutating func fail(_ message: String, file: String? = nil, line: Int? = nil) {
        emit(.fail, message, file: file, line: line)
    }

    public mutating func warn(_ message: String, file: String? = nil, line: Int? = nil) {
        emit(.warn, message, file: file, line: line)
    }

    public mutating func pass(_ message: String, file: String? = nil, line: Int? = nil) {
        emit(.pass, message, file: file, line: line)
    }

    /// A check that could not run. It carries no evidence and never moves the verdict.
    public mutating func skip(_ message: String, file: String? = nil, line: Int? = nil) {
        emit(.skip, message, file: file, line: line)
    }

    /// Indented evidence under the previous finding.
    public mutating func detail(_ text: String) {
        guard !findings.isEmpty else { return }
        var lines = text.lineSlices().map(String.init)
        while lines.last == "" { lines.removeLast() }
        findings[findings.count - 1].detail += lines
    }

    private mutating func emit(_ severity: Severity, _ message: String, file: String?, line: Int?) {
        let catalogued = RuleID(rawValue: rule)
        let evidence = evidenceOverride ?? catalogued?.evidence
        let confidence = confidenceOverride ?? catalogued?.confidence
        let carriesMessage = severity == .fail || severity == .warn
        let reason = context.suppressor.reason(rule: rule, file: file, line: line, message: carriesMessage ? message : nil)
        findings.append(Finding(
            ruleID: rule,
            severity: severity,
            message: message,
            file: file,
            line: line,
            evidence: evidence,
            confidence: confidence,
            buildConfig: context.buildConfig,
            runtimeTarget: context.runtimeTarget,
            suppressionReason: reason
        ))
    }
}

/// Every rule, in the order the report lists them.
public enum RuleRegistry {
    /// Repository rules, with the gap records first.
    public static let source: [any PrecheckRule] = [
        StoreListingGap(),
        FrameworkGap(),
        PrivacyManifestParity(),
        VendoredSDKPrivacy(),
        CommonlyUsedSDKPrivacy(),
        AppleFontBundled(),
        UsageDescriptionCrosscheck(),
        ATTUsage(),
        CompetitorMentions(),
        MetadataCharLimits(),
        LocaleMetadataParity(),
        ScreenshotsPerLocale(),
        ScreenshotDimensions(),
        SubscriptionChecks(),           // in-app purchase detection and the subscription checks behind it
        PrivateAPI(),
        MinFunctionalityNav(),
        ScreentimeJustification(),
        SIWAParity(),
        ExternalPurchaseLink(),
        TrackingSDKNoATT(),
        ExportCompliance(),
        SupportPrivacyURL(),
        AnalyticsPrivacyInfoMismatch(),
        PlaceholderMetadata(),
        ThirdpartyPaymentSDK(),
        UGCNoModeration(),
        ATSArbitraryLoads(),
        ApplePayRecurringDisclosure(),
        CustomReviewPrompt(),
        MisleadingMarketing(),
        KidsWording(),
        KeyboardFullAccess(),
        HealthICloudSync(),
        VPNNetworkExtension(),
        DemoAccount(),
        ExecutableCodeDownload(),
        BackgroundModesUnused(),
        CryptoWalletMining(),
        WebviewWrapper(),
        RemoteDesktop(),
        SafariExtension(),
        AccountNoDelete(),
        KidsAdsAnalytics(),
        RealmoneyGambling(),
        MDM(),
        PermissionPrimingCTA(),
        PaywallTrialEmphasis(),
        MetadataPricingLanguage(),
        GenericPurposeString(),
        AIProviderConsent(),
        PaywallUrgency(),
        RatingSentimentFilter(),
        ForcedLogin(),
        PushMarketingOptout(),
        XcodeSDKRequirement(),
        SaturatedCategory(),
        IPv4Literal(),
        StaticGuidelineChecks(),
    ]
    /// Built-app rules.
    public static let artifact: [any PrecheckRule] = [
        ArtifactChecks(),
        BundleTextChecks(),
    ]
    /// Store listing review rules (`--metadata`).
    public static let metadata: [any PrecheckRule] = [
        MetadataChecks(),
    ]

    /// Runs rules concurrently and returns their records in registry order.
    public static func evaluate(_ rules: [any PrecheckRule], context: ScanContext) -> [Finding] {
        guard !rules.isEmpty else { return [] }
        let results = ResultSlots(count: rules.count)
        DispatchQueue.concurrentPerform(iterations: rules.count) { index in
            results.set(index, rules[index].evaluate(context))
        }
        return results.all.flatMap { $0 }
    }
}

private final class ResultSlots: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [[Finding]]

    init(count: Int) {
        slots = Array(repeating: [], count: count)
    }

    func set(_ index: Int, _ findings: [Finding]) {
        lock.lock()
        defer { lock.unlock() }
        slots[index] = findings
    }

    var all: [[Finding]] {
        lock.lock()
        defer { lock.unlock() }
        return slots
    }
}
