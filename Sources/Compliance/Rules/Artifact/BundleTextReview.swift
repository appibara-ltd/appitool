import Foundation

/// Checks on the text inside a built app (`--path`; a rulebook names them `{ by: ipa }`): the property
/// lists, string files, JavaScript bundles and the printable strings of the app's executables.
/// Nothing is executed. Like the other built-app checks, a hit is a record for a person to look at;
/// a rulebook rule of the same id decides whether it blocks.
public enum BundleTextReview {
    public typealias Record = ArtifactReview.Record

    /// The checks, in report order. `ai-provider-consent` is the built-app side of the source check.
    public static let checks: [RuleID] = [
        .purposeStringEmpty, .bannedContentTerms, .otaUpdatesEnabled, .remoteFeatureSwitch, .debugMenuInProd, .aiProviderConsent,
    ]

    /// Signs that the app has a login, for the demo account check of the store listing review.
    public struct LoginSignal: Sendable, Equatable {
        /// A sign-in SDK or a "Forgot password" text was found.
        public var detected: Bool
        /// A "Forgot password" text was found (a sign-in SDK alone is weaker).
        public var strong: Bool
        public var evidence: [String]

        public init(detected: Bool = false, strong: Bool = false, evidence: [String] = []) {
            self.detected = detected
            self.strong = strong
            self.evidence = evidence
        }
    }

    /// One readable file of the app, as text.
    struct Text {
        let path: String
        let text: String
    }

    /// What the checks read from the app.
    struct Contents {
        var info: [String: Any] = [:]
        /// Names under `Frameworks/` without `.framework`, sorted.
        var frameworks: [String] = []
        var texts: [Text] = []
        /// `Expo.plist` at the app's root: nil when absent, `.failure` when unreadable.
        var expoPlist: Result<[String: Any], ExpoUnreadable>?
        var hasShorebird = false
    }

    struct ExpoUnreadable: Error {}

    /// Files larger than this are not read.
    static let maxFileSize = 150 * 1024 * 1024
    static let textExtensions: Set<String> = [".strings", ".stringsdict", ".json", ".js", ".txt", ".html", ".plist", ".xcstrings"]
    static let plistExtensions: Set<String> = [".strings", ".stringsdict", ".plist"]

    // MARK: Reading

    static func read(_ app: URL) -> Contents {
        var contents = Contents()
        contents.info = ArtifactBundle.info(app) ?? [:]
        let fm = FileManager.default
        let frameworksDirectory = app.appendingPathComponent("Frameworks")
        contents.frameworks = ((try? fm.contentsOfDirectory(atPath: frameworksDirectory.path)) ?? [])
            .filter { $0.hasSuffix(".framework") }
            .map { String($0.dropLast(".framework".count)) }
            .sorted()
        var binaries: Set<String> = ["Frameworks/App.framework/App"]
        if let executable = contents.info["CFBundleExecutable"] as? String, !executable.isEmpty { binaries.insert(executable) }

        for relative in ArtifactBundle.files(app) where relative != "Info.plist" {
            let url = app.appendingPathComponent(relative)
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            guard size <= maxFileSize else { continue }
            let suffix = "." + (relative.split(separator: ".").last.map { $0.lowercased() } ?? "")
            if binaries.contains(relative) {
                guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { continue }
                contents.texts.append(Text(path: relative, text: printableStrings(data)))
            } else if suffix == ".jsbundle" {
                guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { continue }
                // Hermes bytecode is binary; a plain JavaScript bundle is UTF-8 text.
                let isText = !data.prefix(4096).contains(0)
                contents.texts.append(Text(path: relative, text: isText ? String(decoding: data, as: UTF8.self) : printableStrings(data)))
            } else if textExtensions.contains(suffix), relative.contains(".") {
                guard let data = try? Data(contentsOf: url) else { continue }
                if plistExtensions.contains(suffix), data.starts(with: Data("bplist".utf8)) {
                    let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                    contents.texts.append(Text(path: relative, text: plistText(value)))
                } else {
                    contents.texts.append(Text(path: relative, text: String(decoding: data, as: UTF8.self)))
                }
            }
        }

        let expo = app.appendingPathComponent("Expo.plist")
        if fm.fileExists(atPath: expo.path) {
            if let value = ArtifactBundle.plist(expo) as? [String: Any] {
                contents.expoPlist = .success(value)
            } else {
                contents.expoPlist = .failure(ExpoUnreadable())
            }
        }
        contents.hasShorebird = fm.fileExists(atPath: app.appendingPathComponent("Frameworks/App.framework/flutter_assets/shorebird.yaml").path)
        return contents
    }

