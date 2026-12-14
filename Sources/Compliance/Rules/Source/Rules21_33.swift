import Foundation

// Payments, user content, networking, review prompts, listing claims, extensions and background modes.

/// Reads of an Info.plist-style property list file.
enum PlistText {
    /// The file parsed as a property list dictionary (XML, binary or OpenStep), or nil.
    static func dictionary(_ file: String, files: FileIndex) -> [String: Any]? {
        guard files.isFile(file), let data = files.rawData(file) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    /// `<true/>`, or a `YES`/`true` string as a build setting writes it.
    static func isTrue(_ value: Any?) -> Bool {
        guard let value else { return false }
        if let string = value as? String { return ["yes", "true", "1"].contains(string.lowercased()) }
        if PlistValue.kind(value) == .bool, let bool = value as? Bool { return bool }
        return false
    }

    /// True when a line matching `key`, or the line after it, matches `value`.
    static func keyOrNextLine(_ key: any SearchPattern, _ value: any SearchPattern, file: String, files: FileIndex) -> Bool {
        guard let lines = files.lines(file) else { return false }
        let key = key.compiled(ignoreCase: false)
        let value = value.compiled(ignoreCase: false)
        for (index, line) in lines.enumerated() where SourceSearch.matches(key, in: line) {
            if SourceSearch.matches(value, in: line) { return true }
            if index + 1 < lines.count, SourceSearch.matches(value, in: lines[index + 1]) { return true }
        }
        return false
    }
}

/// 3.1.1 third-party payment SDK.
struct ThirdpartyPaymentSDK: PrecheckRule {
    static let id = RuleID.thirdpartyPaymentSDK
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory,
              let sdk = context.firstAppSource(matching: #/import Stripe|StripePaymentSheet|StripeApplePay|import Braintree|BTPaymentFlow|import PayPal|PayPalCheckout|PayPalNativeCheckout|import Square|SquareInAppPayments|import Adyen|AdyenComponents|RazorpaySDK|import Paddle/#)
        else { return [] }
        out.warn("3.1.1 Third-party payment SDK — '\(ScanContext.basename(sdk))' detected; verify the actual digital/physical offering, storefront, distribution and 3.1.1/3.1.3 exception before deciding which payment methods are allowed. SDK presence alone establishes no violation.")
        return out.findings
    }
}

/// 1.2 user-generated (or AI-generated) content without moderation.
struct UGCNoModeration: PrecheckRule {
    static let id = RuleID.ugcNoModeration
    static let scope = RuleScope.source

