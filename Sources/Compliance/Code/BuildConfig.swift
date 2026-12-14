import Foundation

/// The code checker's build-configuration checks: what the project's files say about the build that
/// ships. The development push environment, a project version below the one asked about, Expo's
/// default permission texts, App Transport Security exceptions nothing uses, Remote Config keys
/// nothing reads, Google's on-device conversion measurement, a native (or compatibility-mode) iPad
/// app with paywalls, Apple's name on purchases and background audio nothing plays. Each speaks only
/// when it found something (background audio also when it cannot tell). On React Native, Expo and
/// Flutter, `generic-purpose-string` and `permission-priming-cta` get the same treatment here, under
/// their existing ids. Reading is textual; nothing is run.
extension CodeChecker {
    struct ConfigContext {
        var facts: CodeFacts
        /// The version the check was asked about (`--app-version`); nil skips the version check.
        var version: String?
        var deadline: Date
        var now: () -> Date
        /// The Expo config files present, comments blanked in the scripts.
        var expo: [(path: String, text: String)]

        init(_ facts: CodeFacts, version: String?, deadline: Date, now: @escaping () -> Date) {
            self.facts = facts
            self.version = version
            self.deadline = deadline
            self.now = now
            expo = expoConfigFiles.compactMap { path in
                guard let text = facts.inventory.read(path) else { return nil }
                return (path, path.hasSuffix(".json") ? text : SourceText.stripComments(text, language: .ts))
            }
        }

        var inventory: CodeInventory { facts.inventory }

        /// Whether the walk read every file: a name absent from the files read is absent from the app
        /// only then.
        var allRead: Bool { !inventory.skipped.isGap }

        /// Reads each source file once; false when the deadline passed before all were read.
        func eachSource(_ visit: (String, CodeLanguage, String) -> Void) -> Bool {
            for file in inventory.files where sourceLanguages.contains(file.language) {
                if now() > deadline { return false }
                if let text = inventory.read(file.path) { visit(file.path, file.language, text) }
            }
            return true
        }
    }

    static let expoConfigFiles = ["app.json", "app.config.ts", "app.config.js", "app.config.mjs", "app.config.cjs"]
    static let maxNamed = 10

    static func isNonProdPath(_ path: String) -> Bool { CodeInventory.environmentRank(path) == 2 }

    /// The first ten names, then "and N more".
    static func named(_ items: [String]) -> String {
        let shown = items.prefix(maxNamed).joined(separator: ", ")
        return items.count > maxNamed ? "\(shown) and \(items.count - maxNamed) more" : shown
    }

    static func lineAt(_ text: String, _ offset: Int) -> Int {
        CodeInventory.lineCount(text, upTo: min(max(0, offset), (text as NSString).length)) + 1
    }

    static func configEvidence(_ path: String, _ line: Int, _ quote: String) -> CodeEvidence {
        CodeEvidence(path: path, line: line, quote: Redact.quote(quote.trimmingCharacters(in: .whitespaces)))
    }

    static func configVerdict(_ rule: RuleID, _ evidence: [CodeEvidence], _ title: String, _ detail: String, fix: String, medium: Bool = true) -> CodeVerdict {
        CodeVerdict(rule: rule, status: .fail, message: "\(title) \(detail)", evidence: cap(evidence), medium: medium, armed: nil, fix: fix)
    }

