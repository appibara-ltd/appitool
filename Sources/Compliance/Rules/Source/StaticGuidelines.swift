import Foundation

// Guideline checks over sources, resources, dependencies, property lists and store metadata.
// Each check returns a pass, a warning or a skip with its reason; a skip becomes a coverage gap.

/// One check's result.
public struct StaticOutcome: Sendable, Equatable {
    public enum Status: String, Sendable { case warn = "WARN", pass = "PASS", skip = "SKIP" }
    public let status: Status
    public let reason: String
    /// Root-relative path, or "" when the check names no file.
    public let file: String

    static func make(hit: Bool = false, reason: String = "", path: String? = nil, skip: Bool = false) -> StaticOutcome {
        StaticOutcome(
            status: skip ? .skip : hit ? .warn : .pass,
            reason: reason.isEmpty ? "No matching risk signal in scanned inputs." : reason,
            file: path ?? ""
        )
    }
}

/// The reader's result: one outcome per check id, plus the files it could not read.
public struct StaticGuidelineResult: Sendable {
    public var outcomes: [String: StaticOutcome]
    /// The number of inputs that could not be read, and the first three of their paths, sorted.
    public var inputGapCount: Int
    public var inputGapPaths: [String]
}

enum StaticGuidelines {
    /// Each check id with its guideline number, in the order the results are reported.
    static let table: [(id: RuleID, guideline: String)] = [
        (.releaseNotesSpecificity, "2.3.12"), (.deviceRestartInstructions, "2.4.4"), (.browserEngine, "2.5.6"),
        (.intentHandlerParity, "2.5.11"), (.callFilterControls, "2.5.12"), (.faceAuthentication, "2.5.13"),
        (.documentBrowserAccess, "2.5.15"), (.extensionBundleParity, "2.5.16"), (.matterExtension, "2.5.17"),
        (.extensionAdvertising, "2.5.18"), (.arIntegrationDepth, "4.2.1"), (.companionAppRequired, "4.2.3"),
        (.gameCenterIDSharing, "4.5.5"), (.metadataEmoji, "4.5.6"), (.miniappNativeBridge, "4.7.2"),
        (.appleEndorsementClaims, "5.2.4"), (.reviewMode, "2.5.19"), (.sharedLocationDescriptor, "2.3.6"),
        (.datingAgeDescriptor, "2.3.6"), (.onDemandResources, "2.1"), (.requiredDeviceCapabilities, "2.4.1"),
        (.reviewNotesCompleteness, "2.1"),
    ]

    static let independent: Set<RuleID> = [.releaseNotesSpecificity, .metadataEmoji, .appleEndorsementClaims, .datingAgeDescriptor]
    static let needsMain: Set<RuleID> = [.intentHandlerParity, .companionAppRequired, .requiredDeviceCapabilities]

    /// A check failed to read an input it needed.
    struct InputFailure: Error {
        let reason: String
    }

    /// Runs every guideline check over the repository, the metadata folder and the main Info.plist.
    static func evaluate(files: FileIndex, storeAssets: String, mainPlist: URL, excludes: [String], buildSettings: [String: String] = [:]) -> StaticGuidelineResult {
        var c = StaticInputs(files: files, storeAssets: storeAssets, mainPlist: mainPlist, excludes: excludes)
        c.mergeBuildSettings(buildSettings)
        var outcomes: [String: StaticOutcome] = [:]
        for (id, _) in table {
            if !independent.contains(id), c.src.isEmpty {
                outcomes[id.rawValue] = .make(reason: "Source directory unavailable or no source files were read.", skip: true)
                continue
            }
            if needsMain.contains(id), c.main.isEmpty {
                outcomes[id.rawValue] = .make(reason: "Main Info.plist unavailable for manifest comparison.", skip: true)
                continue
            }
            do {
                outcomes[id.rawValue] = try check(id, c, files: files)
            } catch let failure as InputFailure {
                outcomes[id.rawValue] = .make(reason: "Input could not be completely read: " + failure.reason, skip: true)
            } catch let error as StaticInputs.ReadError {
                // Only a file system error names the file; other read failures say "input".
                var name = "input"
                if case .os = error.kind { name = error.path }
                if error.isSpecial { name += " (special file skipped)" }
                outcomes[id.rawValue] = .make(reason: "Input could not be completely read: \(name) (\(error.reason))", skip: true)
            } catch {
                outcomes[id.rawValue] = .make(reason: "Input could not be completely read: input (read error)", skip: true)
            }
        }
        let unique = Set(c.gaps).sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
        return StaticGuidelineResult(outcomes: outcomes, inputGapCount: unique.count, inputGapPaths: Array(unique.prefix(3)))
    }

