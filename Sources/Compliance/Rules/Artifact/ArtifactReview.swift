import Foundation
import X509

/// Nine read-only checks on a built `.app`, `.ipa` or `.xcarchive`. Nothing is executed: the
/// Mach-O files, code signatures, provisioning profiles and property lists are parsed directly,
/// without `codesign`, `otool`, `nm` or `security`.
public enum ArtifactReview {
    public enum Status: String, Sendable {
        case pass = "PASS"
        case finding = "FINDING"
        case needsReview = "NEEDS_REVIEW"
        case skip = "SKIP"
        case notRun = "NOT_RUN"
    }

    public struct Record: Sendable, Equatable {
        public let check: RuleID
        public let status: Status
        public let reason: String
        public let evidence: [String]

        public init(_ check: RuleID, _ status: Status, _ reason: String, _ evidence: [String] = []) {
            self.check = check
            self.status = status
            self.reason = reason
            self.evidence = evidence
        }
    }

    /// The checks, in report order.
    public static let checks: [RuleID] = [
        .artifactEntitlements, .artifactReasonAPI, .artifactPrivateAPI,
        .artifactURLSchemes, .artifactATS, .artifactSDK,
        .artifactEmbeddedSDK, .artifactExecutableLoading, .artifactDebug, .artifactAppleFont,
    ]

    /// Signing evidence for one bundle (the app or an embedded framework).
    public struct Signing: Sendable {
        public let bundle: String
        public let status: CodeSignatureVerifier.Status
        public let profileIssues: [String]
        public let gaps: [String]
    }

    /// Whether a signing certificate has been revoked, as an injected lookup found it.
    public enum RevocationStatus: Sendable, Equatable {
        case good
        case revoked(String)
        /// The lookup could not decide (responder unreachable, no credentials…).
        case unknown(String)
    }

    /// Checks a signing chain (leaf first, anchor last) for revocation. Supplied by the caller,
    /// so this target makes no network calls of its own.
    public typealias RevocationCheck = @Sendable (_ chain: [Certificate]) async -> RevocationStatus

    /// The checks' records, and things worth telling the user that are not findings.
    public struct Outcome: Sendable {
        public let records: [Record]
        public let notices: [String]
        /// The inspected app's `CFBundleIdentifier`, when its Info.plist was readable.
        public let bundleIdentifier: String?
        /// The built-app text checks (`BundleTextReview.checks`).
        public let textRecords: [Record]
        /// Signs of a login in the app, for the store listing review's demo account check.
        public let login: BundleTextReview.LoginSignal?

        public init(
            records: [Record],
            notices: [String],
            bundleIdentifier: String? = nil,
            textRecords: [Record] = [],
            login: BundleTextReview.LoginSignal? = nil
        ) {
            self.records = records
            self.notices = notices
            self.bundleIdentifier = bundleIdentifier
            self.textRecords = textRecords
            self.login = login
        }
    }

    /// Each code bundle's signature verification, by path relative to the app ("" for the app).
    typealias Verifications = [String: CodeSignatureVerifier.Result]

    /// Runs every check on the artifact at `path`, without revocation lookups. An IPA is
    /// unpacked into a private scratch directory that is removed before returning.
    public static func run(path: URL?, now: Date = Date(), anchors: TrustAnchors = .apple) -> [Record] {
        outcome(path: path, now: now, anchors: anchors).records
    }

    /// As `run`, also returning the app's bundle identifier, the built-app text checks (`terms` is the
    /// rulebook's banned-content word list) and the login signal.
    public static func outcome(path: URL?, now: Date = Date(), anchors: TrustAnchors = .apple, terms: [String]? = nil,
                               commonlyUsedSDKs: CommonlyUsedSDKs = CommonlyUsedSDKs(), appleFonts: AppleSystemFonts = AppleSystemFonts()) -> Outcome {
        let fm = FileManager.default
        let scratch = makeScratch()
        defer { try? fm.removeItem(at: scratch) }

        let selection = ArtifactBundle.select(path, scratch: scratch)
        guard let app = selection.app else {
            return notRun(selection.gap)
        }
        let verifications = verifyAll(app, anchors: anchors, now: now)
        let records = inspect(app, signatures: signingEvidence(app, verifications: verifications, now: now, anchors: anchors), verifications: verifications,
                              commonlyUsedSDKs: commonlyUsedSDKs, appleFonts: appleFonts)
        let text = BundleTextReview.review(app, records: records, terms: terms)
        return Outcome(records: text.records, notices: [], bundleIdentifier: bundleIdentifier(app), textRecords: text.textRecords, login: text.login)
    }

    /// Every check not run, for the same reason.
    static func notRun(_ reason: String) -> Outcome {
        Outcome(
            records: checks.map { Record($0, .notRun, reason) },
            notices: [],
            textRecords: BundleTextReview.checks.map { Record($0, .notRun, reason) }
        )
    }

    static func bundleIdentifier(_ app: URL) -> String? {
        ArtifactBundle.info(app)?["CFBundleIdentifier"] as? String
    }

    /// Runs every check, first asking `revocation` about each distinct signing certificate.
    /// A revoked certificate makes its bundles' signatures invalid; an undecided lookup becomes a notice.
    public static func review(path: URL?, now: Date = Date(), anchors: TrustAnchors = .apple, revocation: RevocationCheck?, terms: [String]? = nil,
                              commonlyUsedSDKs: CommonlyUsedSDKs = CommonlyUsedSDKs(), appleFonts: AppleSystemFonts = AppleSystemFonts()) async -> Outcome {
        let fm = FileManager.default
        let scratch = makeScratch()
        defer { try? fm.removeItem(at: scratch) }

        let selection = ArtifactBundle.select(path, scratch: scratch)
        guard let app = selection.app else {
            return notRun(selection.gap)
        }
        var verifications = verifyAll(app, anchors: anchors, now: now)
        var notices: [String] = []
        if let revocation {
            var cache: [Certificate: RevocationStatus] = [:]
            for relative in ArtifactBundle.codeBundles(app) {
                // Only chains that end at a trusted (Apple) root are looked up: a self-signed
                // chain's certificates name whatever responder URL their author chose.
                guard let result = verifications[relative], result.status != .invalid,
                      let trust = result.trust, trust.anchoredToApple, let leaf = trust.leaf else { continue }
                let status: RevocationStatus
                if let cached = cache[leaf] {
                    status = cached
                } else {
                    status = await revocation(trust.chain)
                    cache[leaf] = status
                    if case .unknown(let reason) = status {
                        notices.append("Revocation of the signing certificate of \(relative.isEmpty ? "the app" : relative) was not confirmed: \(reason)")
                    }
                }
                if case .revoked(let reason) = status {
                    verifications[relative] = CodeSignatureVerifier.Result(
                        status: .invalid,
                        problems: ["CSSMERR_TP_CERT_REVOKED: \(reason)"],
                        signature: result.signature,
                        trust: trust
                    )
                }
            }
        }
        let records = inspect(app, signatures: signingEvidence(app, verifications: verifications, now: now, anchors: anchors), verifications: verifications,
                              commonlyUsedSDKs: commonlyUsedSDKs, appleFonts: appleFonts)
        let text = BundleTextReview.review(app, records: records, terms: terms)
        return Outcome(records: text.records, notices: notices, bundleIdentifier: bundleIdentifier(app), textRecords: text.textRecords, login: text.login)
    }

