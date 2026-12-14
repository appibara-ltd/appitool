import Foundation

// Gap records, privacy and purpose-string checks, and the store listing checks.
// Messages are part of the finding id (which baselines match on), so changing one resets its baseline entry.

/// No store assets folder: the store-listing checks never ran.
struct StoreListingGap: PrecheckRule {
    static let id = RuleID.storeListingNotAudited
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard !context.hasStoreAssets else { return [] }
        let rules = RuleID.rules(withEvidence: .metadata).filter { !MetadataReview.checks.contains($0) }
        out.skip("metadata — no store assets folder found; \(rules.count) store-listing checks did not run. Run `appitool apple metadata download` and `appitool apple assets download`, or point --store-assets (or storeAssetsDir in \(PrecheckConfig.defaultFileName)) at a folder with <locale>/metadata/*.txt.")
        out.detail(rules.map(\.rawValue).joined(separator: " "))
        return out.findings
    }
}

/// React Native, Flutter or Kotlin Multiplatform: the Swift/ObjC greps under-detect.
struct FrameworkGap: PrecheckRule {
    static let id = RuleID.frameworkNotAudited
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        let framework = context.framework.framework
        guard framework != .native else { return [] }
        var out = output(context)
        let rules = RuleID.rules(withEvidence: .source, through: 55)
        let name = framework.rawValue
        out.skip("framework — \(rules.count) code-level checks under-detect on \(name) (source greps read Swift/ObjC only): the metadata, manifest, resource and build-setting checks apply in full, but a \(name) app's logic lives outside the files those checks read, so a clean result from them is partial. Review the listed guidelines against the \(name) code by hand, or also check the built app with --path.")
        out.detail(rules.map(\.rawValue).joined(separator: " "))
        return out.findings
    }
}

/// 5.1.1 Required Reason API parity with PrivacyInfo.xcprivacy.
struct PrivacyManifestParity: PrecheckRule {
    static let id = RuleID.privacyManifestParity
    static let scope = RuleScope.source