    static func check(_ id: RuleID, _ c: StaticInputs, files: FileIndex) throws -> StaticOutcome {
        switch id {
        case .releaseNotesSpecificity: return try releaseNotes(c)
        case .deviceRestartInstructions: return restart(c)
        case .browserEngine: return browser(c)
        case .intentHandlerParity: return intents(c)
        case .callFilterControls: return callFilter(c)
        case .faceAuthentication: return faceAuth(c)
        case .documentBrowserAccess: return documents(c)
        case .extensionBundleParity: return extensionParity(c)
        case .matterExtension: return matter(c)
        case .extensionAdvertising: return extensionAds(c)
        case .arIntegrationDepth: return arDepth(c)
        case .companionAppRequired: return companion(c)
        case .gameCenterIDSharing: return gameIDs(c)
        case .metadataEmoji: return emoji(c, files: files)
        case .miniappNativeBridge: return miniapp(c)
        case .appleEndorsementClaims: return try endorsements(c)
        case .reviewMode: return reviewModeSwitch(c)
        case .sharedLocationDescriptor: return try sharedLocation(c)
        case .datingAgeDescriptor: return try datingDescriptor(c)
        case .onDemandResources: return onDemandResources(c)
        case .requiredDeviceCapabilities: return requiredCapabilities(c)
        case .reviewNotesCompleteness: return try reviewNotes(c)
        default: return .make(skip: true)
        }
    }

    // MARK: Helpers

    /// `hit_file`: the first file whose text matches, case-insensitively.
    static func hitFile(_ files: [(path: String, text: String)], _ pattern: any SearchPattern) -> String? {
        let compiled = pattern.compiled(ignoreCase: true)
        return files.first { SourceSearch.matches(compiled, in: $0.text, ignoreCase: true) }?.path
    }

    static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    static func isSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    static func isFile(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
    }

    /// Reads a file outside the walk with the same checks (size, UTF-8) as walked files.
    static func text(_ url: URL, _ c: StaticInputs) throws -> String {
        try StaticInputs.checkedText(url, display: c.display(url))
    }