    static func makeScratch() -> URL {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("appitool-precheck-artifact-\(UUID().uuidString)")
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        return scratch
    }

    static func verifyAll(_ app: URL, anchors: TrustAnchors, now: Date) -> Verifications {
        var results: Verifications = [:]
        var cache: [String: CodeSignatureVerifier.Result] = [:]
        for relative in ArtifactBundle.codeBundles(app) {
            results[relative] = CodeSignatureVerifier.verify(
                bundle: ArtifactBundle.url(app, relative), anchors: anchors, now: now, cache: &cache
            )
        }
        return results
    }

    // MARK: inspect

    static func inspect(_ app: URL, signatures: [Signing], verifications: Verifications, commonlyUsedSDKs: CommonlyUsedSDKs = CommonlyUsedSDKs(),
                        appleFonts: AppleSystemFonts = AppleSystemFonts()) -> [Record] {
        guard let info = ArtifactBundle.info(app) else {
            return checks.map { Record($0, .skip, "App Info.plist is absent or unreadable") }
        }
        let binary = ArtifactBundle.executable(app, info: info)
        var records: [Record] = []
        var mainEntitlements: [String: Any]?
        for (relative, signed) in zip(ArtifactBundle.codeBundles(app), signatures) {
            if BundlePath.suffix(relative.split(separator: "/").last.map(String.init) ?? relative) == ".framework" { continue }
            let bundle = ArtifactBundle.url(app, relative)
            guard let bundleInfo = ArtifactBundle.info(bundle) else {
                records.append(Record(.artifactEntitlements, .skip, "Bundle Info.plist unavailable"))
                continue
            }
            var (entitlements, error) = readEntitlements(bundle, verification: verifications[relative])
            if signed.status != .verified {
                entitlements = nil
                error = "Signature unavailable or invalid; entitlement inspection cannot establish signed consistency"
            }
            if relative.isEmpty { mainEntitlements = entitlements }
            var row = reviewEntitlements(info: bundleInfo, entitlements: entitlements, error: error,
                                         binary: ArtifactBundle.executable(bundle, info: bundleInfo))
            if !signed.profileIssues.isEmpty {
                row = Record(.artifactEntitlements, .needsReview, "Decoded provisioning profile and signed entitlement mismatch",
                             row.evidence + signed.profileIssues)
            }
            records.append(Record(row.check, row.status, row.reason, row.evidence.map { signed.bundle + ": " + $0 }))
        }
        let issues = records.filter { $0.status == .needsReview }.flatMap(\.evidence)
        let gaps = records.filter { $0.status == .skip }.map(\.reason)
        let combined: Record
        if !issues.isEmpty {
            combined = Record(.artifactEntitlements, .needsReview, "App/extension entitlement or profile mismatch requires review", issues + gaps)
        } else if !gaps.isEmpty {
            combined = Record(.artifactEntitlements, .skip, "App/extension signed entitlement inspection incomplete", gaps)
        } else {
            combined = Record(.artifactEntitlements, .pass, "No checked app/extension entitlement or decoded profile mismatch observed")
        }
        return [
            combined,
            reviewReasons(app, binary: binary),
            reviewPrivate(app, binary: binary),
            reviewSchemes(info),
            reviewATS(info),
            reviewSDK(info),
            commonlyUsedSDKs.isEmpty
                ? reviewFrameworks(app, info: info, verifications: verifications)
                : reviewFrameworks(app, info: info, verifications: verifications, listed: commonlyUsedSDKs),
            reviewLoading(binary),
            reviewDebug(app, entitlements: mainEntitlements),
            reviewFonts(app, appleFonts: appleFonts),
        ]
    }

    // MARK: Entitlements