    static var ugc: some SearchPattern { #/userGeneratedContent|\bUGC\b|StreamChat|MessageKit|SendbirdSDK|PubNub|postComment|submitComment|createPost|publishPost|uploadUserPhoto|uploadVideo|/images/generations|/images/edits|/v1/videos/generations|api\.replicate\.com|replicate\.run|api\.stability\.ai|stability\.ai|fal\.ai|fal\.run|api\.runwayml\.com|api\.dev\.runwayml\.com|import ImagePlayground|ImageCreator\b|ImagePlaygroundViewController|imagePlaygroundSheet|generateImage\b|generateVideo\b|imageGeneration\b|videoGeneration\b|textToImage\b|text-to-image|txt2img|StableDiffusion/# }
    static var moderation: some SearchPattern { #/report(Content|User|Abuse|Post|Comment|Message|Reason|ed)|block(ed)?User|unblockUser|moderat(e|ion|or)|flag(Content|Post|User|Comment|Message)|content.?filter/# }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory, let signal = context.firstAppSource(matching: Self.ugc) else { return [] }
        if context.appSourcesContain(Self.moderation, ignoreCase: true) {
            out.pass("1.2 UGC — user-generated content with report/block/moderation affordances present")
        } else {
            out.warn("1.2 UGC — user-generated or AI-generated content detected (e.g. \(ScanContext.basename(signal))) but no report/block/moderation mechanism found; apps that let users create, generate, upload or share content (including AI content creation apps) must offer content filtering, a report mechanism, user blocking, and published contact info, and must guard against nonconsensual intimate imagery; missing safeguards are also a Developer Code of Conduct violation (1.2)")
        }
        return out.findings
    }
}

/// 1.6 NSAllowsArbitraryLoads = true.
struct ATSArbitraryLoads: PrecheckRule {
    static let id = RuleID.atsArbitraryLoads
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let plist = context.infoPlist
        let ats = context.effectiveInfoPlist.dictionary("NSAppTransportSecurity")
        guard PlistText.isTrue(ats?["NSAllowsArbitraryLoads"]) else { return [] }
        out.warn("1.6 App Transport Security — NSAllowsArbitraryLoads=true in Info.plist disables ATS app-wide; prefer per-domain exceptions, and expect a data-security justification request at review (1.6)", file: plist)
        return out.findings
    }
}

/// 4.9 recurring Apple Pay.
struct ApplePayRecurringDisclosure: PrecheckRule {
    static let id = RuleID.applepayRecurringDisclosure
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory, context.appSourcesContain(#/PKRecurringPaymentRequest/#) else { return [] }
        out.warn("4.9 Apple Pay — recurring Apple Pay (PKRecurringPaymentRequest) detected; verify you disclose the renewal term, what's provided, the charges, and how to cancel before purchase (4.9)")
        return out.findings
    }
}

/// 5.6.1 custom review prompts.
struct CustomReviewPrompt: PrecheckRule {
    static let id = RuleID.customReviewPrompt
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory,
              let link = context.firstAppSource(matching: #/write-review|action=write-review|itms-apps[^"]*review/#)
        else { return [] }
        if context.appSourcesContain(#/requestReview|SKStoreReviewController|\.requestReview/#) {
            out.pass("5.6.1 App reviews — uses the system requestReview API alongside the review link")
        } else {
            out.warn("5.6.1 App reviews — a direct App Store review link/prompt was found (e.g. \(ScanContext.basename(link))) but no system requestReview (SKStoreReviewController) call; Apple disallows custom review prompts (5.6.1)")
        }
        return out.findings
    }
}

/// Metadata hits sorted by path (byte order), then by line number.
enum MetadataHits {
    static func sorted(_ hits: [SourceSearch.Hit]) -> [SourceSearch.Hit] {
        hits.sorted { lhs, rhs in
            if lhs.file != rhs.file { return lhs.file.utf8.lexicographicallyPrecedes(rhs.file.utf8) }
            return lhs.line < rhs.line
        }
    }
}

/// 2.3.1 misleading marketing claims.
struct MisleadingMarketing: PrecheckRule {
    static let id = RuleID.misleadingMarketing
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasStoreAssets else { return [] }
        let pattern = #/virus scan|virus scanner|antivirus|anti-virus|malware (scan|remov|clean)|spyware remov|clean your (iphone|device)|speed booster|boost.*(speed|ram)|free money|guaranteed.*(win|prize)/#
        let hits = Array(MetadataHits.sorted(SourceSearch.hits(pattern, in: context.allMetadataFiles(), files: context.files, ignoreCase: true, skipBinary: true)).prefix(10))
        if let first = hits.first {
            out.warn("2.3.1 Misleading marketing — claims that often violate 2.3.1 (e.g. iOS virus/malware scanners, fake speed boosters) in metadata; verify the app truly delivers them or remove the claim:", file: first.file)
            out.detail(hits.map(\.formatted).joined(separator: "\n"))
        }
        return out.findings
    }
}