    /// `strings(1)`: runs of at least `minLength` printable ASCII bytes, one per line.
    static func printableStrings(_ data: Data, minLength: Int = 6) -> String {
        var out: [String] = []
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var start = -1
            for index in 0...buffer.count {
                let byte = index < buffer.count ? buffer[index] : 0
                if byte >= 0x20 && byte < 0x7f {
                    if start < 0 { start = index }
                } else if start >= 0 {
                    if index - start >= minLength {
                        out.append(String(decoding: UnsafeRawBufferPointer(rebasing: buffer[start..<index]), as: UTF8.self))
                    }
                    start = -1
                }
            }
        }
        return out.joined(separator: "\n")
    }

    /// Every string in a property list, one per line.
    static func plistText(_ value: Any?) -> String {
        switch value {
        case let string as String: return string
        case let array as [Any]: return array.map(plistText).joined(separator: "\n")
        case let dictionary as [String: Any]: return dictionary.keys.sorted().map { plistText(dictionary[$0]) }.joined(separator: "\n")
        default: return ""
        }
    }

    // MARK: Checks

    /// Purpose texts that are too short, placeholders or unexpanded build settings.
    static func purposeStrings(_ contents: Contents) -> Record {
        let placeholder = #/^(?i:todo|tbd|placeholder|lorem.*|test|description|usage description|\.+|-+)$/#
        let bad = contents.info.keys
            .filter { $0.wholeMatch(of: #/NS\w+UsageDescription/#) != nil }
            .sorted()
            .compactMap { key -> String? in
                let raw = contents.info[key] as? String ?? (contents.info[key].map { "\($0)" } ?? "")
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard value.count < 4 || value.wholeMatch(of: placeholder) != nil || value.contains("$(") else { return nil }
                return "Info.plist: \(key) = \"\(raw)\""
            }
        return bad.isEmpty
            ? Record(.purposeStringEmpty, .pass, "Every permission text has real content")
            : Record(.purposeStringEmpty, .finding, "\(bad.count) permission text(s) are empty or placeholders", bad)
    }

    /// The rulebook's `banned-content-terms` words anywhere in the app's text.
    static func bannedTerms(_ contents: Contents, terms: [String]?) -> Record {
        guard let terms, !terms.isEmpty else {
            return Record(.bannedContentTerms, .skip, "No word list: a rulebook with a banned-content-terms rule and its terms is needed (--rulebook)")
        }
        var evidence: [String] = []
        for text in contents.texts {
            for hit in TermMatcher.find(text.text, terms: terms) { evidence.append("\(text.path): \(hit.excerpt)") }
        }
        return evidence.isEmpty
            ? Record(.bannedContentTerms, .pass, "No banned words in the app")
            : Record(.bannedContentTerms, .finding, "Banned words found in the app (\(evidence.count))", Array(evidence.prefix(10)))
    }

    /// Frameworks and symbols of hot-patching tools; filed under `artifact-executable-loading`.
    static func hotPatchEvidence(_ contents: Contents) -> [String] {
        let frameworks = contents.frameworks
            .filter { $0.wholeMatch(of: #/(?i:JSPatch|Rollout|RolloutSDK|DynamicCocoa)/#) != nil }
            .map { "Frameworks/\($0).framework" }
        return frameworks + textsContaining(contents, ["JPEngine", "wax_start"])
    }

    static func otaUpdates(_ contents: Contents) -> Record {
        var evidence: [String] = []
        switch contents.expoPlist {
        case .failure:
            return Record(.otaUpdatesEnabled, .skip, "Expo.plist could not be read")
        case .success(let expo):
            if (expo["EXUpdatesEnabled"] as? Bool) == true, let url = expo["EXUpdatesURL"], !"\(url)".isEmpty {
                evidence.append("Expo.plist: EXUpdatesEnabled = true, EXUpdatesURL = \(url)")
            }
        case nil:
            break
        }
        if let key = contents.info["CodePushDeploymentKey"], !"\(key)".isEmpty { evidence.append("Info.plist: CodePushDeploymentKey") }
        if contents.hasShorebird { evidence.append("Frameworks/App.framework/flutter_assets/shorebird.yaml") }
        return evidence.isEmpty
            ? Record(.otaUpdatesEnabled, .pass, "No over-the-air update mechanism enabled")
            : Record(.otaUpdatesEnabled, .finding, "Over-the-air code updates are enabled", evidence)
    }

    static func remoteConfig(_ contents: Contents) -> Record {
        // ROXCore is CloudBees' feature-flag SDK, not hot patching.
        let frameworks = contents.frameworks
            .filter { $0.prefixMatch(of: #/FirebaseRemoteConfig|LaunchDarkly|Statsig|Optimizely|GrowthBook|ConfigCat|Unleash|ROXCore/#) != nil }
            .map { "Frameworks/\($0).framework" }
        let evidence = frameworks + textsContaining(contents, ["FIRRemoteConfig", "RNFBConfigModule", "firebase_remote_config"])
        return evidence.isEmpty
            ? Record(.remoteFeatureSwitch, .pass, "No remote-config SDK found")
            : Record(.remoteFeatureSwitch, .finding, "A remote-config SDK can change the app after review; check what it switches", evidence)
    }

    static func debugMenu(_ contents: Contents) -> Record {
        // Not "Developer Menu": React Native ships that string in every release JavaScript bundle.
        let evidence = textsContaining(contents, ["FLEXManager", "Debug Menu", "Debug Settings"])
        return evidence.isEmpty
            ? Record(.debugMenuInProd, .pass, "No debug menu strings found")
            : Record(.debugMenuInProd, .finding, "Debug or internal tooling strings are in the build", evidence)
    }

    /// AI provider endpoints and the names a consent text must use for each.
    static let aiEndpoints: [(host: String, names: [String])] = [
        ("api.openai.com", ["OpenAI", "ChatGPT"]),
        ("api.anthropic.com", ["Anthropic", "Claude"]),
        ("generativelanguage.googleapis.com", ["Google", "Gemini"]),
        ("api.deepseek.com", ["DeepSeek"]),
        ("api.mistral.ai", ["Mistral"]),
        ("api.x.ai", ["xAI", "Grok"]),
        ("api.groq.com", ["Groq"]),
        ("openrouter.ai", ["OpenRouter"]),
    ]

    /// An AI provider's endpoint in the build needs a text that names the provider next to a consent
    /// or data-sharing word.
    static func aiConsent(_ contents: Contents) -> Record {
        let used = aiEndpoints.filter { endpoint in contents.texts.contains { $0.text.contains(endpoint.host) } }
        guard !used.isEmpty else {
            return Record(.aiProviderConsent, .pass, "No direct AI-provider endpoint in the build (a backend may still call one)")
        }
        let names = Array(Set(used.flatMap(\.names))).sorted().map(NSRegularExpression.escapedPattern(for:))
        // A provider name that is not part of a host name or path ("api.openai.com" does not name OpenAI).
        guard let providers = try? NSRegularExpression(pattern: "(?<![\\w./])(\(names.joined(separator: "|")))(?![\\w./])", options: [.caseInsensitive]),
              let consentWords = try? NSRegularExpression(pattern: "\\b(share|shared|send|sent|consent|agree|permission)\\b", options: [.caseInsensitive])
        else { return Record(.aiProviderConsent, .skip, "Provider names could not be matched") }
        let consent = contents.texts.contains { text in
            let ns = text.text as NSString
            for match in providers.matches(in: text.text, range: NSRange(location: 0, length: ns.length)) {
                let start = max(0, match.range.location - 200)
                let end = min(ns.length, match.range.location + 200)
                let around = NSRange(location: start, length: end - start)
                if consentWords.firstMatch(in: text.text, range: around) != nil { return true }
            }
            return false
        }
        return consent
            ? Record(.aiProviderConsent, .pass, "AI endpoint found together with a consent text naming its provider")
            : Record(.aiProviderConsent, .finding,
                     "The app calls an AI provider directly, but no text names that provider next to a consent or data-sharing statement",
                     textsContaining(contents, used.map(\.host)))
    }

    /// Sign-in SDKs and "Forgot password" texts. Not FBSDKLoginKit or FirebaseAuth: they ship in many
    /// apps without a login.
    static func loginSignal(_ contents: Contents) -> LoginSignal {
        let frameworks = contents.frameworks
            .filter { $0.prefixMatch(of: #/GoogleSignIn|AppAuth|Auth0|Supabase|AWSCognito/#) != nil }
            .map { "Frameworks/\($0).framework" }
        let texts = contents.texts
            .filter { $0.text.firstMatch(of: #/(?i)forgot (your )?password/#) != nil }
            .map { "\($0.path): Forgot password" }
        let evidence = frameworks + texts
        return LoginSignal(detected: !evidence.isEmpty, strong: !texts.isEmpty, evidence: Array(evidence.prefix(5)))
    }

    /// `path: needle` for each text holding one of the needles, at most ten.
    static func textsContaining(_ contents: Contents, _ needles: [String]) -> [String] {
        var evidence: [String] = []
        for text in contents.texts {
            if let hit = needles.first(where: { text.text.contains($0) }) {
                evidence.append("\(text.path): \(hit)")
                if evidence.count == 10 { break }
            }
        }
        return evidence
    }

    // MARK: Running

    /// The checks over an unpacked app, the loading record with any hot-patching evidence added,
    /// and the login signal.
    static func review(_ app: URL, records: [ArtifactReview.Record], terms: [String]?)
        -> (records: [ArtifactReview.Record], textRecords: [Record], login: LoginSignal) {
        let contents = read(app)
        guard !contents.info.isEmpty else {
            return (records, checks.map { Record($0, .skip, "App Info.plist is absent or unreadable") }, LoginSignal())
        }
        let textRecords = [
            purposeStrings(contents), bannedTerms(contents, terms: terms), otaUpdates(contents),
            remoteConfig(contents), debugMenu(contents), aiConsent(contents),
        ]
        return (addHotPatch(hotPatchEvidence(contents), to: records), textRecords, loginSignal(contents))
    }

    /// Files hot-patching evidence under `artifact-executable-loading` (rulebook: `hot-patch-framework`).
    static func addHotPatch(_ evidence: [String], to records: [ArtifactReview.Record]) -> [ArtifactReview.Record] {
        guard !evidence.isEmpty else { return records }
        return records.map { record in
            guard record.check == .artifactExecutableLoading else { return record }
            let reason = "A hot-patching framework is in the build, so its code can change after review (2.5.2)"
            if record.status == .needsReview {
                return Record(record.check, .needsReview, record.reason + "; " + reason.prefix(1).lowercased() + reason.dropFirst(), evidence + record.evidence)
            }
            return Record(record.check, .needsReview, reason, evidence)
        }
    }
}

/// Files the built-app text checks as findings: a hit is a WARN, which a rulebook rule of the same id
/// can make a FAIL (its `{ by: ipa }` check's severity, else the rule's).
struct BundleTextChecks: PrecheckRule {
    static let id = RuleID.purposeStringEmpty
    static let scope = RuleScope.artifact

    static let guidelines: [RuleID: String] = [
        .purposeStringEmpty: "5.1.1",
        .bannedContentTerms: "1.1",
        .otaUpdatesEnabled: "2.5.2",
        .remoteFeatureSwitch: "2.3.1",
        .debugMenuInProd: "2.3.1",
        .aiProviderConsent: "5.1.2",
    ]

    func evaluate(_ context: ScanContext) -> [Finding] {
        guard let artifact = context.artifact else { return [] }
        let records = context.artifactTextRecords ?? ArtifactReview.outcome(path: artifact.path, now: context.now).textRecords
        var out = RuleOutput(rule: Self.id.rawValue, context: context)
        let basename = artifact.path.lastPathComponent
        for check in BundleTextReview.checks {
            out.setRule(check.rawValue)
            let guideline = Self.guidelines[check] ?? "2.1"
            guard let record = records.first(where: { $0.check == check }) else { continue }
            switch record.status {
            case .pass:
                out.pass("\(guideline) \(check.rawValue) — \(record.reason)")
            case .finding, .needsReview:
                out.warn("\(guideline) \(check.rawValue) — \(record.reason) (read from \(basename), not executed)", file: artifact.display)
                if !record.evidence.isEmpty { out.detail(record.evidence.prefix(10).joined(separator: "\n")) }
            case .skip, .notRun:
                out.skip("\(guideline) \(check.rawValue) — \(record.reason)")
            }
        }
        return out.findings.map { finding in
            var finding = finding
            finding.checker = .ipa
            return finding
        }
    }
}