    /// The signed entitlements (`codesign -d --entitlements :-`), reusing an already-parsed signature when supplied.
    static func readEntitlements(_ bundle: URL, verification: CodeSignatureVerifier.Result? = nil) -> ([String: Any]?, String) {
        let parsedSignature: CodeSignature?
        if let verification {
            parsedSignature = verification.signature
        } else {
            let layout = CodeSignatureVerifier.Layout.of(bundle)
            parsedSignature = layout.executable.flatMap(MachO.init(url:)).flatMap(CodeSignature.read)
        }
        guard let signature = parsedSignature else {
            return (nil, "Code-signing entitlements unavailable; signature not verified")
        }
        guard let xml = signature.entitlementsXML, !xml.isEmpty else {
            return (nil, "No readable code-signing entitlements (unsigned simulator app or invalid signature)")
        }
        guard let value = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil) else {
            return (nil, "Could not parse code-signing entitlements")
        }
        return (value as? [String: Any], "")
    }

    static func reviewEntitlements(info: [String: Any], entitlements: [String: Any]?, error: String, binary: URL?) -> Record {
        guard let entitlements else { return Record(.artifactEntitlements, .skip, error) }
        var issues: [String] = []
        let truthy = StaticInputs.truthy
        if truthy(entitlements["com.apple.developer.healthkit"]),
           !["NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription"].contains(where: { truthy(info[$0]) }) {
            issues.append("HealthKit entitlement without Health usage description")
        }
        let modes = truthy(info["UIBackgroundModes"]) ? info["UIBackgroundModes"] : nil
        if plistContains(modes, "remote-notification"), !truthy(entitlements["aps-environment"]) {
            issues.append("remote-notification background mode without aps-environment entitlement")
        }
        if let domains = entitlements["com.apple.developer.associated-domains"], truthy(domains),
           PlistValue.kind(domains) != .array {
            issues.append("associated-domains entitlement is malformed")
        }
        if let binary, let data = try? Data(contentsOf: binary, options: .alwaysMapped) {
            if data.range(of: Data("HKHealthStore".utf8)) != nil, !truthy(entitlements["com.apple.developer.healthkit"]) {
                issues.append("HealthKit symbol without HealthKit entitlement")
            }
            if data.range(of: Data("registerForRemoteNotifications".utf8)) != nil, !truthy(entitlements["aps-environment"]) {
                issues.append("push registration symbol without aps-environment entitlement")
            }
        }
        if !issues.isEmpty {
            return Record(.artifactEntitlements, .needsReview, "Entitlements and Info.plist need reconciliation", issues)
        }
        return Record(.artifactEntitlements, .pass, "No checked entitlement/Info.plist mismatch observed")
    }

    /// True when a property list value holds `needle`: as an array item, a dictionary key, or a substring.
    static func plistContains(_ container: Any?, _ needle: String) -> Bool {
        guard let container else { return false }
        if PlistValue.kind(container) == .string, let text = container as? String { return text.contains(needle) }
        if let array = container as? [Any] {
            return array.contains { PlistValue.kind($0) == .string && ($0 as? String) == needle }
        }
        if let dictionary = container as? [String: Any] { return dictionary[needle] != nil }
        return false
    }

    // MARK: Required-reason APIs

    /// Identifiers checked against Apple's required-reason API documentation, 2026-09-27.
    static let approvedReasons: [String: Set<String>] = [
        "NSPrivacyAccessedAPICategoryFileTimestamp": ["DDA9.1", "C617.1", "3B52.1", "0A2A.1"],
        "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1", "8FFB.1", "3D61.1"],
        "NSPrivacyAccessedAPICategoryDiskSpace": ["85F4.1", "E174.1", "7D9E.1", "B728.1"],
        "NSPrivacyAccessedAPICategoryActiveKeyboards": ["3EC4.1", "54BD.1"],
        "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1", "1C8F.1", "C56D.1", "AC6B.1"],
    ]

    struct ReasonSignature: Sendable {
        let category: String
        let undefined: [String]
        let selectors: [String]
        let classes: [String]
    }

    static let reasonSignatures: [ReasonSignature] = [
        ReasonSignature(
            category: "NSPrivacyAccessedAPICategoryFileTimestamp",
            undefined: ["_stat", "_fstat", "_lstat", "_fstatat", "_getattrlist"],
            selectors: ["fileCreationDate", "fileModificationDate", "attributesOfItemAtPath:error:"],
            classes: []
        ),
        ReasonSignature(
            category: "NSPrivacyAccessedAPICategoryDiskSpace",
            undefined: ["_statfs", "_fstatfs", "_statvfs", "_fstatvfs"],
            selectors: [],
            classes: []
        ),
        ReasonSignature(
            category: "NSPrivacyAccessedAPICategoryUserDefaults",
            undefined: ["_OBJC_CLASS_$_NSUserDefaults"],
            selectors: [],
            classes: ["NSUserDefaults"]
        ),
        ReasonSignature(
            category: "NSPrivacyAccessedAPICategorySystemBootTime",
            undefined: ["_mach_absolute_time"],
            selectors: ["systemUptime"],
            classes: []
        ),
        ReasonSignature(
            category: "NSPrivacyAccessedAPICategoryActiveKeyboards",
            undefined: ["_OBJC_CLASS_$_UITextInputMode"],
            selectors: ["activeInputModes"],
            classes: ["UITextInputMode"]
        ),
    ]

    /// `nm -u` output for every architecture, or nil when the file is not Mach-O.
    static func undefinedSymbols(_ binary: URL) -> String? {
        guard let macho = MachO(url: binary) else { return nil }
        return macho.slices.flatMap(\.undefinedSymbols).joined(separator: "\n") + "\n"
    }

    static func observedReasonCategories(in macho: MachO) -> Set<String> {
        let undefined = Set(macho.slices.flatMap(\.undefinedSymbols))
        let selectors = Set(macho.slices.flatMap(\.objcMethodNames))
        let classes = Set(macho.slices.flatMap(\.objcClassNames))
        var observed = Set<String>()
        for entry in reasonSignatures {
            if entry.undefined.contains(where: { undefined.contains($0) })
                || entry.selectors.contains(where: { selectors.contains($0) })
                || entry.classes.contains(where: { classes.contains($0) }) {
                observed.insert(entry.category)
            }
        }
        return observed
    }

    /// One code bundle (the app, a framework or an extension) against its own manifest: the Required
    /// Reason API categories its executable calls that the bundle's `PrivacyInfo.xcprivacy` gives no
    /// valid reason for, and manifest entries that are malformed. `declared` is what the manifest covers.
    static func bundleReasons(_ bundle: URL, label: String) -> (issues: [String], unavailable: [String], declared: Set<String>) {
        var issues: [String] = []
        var unavailable: [String] = []
        let candidate = ArtifactBundle.info(bundle).flatMap { ArtifactBundle.executable(bundle, info: $0) }
        let manifestURL = bundle.appendingPathComponent("PrivacyInfo.xcprivacy")
        var declared = Set<String>()
        if let manifest = ArtifactBundle.plist(manifestURL) {
            var rows: [Any] = []
            if let dictionary = manifest as? [String: Any] {
                if let value = dictionary["NSPrivacyAccessedAPITypes"] {
                    if let array = value as? [Any], PlistValue.kind(value) == .array {
                        rows = array
                    } else {
                        issues.append(label + ": malformed required-reason API array")
                    }
                }
            } else {
                issues.append(label + ": malformed required-reason API array")
            }
            for item in rows {
                guard let item = item as? [String: Any] else {
                    issues.append(label + ": malformed required-reason API entry")
                    continue
                }
                let category = item["NSPrivacyAccessedAPIType"].flatMap { PlistValue.kind($0) == .string ? $0 as? String : nil }
                let reasons = item["NSPrivacyAccessedAPITypeReasons"]
                guard let category, let allowed = approvedReasons[category] else {
                    issues.append(label + ": unknown API category; compare current Apple documentation")
                    continue
                }
                let list = reasons as? [Any]
                let valid = list.map { list in
                    !list.isEmpty && list.allSatisfy { reason in
                        PlistValue.kind(reason) == .string && (reason as? String).map { allowed.contains($0) } == true
                    }
                } ?? false
                if valid {
                    declared.insert(category)
                } else {
                    issues.append(label + ":" + category + ": empty, malformed or unrecognized reason identifier")
                }
            }
        } else if FileManager.default.fileExists(atPath: manifestURL.path) {
            issues.append(label + ": unreadable privacy manifest")
        }
        guard let candidate else {
            unavailable.append(label + ": executable unavailable")
            return (issues, unavailable, declared)
        }
        guard let macho = MachO(url: candidate) else {
            unavailable.append(label + ": nm unavailable")
            return (issues, unavailable, declared)
        }
        let observed = observedReasonCategories(in: macho)
        issues += observed.subtracting(declared).sorted().map {
            label + ":" + $0 + ": no valid reason in this code bundle manifest"
        }
        return (issues, unavailable, declared)
    }

    static func reviewReasons(_ app: URL, binary: URL?) -> Record {
        guard binary != nil else { return Record(.artifactReasonAPI, .skip, "CFBundleExecutable is missing") }
        var issues: [String] = []
        var unavailable: [String] = []
        var mainDeclared = Set<String>()
        for relative in ArtifactBundle.codeBundles(app) {
            let label = ArtifactBundle.label(relative)
            let result = bundleReasons(ArtifactBundle.url(app, relative), label: label)
            issues += result.issues
            unavailable += result.unavailable
            if relative.isEmpty { mainDeclared = result.declared }
        }
        for dylib in ArtifactBundle.standaloneDylibs(app) {
            let url = ArtifactBundle.url(app, dylib)
            guard let macho = MachO(url: url) else {
                unavailable.append(dylib + ": nm unavailable")
                continue
            }
            let observed = observedReasonCategories(in: macho)
            issues += observed.subtracting(mainDeclared).sorted().map {
                dylib + ":" + $0 + ": no valid reason in this code bundle manifest"
            }
        }
        if !issues.isEmpty {
            return Record(.artifactReasonAPI, .needsReview,
                          "Bundle-local API/reason mismatch; applicability and actual API purpose require review", issues + unavailable)
        }
        if !unavailable.isEmpty {
            return Record(.artifactReasonAPI, .skip, "Could not inspect every code bundle", unavailable)
        }
        return Record(.artifactReasonAPI, .pass, "Mapped bundle-local symbols/reason identifiers are consistent; dynamic use and reason eligibility remain unverified")
    }

    // MARK: Private APIs

    static let privateObjCClasses: Set<String> = [
        "LSApplicationWorkspace", "_UIBackdropView", "SBFWallpaperView", "MCProfileConnection",
    ]
    static let privateObjCMethods: Set<String> = [
        "_terminateWithStatus:", "openApplicationWithBundleID:", "allInstalledApplications",
    ]
    /// Classes App Store Connect rejects at upload (ITMS-90809 for UIWebView).
    static let rejectedObjCClasses: Set<String> = ["UIWebView"]
    /// Deprecated classes the source `private-api` check also reports.
    static let legacyObjCClasses: Set<String> = ["UIAlertView", "UIActionSheet", "NSURLConnection"]

    /// Class names the image links against (`_OBJC_CLASS_$_UIWebView` → `UIWebView`), so a
    /// Swift or Objective-C reference is seen even though `__objc_classname` lists only the
    /// classes the image defines.
    static func referencedObjCClasses(_ macho: MachO) -> Set<String> {
        let prefix = "_OBJC_CLASS_$_"
        return Set(macho.slices.flatMap(\.undefinedSymbols).compactMap { symbol in
            symbol.hasPrefix(prefix) ? String(symbol.dropFirst(prefix.count)) : nil
        })
    }

    static func reviewPrivate(_ app: URL, binary: URL?) -> Record {
        guard let binary else { return Record(.artifactPrivateAPI, .skip, "CFBundleExecutable is missing") }
        var privateLinks: [String] = []
        var rejected: [String] = []
        var restricted: [String] = []
        var unavailable: [String] = []
        for candidate in ArtifactBundle.machos(app, main: binary) {
            let name = candidate.lastPathComponent
            guard let macho = MachO(url: candidate) else {
                unavailable += [name + ":otool", name + ":nm"]
                continue
            }
            privateLinks += macho.slices.flatMap(\.dylibs).map(\.otoolLine)
                .filter { $0.contains("/System/Library/PrivateFrameworks/") }
                .map { name + ":" + $0 }
            let symbols = Set(macho.slices.flatMap(\.undefinedSymbols))
            if symbols.contains("_task_for_pid") {
                restricted.append(name + ":task_for_pid")
            }
            let defined = Set(macho.slices.flatMap(\.objcClassNames))
            let referenced = referencedObjCClasses(macho)
            for symbol in defined.union(referenced).intersection(rejectedObjCClasses).sorted() {
                rejected.append(name + ":class:" + symbol)
            }
            for symbol in referenced.intersection(legacyObjCClasses.union(privateObjCClasses)).sorted() {
                restricted.append(name + ":class:" + symbol)
            }
            let objcClasses = defined.intersection(privateObjCClasses)
            let objcMethods = Set(macho.slices.flatMap(\.objcMethodNames)).intersection(privateObjCMethods)
            for symbol in objcClasses.union(objcMethods).sorted() {
                restricted.append(name + ":objc:" + symbol)
            }
        }
        if !privateLinks.isEmpty || !rejected.isEmpty {
            let reason = privateLinks.isEmpty
                ? "App references UIWebView, which App Store Connect rejects at upload (ITMS-90809)"
                : "App executable directly links a private Apple framework"
            return Record(.artifactPrivateAPI, .finding, reason, privateLinks + rejected)
        }
        if !restricted.isEmpty {
            return Record(.artifactPrivateAPI, .needsReview, "Restricted symbol observed; verify public API entitlement and use", restricted + unavailable)
        }
        if !unavailable.isEmpty {
            return Record(.artifactPrivateAPI, .skip, "Could not parse some Mach-O files", unavailable)
        }
        return Record(.artifactPrivateAPI, .pass, "No direct private framework linkage observed; selectors resolved at runtime remain unverified")
    }

    // MARK: Info.plist checks

    static func reviewSchemes(_ info: [String: Any]) -> Record {
        let value: Any = info["LSApplicationQueriesSchemes"] ?? [Any]()
        guard PlistValue.kind(value) == .array, let list = value as? [Any] else {
            return Record(.artifactURLSchemes, .needsReview, "LSApplicationQueriesSchemes is not an array")
        }
        let blocked: Set<String> = ["cydia", "sileo", "zbra", "filza"]
        let suspicious = list.compactMap { item -> String? in
            guard PlistValue.kind(item) == .string, let text = item as? String, blocked.contains(text.lowercased()) else { return nil }
            return text
        }
        let malformed = list.compactMap { item -> String? in
            if PlistValue.kind(item) == .string, let text = item as? String,
               SourceSearch.wholeMatch(#/[A-Za-z][A-Za-z0-9+.-]*/#, text) {
                return nil
            }
            return plistText(item)
        }
        if !suspicious.isEmpty || !malformed.isEmpty {
            return Record(.artifactURLSchemes, .needsReview, "URL scheme queries need purpose and format review", suspicious + malformed)
        }
        return Record(.artifactURLSchemes, .pass, "Declared URL scheme queries have no mapped suspicious or malformed values")
    }

    static func reviewATS(_ info: [String: Any]) -> Record {
        let value: Any = info["NSAppTransportSecurity"] ?? [String: Any]()
        guard let ats = value as? [String: Any] else {
            return Record(.artifactATS, .needsReview, "NSAppTransportSecurity is malformed")
        }
        var exceptions = ["NSAllowsArbitraryLoads", "NSAllowsArbitraryLoadsInWebContent", "NSAllowsLocalNetworking"]
            .filter { StaticInputs.truthy(ats[$0]) }
        if let domains = ats["NSExceptionDomains"] as? [String: Any] {
            // Property list parsing does not keep key order, so keys are sorted for a stable report.
            exceptions += domains.keys.sorted().map { "NSExceptionDomains:" + $0 }
        }
        if !exceptions.isEmpty {
            return Record(.artifactATS, .needsReview, "ATS exception requires a documented transport justification", exceptions)
        }
        return Record(.artifactATS, .pass, "No Info.plist ATS exception observed")
    }

    /// Dotted digits as an integer tuple.
    static func version(_ value: Any?) -> [Int]? {
        guard let value, PlistValue.kind(value) == .string, let text = value as? String,
              SourceSearch.wholeMatch(#/\d+(?:\.\d+)*/#, text) else { return nil }
        let parts = text.split(separator: ".").map { Int($0) }
        guard parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.compactMap { $0 }
    }

    /// True when version `a` is greater than `b`, compared part by part (a longer version wins a tie).
    static func greater(_ a: [Int], _ b: [Int]) -> Bool {
        for (x, y) in zip(a, b) where x != y { return x > y }
        return a.count > b.count
    }

    static func reviewSDK(_ info: [String: Any]) -> Record {
        let minimum = info["MinimumOSVersion"]
        let sdk = info["DTSDKName"]
        let sdkText = sdk.flatMap { PlistValue.kind($0) == .string ? $0 as? String : nil }
        guard let minimumVersion = version(minimum), let sdkText,
              SourceSearch.wholeMatch(#/iphone(?:os|simulator)\d+(?:\.\d+)*/#, sdkText),
              let digits = sdkText.range(of: "[0-9.]+$", options: .regularExpression),
              let sdkVersion = version(String(sdkText[digits]))
        else {
            return Record(.artifactSDK, .needsReview, "MinimumOSVersion or DTSDKName is missing/malformed",
                          ["MinimumOSVersion=" + plistText(minimum), "DTSDKName=" + plistText(sdk)])
        }
        let minimumText = minimum as? String ?? ""
        if greater(minimumVersion, sdkVersion) {
            return Record(.artifactSDK, .finding, "MinimumOSVersion exceeds build SDK version",
                          ["minimum=" + minimumText, "sdk=" + sdkText])
        }
        return Record(.artifactSDK, .needsReview, "Versions are internally consistent",
                      ["minimum=" + minimumText, "sdk=" + sdkText])
    }

    /// A property list value as text for evidence lines (`None` when absent).
    static func plistText(_ value: Any?) -> String {
        guard let value else { return "None" }
        switch PlistValue.kind(value) {
        case .string: return value as? String ?? ""
        case .bool: return StaticInputs.truthy(value) ? "True" : "False"
        case .int:
            if let integer = value as? Int { return String(integer) }
            return (value as? NSNumber)?.stringValue ?? "\(value)"
        case .real:
            let number = (value as? NSNumber)?.doubleValue ?? 0
            return number == number.rounded() && abs(number) < 1e16 ? String(format: "%.1f", number) : "\(number)"
        case .array:
            return "[" + ((value as? [Any]) ?? []).map(pyRepr).joined(separator: ", ") + "]"
        case .dictionary:
            let dictionary = (value as? [String: Any]) ?? [:]
            return "{" + dictionary.keys.sorted().map { pyRepr($0) + ": " + pyRepr(dictionary[$0]!) }.joined(separator: ", ") + "}"
        default: return "\(value)"
        }
    }

    static func pyRepr(_ value: Any) -> String {
        guard PlistValue.kind(value) == .string, let text = value as? String else { return plistText(value) }
        let quote = text.contains("'") && !text.contains("\"") ? "\"" : "'"
        var escaped = text.replacingOccurrences(of: "\\", with: "\\\\")
        if quote == "'" { escaped = escaped.replacingOccurrences(of: "'", with: "\\'") }
        escaped = escaped.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t").replacingOccurrences(of: "\r", with: "\\r")
        return quote + escaped + quote
    }

    // MARK: Embedded frameworks

    static func reviewFrameworks(_ app: URL, info: [String: Any], verifications: Verifications) -> Record {
        let frameworks = ArtifactBundle.codeBundles(app).dropFirst().filter {
            BundlePath.suffix(BundlePath.name($0)) == ".framework"
        }
        guard !frameworks.isEmpty else { return Record(.artifactEmbeddedSDK, .pass, "No embedded frameworks found") }
        var issues: [String] = []
        var unverified: [String] = []
        let simulator = StaticInputs.string(info["DTSDKName"]).hasPrefix("iphonesimulator")
        for relative in frameworks {
            let framework = ArtifactBundle.url(app, relative)
            let name = framework.lastPathComponent
            if ArtifactBundle.plist(framework.appendingPathComponent("PrivacyInfo.xcprivacy")) == nil {
                issues.append(name + ": no readable PrivacyInfo.xcprivacy")
            }
            let status = verifications[relative]?.status ?? CodeSignatureVerifier.verify(bundle: framework).status
            if status == .unavailable {
                unverified.append(name + ": designated requirement not fully evaluated")
            } else if status != .verified {
                if simulator {
                    unverified.append(name + ": signature not verified")
                } else {
                    issues.append(name + ": signature not verified")
                }
            }
        }
        if !issues.isEmpty {
            return Record(.artifactEmbeddedSDK, .needsReview,
                          "Embedded SDK manifest/signature review required; not every framework necessarily requires a manifest", issues + unverified)
        }
        if !unverified.isEmpty {
            return Record(.artifactEmbeddedSDK, .skip, "Embedded signature verification unavailable", unverified)
        }
        return Record(.artifactEmbeddedSDK, .pass, "Embedded frameworks contain readable manifests and signatures verified")
    }

    /// `reviewFrameworks` with Apple's commonly used SDK list: a listed SDK without a privacy manifest
    /// (in its framework, or for a static SDK in its resource bundle) or, outside the simulator, with a
    /// signature that does not verify makes the record a `finding`, which is reported as a FAIL; App
    /// Store Connect rejects such an upload (ITMS-91061). Every other framework is a "needs a look"
    /// line as without the list.
    static func reviewFrameworks(_ app: URL, info: [String: Any], verifications: Verifications, listed: CommonlyUsedSDKs) -> Record {
        let frameworks = ArtifactBundle.codeBundles(app).dropFirst().filter {
            BundlePath.suffix(BundlePath.name($0)) == ".framework"
        }
        let simulator = StaticInputs.string(info["DTSDKName"]).hasPrefix("iphonesimulator")
        // Static SDKs ship their manifest in a resource bundle: which listed SDK each bundle is, and whether one holds it.
        var bundleManifest: [String: Bool] = [:]
        for bundle in resourceBundles(app) {
            guard let sdk = listed.owner(ofBundle: bundle.lastPathComponent) else { continue }
            bundleManifest[sdk] = (bundleManifest[sdk] ?? false) || CommonlyUsedSDKs.hasManifest(in: bundle, depth: 2)
        }
        var failing: [String] = []
        var issues: [String] = []
        var unverified: [String] = []
        var listedFrameworks: Set<String> = []
        for relative in frameworks {
            let framework = ArtifactBundle.url(app, relative)
            let name = framework.lastPathComponent
            let sdk = listed.listed(name)
            let own = ArtifactBundle.plist(framework.appendingPathComponent("PrivacyInfo.xcprivacy")) != nil
            if let sdk {
                listedFrameworks.insert(sdk)
                if !own, !CommonlyUsedSDKs.hasManifest(in: framework), bundleManifest[sdk] != true {
                    failing.append(name + ": on Apple's list of commonly used SDKs and ships no privacy manifest")
                }
            } else if !own {
                issues.append(name + ": no readable PrivacyInfo.xcprivacy")
            }
            let status = verifications[relative]?.status ?? CodeSignatureVerifier.verify(bundle: framework).status
            if status == .unavailable {
                unverified.append(name + ": designated requirement not fully evaluated")
            } else if status != .verified {
                if simulator {
                    unverified.append(name + ": signature not verified")
                } else if sdk != nil {
                    failing.append(name + ": on Apple's list of commonly used SDKs and its signature is not verified")
                } else {
                    issues.append(name + ": signature not verified")
                }
            }
        }
        for (sdk, has) in bundleManifest.sorted(by: { $0.key < $1.key }) where !has && !listedFrameworks.contains(sdk) {
            failing.append(sdk + " (linked statically): on Apple's list of commonly used SDKs and its resource bundle holds no privacy manifest")
        }
        if !failing.isEmpty {
            return Record(.artifactEmbeddedSDK, .finding,
                          "SDKs on Apple's list of commonly used SDKs without a privacy manifest or a verified signature: App Store Connect rejects the upload (ITMS-91061)",
                          failing + issues + unverified)
        }
        if frameworks.isEmpty { return Record(.artifactEmbeddedSDK, .pass, "No embedded frameworks found") }
        if !issues.isEmpty {
            return Record(.artifactEmbeddedSDK, .needsReview,
                          "Embedded SDK manifest/signature review required; not every framework necessarily requires a manifest", issues + unverified)
        }
        if !unverified.isEmpty {
            return Record(.artifactEmbeddedSDK, .skip, "Embedded signature verification unavailable", unverified)
        }
        return Record(.artifactEmbeddedSDK, .pass, "Embedded frameworks contain readable manifests and signatures verified")
    }

    /// The `*.bundle` folders of the app and of its frameworks (not plug-ins' or nested apps').
    static func resourceBundles(_ app: URL) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        var stack: [(URL, Int)] = [(app, 0)]
        while let (folder, level) = stack.popLast() {
            guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { continue }
            for name in names.sorted() {
                let url = folder.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                      (try? fm.destinationOfSymbolicLink(atPath: url.path)) == nil else { continue }
                if name.hasSuffix(".bundle") {
                    out.append(url)
                } else if level < 2, name == "Frameworks" || name.hasSuffix(".framework") {
                    stack.append((url, level + 1))
                }
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    // MARK: Executable loading and debug artifacts

    /// Loads code from memory: worth a look on its own.
    static let memoryLoaderUndefined: Set<String> = ["_NSCreateObjectFileImageFromMemory", "_NSLinkModule"]
    /// Loads a native library by path; `_dlsym` alone is not listed, since most SDKs use it.
    static let nativeLoaderUndefined: Set<String> = ["_dlopen"]
    static let scriptLoaderUndefined: Set<String> = ["_OBJC_CLASS_$_JSContext", "_OBJC_CLASS_$_JSVirtualMachine"]
    static let scriptLoaderClasses: Set<String> = ["JSContext", "JSVirtualMachine"]
    static let scriptLoaderMethods: Set<String> = ["evaluateScript:", "evaluateScript:withSourceURL:"]

    /// Remote native code: an http(s) URL to a `.dylib`, `.framework`, `.bundle` or `.so`.
    static var remoteNativePattern: Regex<Substring> { #/https?://\S+\.(?:dylib|framework|bundle|so)\b/# }
    /// Remote script: an http(s) URL to a `.js` file.
    static var remoteScriptPattern: Regex<Substring> { #/https?://\S+\.js\b/# }

    /// Needs review when the binary pairs a loader with a URL to code of the same kind: `dlopen`
    /// with a remote `.dylib`/`.framework`/`.bundle`, JavaScriptCore with a remote `.js`, or loads
    /// a Mach-O image from memory. A loader next to ordinary networking is not enough.
    static func reviewLoading(_ binary: URL?) -> Record {
        guard let binary else { return Record(.artifactExecutableLoading, .skip, "CFBundleExecutable is missing") }
        if let macho = MachO(url: binary), macho.slices.contains(where: \.hasTextSections) {
            let undefined = Set(macho.slices.flatMap(\.undefinedSymbols))
            let classes = Set(macho.slices.flatMap(\.objcClassNames))
            let methods = Set(macho.slices.flatMap(\.objcMethodNames))
            let strings = macho.slices.flatMap(\.cStrings)

            func firstRemote(_ pattern: any SearchPattern) -> [String] {
                var seen = Set<String>()
                var hits: [String] = []
                for text in strings where SourceSearch.matches(pattern, in: text, ignoreCase: true) {
                    if seen.insert(text).inserted { hits.append(text) }
                    if hits.count == 3 { break }
                }
                return hits
            }

            var evidence: [String] = undefined.intersection(memoryLoaderUndefined).sorted()
            let native = undefined.intersection(nativeLoaderUndefined).sorted()
            if !native.isEmpty {
                let remote = firstRemote(remoteNativePattern)
                if !remote.isEmpty { evidence += native + remote }
            }
            let script = (undefined.intersection(scriptLoaderUndefined).map { String($0.dropFirst("_OBJC_CLASS_$_".count)) }
                + classes.intersection(scriptLoaderClasses) + methods.intersection(scriptLoaderMethods))
            if !script.isEmpty {
                let remote = firstRemote(remoteScriptPattern)
                if !remote.isEmpty { evidence += Array(Set(script)).sorted() + remote }
            }
            if !evidence.isEmpty {
                return Record(
                    .artifactExecutableLoading,
                    .needsReview,
                    "Binary pairs a code loader with remote code or loads code from memory; inspect the code path (2.5.2)",
                    evidence
                )
            }
            return Record(.artifactExecutableLoading, .pass, "No code loader paired with a remote code URL observed")
        }
        guard let data = try? Data(contentsOf: binary, options: .alwaysMapped) else {
            return Record(.artifactExecutableLoading, .skip, "Could not read executable")
        }
        let tokens = ["download", "executable"].filter { data.range(of: Data($0.utf8)) != nil }
        if tokens.count == 2 {
            return Record(.artifactExecutableLoading, .needsReview,
                          "Binary strings suggest dynamic loading or downloaded executable content; inspect code path", tokens)
        }
        return Record(.artifactExecutableLoading, .pass, "No mapped dynamic loading/download string combination observed")
    }

    static func reviewDebug(_ app: URL, entitlements: [String: Any]?) -> Record {
        var paths = ArtifactBundle.files(app).filter { relative in
            let name = BundlePath.name(relative)
            let suffix = BundlePath.suffix(name)
            return (suffix == ".mobileprovision" && name != "embedded.mobileprovision")
                || suffix == ".dSYM" || suffix == ".xctest"
                || name == ".DS_Store" || name == "debug.log"
        }
        if let value = entitlements?["get-task-allow"], PlistValue.kind(value) == .bool, StaticInputs.truthy(value) {
            paths.append("get-task-allow=true")
        }
        if !paths.isEmpty {
            return Record(.artifactDebug, .needsReview, "Bundle contains debug/test artifacts or a development entitlement", Array(paths.prefix(30)))
        }
        if entitlements == nil {
            return Record(.artifactDebug, .skip, "No mapped debug files found, but entitlements could not be read")
        }
        return Record(.artifactDebug, .pass, "No mapped debug artifacts or get-task-allow entitlement observed")
    }

    // MARK: Fonts

    /// The font files in the bundle (frameworks and resource bundles included), each read for the
    /// markers of a font Apple designs (ITMS-91182). Fonts compiled into an asset catalog
    /// (`Assets.car`) can't be read here; the source check reads them in the project. With Apple's
    /// system fonts list, each line also says where the list makes the font available.
    static func reviewFonts(_ app: URL, appleFonts: AppleSystemFonts = AppleSystemFonts()) -> Record {
        let paths = ArtifactBundle.files(app).filter { FontFile.isFontFile(BundlePath.name($0)) }
        guard !paths.isEmpty else {
            return Record(.artifactAppleFont, .pass, "No font files in the bundle")
        }
        var apple: [String] = []
        var listed: [String] = []
        var unreadable: [String] = []
        for relative in paths {
            let contents = FontFile.read(ArtifactBundle.url(app, relative))
            apple += AppleFontBundled.appleLines(relative, contents, list: appleFonts)
            listed += AppleFontBundled.listedLines(relative, contents, list: appleFonts)
            if let problem = contents.problem { unreadable.append("\(relative): \(problem)") }
        }
        if !apple.isEmpty {
            return Record(.artifactAppleFont, .finding, "\(apple.count) bundled font(s) Apple designs (ITMS-91182)", apple + listed + unreadable)
        }
        if !unreadable.isEmpty {
            return Record(.artifactAppleFont, .needsReview, "\(unreadable.count) of \(paths.count) font file(s) could not be read as TrueType or OpenType", unreadable + listed)
        }
        return Record(.artifactAppleFont, .pass, "None of the \(paths.count) font file(s) is a font Apple designs", listed)
    }

    // MARK: Signing evidence

    static func signingEvidence(_ app: URL, verifications: Verifications, now: Date, anchors: TrustAnchors = .apple) -> [Signing] {
        ArtifactBundle.codeBundles(app).map { relative in
            let bundle = ArtifactBundle.url(app, relative)
            let info = ArtifactBundle.info(bundle) ?? [:]
            let verification = verifications[relative]
            let status = verification?.status ?? CodeSignatureVerifier.verify(bundle: bundle, anchors: anchors, now: now).status
            let (entitlements, _) = readEntitlements(bundle, verification: verification)
            var issues: [String] = []
            var gaps: [String] = []
            if status != .verified { gaps.append("Code signature not verified") }
            if entitlements == nil { gaps.append("Entitlements not readable") }
            let profileURL = bundle.appendingPathComponent("embedded.mobileprovision")
            switch ArtifactBundle.verifyProfile(profileURL, anchors: anchors, now: now) {
            case .verified(let profile):
                checkProfile(profile, entitlements: entitlements, info: info, now: now, issues: &issues, gaps: &gaps)
            case .untrusted(let profile, let reason):
                issues.append(reason)
                checkProfile(profile, entitlements: entitlements, info: info, now: now, issues: &issues, gaps: &gaps)
            case .missing:
                gaps.append("Embedded provisioning profile consistency not inspected")
            case .unreadable:
                issues.append("Embedded provisioning profile could not be decoded")
            }
            return Signing(bundle: ArtifactBundle.label(relative), status: status, profileIssues: issues, gaps: gaps)
        }
    }

    private static func checkProfile(
        _ profile: [String: Any],
        entitlements: [String: Any]?,
        info: [String: Any],
        now: Date,
        issues: inout [String],
        gaps: inout [String]
    ) {
        guard let allowed = profile["Entitlements"] as? [String: Any], let entitlements else {
            gaps.append("Embedded provisioning profile consistency not inspected")
            return
        }
        for key in entitlements.keys.sorted() {
            guard let rule = allowed[key], ArtifactBundle.permitted(entitlements[key]!, rule) else {
                issues.append("Entitlement not authorized by decoded profile: " + key)
                continue
            }
        }
        let appID = entitlements["application-identifier"] as? String
        let bundleID = info["CFBundleIdentifier"] as? String
        if appID == nil || bundleID == nil || !appID!.hasSuffix("." + bundleID!) {
            issues.append("Signed application identifier does not match bundle identifier")
        }
        if let expiration = profile["ExpirationDate"] as? Date {
            if expiration <= now { issues.append("Decoded provisioning profile has expired") }
        } else {
            gaps.append("Profile expiry unavailable")
        }
    }
}

/// Files the nine built-app checks as catalogued rules.
/// FINDING and NEEDS_REVIEW become WARN, never FAIL: the tier says "look at this", a person decides.
struct ArtifactChecks: PrecheckRule {
    static let id = RuleID.artifactEntitlements
    static let scope = RuleScope.artifact

    /// The guideline each check is filed under (coverage reads it too).
    static let guidelines: [RuleID: String] = [
        .artifactEntitlements: "2.1",
        .artifactReasonAPI: "5.1.1",
        .artifactPrivateAPI: "2.5.1",
        .artifactURLSchemes: "2.5.1",
        .artifactATS: "1.6",
        .artifactSDK: "2.1",
        .artifactEmbeddedSDK: "5.1.1",
        .artifactExecutableLoading: "2.5.2",
        .artifactDebug: "2.1",
        .artifactAppleFont: "2.1",
    ]

    func evaluate(_ context: ScanContext) -> [Finding] {
        guard let artifact = context.artifact else { return [] }
        let records = context.artifactRecords ?? ArtifactReview.run(path: artifact.path, now: context.now)
        return ArtifactChecks.emit(records, artifact: artifact, context: context)
    }

    static func emit(_ records: [ArtifactReview.Record], artifact: ArtifactInput, context: ScanContext) -> [Finding] {
        var out = RuleOutput(rule: id.rawValue, context: context)
        let basename = artifact.path.lastPathComponent
        for check in ArtifactReview.checks {
            out.setRule(check.rawValue)
            let guideline = guidelines[check] ?? "2.1"
            guard let record = records.first(where: { $0.check == check }) else {
                out.skip("\(guideline) \(check.rawValue) — artifact-review returned no row for \(check.rawValue)")
                continue
            }
            // Replace line breaks and tabs with spaces so the reason fits on one line.
            let reason = String(record.reason.map { "\n\r\t".contains($0) ? " " : $0 })
            if check == .artifactSDK, let major = ArtifactReview.sdkMajorVersion(record), let built = ArtifactReview.sdkName(record) {
                // Against the SDK App Store Connect requires: below it the upload is refused, so FAIL.
                let verdict = SDKRequirements.from(context.config).requirements.judge(sdk: major, at: context.now)
                var sentence = SDKRequirements.sentence(verdict, built: built)
                if record.status == .finding { sentence += "; also \(reason)" }
                let message = "\(guideline) \(check.rawValue) — \(sentence) (read from \(basename), not executed)"
                switch verdict {
                case .refused: out.fail(message, file: artifact.display)
                case .upcoming: out.warn(message, file: artifact.display)
                case .meets where record.status == .finding: out.warn(message, file: artifact.display)
                case .meets: out.pass("\(guideline) \(check.rawValue) — \(sentence)")
                }
                if case .meets = verdict, record.status != .finding { continue }
                out.detail(record.evidence.joined(separator: "\n"))
                continue
            }
            if check == .artifactAppleFont, record.status == .finding {
                // App Store Connect warns now and refuses the upload from the policy date.
                let message = "\(guideline) \(check.rawValue) — \(reason) (read from \(basename), not executed)"
                if AppleFontPolicy.isRefused(at: context.now) {
                    out.fail(message + "; the upload is refused (TN3214)", file: artifact.display)
                } else {
                    out.warn(message + "; uploads are refused from 2027-10-01 (TN3214)", file: artifact.display)
                }
                out.detail(record.evidence.joined(separator: "\n"))
                continue
            }
            if check == .artifactEmbeddedSDK, record.status == .finding {
                // Only an SDK on Apple's commonly used list makes this record a finding: the upload is refused.
                out.fail("\(guideline) \(check.rawValue) — \(reason) (read from \(basename), not executed)", file: artifact.display)
                out.detail(record.evidence.joined(separator: "\n"))
                continue
            }
            switch record.status {
            case .pass:
                out.pass("\(guideline) \(check.rawValue) — \(reason)")
            case .finding, .needsReview:
                out.warn("\(guideline) \(check.rawValue) — \(reason) (read from \(basename), not executed)", file: artifact.display)
                // At most five evidence lines, without trailing empty ones.
                var lines = record.evidence.joined(separator: "\n")
                    .lineSlices().prefix(5).map(String.init)
                while lines.last == "" { lines.removeLast() }
                if !lines.isEmpty { out.detail(lines.joined(separator: "\n")) }
            case .skip, .notRun:
                out.skip("\(guideline) \(check.rawValue) — \(reason)")
            }
        }
        return out.findings
    }
}

extension ArtifactReview {
    /// Resolves source-tier findings that the inspected built app directly disproves, but only when
    /// the app was built from the scanned project: its bundle identifier must be one the project
    /// declares (`PRODUCT_BUNDLE_IDENTIFIER` in a `.pbxproj`, or a literal `CFBundleIdentifier`).
    /// Returns a notice when the findings were left as they are because that could not be confirmed.
    @discardableResult
    public static func reconcile(
        _ findings: inout [Finding],
        records: [Record],
        artifactBundleID: String?,
        sourceBundleIDs: Set<String>
    ) -> String? {
        guard let artifactBundleID, sourceBundleIDs.contains(artifactBundleID) else {
            let shown = artifactBundleID ?? "unknown"
            return "Source findings were not reconciled with the built app: its bundle identifier (\(shown)) is not one the project declares"
        }
        reconcile(&findings, records: records)
        return nil
    }

    /// Resolves source-tier findings that the inspected built app directly disproves. The private-API
    /// check reads referenced classes, so a passing record rules out the source matches; the privacy
    /// manifest check is not reconciled because the built-app check maps fewer APIs than the source one.
    static func reconcile(_ findings: inout [Finding], records: [Record]) {
        let byCheck = Dictionary(uniqueKeysWithValues: records.map { ($0.check, $0) })
        for index in findings.indices {
            // The source SDK record is "not checked"; a built app's SDK settles it as well.
            let sdkNotChecked = findings[index].ruleID == RuleID.xcodeSDKRequirement.rawValue && findings[index].severity == .skip && !findings[index].suppressed
            guard findings[index].isLiveIssue || sdkNotChecked else { continue }
            let resolver: RuleID?
            switch findings[index].ruleID {
            case RuleID.privateAPI.rawValue:
                resolver = byCheck[.artifactPrivateAPI]?.status == .pass ? .artifactPrivateAPI : nil
            case RuleID.atsArbitraryLoads.rawValue:
                resolver = byCheck[.artifactATS]?.status == .pass ? .artifactATS : nil
            case RuleID.xcodeSDKRequirement.rawValue:
                // The built app's SDK settles what the project's upgrade-check field only suggests;
                // the artifact-sdk finding then carries the verdict.
                resolver = byCheck[.artifactSDK].flatMap(sdkMajorVersion) != nil ? .artifactSDK : nil
            default:
                resolver = nil
            }
            if let resolver {
                findings[index].severity = .resolved
                findings[index].resolvedBy = resolver.rawValue
                findings[index].needsBuildVerification = false
            }
        }
    }

    /// "iOS 26.2 SDK" from the record's `sdk=iphoneos26.2` evidence (the simulator SDK is named so).
    static func sdkName(_ record: Record) -> String? {
        for item in record.evidence {
            for (prefix, name) in [("sdk=iphoneos", "iOS"), ("sdk=iphonesimulator", "iOS Simulator")] where item.hasPrefix(prefix) {
                return "\(name) \(item.dropFirst(prefix.count)) SDK"
            }
        }
        return nil
    }

    static func sdkMajorVersion(_ record: Record) -> Int? {
        for item in record.evidence {
            for prefix in ["sdk=iphoneos", "sdk=iphonesimulator"] where item.hasPrefix(prefix) {
                let versionPart = item.dropFirst(prefix.count)
                let digits = versionPart.prefix { $0.isASCII && $0.isNumber }
                if let major = Int(digits) { return major }
            }
        }
        return nil
    }
}

/// The built artifact a run inspects (`--path`).
public struct ArtifactInput: Sendable {
    public let path: URL
    /// The path as findings print it.
    public let display: String

    public init(path: URL, display: String? = nil) {
        self.path = path
        self.display = display ?? path.path
    }
}