/// 2.3.8 child-audience wording outside the Kids Category.
struct KidsWording: PrecheckRule {
    static let id = RuleID.kidsWording
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasStoreAssets else { return [] }
        let pattern = #/for kids|for children|for your (kid|child)|kids\s?app|für kinder|para niños|pour enfants/#
        let hits = Array(MetadataHits.sorted(SourceSearch.hits(pattern, in: context.allMetadataFiles(), files: context.files, ignoreCase: true, skipBinary: true)).prefix(10))
        // Warn only when no tracking or analytics SDK was found; with one present,
        // kids-ads-analytics reports the case instead.
        guard let first = hits.first,
              context.firstAppSource(matching: TrackingSignals.trackingSDK) == nil,
              context.firstAppSource(matching: AnalyticsPrivacyInfoMismatch.analyticsSDK) == nil
        else { return [] }
        out.warn("2.3.8 'For Kids/Children' wording — terms implying a child audience are reserved for the Kids Category (2.3.8); if not enrolled, remove them from name/subtitle/keywords/description:", file: first.file)
        out.detail(hits.map(\.formatted).joined(separator: "\n"))
        return out.findings
    }
}

/// 4.4.1 keyboard extension requesting full access.
struct KeyboardFullAccess: PrecheckRule {
    static let id = RuleID.keyboardFullAccess
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let candidates = SourceSearch.filesMatching(#/com\.apple\.keyboard-service/#, in: context.repoSources(includes: ["Info.plist"]), files: context.files)
        let plist = Layout.pickShallowest(candidates)
        guard !plist.isEmpty else { return [] }
        let attributes = (PlistText.dictionary(plist, files: context.files)?["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
        let openAccess = attributes.map { PlistText.isTrue($0["RequestsOpenAccess"]) }
            ?? PlistText.keyOrNextLine(#/RequestsOpenAccess/#, #/<true/#, file: plist, files: context.files)
        if openAccess {
            out.warn("4.4.1 Keyboard extension — RequestsOpenAccess=true in \(ScanContext.basename(plist)); keyboards must remain functional without full access and may only collect data to enhance the keyboard (4.4.1). Justify full access in your review notes.")
        } else {
            out.pass("4.4.1 Keyboard extension — present without requiring full access")
        }
        return out.findings
    }
}

/// 5.1.3 HealthKit with an iCloud sync path.
struct HealthICloudSync: PrecheckRule {
    static let id = RuleID.healthICloudSync
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory, context.appSourcesContain(#/import HealthKit|HKHealthStore/#) else { return [] }
        if context.appSourcesContain(#/import CloudKit|CKRecord|CKContainer|NSUbiquitousKeyValueStore|NSUbiquitousContainer/#) {
            out.warn("5.1.3 Health data — HealthKit and iCloud/CloudKit are both used; personal health information must not be stored in iCloud (5.1.3). Verify HealthKit data is not synced to iCloud.")
        } else {
            out.pass("5.1.3 Health data — HealthKit used without an obvious iCloud sync path")
        }
        return out.findings
    }
}

/// 5.4 VPN apps.
struct VPNNetworkExtension: PrecheckRule {
    static let id = RuleID.vpnNetworkExtension
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory,
              let vpn = context.firstAppSource(matching: #/NEVPNManager|NETunnelProviderManager|NEPacketTunnelProvider|NEVPNProtocol/#)
        else { return [] }
        out.warn("5.4 VPN — NetworkExtension/NEVPNManager usage detected (e.g. \(ScanContext.basename(vpn))); VPN apps must be offered by an organization account, disclose data collection on-screen before use, and not sell/share data (5.4). Verify compliance.")
        return out.findings
    }
}

/// 2.1 demo account for a credential login.
struct DemoAccount: PrecheckRule {
    static let id = RuleID.demoAccount
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory else { return [] }
        var auth = context.firstAppSource(matching: #/SecureField/#)
        if auth == nil {
            auth = context.files.find(from: context.iosDirectory, name: "*Login*View*.swift").first
                ?? context.files.find(from: context.iosDirectory, name: "*SignIn*View*.swift").first
        }
        guard let signal = auth else { return [] }
        var present = false
        let appMetadata = context.layout.appMetadataDirectory
        if context.hasStoreAssets, context.files.isDirectory(appMetadata) {
            present = ["review_demo_account_name.txt", "review_notes.txt"].contains {
                LocaleMetadataParity.hasContent(context.files.url(for: "\(appMetadata)/\($0)"))
            }
        }
        let notes = context.layout.reviewPrepNotes
        if !present, !notes.isEmpty, context.files.isFile(notes) {
            present = SourceSearch.fileContains(#/demo|review.*(account|credential)|test.*account/#, file: notes, files: context.files, ignoreCase: true)
        }
        if present {
            out.pass("2.1 Demo account — credential login present and reviewer demo credentials/notes found")
        } else {
            out.warn("2.1 Demo account — a credential login was detected (e.g. \(ScanContext.basename(signal))) but no demo account/credentials for App Review found (metadata/review_demo_account_name.txt, metadata/review_notes.txt or .reviewPrepNotes); apps behind a login must give reviewers working credentials (2.1)")
        }
        return out.findings
    }
}

/// 2.5.2 native hot-patching frameworks.
struct ExecutableCodeDownload: PrecheckRule {
    static let id = RuleID.executableCodeDownload
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory,
              let hot = context.firstAppSource(matching: #/import JSPatch|JSPatch\.|[Jj][Ss][Pp]atch|import Rollout|Rollout\.|rollout\.io|DynamicCocoa|import SwiftPatch/#)
        else { return [] }
        out.warn("2.5.2 Executable code — a hot-patch / remote-code framework was detected (e.g. \(ScanContext.basename(hot))); apps may not download or run code that changes features (JSPatch/Rollout-style native hot-patching). Allowed JS-bundle OTA (e.g. React Native CodePush) is fine — verify this is not native hot-patching (2.5.2)")
        return out.findings
    }
}

/// 2.5.4 background modes declared without matching API use.
struct BackgroundModesUnused: PrecheckRule {
    static let id = RuleID.backgroundModesUnused
    static let scope = RuleScope.source

    /// The APIs that show each background mode is used.
    static var usage: [String: any SearchPattern] {
        [
            "location": #/CLLocationManager|CoreLocation/#,
            "audio": #/AVAudioSession|AVPlayer|AVAudioPlayer|AVQueuePlayer|AVAudioEngine|AVKit|VideoPlayer|AVPlayerViewController|MPMusicPlayerController|MPNowPlayingInfoCenter/#,
            "voip": #/PushKit|PKPushRegistry|CallKit|CXProvider/#,
            "fetch": #/BGAppRefreshTask|BGTaskScheduler|BackgroundTasks|setMinimumBackgroundFetchInterval|performFetchWithCompletionHandler/#,
            "processing": #/BGProcessingTask|BGTaskScheduler|BackgroundTasks/#,
            "bluetooth-central": #/CoreBluetooth|CBCentralManager|CBPeripheralManager/#,
            "bluetooth-peripheral": #/CoreBluetooth|CBCentralManager|CBPeripheralManager/#,
            "remote-notification": #/didReceiveRemoteNotification|UNUserNotificationCenter|registerForRemoteNotifications/#,
        ]
    }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let plist = context.infoPlist
        let info = context.effectiveInfoPlist
        guard info.isAvailable, context.hasIOSDirectory else { return [] }
        let modes = info.strings("UIBackgroundModes")
        guard !modes.isEmpty else { return [] }
        var unused = ""
        for mode in modes where !mode.isEmpty {
            guard let pattern = Self.usage[mode] else { continue }
            if !context.appSourcesContain(pattern) { unused += " \(mode)" }
        }
        if unused.isEmpty {
            out.pass("2.5.4 Background modes — declared modes have matching API usage")
        } else {
            out.warn("2.5.4 Background modes —\(unused) declared in UIBackgroundModes but no matching API usage found in Swift; declare only the background modes the app actually uses (2.5.4)", file: plist)
        }
        return out.findings
    }
}