    static var categories: [(String, any SearchPattern)] {
        [
            ("UserDefaults", #/UserDefaults|@AppStorage/#),
            ("FileTimestamp", #/attributesOfItem|fileCreationDate|fileModificationDate|creationDateKey|contentModificationDateKey|contentModificationDate/#),
            ("SystemBootTime", #/systemUptime|mach_absolute_time|CACurrentMediaTime\(\)/#),
            ("DiskSpace", #/volumeAvailableCapacity|volumeTotalCapacity/#),
            ("ActiveKeyboard", #/activeInputModes|UITextInputMode/#),
        ]
    }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let privacy = context.layout.privacyManifest
        if !context.hasIOSDirectory {
            out.skip("layout — could not auto-detect the iOS source dir, so the Required Reason API parity check did not run; set .iosSourceDir in \(context.config.displayName)")
        } else if privacy.isEmpty {
            out.fail("5.1.1 Required Reason API — the app has no PrivacyInfo.xcprivacy of its own (required since May 2024 for apps using Required Reason APIs; a manifest inside a framework or SDK bundle covers only that SDK)", file: context.infoPlist)
        } else {
            for (category, pattern) in Self.categories {
                let hit = context.firstAppSource(matching: pattern)
                let declared = SourceSearch.lineCount(SourceSearch.pattern("NSPrivacyAccessedAPICategory" + category), file: privacy, files: context.files)
                if let hit, declared == 0 {
                    out.fail("5.1.1 Required Reason API — '\(category)' used in code (e.g. \(hit)) but not declared in PrivacyInfo.xcprivacy", file: privacy)
                } else if hit == nil, declared > 0 {
                    out.confidenceOverride = .judgmentCall
                    out.warn("5.1.1 PrivacyInfo — '\(category)' declared but no code usage grepped (may be a false positive, verify manually)", file: privacy)
                    out.confidenceOverride = nil
                } else if hit != nil, declared > 0 {
                    out.pass("5.1.1 Required Reason API — '\(category)' parity OK")
                }
            }
        }
        return out.findings
    }
}

/// 5.1.1 purpose strings: empty values and frameworks used without their key.
struct UsageDescriptionCrosscheck: PrecheckRule {
    static let id = RuleID.usageDescriptionCrosscheck
    static let scope = RuleScope.source

    /// An API that needs a permission, and the Info.plist keys of which any one satisfies it.
    /// Each pattern names a call that actually asks for access, not a framework import: a bare
    /// `import CoreLocation` (coordinates, geocoding), `ContactsUI`'s picker, a photos-only image
    /// picker and audio playback need no purpose string.
    struct PermissionCheck {
        let pattern: any SearchPattern
        let keys: [String]
        let message: String
    }

    static var permissionChecks: [PermissionCheck] {
        [
            PermissionCheck(
                pattern: #/\bimport (FamilyControls|ManagedSettings|DeviceActivity)\b|\b(FamilyControls|ManagedSettings|DeviceActivity)\./#,
                keys: ["NSFamilyControlsUsageDescription"],
                message: "5.1.1 framework 'FamilyControls' imported but Info.plist is missing 'NSFamilyControlsUsageDescription'"
            ),
            PermissionCheck(
                pattern: #/requestWhenInUseAuthorization|requestAlwaysAuthorization|requestTemporaryFullAccuracyAuthorization|startUpdatingLocation|\.requestLocation\(|startMonitoringSignificantLocationChanges|startMonitoringVisits|startMonitoring\(for:|CLLocationUpdate\.liveUpdates|CLServiceSession|CLMonitor\b|\bLocationButton\b/#,
                keys: ["NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription"],
                message: "5.1.1 location access requested (CoreLocation) but Info.plist is missing 'NSLocationWhenInUseUsageDescription'"
            ),
            PermissionCheck(
                pattern: #/\bCNContactStore\b/#,
                keys: ["NSContactsUsageDescription"],
                message: "5.1.1 contacts accessed (CNContactStore) but Info.plist is missing 'NSContactsUsageDescription'"
            ),
            PermissionCheck(
                pattern: #/\bimport HealthKit\b|\bHKHealthStore\b/#,
                keys: ["NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription"],
                message: "5.1.1 framework 'HealthKit' imported but Info.plist is missing 'NSHealthShareUsageDescription'"
            ),
            PermissionCheck(
                pattern: #/\bAVCaptureDevice\b|\bAVCaptureSession\b|sourceType\s*[:=]\s*(UIImagePickerController\.SourceType)?\.camera\b|UIImagePickerControllerSourceTypeCamera|\bVNDocumentCameraViewController\b|\bDataScannerViewController\b/#,
                keys: ["NSCameraUsageDescription"],
                message: "5.1.1 camera capture API used but Info.plist is missing 'NSCameraUsageDescription'"
            ),
            PermissionCheck(
                pattern: #/\bAVAudioRecorder\b|\.inputNode\b|AVAudioSession[^;]*\.(playAndRecord|record)\b|AVCaptureDevice[^;)]*\.audio|requestAccess\(for:\s*\.audio|requestRecordPermission|SFSpeechAudioBufferRecognitionRequest/#,
                keys: ["NSMicrophoneUsageDescription"],
                message: "5.1.1 microphone/recording API used but Info.plist is missing 'NSMicrophoneUsageDescription'"
            ),
        ]
    }

    static var photosRead: some SearchPattern { #/\bPHAsset\b|PHFetchResult|PHImageManager|PHAssetCollection/# }
    /// Saving to the photo library. A bare `performChanges` also belongs to other APIs, so it
    /// only counts on `PHPhotoLibrary`.
    static var photosAdd: some SearchPattern { #/PHAssetCreationRequest|PHAssetChangeRequest|UIImageWriteToSavedPhotosAlbum|UISaveVideoAtPathToSavedPhotosAlbum|PHPhotoLibrary\.shared\(\)\.performChanges/# }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let plist = context.infoPlist
        let info = context.effectiveInfoPlist
        guard info.isAvailable else {
            if context.hasIOSDirectory {
                out.skip("5.1.1 Info.plist not found at \(plist) and the app target sets no INFOPLIST_KEY_* build settings — the purpose-string cross-check did not run (set .iosSourceDir, or verify purpose strings by hand)", file: plist)
            }
            return out.findings
        }

        // A purpose string that is present but empty.
        for (key, value) in info.purposeStrings where value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.evidenceOverride = .manifest
            out.fail("5.1.1 Purpose String — EMPTY:\(key) (empty usage description is rejected by App Review)", file: plist)
            out.evidenceOverride = nil
        }

        for check in Self.permissionChecks where context.appSourcesContain(check.pattern) {
            if !check.keys.contains(where: info.has) {
                out.fail(check.message, file: plist)
            }
        }
        if context.appSourcesContain(Self.photosRead) {
            if !info.has("NSPhotoLibraryUsageDescription") {
                out.fail("5.1.1 Photos read API used but Info.plist is missing 'NSPhotoLibraryUsageDescription'", file: plist)
            }
        } else if context.appSourcesContain(Self.photosAdd) {
            if !info.has("NSPhotoLibraryAddUsageDescription") {
                out.fail("5.1.1 Photos add-only API used but Info.plist is missing 'NSPhotoLibraryAddUsageDescription'", file: plist)
            }
        }
        return out.findings
    }
}

/// Ad, attribution and IDFA SDK signals, shared by the ATT checks.
enum TrackingSignals {
    static var trackingSDK: some SearchPattern { #/advertisingIdentifier|ASIdentifierManager|import AdSupport|GADMobileAds|GoogleMobileAds|AppLovinSDK|ALSdk|AppsFlyerLib|import Adjust|Adjust\.|FBAudienceNetwork|BranchSDK|IronSource|UnityAds|VungleAds|Chartboost|InMobi|IMSdk|MTGSDK|PAGAdSDK|BUAdSDK|import Singular|SingularConfig|KochavaTracker|KVATracker|TenjinSDK/# }
    static var att: some SearchPattern { #/AppTrackingTransparency|ATTrackingManager/# }
}

/// 5.1.2 App Tracking Transparency used without its purpose string.
struct ATTUsage: PrecheckRule {
    static let id = RuleID.attUsage
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let tracking = context.firstAppSource(matching: TrackingSignals.trackingSDK)
        if let att = context.firstAppSource(matching: TrackingSignals.att) {
            if context.infoPlistDeclares("NSUserTrackingUsageDescription") {
                out.pass("5.1.2 ATT — used + NSUserTrackingUsageDescription present")
            } else {
                out.fail("5.1.2 ATT framework imported but NSUserTrackingUsageDescription missing in Info.plist (\(att))", file: context.infoPlist)
            }
        } else if tracking == nil {
            out.pass("5.1.2 ATT — not used (no tracking)")
        }
        return out.findings
    }
}

/// 2.3.10 other platforms named in the store listing.
struct CompetitorMentions: PrecheckRule {
    static let id = RuleID.competitorMentions
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasStoreAssets else { return [] }
        let pattern = #/Android|Google\s?Play|Play\s?Store|Windows\s?Phone|Samsung Galaxy|Huawei AppGallery|F-Droid/#
        let hits = SourceSearch.hits(pattern, in: context.allMetadataFiles(), files: context.files, skipBinary: true).prefix(30)
        if hits.isEmpty {
            out.pass("2.3.10 Other-platform mentions — metadata clean")
        } else {
            out.fail("2.3.10 Other-platform mention — banned reference in metadata:")
            out.detail(hits.map(\.formatted).joined(separator: "\n"))
        }
        return out.findings
    }
}

/// 2.3.1 metadata length limits, in Unicode code points like App Store Connect.
struct MetadataCharLimits: PrecheckRule {
    static let id = RuleID.metadataCharLimits
    static let scope = RuleScope.source

    static let limits: [(String, Int, String)] = [
        ("name.txt", 30, "name"), ("subtitle.txt", 30, "subtitle"), ("keywords.txt", 100, "keywords"),
        ("promotional_text.txt", 170, "promo"), ("description.txt", 4000, "description"),
        ("whats_new.txt", 4000, "whats_new"),
    ]

    /// The text length in Unicode code points, with `\r\n` and `\r` counted as one line break and trailing line breaks dropped.
    static func length(of url: URL) -> Int? {
        guard let data = FileManager.default.contents(atPath: url.path),
              var text = String(data: data, encoding: .utf8) else { return nil }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        while text.hasSuffix("\n") { text.removeLast() }
        return text.unicodeScalars.count
    }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        for locale in context.layout.locales {
            let directory = context.layout.localeMetadataDirectory(locale)
            guard context.files.isDirectory(directory) else { continue }
            for (name, limit, label) in Self.limits {
                let file = "\(directory)/\(name)"
                guard context.files.isFile(file), let length = Self.length(of: context.files.url(for: file)) else { continue }
                if length > limit {
                    out.fail("2.3.7 \(label)[\(locale)] — \(file) \(length) chars (limit \(limit))", file: file)
                }
            }
        }
        return out.findings
    }
}

/// 2.3 every locale carries the required listing files.
struct LocaleMetadataParity: PrecheckRule {
    static let id = RuleID.localeMetadataParity
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let locales = context.layout.locales
        guard !locales.isEmpty else { return [] }
        for locale in locales {
            let directory = context.layout.localeMetadataDirectory(locale)
            guard context.files.isDirectory(directory) else {
                if context.layout.localesFromConfig {
                    out.warn("2.3 Locale '\(locale)' is in \(PrecheckConfig.defaultFileName) but has no metadata folder (\(directory)) — add it or remove '\(locale)' from the config 'locales' list")
                } else {
                    out.fail("2.3 Locale missing — \(directory) does not exist")
                }
                continue
            }
            for name in ["name.txt", "subtitle.txt", "description.txt", "keywords.txt"] {
                let file = "\(directory)/\(name)"
                if Self.hasContent(context.files.url(for: file)) { continue }
                if name == "name.txt" || name == "description.txt" {
                    out.fail("2.3 Metadata missing — \(file) is empty or absent")
                } else {
                    out.confidenceOverride = .judgmentCall
                    out.warn("2.3 Metadata gap — \(file) is empty or absent (optional in App Store Connect, but every other locale should not be the only place it exists)")
                    out.confidenceOverride = nil
                }
            }
        }
        out.pass("2.3 Localized metadata — checked \(locales.count) locales")
        return out.findings
    }

    /// True when the file exists and is not empty.
    static func hasContent(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return ((attributes?[.size] as? NSNumber)?.intValue ?? 0) > 0
    }
}

/// 2.3.3 screenshots for every locale, in `<store assets>/<locale>/<display type>/`.
struct ScreenshotsPerLocale: PrecheckRule {
    static let id = RuleID.screenshotsPerLocale
    static let scope = RuleScope.source

    static let imagePatterns = ["*.png", "*.jpg", "*.jpeg"]

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let store = context.storeAssetsDirectory
        let locales = context.layout.locales
        guard context.hasStoreAssets, locales.contains(where: { !context.screenshotFolders($0).isEmpty }) else {
            out.skip("2.3.3 Screenshots — no screenshots in the store assets folder; the screenshot checks (count per locale, format, dimensions) did not run. Run `appitool apple assets download`, or point --store-assets at a folder with <locale>/<display type>/ images.")
            return out.findings
        }
        for locale in locales {
            let folders = context.screenshotFolders(locale)
            guard !folders.isEmpty else {
                out.confidenceOverride = .judgmentCall
                out.warn("2.3.3 Screenshots — no screenshot folder for \(locale)")
                out.confidenceOverride = nil
                continue
            }
            let count = folders.reduce(0) { $0 + Self.images(in: $1, maxDepth: 1, files: context.files).count }
            if count == 0 {
                out.fail("2.3.3 Screenshots — \(locale) screenshot folders are empty (at least one iPhone screenshot required)")
            } else if count < 3 {
                out.confidenceOverride = .judgmentCall
                out.warn("2.3.3 Screenshots — \(locale) has only \(count) image(s) (3-10 recommended)")
                out.confidenceOverride = nil
            }
        }
        out.pass("2.3.3 Screenshots — checked \(locales.count) locales under \(store)")
        return out.findings
    }

    /// Image files (`.png`, `.jpg`, `.jpeg`) at most `maxDepth` levels under a folder.
    static func images(in directory: String, maxDepth: Int, files: FileIndex) -> [String] {
        files.walk(from: directory)
            .filter { item in
                item.depth <= maxDepth && item.entry.isRegularFile
                    && imagePatterns.contains { globMatch($0, String(item.entry.name)) }
            }
            .map(\.printed)
    }
}

/// 2.3.3 screenshot format and PNG dimensions. Warn-only.
struct ScreenshotDimensions: PrecheckRule {
    static let id = RuleID.screenshotDimensions
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasStoreAssets else { return [] }
        let images = context.layout.locales
            .flatMap { context.screenshotFolders($0) }
            .flatMap { ScreenshotsPerLocale.images(in: $0, maxDepth: 1, files: context.files) }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        for image in images {
            let url = context.files.url(for: image)
            let format = ImageHeader.format(of: url)
            if image.hasSuffix(".png") {
                guard format == .png else {
                    out.warn("2.3.3 Screenshot \(image) is not a valid PNG (file content does not match .png extension)", file: image)
                    continue
                }
                if let size = ImageHeader.pngDimensions(of: url) {
                    if !ImageHeader.isAcceptedScreenshotSize(width: size.width, height: size.height) {
                        out.warn("2.3.3 Screenshot \(image) is \(size.width)x\(size.height), which matches no known App Store screenshot size — verify against the current spec", file: image)
                    }
                } else {
                    out.confidenceOverride = .judgmentCall
                    out.warn("2.3.3 Screenshot \(image) — could not read PNG dimensions (possibly truncated)", file: image)
                    out.confidenceOverride = nil
                }
            } else if format != .jpeg {
                out.warn("2.3.3 Screenshot \(image) is not a valid JPEG (file content does not match extension)", file: image)
            }
        }
        return out.findings
    }
}