    static func firstRange(_ regex: NSRegularExpression, _ text: String) -> NSRange? {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))?.range
    }

    static func json(_ text: String) -> JSONValue? { try? JSONValue.parse(Data(text.utf8)) }

    /// `expo.ios` of an app.json, or its top-level `ios`.
    static func expoIOS(_ text: String) -> JSONValue? {
        let parsed = json(text)
        return parsed?["expo"]?["ios"] ?? parsed?["ios"]
    }

    static func keys(_ value: JSONValue?) -> [String] {
        guard case .object(let members)? = value else { return [] }
        return members.map(\.key)
    }

    /// The build-configuration verdicts (fails only, plus a background-audio "cannot tell").
    static func buildConfig(_ facts: CodeFacts, version: String?, deadline: Date, now: @escaping () -> Date) -> [CodeVerdict] {
        let context = ConfigContext(facts, version: version, deadline: deadline, now: now)
        let strings = scanStrings(context)
        var out: [CodeVerdict?] = [
            pushDevelopment(context), versionMismatch(context), expoDefaultTexts(context), atsUnused(context),
        ]
        if facts.inventory.stack.isCrossPlatform { out.append(genericPurpose(context)) }
        out += [remoteKeysUnread(context), adAttribution(context), ipadNative(context)]
        if facts.inventory.stack.isCrossPlatform { out.append(permissionPriming(strings)) }
        out += [appleBranding(context, strings.apple), backgroundAudioUnused(context)]
        return out.compactMap { $0 }
    }

    // MARK: - The development push environment

    static let apsDevelopmentPlist = SourceText.regex(#"<key>\s*aps-environment\s*</key>\s*<string>\s*development\s*</string>"#)
    static let apsDevelopmentExpo = SourceText.regex(#"['"]aps-environment['"]\s*:\s*['"]development['"]"#)
    static let apsProductionExpo = SourceText.regex(#"['"]aps-environment['"]\s*:\s*['"]production['"]"#)

    static func pushDevelopment(_ context: ConfigContext) -> CodeVerdict? {
        var found: [CodeEvidence] = []
        func development(_ path: String) {
            guard let text = context.inventory.read(path), let range = firstRange(apsDevelopmentPlist, text) else { return }
            found.append(configEvidence(path, lineAt(text, range.location), "aps-environment = development"))
        }
        // The file the app target's release configuration signs with; only when no build setting names
        // one, the single tracked entitlements file that is not a dev variant's.
        if let named = context.inventory.appEntitlements {
            if let path = named.path { development(path) }
        } else {
            let tracked = context.inventory.entitlements.filter { !isNonProdPath($0) }
            if tracked.count == 1 { development(tracked[0]) }
        }
        for config in context.expo {
            // A config that also sets production splits the two by variant.
            if let range = firstRange(apsDevelopmentExpo, config.text), !SourceText.matches(apsProductionExpo, config.text) {
                found.append(configEvidence(config.path, lineAt(config.text, range.location), "ios.entitlements aps-environment = development"))
            }
        }
        guard !found.isEmpty else { return nil }
        return configVerdict(.configPushDevelopment, found,
                      "The app's entitlements say aps-environment development.",
                      "Xcode normally rewrites it to production when signing for the App Store, so this may be harmless; confirm the CI export method and check the signed build's aps-environment. A build that ships with development receives no push notifications from the production service.",
                      fix: "Check the signed build's aps-environment; set it to production for the release configuration if the export does not.")
    }

    // MARK: - The project's version

    static let plainVersion = SourceText.regex(#"^\d+(?:\.\d+)*$"#)
    static let easRemoteVersion = SourceText.regex(#""appVersionSource"\s*:\s*"remote""#)

    static func versionMismatch(_ context: ConfigContext) -> CodeVerdict? {
        let requested = context.version?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !requested.isEmpty else { return nil }
        var titles: [String] = []
        var evidence: [CodeEvidence] = []
        // Between releases the project is ahead of the version in review or live: only a project below
        // the requested version is a finding.
        if let version = context.facts.deps.appVersion {
            let value = version.value.trimmingCharacters(in: .whitespaces)
            if SourceText.matches(plainVersion, requested), SourceText.matches(plainVersion, value), compareVersions(value, requested) < 0 {
                titles.append("The project's version is \(version.value), not \(requested).")
                evidence.append(configEvidence(version.path, version.line, "version \(version.value)"))
            }
        }
        // EAS numbers the builds itself when the version source is remote.
        let remote = context.inventory.read("eas.json").map { SourceText.matches(easRemoteVersion, $0) } ?? false
        if let build = context.facts.deps.appBuild, !remote, Int(build.value) == 0 {
            titles.append("The project's build number is 0.")
            evidence.append(configEvidence(build.path, build.line, "build number \(build.value)"))
        }
        guard let title = titles.first else { return nil }
        let rest = titles.dropFirst().map { "\($0) " }.joined()
        return configVerdict(.configVersionMismatch, evidence, title,
                      "\(rest)The check was asked about version \(requested). This is what the project holds; the build pipeline may set the version or the build number when it builds (Flutter --build-name and --build-number, fastlane, Xcode Cloud), so confirm what the pipeline uploads.",
                      fix: "If the pipeline does not set them, set the project's version to the one being submitted and a build number above the last upload (or let EAS number the builds).")
    }

    // MARK: - Expo's default permission texts

    /// Expo packages that write their own default permission text unless the app sets one.
    static let expoDefaultTexts: [(package: String, keys: [String])] = [
        ("expo-image-picker", ["NSPhotoLibraryUsageDescription", "NSCameraUsageDescription", "NSMicrophoneUsageDescription"]),
        ("expo-av", ["NSMicrophoneUsageDescription"]),
        ("expo-audio", ["NSMicrophoneUsageDescription"]),
        ("expo-camera", ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"]),
        ("expo-media-library", ["NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription"]),
        ("expo-location", ["NSLocationWhenInUseUsageDescription"]),
        ("expo-contacts", ["NSContactsUsageDescription"]),
        ("expo-calendar", ["NSCalendarsUsageDescription"]),
        ("expo-tracking-transparency", ["NSUserTrackingUsageDescription"]),
        ("expo-local-authentication", ["NSFaceIDUsageDescription"]),
    ]

    static func expoDefaultTexts(_ context: ConfigContext) -> CodeVerdict? {
        let deps = context.facts.deps
        guard context.inventory.stack == .expo else { return nil }
        var pairs: [(package: String, key: String)] = []
        for (package, keys) in expoDefaultTexts where deps.npm.contains(package) {
            // A plugin option set to false switches the text off: Expo then writes no key at all.
            for key in keys where deps.plist[key] == nil && !deps.plistOff.contains("\(package)|\(key)") && !deps.plistOff.contains("|\(key)") {
                pairs.append((package, key))
            }
        }
        guard let first = pairs.first else { return nil }
        let more = pairs.count > 1 ? " (and \(CodeFindings.plural(pairs.count - 1, "more place")))" : ""
        var seen: Set<String> = []
        let packages = pairs.map(\.package).filter { seen.insert($0).inserted }
        return configVerdict(.configExpoDefaultPermissionText, dependencyEvidence(packages, context.facts),
                      "\(first.package) may add Expo's default purpose text for \(first.key)\(more).",
                      "The app does not set the text in the package's plugin options or under ios.infoPlist, and without it the package writes its own generic sentence into the Info.plist (\(named(pairs.map { "\($0.package): \($0.key)" }))). This is read from the project's files and not verified on a built Info.plist.",
                      fix: "Set a purpose text that says what the app does with the permission, in the package's plugin options or under ios.infoPlist, and check the built Info.plist.")
    }

    // MARK: - App Transport Security exceptions nothing uses

    struct Domain {
        var name: String
        var path: String
        var line: Int
    }

    static func plistDomains(_ context: ConfigContext) -> [Domain] {
        let inventory = context.inventory
        guard let path = inventory.infoPlist ?? inventory.iosAppDir.map({ $0 == "." ? "Info.plist" : "\($0)/Info.plist" }),
              let text = inventory.read(path), text.drop(while: \.isWhitespace).hasPrefix("<"),
              let parsed = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [String: Any],
              let domains = (parsed["NSAppTransportSecurity"] as? [String: Any])?["NSExceptionDomains"] as? [String: Any]
        else { return [] }
        let ns = text as NSString
        let from = max(0, ns.range(of: "<key>NSExceptionDomains</key>").location == NSNotFound ? 0 : ns.range(of: "<key>NSExceptionDomains</key>").location)
        return domains.keys.sorted().map { name in
            let found = ns.range(of: "<key>\(name)</key>", range: NSRange(location: from, length: ns.length - from))
            return Domain(name: name, path: path, line: found.location == NSNotFound ? 1 : lineAt(text, found.location))
        }
    }

    /// The domains an Expo config names under NSExceptionDomains (app.json as JSON, a script as tokens).
    static func expoDomains(_ context: ConfigContext) -> [Domain] {
        var out: [Domain] = []
        for config in context.expo {
            if config.path == "app.json" {
                let names = keys(expoIOS(config.text)?["infoPlist"]?["NSAppTransportSecurity"]?["NSExceptionDomains"])
                let ns = config.text as NSString
                let anchor = ns.range(of: "\"NSExceptionDomains\"")
                let from = anchor.location == NSNotFound ? 0 : anchor.location
                for name in names {
                    let found = ns.range(of: "\"\(name)\"", range: NSRange(location: from, length: ns.length - from))
                    out.append(Domain(name: name, path: config.path, line: found.location == NSNotFound ? 1 : lineAt(config.text, found.location)))
                }
                continue
            }
            let tokens = CodeDeps.tokenize(config.text)
            var index = 0
            while index + 2 < tokens.count {
                defer { index += 1 }
                guard tokens[index].word == "NSExceptionDomains", tokens[index + 1].isPunctuation(":"), tokens[index + 2].isPunctuation("{") else { continue }
                var depth = 0
                var cursor = index + 2
                while cursor < tokens.count {
                    let token = tokens[cursor]
                    if token.isPunctuation("{[(") {
                        depth += 1
                    } else if token.isPunctuation("}])") {
                        depth -= 1
                        if depth == 0 { break }
                    } else if depth == 1, let name = token.word, cursor + 1 < tokens.count, tokens[cursor + 1].isPunctuation(":") {
                        out.append(Domain(name: name, path: config.path, line: token.line))
                    }
                    cursor += 1
                }
            }
        }
        return out
    }

    static let localHosts: Set<String> = ["localhost", "127.0.0.1"]
    static let secondLevel: Set<String> = ["co", "com", "org", "net", "gov", "ac", "edu"]

    /// `example.com` of `cdn.example.com`; three labels under a country's second level.
    static func registrable(_ name: String) -> String {
        let labels = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count > 2, let last = labels.last, Int(last) == nil else { return name }
        let second = secondLevel.contains(labels[labels.count - 2]) && last.count == 2
        return labels.suffix(second ? 3 : 2).joined(separator: ".")
    }

    static func atsUnused(_ context: ConfigContext) -> CodeVerdict? {
        guard context.allRead else { return nil }
        var seen: Set<String> = []
        let domains = (plistDomains(context) + expoDomains(context)).filter { domain in
            let name = domain.name.trimmingCharacters(in: .whitespaces).lowercased()
            return !name.isEmpty && !localHosts.contains(name) && seen.insert(domain.name.lowercased()).inserted
        }
        guard !domains.isEmpty else { return nil }
        var unused = Set(domains.map { $0.name.lowercased() })
        // A name in a comment counts as a reference; the config that declares the exception does not.
        let declaring = Set(domains.map(\.path))
        let complete = context.eachSource { path, _, text in
            guard !declaring.contains(path), !unused.isEmpty else { return }
            let lower = text.lowercased()
            for domain in unused where lower.contains(domain) || lower.contains(registrable(domain)) { unused.remove(domain) }
        }
        guard complete else { return nil }
        let list = domains.filter { unused.contains($0.name.lowercased()) }
        guard !list.isEmpty else { return nil }
        return configVerdict(.configATSUnusedException, list.map { configEvidence($0.path, $0.line, "NSExceptionDomains \($0.name)") },
                      "Insecure loads are allowed for \(named(list.map(\.name))), which the code never names.",
                      "An App Transport Security exception lets the app load that domain over plain HTTP; no source file the code check read mentions \(list.count == 1 ? "it" : "them"), so the exception may be left over from a test and App Review may ask why it is there. A domain kept in a .env file or in JSON configuration is not searched.",
                      fix: "Remove each exception the app does not need, or say in the review notes which feature loads that domain.")
    }

    // MARK: - Permission texts that only restate the permission

    static let permissionWords: Set<String> = Set((
        "this app we wants needs requires would like to access use used uses save your you the a of for in order allow "
            + "permission data device photos photo library camera microphone location contacts track tracking activity across other companies apps "
            + "websites personalized personalised ads advertising experience better improve provide deliver will be can may and"
    ).split(separator: " ").map(String.init))
    static let buildVariable = SourceText.regex(#"\$\([^)]*\)|\$\{[^}]*\}"#)
    static let possessive = SourceText.regex(#"['’]s\b"#)
    static let wordPattern = SourceText.regex("[a-z0-9]+")
    static let onlyVariable = SourceText.regex(#"^\$[({][^)}]*[)}]$"#)
    static let usageKey = SourceText.regex(#"^NS[A-Za-z]+UsageDescription$"#)

    static func purposeWords(_ text: String) -> [String] {
        var lower = SourceText.replace(buildVariable, in: text.lowercased()) { _ in " " }
        lower = SourceText.replace(possessive, in: lower) { _ in "" }
        let ns = lower as NSString
        return wordPattern.matches(in: lower, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    /// Words that say what tracking is for. In the tracking text (NSUserTrackingUsageDescription)
    /// "to deliver personalized ads" is the purpose itself, so there they are not filler.
    static let trackingPurposeWords: Set<String> = ["personalized", "personalised", "ads", "advertising", "deliver"]
    static let trackingKey = "NSUserTrackingUsageDescription"

    /// True when, with the words that only ask for access and the app's own name removed, fewer than
    /// two words are left. `key` is the Info.plist key the text is for.
    static func isGenericPurpose(_ text: String, key: String? = nil, appNames: [String] = []) -> Bool {
        let own = Set(appNames.flatMap(purposeWords))
        let filler = key == trackingKey ? permissionWords.subtracting(trackingPurposeWords) : permissionWords
        return purposeWords(text).filter { !filler.contains($0) && !own.contains($0) }.count < 2
    }

    static let expoScriptName = SourceText.regex(#"^[ \t]*name\s*:\s*['"`]([^'"`$]+)['"`]"#, .anchorsMatchLines)

    /// The app's display name, as the Info.plist or the Expo config gives it.
    static func appNames(_ context: ConfigContext) -> [String] {
        var names: [String] = []
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let entry = context.facts.deps.plist[key], !entry.dynamic, !entry.value.contains("$") { names.append(entry.value) }
        }
        for config in context.expo {
            if config.path == "app.json" {
                let parsed = json(config.text)
                if let name = (parsed?["expo"]?["name"] ?? parsed?["name"])?.stringValue { names.append(name) }
            } else if let match = expoScriptName.firstMatch(in: config.text, range: NSRange(location: 0, length: (config.text as NSString).length)) {
                names.append((config.text as NSString).substring(with: match.range(at: 1)))
            }
        }
        return names
    }

    static func genericPurpose(_ context: ConfigContext) -> CodeVerdict? {
        let names = appNames(context)
        // An empty text or only a build variable is purpose-string-empty's.
        let hits = context.facts.deps.plist.sorted { ($0.value.path, $0.value.line, $0.key) < ($1.value.path, $1.value.line, $1.key) }.filter { key, entry in
            let value = entry.value.trimmingCharacters(in: .whitespaces)
            return SourceText.matches(usageKey, key) && !entry.dynamic && !value.isEmpty && !SourceText.matches(onlyVariable, value)
                && isGenericPurpose(entry.value, key: key, appNames: names)
        }
        guard let (key, first) = hits.first.map({ ($0.key, $0.value) }) else { return nil }
        let more = hits.count > 1 ? " (and \(CodeFindings.plural(hits.count - 1, "more text")))" : ""
        return configVerdict(.genericPurposeString, hits.map { configEvidence($0.value.path, $0.value.line, "\($0.key): \($0.value.value)") },
                      "The purpose text for \(key) only restates the permission\(more).",
                      "After the words that only ask for access are removed, nothing is left that says what the app does with it (\"\(Redact.clip(first.value))\"). App Review rejects purpose texts that do not explain the feature. (also: config-generic-purpose-string)",
                      fix: "Write each text so it says what the app does with the data and what the person gets (\"We use the camera to scan QR codes\"), not that the app wants access.")
    }

    // MARK: - Remote Config keys nothing reads

    static let riskyWord = SourceText.regex(#"^(?:paywall|trial|toggle|rate|rating|review|redeem|close|purchase|wall|offer|gift|coach|discount)(?:s|es|d|ed|ing|er|ers)?$"#)
    static let keySplit = SourceText.regex(#"[-_ .]+|(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])"#)
    static let spellingSplit = SourceText.regex(#"[-_ .]+|(?<=[a-z0-9])(?=[A-Z])"#)
    static let identifier = SourceText.regex(#"[A-Za-z_$][\w$]*"#)
    static let plainIdentifier = SourceText.regex(#"^[A-Za-z_$][\w$]*$"#)

    static func split(_ text: String, _ regex: NSRegularExpression) -> [String] {
        let marked = SourceText.replace(regex, in: text) { _ in "\u{1}" }
        return marked.split(separator: "\u{1}").map(String.init).filter { !$0.isEmpty }
    }

    /// The words of a key's leaf, lower-cased.
    static func keyWords(_ leaf: String) -> [String] { split(leaf, keySplit).map { $0.lowercased() } }

    /// A key is switch-like when one of its words is a word of the list (or its plural, past or -ing form).
    static func isRiskyKey(_ leaf: String) -> Bool { keyWords(leaf).contains { SourceText.matches(riskyWord, $0) } }

    /// A key's spellings: as written, camelCase, snake_case and kebab-case.
    static func spellings(_ leaf: String) -> [String] {
        let words = split(leaf, spellingSplit).map { $0.lowercased() }
        guard let head = words.first else { return [leaf] }
        let camel = head + words.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        var seen: Set<String> = []
        return [leaf, camel, words.joined(separator: "_"), words.joined(separator: "-")].filter { seen.insert($0).inserted }
    }

    static func remoteKeysUnread(_ context: ConfigContext) -> CodeVerdict? {
        guard context.allRead else { return nil }
        let shipped = context.facts.defaults.values.filter { !$0.fromNonProd }.sorted { ($0.path, $0.line, $0.key) < ($1.path, $1.line, $1.key) }
        let risky = shipped.filter { isRiskyKey(leaf($0.key)) }
        guard !risky.isEmpty else { return nil }
        let defaultsPaths = Set(shipped.map(\.path))
        var seenLeaf: Set<String> = []
        let leaves = shipped.map { leaf($0.key) }.filter { seenLeaf.insert($0).inserted }
        let forms = Dictionary(uniqueKeysWithValues: leaves.map { ($0, spellings($0)) })
        // A file naming at least half of the keys (and at least three) lists them; it does not read them.
        let registryAt = max(3, (leaves.count + 1) / 2)
        var readBy: Set<String> = []
        let complete = context.eachSource { path, _, text in
            guard !RemoteConfigDefaults.isDefaultsFile(path), !defaultsPaths.contains(path) else { return }
            let ns = text as NSString
            let identifiers = Set(identifier.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) })
            let has = leaves.filter { leaf in
                forms[leaf, default: [leaf]].contains { SourceText.matches(plainIdentifier, $0) ? identifiers.contains($0) : text.contains($0) }
            }
            if has.count >= registryAt { return }
            readBy.formUnion(has)
        }
        guard complete else { return nil }
        let unread = risky.filter { !readBy.contains(leaf($0.key)) }
        guard !unread.isEmpty else { return nil }
        var seenKey: Set<String> = []
        let keys = unread.map(\.key).filter { seenKey.insert($0).inserted }
        return configVerdict(.configRemoteKeysUnread, unread.map { configEvidence($0.path, $0.line, "\($0.key) = \($0.value)") },
                      "Remote Config ships keys nothing in the app reads.",
                      "The keys are \(named(keys)). They sit in the defaults the build ships, and no source file the code check read (other than the defaults and the key list) names them; a key that changes behaviour from the console with no code behind it in this build may be a hidden feature switch, and one the code builds from parts may be a false alarm.",
                      fix: "Remove the keys the app does not read, or check that the code reads them under the names given.")
    }

    // MARK: - Google's on-device conversion measurement

    static let conversionFlag = SourceText.regex(#"RNFirebaseAnalyticsGoogleAppMeasurementOnDeviceConversion['"]?\s*[=:]\s*['"]?true\b"#)
    static let conversionPod = SourceText.regex(#"^\s*pod\s+['"]GoogleAppMeasurementOnDeviceConversion['"]"#, .anchorsMatchLines)
    static let rubyComment = SourceText.regex(#"^\s*#.*$"#, .anchorsMatchLines)
    static let pluginFolder = SourceText.regex(#"(?:^|/)plugins?/"#, .caseInsensitive)
    static let pluginFile = SourceText.regex(#"(?:^|/)with[A-Z][\w-]*\.[jt]s$"#)
    static let configScript = SourceText.regex(#"(?:^|/)app\.config\.[cm]?[jt]s$"#)
    static let podProperties = SourceText.regex(#"(?:^|/)Podfile\.properties\.json$"#)

    static func adAttribution(_ context: ConfigContext) -> CodeVerdict? {
        var found: [CodeEvidence] = []
        func look(_ path: String, _ text: String) {
            guard let match = conversionFlag.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
                ?? conversionPod.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return }
            let quote = (text as NSString).substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)
            let lead = (text as NSString).substring(with: match.range).prefix { $0.isWhitespace || $0.isNewline }.utf16.count
            found.append(configEvidence(path, lineAt(text, match.range.location + lead), quote))
        }
        for path in context.inventory.podfiles {
            if let text = context.inventory.read(path) {
                look(path, SourceText.replace(rubyComment, in: text) { groups in String(repeating: " ", count: groups[0]?.count ?? 0) })
            }
        }
        for file in context.inventory.files {
            let script = sourceLanguages.contains(file.language)
                && (SourceText.matches(pluginFolder, file.path) || SourceText.matches(pluginFile, file.path) || SourceText.matches(configScript, file.path))
            guard script || SourceText.matches(podProperties, file.path), let text = context.inventory.read(file.path) else { continue }
            look(file.path, file.language == .json ? text : SourceText.stripComments(text, language: file.language))
        }
        // The lock file says the pod is linked, whatever put it there.
        let pod = "GoogleAppMeasurementOnDeviceConversion"
        if context.facts.deps.pods.contains(pod), let path = context.facts.deps.podLockPaths.first, let text = context.inventory.read(path) {
            let range = (text as NSString).range(of: pod)
            if range.location != NSNotFound { found.append(configEvidence(path, lineAt(text, range.location), pod)) }
        }
        guard !found.isEmpty else { return nil }
        return configVerdict(.configAdAttribution, found,
                      "Google's on-device conversion measurement is linked.",
                      "It measures ad conversions on the device, so the app's privacy label and tracking answers must declare ad attribution (and the tracking prompt must be shown where the label says the data is used for tracking).",
                      fix: "Declare the data as ad attribution in the App Privacy label, or turn the measurement off (remove the flag or the pod).")
    }

    // MARK: - iPad

    static let supportsTabletTrue = SourceText.regex(#"\bsupportsTablet['"]?\s*:\s*true\b"#)
    static let tabletOnlyTrue = SourceText.regex(#"\bisTabletOnly['"]?\s*:\s*true\b"#)
    static let supportsTabletOther = SourceText.regex(#"\bsupportsTablet['"]?\s*:\s*(?!true\b|false\b)[^\s,}]"#)
    static let supportsTabletFalse = SourceText.regex(#"\bsupportsTablet['"]?\s*:\s*false\b"#)
    static let spread = SourceText.regex(#"\.\.\.\s*[\w$(]"#)
    static let paywallFile = SourceText.regex("paywall|premium|subscription", .caseInsensitive)

    static func isExpoApp(_ context: ConfigContext) -> Bool {
        context.facts.deps.npm.contains("expo") || context.expo.contains { $0.path == "app.json" && json($0.text)?["expo"] != nil }
    }

    static func ipadNative(_ context: ConfigContext) -> CodeVerdict? {
        var universal: [CodeEvidence] = []
        var phoneOnly: [CodeEvidence] = []
        if let family = context.inventory.deviceFamily {
            // A build variable is not guessed from anything else.
            if family.unresolved { return nil }
            let kinds = family.value.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
            if kinds.contains("2") {
                universal.append(configEvidence(family.path, family.line, "TARGETED_DEVICE_FAMILY = \(family.value)"))
            } else if kinds == ["1"] {
                phoneOnly.append(configEvidence(family.path, family.line, "TARGETED_DEVICE_FAMILY = \(family.value)"))
            }
        } else if !context.expo.isEmpty, isExpoApp(context) {
            for config in context.expo {
                for regex in [supportsTabletTrue, tabletOnlyTrue] {
                    if let range = firstRange(regex, config.text) {
                        universal.append(configEvidence(config.path, lineAt(config.text, range.location), (config.text as NSString).substring(with: range)))
                    }
                }
            }
            if universal.isEmpty {
                if context.expo.contains(where: { SourceText.matches(supportsTabletOther, $0.text) }) { return nil }
                let set = context.expo.contains { SourceText.matches(supportsTabletFalse, $0.text) }
                if !set, context.expo.contains(where: { SourceText.matches(spread, $0.text) }) { return nil }
                let first = context.expo[0]
                let range = firstRange(supportsTabletFalse, first.text)
                phoneOnly.append(configEvidence(first.path, range.map { lineAt(first.text, $0.location) } ?? 1,
                                                range == nil ? "ios.supportsTablet is not set" : "ios.supportsTablet: false"))
            }
        }
        guard !universal.isEmpty || !phoneOnly.isEmpty else { return nil }
        let paywalls = context.inventory.files.filter { sourceLanguages.contains($0.language) && SourceText.matches(paywallFile, $0.path) }.map(\.path)
        guard !paywalls.isEmpty else { return nil }
        let screens = paywalls.prefix(3).map { configEvidence($0, 1, "paywall screen file") }
        if !universal.isEmpty {
            return configVerdict(.configIPadNative, universal + screens,
                          "The app runs natively on iPad; App Review may test its paywalls there.",
                          "The project builds for iPad, and the code has paywall files (\(named(paywalls))); App Review runs an iPad build on an iPad, where the layout, the close button and the price text must work as they do on the phone.",
                          fix: "Open each paywall on an iPad (or iPad simulator), or restrict the app to iPhone if it was not made for iPad.")
        }
        return configVerdict(.configIPadNative, phoneOnly + screens,
                      "The app is iPhone-only; App Review may still run it on an iPad in compatibility mode.",
                      "The project builds for iPhone only, and the code has paywall files (\(named(paywalls))); App Review can run an iPhone app on an iPad in compatibility mode, scaled up. Check the paywall and its close button at iPad compatibility size.",
                      fix: "Run each paywall on an iPad (or iPad simulator) in compatibility mode and check that the close button and the price text are visible and tappable.")
    }

    // MARK: - Strings read from the source: permission priming, Apple's name on purchases

    static let permissionNoun = "camera|photos?|location|notifications?|microphone|contacts|tracking"
    /// A label that asks for the permission itself ("Allow Access", "Enable Notifications", "Access Camera").
    static let primingLabel = SourceText.regex(
        #"^(?:(?:allow|enable|grant|give|turn on)\b.*\b(?:access|"# + permissionNoun + #")\b|access\s+(?:the\s+|your\s+)?(?:"# + permissionNoun + #")\b)"#,
        .caseInsensitive)
    static let buttonWord = SourceText.regex(#"button|btn|cta|onpress|onpressed|child:\s*text|button\("#, .caseInsensitive)
    static let buttonField = SourceText.regex(#"\w(?:Action|Cta|Button|Btn)(?:Label|Text|Title)?["']?\s*[:=]\s*$"#)
    static let settingsWord = SourceText.regex(#"openSettings|openAppSettings|Linking|UIApplication\.shared\.open|\bSwitch|toggle|status"#, .caseInsensitive)
    static let permissionCall = SourceText.regex([
        #"AVCaptureDevice\.requestAccess"#, #"\bPHPhotoLibrary\.requestAuthorization"#, #"\brequestTrackingAuthorization"#,
        #"\brequest\w*PermissionsAsync\b"#, #"\brequestPermissions?\b"#, #"\brequest(?:Multiple)?\(\s*(?:PERMISSIONS\b|Platform\.select)"#,
        #"\brequestNotifications\("#, #"\brequest(?:WhenInUse|Always)Authorization\b"#, #"\brequestAuthorization\("#,
    ].joined(separator: "|"))
    static let weakPermissionCall = SourceText.regex(#"\.request\(\s*\)|\bPermission\.\w+"#)
    static let permissionWord = SourceText.regex(permissionNoun, .caseInsensitive)
    static let permissionPackage = SourceText.regex(#"permission_handler|react-native-permissions|expo-(?:camera|notifications|image-picker|location|contacts|media-library|tracking-transparency)|package:camera\b"#)
    /// Apple's name used as a seal; Apple Pay, Apple Card and the other products are not.
    static let appleBrandingText = SourceText.regex(#"\b(?:Secured with Apple|Apple Secured|Protected by Apple|Verified by Apple)\b(?!\s*(?:Pay|Card|Wallet|Health|Music|Cash|ID|Watch|TV|Arcade)\b)"#, .caseInsensitive)
    static let verifiedOnly = SourceText.regex(#"^verified by apple$"#, .caseInsensitive)
    static let verifiedString = SourceText.regex(#"["'`]\s*verified by apple\s*["'`]"#, .caseInsensitive)
    static let logLine = SourceText.regex(#"console\.|logger\.|\bprint\(|debugPrint|NSLog|os_log|\bLog\."#, .caseInsensitive)
    static let purchasePath = SourceText.regex("paywall|purchase|premium|subscription", .caseInsensitive)
    static let localeJSON = SourceText.regex("locale|i18n|translation|lang|strings|messages", .caseInsensitive)
    static let notShippedUI = SourceText.regex(#"(?:^|/)(?:storybook|\.storybook|widgetbook|stories|examples?)(?:/|$)|\.(?:stories|story)\."#, .caseInsensitive)
    static let labelWords = SourceText.regex(#"\b(?:allow|enable|grant|give|turn on|access|configure)\b"#, .caseInsensitive)
    static let quotedLabel = SourceText.regex(#"(["'`])([^"'`\\\n]{4,40})\1"#)
    static let sentenceEnd = SourceText.regex(#"[.!?:]$"#)
    static let labelLanguages: Set<CodeLanguage> = [.ts, .js, .dart, .swift]
    static let maxLabels = 5

    struct StringHit {
        var path: String
        var line: Int
        var text: String
    }

    struct Strings {
        var labels: [StringHit] = []
        var calls: [String] = []
        var apple: [StringHit] = []
    }

    static func scanStrings(_ context: ConfigContext) -> Strings {
        var out = Strings()
        for file in context.inventory.files {
            let source = sourceLanguages.contains(file.language)
            let locale = file.language == .json && SourceText.matches(localeJSON, file.path)
            guard source || locale, !isNonProdPath(file.path), !SourceText.matches(notShippedUI, file.path) else { continue }
            if context.now() > context.deadline { break }
            guard let raw = context.inventory.read(file.path) else { continue }
            let text = file.language == .json ? raw : SourceText.stripComments(raw, language: file.language)
            let lines = text.components(separatedBy: "\n")
            if source, SourceText.matches(permissionCall, text)
                || (SourceText.matches(weakPermissionCall, text)
                    && (SourceText.matches(permissionPackage, text) || lines.contains { SourceText.matches(weakPermissionCall, $0) && SourceText.matches(permissionWord, $0) })) {
                out.calls.append(file.path)
            }
            let purchaseFile = SourceText.matches(purchasePath, file.path)
            if SourceText.matches(appleBrandingText, text) {
                for (index, line) in lines.enumerated() {
                    let ns = line as NSString
                    guard let match = appleBrandingText.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                          !SourceText.matches(logLine, line), purchaseFile || SourceText.matches(purchasePath, line) else { continue }
                    let found = ns.substring(with: match.range)
                    // "Verified by Apple" is only the seal when it is the whole string.
                    if SourceText.matches(verifiedOnly, found), !SourceText.matches(verifiedString, line) { continue }
                    out.apple.append(StringHit(path: file.path, line: index + 1, text: found))
                }
            }
            if labelLanguages.contains(file.language), SourceText.matches(labelWords, text) {
                for (index, line) in lines.enumerated() {
                    let ns = line as NSString
                    for match in quotedLabel.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                        let label = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                        guard SourceText.matches(primingLabel, label), !SourceText.matches(sentenceEnd, label),
                              label.split(whereSeparator: \.isWhitespace).count <= 4 else { continue }
                        let before = ns.substring(to: match.range.location)
                        let above = lines[max(0, index - 2)...index].joined(separator: "\n")
                        let isButton = SourceText.matches(buttonField, before) || SourceText.matches(buttonWord, above)
                        let settings = SourceText.matches(settingsWord, lines[max(0, index - 3)...index].joined(separator: "\n"))
                        if isButton, !settings {
                            out.labels.append(StringHit(path: file.path, line: index + 1, text: label))
                            break
                        }
                    }
                }
            }
        }
        return out
    }

    static func permissionPriming(_ strings: Strings) -> CodeVerdict? {
        // The request is in the same file or the same folder.
        let labels = strings.labels.filter { hit in
            strings.calls.contains { $0 == hit.path || CodeInventory.directory(of: $0) == CodeInventory.directory(of: hit.path) }
        }
        guard let first = labels.first else { return nil }
        var seen: Set<String> = []
        let others = labels.dropFirst().map { "\"\(Redact.redact($0.text))\"" }.filter { seen.insert($0).inserted }
        let more = others.isEmpty ? "" : "; other labels: \(others.prefix(maxLabels).joined(separator: ", "))"
        return configVerdict(.permissionPrimingCTA, labels.map { configEvidence($0.path, $0.line, $0.text) },
                      "A screen before the system permission alert labels its button \"\(Redact.redact(first.text))\".",
                      "The app asks for a permission (a request call is in the same file or folder), and its own screen before the system alert has a button labelled like the permission\(more). Apple accepts only a neutral \"Continue\" or \"Next\" on the button before the system alert, and App Review rejects \"Allow\", \"Enable\" or \"Grant\" wording that makes the choice for the person. This is read from the source and may be a button that does something else. (also: config-permission-priming)",
                      fix: "Label the button on the screen before the system alert \"Continue\" or \"Next\", and let the system alert carry the choice.")
    }

    static func appleBranding(_ context: ConfigContext, _ apple: [StringHit]) -> CodeVerdict? {
        var hits = apple
        let assets = context.inventory.brandAssets.filter { !isNonProdPath($0) && !SourceText.matches(notShippedUI, $0) }
        if !assets.isEmpty {
            let purchaseFiles = context.inventory.files.filter { sourceLanguages.contains($0.language) && SourceText.matches(purchasePath, $0.path) }
            for asset in assets {
                let file = asset.split(separator: "/").last.map(String.init) ?? asset
                let base = file.contains(".") ? String(file[..<file.lastIndex(of: ".")!]) : file
                // Named by a purchase file inside a string (an import, a require, an asset path).
                let inString = SourceText.regex(#"["'`][^"'`\n]*"# + NSRegularExpression.escapedPattern(for: base) + #"[^"'`\n]*["'`]"#)
                var user: (path: String, line: Int)?
                if SourceText.matches(purchasePath, asset) {
                    user = (asset, 1)
                } else {
                    for purchase in purchaseFiles {
                        guard let text = context.inventory.read(purchase.path), let range = firstRange(inString, text) else { continue }
                        user = (purchase.path, lineAt(text, range.location))
                        break
                    }
                }
                if let user { hits.append(StringHit(path: user.path, line: user.line, text: file)) }
            }
        }
        guard !hits.isEmpty else { return nil }
        let first = hits.first { SourceText.matches(appleBrandingText, $0.text) } ?? hits[0]
        return configVerdict(.configAppleBrandingPurchase, hits.map { configEvidence($0.path, $0.line, $0.text) },
                      "The app shows \"\(Redact.redact(first.text))\" with purchases.",
                      "Apple's name and marks may not be used to imply that Apple endorses, secures or verifies the app's purchase flow; the purchase sheet is Apple's own, and wording or artwork next to it that borrows Apple's name can be rejected under 5.2.5.",
                      fix: "Remove Apple's name and artwork from the paywall and the purchase flow (the system purchase sheet already shows Apple's own).")
    }

    // MARK: - Background audio nothing plays

    /// Code that plays or records audio in the background; a value that is not the word false counts.
    static let backgroundAudioUse = SourceText.regex(#"\b(?:shouldPlayInBackground|allowsBackgroundRecording|staysActiveInBackground|playInBackground)\s*(?::|=\s*\{?)\s*(?!false\b)[^\s,}]|\bsetActiveForLockScreen\s*\(\s*(?!false\b)[^\s)]"#)
    /// Packages whose whole purpose is audio that goes on in the background.
    static let backgroundAudioPackages = ["react-native-track-player", "react-native-audio-pro", "react-native-music-control"]

    enum PluginOption: Equatable { case on, off, dynamic }

    struct PluginUse {
        var line: Int
        var options: [String: PluginOption]
        /// Options the file does not spell out: a variable, or a spread among them.
        var unreadable: Bool
    }

    /// Index of the bracket closing the one at `open`, or the last token.
    static func closing(_ tokens: [CodeDeps.Token], _ open: Int) -> Int {
        var depth = 0
        for index in open..<tokens.count {
            if tokens[index].isPunctuation("[({") { depth += 1 }
            else if tokens[index].isPunctuation("])}") {
                depth -= 1
                if depth == 0 { return index }
            }
        }
        return tokens.count - 1
    }

    /// Where a config lists this plugin, and with which options. Nil when it does not.
    static func pluginUse(_ text: String, _ package: String) -> PluginUse? {
        let tokens = CodeDeps.tokenize(text)
        guard tokens.count > 1 else { return nil }
        for index in 1..<tokens.count {
            guard tokens[index].plainString == package else { continue }
            let before = tokens[index - 1], after: CodeDeps.Token? = index + 1 < tokens.count ? tokens[index + 1] : nil
            guard before.isPunctuation("[,") else { continue }
            if !(before.isPunctuation("[") && after?.isPunctuation(",") == true) {
                guard after == nil || after!.isPunctuation(",]") else { continue }
                return PluginUse(line: tokens[index].line, options: [:], unreadable: false)
            }
            guard index + 2 < tokens.count else { return PluginUse(line: tokens[index].line, options: [:], unreadable: false) }
            let next = tokens[index + 2]
            if next.isPunctuation("]") { return PluginUse(line: tokens[index].line, options: [:], unreadable: false) }
            guard next.isPunctuation("{") else { return PluginUse(line: tokens[index].line, options: [:], unreadable: true) }
            var options: [String: PluginOption] = [:]
            var unreadable = false
            var depth = 1
            var cursor = index + 3
            while cursor < tokens.count, depth > 0 {
                let token = tokens[cursor]
                defer { cursor += 1 }
                if token.isPunctuation("[({") { depth += 1; continue }
                if token.isPunctuation("])}") { depth -= 1; continue }
                guard depth == 1 else { continue }
                if token.isPunctuation("."), cursor + 2 < tokens.count, tokens[cursor + 1].isPunctuation("."), tokens[cursor + 2].isPunctuation(".") {
                    unreadable = true
                }
                guard let key = token.word, cursor + 1 < tokens.count, tokens[cursor + 1].isPunctuation(":") else { continue }
                let value: CodeDeps.Token? = cursor + 2 < tokens.count ? tokens[cursor + 2] : nil
                let end: CodeDeps.Token? = cursor + 3 < tokens.count ? tokens[cursor + 3] : nil
                var option = PluginOption.dynamic
                if case .identifier(let word, _)? = value, word == "true" || word == "false", end?.isPunctuation(",}") == true {
                    option = word == "true" ? .on : .off
                }
                options[key] = option
            }
            return PluginUse(line: tokens[index].line, options: options, unreadable: unreadable)
        }
        return nil
    }

    static let leadingMajor = SourceText.regex(#"^[\^~>=\s]*(\d+)\."#)

    /// The first number of the version package.json asks for (`~57.0.5` is 57).
    static func major(_ context: ConfigContext, _ package: String) -> Int? {
        guard let text = context.inventory.read("package.json"), let parsed = json(text) else { return nil }
        guard let range = (parsed["dependencies"]?[package] ?? parsed["devDependencies"]?[package])?.stringValue,
              let match = leadingMajor.firstMatch(in: range, range: NSRange(location: 0, length: (range as NSString).length))
        else { return nil }
        return Int((range as NSString).substring(with: match.range(at: 1)))
    }

    /// What an Expo project's files make its build declare in UIBackgroundModes for audio: the config
    /// may spell the mode out, or a plugin adds it (expo-audio from 56 unless told not to, 55 unknown;
    /// expo-video when asked).
    static func declaredAudioMode(_ context: ConfigContext) -> (declared: [CodeEvidence], why: [String], unsure: [String]) {
        var declared: [CodeEvidence] = [], why: [String] = [], unsure: [String] = []
        for config in context.expo {
            let tokens = CodeDeps.tokenize(config.text)
            var index = 0
            while index + 2 < tokens.count {
                defer { index += 1 }
                guard tokens[index].word == "UIBackgroundModes", tokens[index + 1].isPunctuation(":"), tokens[index + 2].isPunctuation("[") else { continue }
                var cursor = index + 3
                while cursor < tokens.count, !tokens[cursor].isPunctuation("]") {
                    if tokens[cursor].plainString == "audio" {
                        declared.append(configEvidence(config.path, tokens[cursor].line, #"UIBackgroundModes: ["audio"]"#))
                        why.append("the config lists it")
                    }
                    cursor += 1
                }
            }
            if let audio = pluginUse(config.text, "expo-audio") {
                let playback = audio.options["enableBackgroundPlayback"], recording = audio.options["enableBackgroundRecording"]
                let version = major(context, "expo-audio")
                if playback == .on || recording == .on {
                    declared.append(configEvidence(config.path, audio.line, "expo-audio plugin: background audio on"))
                    why.append("expo-audio's plugin is told to add it")
                } else if playback == .dynamic || recording == .dynamic || audio.unreadable {
                    unsure.append("\(config.path) sets expo-audio's plugin options in a way that can only be read when the config runs")
                } else if playback == nil {
                    if version == nil || version == 55 {
                        unsure.append("expo-audio's version\(version == nil ? "" : " 55") may or may not turn background playback on by default")
                    } else if let version, version > 55 {
                        declared.append(configEvidence(config.path, audio.line, "expo-audio plugin (version \(version)) without enableBackgroundPlayback: false"))
                        why.append("expo-audio \(version)'s plugin adds it unless enableBackgroundPlayback is false")
                    }
                }
            }
            if let video = pluginUse(config.text, "expo-video") {
                let playback = video.options["supportsBackgroundPlayback"]
                if playback == .on {
                    declared.append(configEvidence(config.path, video.line, "expo-video plugin: supportsBackgroundPlayback"))
                    why.append("expo-video's plugin is told to add it")
                } else if playback == .dynamic || video.unreadable {
                    unsure.append("\(config.path) sets expo-video's plugin options in a way that can only be read when the config runs")
                }
            }
        }
        func unique(_ list: [String]) -> [String] {
            var seen: Set<String> = []
            return list.filter { seen.insert($0).inserted }
        }
        return (declared, unique(why), unique(unsure))
    }

    static func backgroundAudioUnused(_ context: ConfigContext) -> CodeVerdict? {
        // A checked-in Info.plist is the one the build uses, and background-modes-unused reads it.
        guard context.inventory.iosAppDir == nil, !context.expo.isEmpty else { return nil }
        let (declared, why, unsure) = declaredAudioMode(context)
        guard !declared.isEmpty || !unsure.isEmpty else { return nil }
        if backgroundAudioPackages.contains(where: context.facts.deps.npm.contains) { return nil }
        var used = false
        let whole = context.eachSource { path, language, text in
            if !used, !isNonProdPath(path), SourceText.matches(backgroundAudioUse, SourceText.stripComments(text, language: language)) { used = true }
        }
        if used { return nil }
        let fix = "Look for audio under UIBackgroundModes in the built app's Info.plist. If the app plays nothing in the background, turn it off."
        if !whole || !context.allRead {
            return CodeVerdict(rule: .configBackgroundAudioUnused, status: .notChecked,
                               message: "not every source file was read, so whether the app plays audio in the background is not known", fix: fix)
        }
        if declared.isEmpty {
            return CodeVerdict(rule: .configBackgroundAudioUnused, status: .notChecked,
                               message: "whether the build declares background audio could not be told: \(unsure.joined(separator: "; "))", fix: fix)
        }
        return configVerdict(.configBackgroundAudioUnused, declared,
                      "The build will declare background audio, and no code plays audio in the background.",
                      "Apple plays the app in the background to test this mode and rejects it when nothing can be heard. \(why.joined(separator: "; ")), and no source file the code check read asks for background playback. This is read from the project's files, not from a built Info.plist.",
                      fix: "Turn the mode off if the app has no background audio (for expo-audio, enableBackgroundPlayback: false and enableBackgroundRecording: false in its plugin options). If it does, make sure the audio goes on in the background and say so in the review notes.")
    }
}