    /// `<locale>/metadata/<name>.txt` for every locale folder of the store assets, names in the order given.
    static func metadataFiles(_ c: StaticInputs, _ names: [String]) throws -> [URL] {
        let base = c.storeAssets
        guard isDirectory(base), !isSymlink(base) else { return [] }
        let folders = ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? [])
            .filter(Layout.isLocaleName)
            .sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
            .map { base.appendingPathComponent($0).appendingPathComponent("metadata") }
            .filter { isDirectory($0) && !isSymlink($0) }
        var files: [URL] = []
        for folder in folders {
            for name in names {
                let file = folder.appendingPathComponent(name + ".txt")
                if isFile(file) || isSymlink(file) { files.append(file) }
            }
        }
        for file in files {
            do {
                _ = try text(file, c)
            } catch let error as StaticInputs.ReadError {
                let name = error.path + (error.isSpecial ? " (special file skipped)" : "")
                throw InputFailure(reason: name + ": " + error.reason)
            }
        }
        return files
    }

    // MARK: Checks

    static func appVersion(_ c: StaticInputs) throws -> String {
        let version = StaticInputs.string(c.main["CFBundleShortVersionString"])
        if SourceSearch.wholeMatch(#/\d+(?:\.\d+){1,2}/#, version) { return version }
        var versions: [String] = []
        for file in c.files where StaticInputs.suffix(of: file.path) == ".pbxproj" {
            for groups in SourceSearch.groups(#/\bMARKETING_VERSION\s*=\s*"?(\d+(?:\.\d+){1,2})"?\s*;/#, in: StaticInputs.uncomment(file.text)) {
                if let value = groups.first, !versions.contains(value) { versions.append(value) }
            }
        }
        return versions.count == 1 ? versions[0] : ""
    }

    static func releaseNotes(_ c: StaticInputs) throws -> StaticOutcome {
        let files = try metadataFiles(c, ["whats_new"])
        if files.isEmpty { return .make(reason: "What's New text (whats_new.txt) unavailable.", skip: true) }
        let version = try appVersion(c)
        var initialEmpty = false
        for file in files {
            let value = try text(file, c).trimmingCharacters(in: .whitespacesAndNewlines)
            let description = file.deletingLastPathComponent().appendingPathComponent("description.txt")
            var same = false
            if isFile(description), !isSymlink(description) {
                let other = try text(description, c)
                same = value == other.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if value.isEmpty, version == "1.0" || version == "1.0.0" {
                initialEmpty = true
                continue
            }
            if value.isEmpty, version.isEmpty {
                return .make(hit: true, reason: "Empty release notes with unknown version; low-confidence update review.", path: c.display(file))
            }
            if value.isEmpty || SourceSearch.wholeMatch(#/lorem(?: ipsum)?[.!]?|TODO|N[/-]A/#, value, ignoreCase: true) || same {
                return .make(hit: true, reason: "Release notes are empty, a placeholder, or repeat the description.", path: c.display(file))
            }
        }
        if initialEmpty { return .make(reason: "empty release notes accepted for the initial version") }
        return .make(reason: "Release notes contain specific non-placeholder text.")
    }

    static func restart(_ c: StaticInputs) -> StaticOutcome {
        let source = c.src.filter { !SourceSearch.matches(#/(?m)^\s*(?:@testable\s+)?import\s+(?:Testing|XCTest)\b/#, in: $0.text) }
        var path = hitFile(source, #/"[^"\n]{0,512}(?:restart your device|reboot|change your settings in Settings\s*>\s*General)[^"\n]{0,512}"/#)
        path = path ?? hitFile(c.resources, #/restart your device|\breboot\b|change your settings in Settings\s*>\s*General/#)
        return .make(hit: path != nil, reason: path != nil ? "Device restart/settings instruction string; inspect the user-facing context." : "", path: path)
    }

    static func dependencies(_ c: StaticInputs) -> [(path: String, text: String)] {
        c.files.filter { file in
            let name = String(file.path.split(separator: "/").last ?? "")
            return StaticInputs.dependencyNames.contains(name) || StaticInputs.suffix(of: file.path) == ".pbxproj"
        }.map { ($0.path, StaticInputs.uncomment($0.text)) }
    }

    static func browser(_ c: StaticInputs) -> StaticOutcome {
        let engine = #/[\"'][^\"'\n]{0,512}\b(?:Chromium|CEF|Gecko|Blink)\b(?![^\"'\n]{0,512}\.(?:swift|m|mm|h|storyboard|xib)[\"'])|\b(?:Chromium|CEF|Gecko|Blink)\.framework/#
        let path = dependencies(c).first { SourceSearch.matches(engine, in: $0.text) }?.path
        if let legacy = hitFile(c.src, #/\bUIWebView\s*(?:\(|[*>])|:\s*UIWebView\b/#) {
            return .make(hit: true, reason: "Deprecated UIWebView reference; verify the shipping target and Xcode SDK before removal.", path: legacy)
        }
        return .make(hit: path != nil, reason: path != nil ? "Non-WebKit engine dependency signal; verify entitlement and regional eligibility." : "", path: path)
    }

    static func intents(_ c: StaticInputs) -> StaticOutcome {
        let declared = c.plists.contains { plist in
            StaticInputs.truthy(plist.value["INIntentsSupported"])
                || SourceSearch.matches(#/intent/#, in: StaticInputs.flatten(plist.value["NSExtension"]), ignoreCase: true)
        }
        let handler = hitFile(c.src, #/\b(?:INExtension|INIntentHandlerProviding|\w+IntentHandling)\b|func\s+handler\s*\(\s*for\s+intent/#)
        let modern = hitFile(c.src, #/:\s*(?:\w+\s*,\s*)?(?:AppIntent|AppShortcutsProvider)\b/#)
        let bad = (declared && handler == nil && modern == nil) || (handler != nil && !declared)
        return .make(
            hit: bad,
            reason: bad ? "Intent declaration/legacy handler mismatch; inspect target membership. AppIntent discovery needs no legacy plist." : "No intent parity mismatch (or intents not used).",
            path: handler
        )
    }

    static func callFilter(_ c: StaticInputs) -> StaticOutcome {
        let path = hitFile(c.src, #/\b(?:ILMessageFilterExtension|CXCallDirectoryProvider|CXCallDirectoryManager)\b/#)
        let ui = hitFile(c.src, #/"[^"\n]{0,512}(?:blocked (?:numbers|callers)|call blocking|spam filter|blocking settings)[^"\n]{0,512}"/#)
            ?? hitFile(c.resources, #/blocked numbers|call blocking|spam filter/#)
        let bad = path != nil && ui == nil
        return .make(hit: bad, reason: bad ? "Call/filter API signal without a visible blocking-control label; inspect reachable settings." : "No missing filter-control signal (or APIs not used).", path: path)
    }

    static func faceAuth(_ c: StaticInputs) -> StaticOutcome {
        let native = hitFile(c.src, #/\b(?:LocalAuthentication|LAContext)\b/#)
        for file in c.src {
            let face = SourceSearch.matches(#/\b(?:VNFaceObservation|VNDetectFace\w*|FaceTecSDK|FacePhi)\b/#, in: file.text)
            let auth = SourceSearch.matches(#/login|authenticate|authentication|identity verification/#, in: file.text, ignoreCase: true)
            if face, auth, native == nil {
                return .make(hit: true, reason: "Face recognition and authentication context coexist without LocalAuthentication; inspect authentication design.", path: file.path)
            }
        }
        return .make(reason: "No custom face-authentication signal (or native authentication present).")
    }

    static func documents(_ c: StaticInputs) -> StaticOutcome {
        if hitFile(c.src, #/\bUIDocumentPicker\w*\b|\.fileImporter\s*\(|\bUIDocumentBrowserViewController\b/#) != nil {
            return .make(reason: "System document access is used; inspect custom browser reachability separately.")
        }
        let title = hitFile(c.src, #/(?:navigationTitle|Text|title\s*=)\s*\(?\s*"(?:My Files|Files|Documents)"/#)
            ?? hitFile(c.resources, #/"(?:My Files|Files|Documents)"/#)
        let custom = title == nil ? nil : c.src.first { file in
            SourceSearch.matches(#/FileManager\.default\.contentsOfDirectory|\benumerator\s*\(\s*at\s*:/#, in: file.text)
                && SourceSearch.matches(#/\b(?:List|Table|UICollectionView|UITableView)\b/#, in: file.text)
        }?.path
        return .make(hit: custom != nil, reason: custom != nil ? "Custom file-browser signal without system document access; inspect Files/iCloud availability." : "No custom file-browser signal.", path: custom)
    }

    static func extensionParity(_ c: StaticInputs) -> StaticOutcome {
        if c.extensions.isEmpty { return .make(reason: "No discoverable extension target.") }
        let mainID = StaticInputs.string(c.main["CFBundleIdentifier"])
        if mainID.isEmpty || mainID.contains("$(") || mainID.contains("${") {
            return .make(reason: "Main bundle identifier is absent or build-setting-derived; archive verification required.", skip: true)
        }
        for plist in c.extensions {
            let bundleID = StaticInputs.string(plist.value["CFBundleIdentifier"])
            if bundleID.isEmpty || bundleID.contains("$(") || bundleID.contains("${") {
                return .make(reason: "Extension bundle id resolved by build settings; archive verification required.", path: plist.path, skip: true)
            }
            if !bundleID.hasPrefix(mainID + ".") {
                return .make(hit: true, reason: "Extension bundle identifier is missing or lacks the main-app prefix; verify target configuration.", path: plist.path)
            }
        }
        return .make(reason: "Literal extension bundle identifiers share the main-app prefix.")
    }

    static func matter(_ c: StaticInputs) -> StaticOutcome {
        let path = hitFile(c.src, #/\bimport\s+(?:MatterSupport|Matter)\b/#)
        let entitlement = c.plists.contains { $0.value["com.apple.developer.matter.allow-setup-payload"] != nil }
        let supported = c.extensions.contains { SourceSearch.matches(#/matter/#, in: StaticInputs.flatten($0.value["NSExtension"]), ignoreCase: true) }
        let bad = (path != nil || entitlement) && !supported
        return .make(hit: bad, reason: bad ? "Matter setup signal without a discoverable MatterSupport extension; verify target configuration." : "No missing Matter extension signal (or Matter not used).", path: path)
    }

    /// An advertising or attribution SDK imported by name.
    static var adImport: some SearchPattern { #/(?:import\s+|@import\s+|#import\s*[<"])(?:GoogleMobileAds|GADMobileAds|AppLovinSDK|ALSdk|AppsFlyerLib|\bAdjust\b|FBAudienceNetwork|BranchSDK|IronSource|UnityAds|VungleAds|Chartboost|InMobi|IMSdk|MTGSDK|PAGAdSDK|BUAdSDK|\bSingular\b|KochavaTracker|TenjinSDK)\b/# }

    static func extensionAds(_ c: StaticInputs) -> StaticOutcome {
        if c.extensions.isEmpty { return .make(reason: "No discoverable extension target; not applicable.", skip: true) }
        for plist in c.extensions {
            let parent = plist.path.lastIndex(of: "/").map { String(plist.path[..<$0]) } ?? ""
            let parentName = parent.split(separator: "/").last.map(String.init) ?? ""
            if parent.isEmpty || ["ios", "Sources", "src"].contains(parentName) {
                return .make(reason: "Extension source dir unresolved; inspect target membership.", path: plist.path, skip: true)
            }
            let files = c.src.filter { $0.path.hasPrefix(parent + "/") }
            if let path = hitFile(files, adImport) {
                return .make(hit: true, reason: "Advertising/attribution SDK imported by extension-directory source; verify extension target membership.", path: path)
            }
        }
        return .make(reason: "No advertising import in discovered extension directories; resolved link phases are not audited.")
    }

    static func arDepth(_ c: StaticInputs) -> StaticOutcome {
        guard let path = hitFile(c.src, #/\bimport\s+ARKit\b/#) ?? hitFile(c.files, #/ARKit\.framework/#) else {
            return .make(reason: "ARKit not used.")
        }
        let sessions = c.src.filter { SourceSearch.matches(#/\b(?:ARSession|ARView|RealityKit)\b/#, in: $0.text) }
        let screens = c.src.reduce(0) { $0 + SourceSearch.matchCount(#/struct\s+\w+\s*:\s*View\b|class\s+\w+\s*:\s*UIViewController\b/#, in: $1.text) }
        let bad = sessions.count == 1 && screens < 2
        return .make(hit: bad, reason: bad ? "AR use is confined to one source file with fewer than two view declarations; low-confidence depth review, not proof of inadequate AR." : "No narrow AR-depth signal.", path: path)
    }

    static func companion(_ c: StaticInputs) -> StaticOutcome {
        let path = hitFile(c.src, #/"[^"\n]{0,512}(?:download|install)[ \t]{1,60}[^"\n]{1,60}[ \t]{1,60}to (?:continue|proceed|use)[^"\n]{0,512}"/#)
            ?? hitFile(c.resources, #/(?:download|install)[ \t]{1,60}[^"\n]{1,60}[ \t]{1,60}to (?:continue|proceed|use)/#)
        let bad = StaticInputs.truthy(c.main["LSApplicationQueriesSchemes"]) && path != nil
        return .make(hit: bad, reason: bad ? "App-query schemes coexist with an install-to-continue instruction; inspect whether core functionality requires another app." : "", path: bad ? path : nil)
    }

    static func gameIDs(_ c: StaticInputs) -> StaticOutcome {
        for file in c.src where SourceSearch.matches(#/\bGameKit\b/#, in: file.text)
            && SourceSearch.matches(#/\b(?:playerID|gamePlayerID|teamPlayerID)\b/#, in: file.text)
            && SourceSearch.matches(#/\b(?:URLRequest|URLSession|Analytics\.logEvent|Mixpanel|Amplitude)\b/#, in: file.text) {
            return .make(hit: true, reason: "Game Center identifier and network/analytics code coexist in one file; trace actual data flow before concluding sharing.", path: file.path)
        }
        return .make(reason: "No co-located Game Center identifier/network signal (or GameKit not used).")
    }

    static func emoji(_ c: StaticInputs, files: FileIndex) -> StaticOutcome {
        guard isDirectory(c.root) else { return .make(reason: "Asset root is unavailable.", skip: true) }
        let tree = StaticInputs.tree(files)
        var seen = 0
        var found: String?
        func visit(_ directory: String) {
            guard found == nil else { return }
            let children = tree[directory] ?? []
            var directories: [FileIndex.Entry] = []
            var names: [FileIndex.Entry] = []
            for entry in children {
                if entry.isDirectory || (entry.isSymlink && files.isDirectory(entry.path)) {
                    directories.append(entry)
                } else {
                    names.append(entry)
                }
            }
            seen += names.count
            let kept = directories.filter { entry in
                !entry.isSymlink && !StaticInputs.pruned.contains { globMatch($0, String(entry.name)) }
            }
            for entry in kept + names {
                let name = String(entry.name)
                let lower = name.lowercased()
                var suspect = lower.hasSuffix(".imageset") && lower.contains("emoji")
                suspect = suspect || lower == "applecoloremoji.ttc"
                suspect = suspect || (SourceSearch.matches(#/(?:^|[_ -])(?:applecoloremoji|emoji)(?:[_ -]|\.)/#, in: name, ignoreCase: true)
                    && StaticInputs.suffix(of: name).lowercased() == ".png")
                if suspect {
                    found = entry.path
                    return
                }
            }
            for entry in kept {
                visit(entry.path)
                if found != nil { return }
            }
        }
        visit("")
        if let found {
            return .make(hit: true, reason: "Possible embedded Apple emoji artwork by asset name; low-confidence visual/license review required.", path: found)
        }
        if seen == 0 { return .make(reason: "No project files were read; emoji artwork assets not audited.", skip: true) }
        return .make(reason: "Apple emoji artwork asset signal not used.")
    }

    static func miniapp(_ c: StaticInputs) -> StaticOutcome {
        let terms: [any SearchPattern] = [
            #/\bWKScriptMessageHandler\b/#,
            #/https?://[^"\s]{1,2048}(?:\.js\b|/scripts?/)/#,
            #/\bevaluateJavaScript\b/#,
            #/\b(?:CLLocationManager|AVCaptureSession|CNContactStore|requestWhenInUseAuthorization)\b/#,
        ]
        for file in c.src where terms.allSatisfy({ SourceSearch.matches($0, in: file.text) }) {
            return .make(hit: true, reason: "Remote JavaScript, message handler, evaluation and native-sensitive API coexist; inspect mini-app bridge exposure.", path: file.path)
        }
        return .make(reason: "No combined remote-script/native-sensitive bridge signal (or webview not used).")
    }

    static func endorsements(_ c: StaticInputs) throws -> StaticOutcome {
        let files = try metadataFiles(c, ["name", "subtitle", "description", "keywords", "promotional_text", "whats_new"])
        if files.isEmpty { return .make(reason: "Store metadata unavailable.", skip: true) }
        for file in files {
            let content = try text(file, c)
            guard SourceSearch.matches(#/Apple recommends|featured by Apple|Apple.s choice|Apple Design Award|#1 on the App Store|(?:official|endorsed by|approved by)\s+(?:Apple|App Store)/#, in: content, ignoreCase: true) else { continue }
            return .make(hit: true, reason: "Apple endorsement/official-product marketing claim; verify authorization and accuracy.", path: c.display(file))
        }
        return .make(reason: "No matched Apple endorsement claim in metadata.")
    }

    // 2.5.19 hidden / dormant / undocumented features.
    static var reviewModeKeys: some SearchPattern { #/(?:^|[^A-Za-z0-9])(?:isAppStoreReview|isAppReview|appStoreReview|appReviewMode|reviewMode|isReviewMode|inReviewMode|isUnderReview|underReview|isReviewing|isReviewBuild|reviewBuild|reviewerMode|hideForReview|hiddenForReview|hide_for_review|hidden_for_review|review_mode|is_under_review|under_review|appstore_review|app_review_mode|is_review_build)(?![A-Za-z0-9])/# }
    static var reviewBuildFlag: some SearchPattern { #/#if\s+!?\s*(?:APPSTORE|APP_STORE|APPSTORE_BUILD|APPSTORE_REVIEW|APP_REVIEW|REVIEW_BUILD|UNDER_REVIEW)\b/# }
    static var dateUnlock: some SearchPattern { #/(?:Date\(\)|Date\.now|\.timeIntervalSince1970)\s*[<>]=?\s*[A-Za-z_.]*(?:unlock|launch|golive|go_live|activation|enable|reveal|hidden|feature)[A-Za-z_.]*|[A-Za-z_.]*(?:unlock|launch|golive|go_live|activation|enable|reveal|hidden|feature)[A-Za-z_.]*\s*[<>]=?\s*(?:Date\(\)|Date\.now)/# }
    static var obfuscationTools: some SearchPattern { #/SwiftShield|swift-?obfuscator|iXGuard|Guardsquare|Arxan|Verimatrix|Promon|obfuscat/# }

    static func reviewModeSwitch(_ c: StaticInputs) -> StaticOutcome {
        let signals: [(any SearchPattern, Bool, String)] = [
            (reviewModeKeys, true, "review-detection or hide-for-review identifier"),
            (reviewBuildFlag, false, "App Store / review build-flag branch"),
            (dateUnlock, true, "date-based feature unlock"),
        ]
        for (pattern, ignoreCase, kind) in signals {
            if let path = c.src.first(where: { SourceSearch.matches(pattern, in: $0.text, ignoreCase: ignoreCase) })?.path {
                return .make(hit: true, reason: "Review-mode switch signal (" + kind + "): 2.5.19 forbids hidden, dormant or undocumented features; verify the branch only drops debug tooling and that every shipped feature is visible to App Review.", path: path)
            }
        }
        let path = hitFile(dependencies(c), obfuscationTools)
            ?? hitFile(c.src, #/\b(?:SwiftShield|ObfuscatedString|StringObfuscator|Obfuscator)\b|import\s+\w*Obfuscat\w*/#)
        if let path {
            return .make(hit: true, reason: "Code/string obfuscation tooling signal: 2.5.19 treats obfuscation used to hide undocumented features as grounds for removal and account termination; confirm nothing reviewable is concealed.", path: path)
        }
        return .make(reason: "No review-mode switch, App Store build-flag branch, date-based unlock or obfuscation tooling signal.")
    }

    // App Store Connect changes of November 2026.
    static var locationAPI: some SearchPattern { #/\bCLLocationManager\b|\bimport\s+CoreLocation\b|request(?:WhenInUse|Always)Authorization|\bCLLocationUpdate\b/# }
    static let locationKeys = ["NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription", "NSLocationAlwaysUsageDescription"]
    static var locationSharing: some SearchPattern { #/shar(?:e|ing)\s+(?:my\s+|your\s+|their\s+|live\s+|real-?time\s+|current\s+)*(?:location|whereabouts|position)|location\s+shar(?:e|ing)|live\s+location|(?:see|show|find|track)\s+(?:where\s+)?(?:your\s+|my\s+)?friends(?:\s+are)?(?:\s+on\s+the\s+map)?|friends?\s+(?:on\s+the\s+|nearby\s+)?map|nearby\s+(?:users|people|members|singles|friends)|people\s+(?:near|around)\s+you|share[A-Za-z]*Location|location[A-Za-z]*Shar/# }
    static var datingTerms: some SearchPattern { #/(?:^|[^a-z])(?:dating|singles|matchmak\w*|soulmates?|hook-?ups?|flirt\w*|swipe\s+(?:right|left)|(?:ai|virtual)\s+(?:girlfriend|boyfriend|companion|partner|lover)|romantic\s+(?:partner|match(?:es)?|connections?)|find\s+(?:your\s+)?(?:love|a\s+partner|a\s+date)|meet\s+(?:local\s+)?singles)(?![a-z])/# }
    static var odrSource: some SearchPattern { #/\bNSBundleResourceRequest\b|\b(?:conditionally)?[bB]eginAccessingResources\b|\bendAccessingResources\b/# }
    static var odrBuild: some SearchPattern { #/ENABLE_ON_DEMAND_RESOURCES\s*=\s*YES|ON_DEMAND_RESOURCES_(?:INITIAL_INSTALL_TAGS|PREFETCH_ORDER)\s*=\s*"?[^;"\s]|ASSET_PACK_MANIFEST_URL_PREFIX|EMBED_ASSET_PACKS_IN_PRODUCT_BUNDLE\s*=\s*YES|\bKnownAssetTags\b/# }
    static let baselineCapabilities: Set<String> = ["arm64", "armv7", "armv7s", "metal", "arkit", "wifi", "accelerometer", "opengles-1", "opengles-2", "opengles-3"]
    static var aiProviders: [(String, any SearchPattern)] {
        [
            ("OpenAI", #/api\.openai\.com|\bimport\s+OpenAI\b|\bOpenAIKit\b/#),
            ("Anthropic", #/api\.anthropic\.com|\bimport\s+Anthropic\b/#),
            ("Gemini", #/generativelanguage\.googleapis\.com|\bGoogleGenerativeAI\b|\bFirebaseVertexAI\b/#),
            ("Mistral", #/api\.mistral\.ai/#), ("OpenRouter", #/openrouter\.ai/#), ("Groq", #/api\.groq\.com/#),
            ("Perplexity", #/api\.perplexity\.ai/#), ("Together", #/api\.together\.xyz/#),
        ]
    }
    static var aiInNotes: some SearchPattern { #/\bAI\b|\bLLM\b|language model|OpenAI|GPT|Anthropic|Claude|Gemini|Mistral|OpenRouter|Groq|Perplexity|Together|external service/# }
    static var subscriptionAPI: some SearchPattern { #/\.autoRenewable\b|SubscriptionInfo|\bRenewalInfo\b|subscriptionGroupIdentifier|SKProductSubscriptionPeriod|\bsubscriptionPeriod\b|Purchases\.shared\.|\bRevenueCat\b/# }
    static var expiredInNotes: some SearchPattern { #/expired|lapsed|cancel+ed\s+subscription|non-?renewing|grace period|billing retry/# }
    static let roleWords = #"admin(?:istrator)?|teacher|student|parent|driver|rider|passenger|host|guest|coach|athlete|patient|doctor|clinician|therapist|provider|seller|buyer|merchant|vendor|employee|employer|manager|landlord|tenant|trainer|client|owner|moderator|organi[sz]er|attendee"#
    static var roleSignal: DynamicPattern {
        SourceSearch.pattern(#"(?:log\s*in|sign\s*in|log\s*on|continue|register|sign\s*up)\s+as\s+(?:an?\s+)?("# + roleWords + #")\b|"#
            + #"\b("# + roleWords + #")\s+(?:account|login|log-?in|sign-?in|portal|mode|dashboard|role)\b"#)
    }

    static func sharedLocation(_ c: StaticInputs) throws -> StaticOutcome {
        let usesLocation = hitFile(c.src, locationAPI) != nil || locationKeys.contains { c.main[$0] != nil }
        if !usesLocation {
            return .make(reason: "No location API or location usage key, so the Shared Location descriptor does not apply.")
        }
        var path = hitFile(c.src + c.resources, locationSharing)
        if path == nil {
            for file in try metadataFiles(c, ["description", "subtitle", "promotional_text", "keywords"]) {
                let content = try text(file, c)
                if SourceSearch.matches(locationSharing, in: content, ignoreCase: true) {
                    path = c.display(file)
                    break
                }
            }
        }
        if let path {
            return .make(hit: true, reason: "Location API plus copy about sharing location with other people: App Store Connect added the \"Shared Location\" age-rating content descriptor in November 2026 and every app must answer the new questions by 2027-01-12 (updates are blocked until then); answer it honestly and check the resulting rating (2.3.6).", path: path)
        }
        return .make(reason: "Location API present but no location-sharing copy; still answer the Shared Location question in App Store Connect.")
    }

    static func datingDescriptor(_ c: StaticInputs) throws -> StaticOutcome {
        let files = try metadataFiles(c, ["name", "subtitle", "description", "keywords", "promotional_text"])
        if files.isEmpty { return .make(reason: "Store metadata unavailable.", skip: true) }
        for file in files {
            let content = try text(file, c)
            guard SourceSearch.matches(datingTerms, in: content, ignoreCase: true) else { continue }
            return .make(hit: true, reason: "Dating / relationship / companion wording in store metadata: the \"Dating and Relationships\" age-rating content descriptor added in November 2026 sets the minimum rating to 18+ (Brazil A18) and every app must answer it by 2027-01-12; confirm the App Store Connect age rating and that the listing fits an 18+ app (2.3.6).", path: c.display(file))
        }
        return .make(reason: "No dating, matchmaking or AI-companion wording in store metadata.")
    }

    static func onDemandResources(_ c: StaticInputs) -> StaticOutcome {
        var path = hitFile(c.src, odrSource)
        if path == nil {
            path = c.files
                .filter { StaticInputs.suffix(of: $0.path) == ".pbxproj" }
                .first { SourceSearch.matches(odrBuild, in: StaticInputs.uncomment($0.text)) }?.path
        }
        if let path {
            return .make(hit: true, reason: "On-Demand Resources signal (NSBundleResourceRequest / asset-pack build settings): App Store Connect stops accepting new apps that use ODR in early 2027 and Apple directs developers to Background Assets; plan the migration before the first submission of a new app (2.1).", path: path)
        }
        return .make(reason: "No On-Demand Resources API or asset-pack build setting.")
    }

    static func requiredCapabilities(_ c: StaticInputs) -> StaticOutcome {
        let declared = c.main["UIRequiredDeviceCapabilities"]
        guard StaticInputs.truthy(declared) else {
            return .make(reason: "No UIRequiredDeviceCapabilities entry; the app is offered to every compatible device.")
        }
        let names: [String]
        if let dictionary = declared as? [String: Any] {
            names = dictionary.filter { StaticInputs.truthy($0.value) }.map(\.key)
        } else if let array = declared as? [Any] {
            names = array.map { StaticInputs.string($0) }
        } else {
            names = [StaticInputs.string(declared)]
        }
        let sorted = names.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
        let extra = sorted.filter { !baselineCapabilities.contains($0) }
        if !extra.isEmpty {
            return .make(hit: true, reason: "UIRequiredDeviceCapabilities narrows the device set with " + extra.joined(separator: ", ") + ": App Review Help says to list only capabilities the core functionality cannot work without, and reviewers test on devices that have them; drop any entry that is merely nice to have (2.4.1).", path: c.mainPath)
        }
        return .make(reason: "UIRequiredDeviceCapabilities lists only architecture / baseline entries.")
    }

    static func reviewNotes(_ c: StaticInputs) throws -> StaticOutcome {
        guard isDirectory(c.storeAssets), !isSymlink(c.storeAssets) else {
            return .make(reason: "Store metadata unavailable.", skip: true)
        }
        let folder = c.storeAssets.appendingPathComponent("metadata")
        let notesFile = folder.appendingPathComponent("review_notes.txt")
        var notes = ""
        var hasNotes = false
        if isFile(notesFile), !isSymlink(notesFile) {
            notes = try text(notesFile, c)
            hasNotes = true
        }
        let target = c.display(hasNotes ? notesFile : folder)
        if let provider = aiProviders.first(where: { hitFile(c.src, $0.1) != nil })?.0,
           !SourceSearch.matches(aiInNotes, in: notes, ignoreCase: true) {
            return .make(hit: true, reason: "Code calls " + provider + " but the review notes (metadata/review_notes.txt) do not mention it: App Review Help asks for every external service the app depends on, AI services included, to be listed in the notes so the reviewer can exercise the feature (2.1).", path: target)
        }
        if hitFile(c.src, subscriptionAPI) != nil, !SourceSearch.matches(expiredInNotes, in: notes, ignoreCase: true) {
            return .make(hit: true, reason: "Auto-renewable subscription code without a demo account in an expired state: App Review Help asks for a second demo account whose subscription has expired so the reviewer can see the lapsed experience; add it to metadata/review_notes.txt (2.1).", path: target)
        }
        var roles: Set<String> = []
        var sources = c.src.map(\.text)
        for file in try metadataFiles(c, ["description"]) { sources.append(try text(file, c)) }
        for source in sources {
            for groups in SourceSearch.groups(roleSignal, in: source, ignoreCase: true) {
                let first = groups.first ?? ""
                let second = groups.count > 1 ? groups[1] : ""
                roles.insert((first.isEmpty ? second : first).lowercased())
            }
        }
        let sortedRoles = roles.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
        let missing = sortedRoles.filter { !SourceSearch.matches(SourceSearch.pattern(#"\b"# + SourceSearch.escape($0) + #"\b"#), in: notes, ignoreCase: true) }
        if roles.count >= 2, !missing.isEmpty {
            return .make(hit: true, reason: "The app has more than one account type (" + sortedRoles.joined(separator: ", ") + ") but the review notes cover only some of them; App Review Help asks for demo credentials for every account type, missing: " + missing.joined(separator: ", ") + " (2.1).", path: target)
        }
        return .make(reason: "Review notes cover the external services, subscription states and account types the code suggests.")
    }
}

/// Files the guideline checks' results as findings, plus `modular-checks-not-audited`.
/// A check that could not run gives no finding: it becomes a coverage gap, and the gaps are
/// summed up in one `modular-checks-not-audited` record.
struct StaticGuidelineChecks: PrecheckRule {
    static let id = RuleID.releaseNotesSpecificity
    static let scope = RuleScope.source

    /// Replaces line breaks and tabs with spaces so the text fits on one line.
    static func flat(_ text: String) -> String {
        String(text.unicodeScalars.map { ["\n", "\r", "\t"].contains($0) ? " " : Character($0) })
    }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let layout = context.layout
        let nonexistent = URL(fileURLWithPath: "/nonexistent")
        let plist = layout.infoPlist.isEmpty ? nonexistent : context.files.url(for: layout.infoPlist)
        let result = StaticGuidelines.evaluate(
            files: context.files,
            storeAssets: layout.storeAssetsDirectory,
            mainPlist: plist,
            excludes: context.files.grepExcludedDirectories,
            buildSettings: layout.infoPlistBuildSettings
        )

        var gaps: [CoverageGap] = []
        var emojiStatus = StaticOutcome.Status.skip
        for (id, guideline) in StaticGuidelines.table {
            out.setRule(id.rawValue)
            let outcome = result.outcomes[id.rawValue] ?? .make(skip: true)
            let reason = Self.flat(outcome.reason)
            let file = Self.flat(outcome.file)
            switch outcome.status {
            case .warn: out.warn("\(guideline) \(id.rawValue) — \(reason)", file: file.isEmpty ? nil : file)
            case .pass: out.pass("\(guideline) \(id.rawValue) — \(reason)")
            case .skip: gaps.append(CoverageGap(ruleID: id.rawValue, guideline: guideline, reason: reason))
            }
            if id == .metadataEmoji { emojiStatus = outcome.status }
        }
        if emojiStatus != .skip {
            gaps.append(CoverageGap(ruleID: RuleID.metadataEmojiIconNotAudited.rawValue, guideline: "4.5.6", reason: "Apple emoji artwork in icon pixels requires visual review."))
        }
        if result.inputGapCount > 0 {
            gaps.append(CoverageGap(
                ruleID: RuleID.sourceInputsNotAudited.rawValue,
                guideline: "source",
                reason: Self.flat("\(result.inputGapCount) files skipped: \(result.inputGapPaths.joined(separator: ", "))")
            ))
        }
        context.coverage.append(gaps)

        guard !gaps.isEmpty else { return out.findings }
        out.setRule(RuleID.modularChecksNotAudited.rawValue)
        let checks = gaps.filter { !RuleID.isGapRecord($0.ruleID) }
        let additional = gaps.filter { RuleID.isGapRecord($0.ruleID) }
            .map { "\($0.ruleID) (\($0.reason))" }
            .joined(separator: "; ")
        if checks.isEmpty {
            out.skip("modular-checks-not-audited — additional coverage gaps: \(additional)")
        } else {
            // Gaps grouped by reason: groups sorted by reason, ids in gap order within a group.
            var reasons: [String] = []
            for gap in checks where !reasons.contains(gap.reason) { reasons.append(gap.reason) }
            reasons.sort { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
            var slugs = reasons.map { reason in
                checks.filter { $0.reason == reason }.map(\.ruleID).joined(separator: ", ") + " (" + reason + ")"
            }.joined(separator: "; ")
            if !additional.isEmpty { slugs += "; additional coverage gaps: " + additional }
            out.skip("modular-checks-not-audited — \(checks.count) check(s) did not run: \(slugs)")
        }
        return out.findings
    }
}
