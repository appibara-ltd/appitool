import Foundation
import Yams

/// The code checker's rules, read from a folder (`--code-rules`): `signals.yaml`, the code shapes worth a
/// look, and `capabilities.yaml`, which packages, pods and Info.plist keys mean which capability. Nothing
/// is bundled: without the folder the React Native, Expo and Flutter checks do not run.
public struct CodeRules: @unchecked Sendable {
    public enum Strength: String, Sendable {
        case strong, medium, weak
    }

    /// One signal: a JavaScript regular expression run over source text with comments stripped.
    public struct Signal: @unchecked Sendable {
        public var id: String
        public var note: String
        public var languages: [CodeLanguage]
        public var pattern: String
        public var flags: String
        /// Matched over the whole file instead of line by line.
        public var multiline: Bool
        public var include: [String]?
        public var exclude: [String]
        public var strength: Strength
        let regex: SignalPattern
        let includeRegexes: [NSRegularExpression]?
        let excludeRegexes: [NSRegularExpression]

        /// Whether the signal reads a file at this repo-relative path.
        func applies(to path: String) -> Bool {
            (includeRegexes.map { $0.contains { SourceText.matches($0, path) } } ?? true)
                && !excludeRegexes.contains { SourceText.matches($0, path) }
        }
    }

    public struct Capability: Sendable, Equatable {
        public var npm: [String] = []
        public var pub: [String] = []
        public var pods: [String] = []
        public var plistKeys: [String] = []
    }

    /// What shows that an app uses one `UIBackgroundModes` value: packages and pods that run in that
    /// mode, and signals whose hits are the app's own code doing so.
    public struct BackgroundMode: Sendable, Equatable {
        public var npm: [String] = []
        public var pub: [String] = []
        public var pods: [String] = []
        public var signals: [String] = []
    }

    public struct LoadError: Error, Sendable, Equatable {
        public let message: String
    }

    /// The capabilities `capabilities.yaml` may name.
    public static let capabilityNames = [
        "camera", "microphone", "photos", "location", "contacts", "calendar", "bluetooth", "health", "tracking", "ads",
        "attribution", "analytics", "purchases", "paywall-builder", "remote-config", "ota", "webview", "social-login",
        "apple-login", "store-review", "push", "ai", "payments", "crypto", "vpn",
    ]

    public static let signalsFile = "signals.yaml"
    public static let capabilitiesFile = "capabilities.yaml"
    /// Optional: which Required Reason API categories the app's dependencies need.
    public static let privacyFile = "privacy-manifest.yaml"
    /// Optional: Apple's list of commonly used third-party SDKs, each of which must ship a privacy
    /// manifest (and a signature, as a binary dependency).
    public static let commonlyUsedSDKsFile = "commonly-used-sdks.yaml"

    /// `privacy-manifest.yaml`: Apple's Required Reason API categories with the reason codes an app may
    /// declare, and the packages whose iOS code uses them.
    public struct PrivacyCatalog: Sendable, Equatable {
        public struct Category: Sendable, Equatable {
            public var app: [String]
            public var sdkOnly: [String]
        }

        public struct Package: Sendable, Equatable {
            /// React Native itself and the Expo SDK.
            public var core: Bool
            /// The package's pod ships these entries in its own manifest, which aggregation merges.
            public var bundled: Bool
            public var source: String
            public var apis: [String: [String]]
        }

        public var categories: [String: Category]
        public var packages: [String: Package]
    }

    public var signals: [Signal]
    public var capabilities: [String: Capability]
    /// Nil when the folder has no `privacy-manifest.yaml`.
    public var privacy: PrivacyCatalog? = nil
    /// Expo config plugin options that write an Info.plist key: plugin → option → key.
    public var expoPluginOptions: [String: [String: String]]
    /// `UIBackgroundModes` value → what shows the app uses it; empty when `capabilities.yaml` has no
    /// `backgroundModes` section, and then the code checker leaves background modes alone.
    public var backgroundModes: [String: BackgroundMode] = [:]
    /// The SDK names in `commonly-used-sdks.yaml` (framework, pod or package names); empty without it.
    public var commonlyUsedSDKs: [String] = []
    /// Apple's system fonts list from `apple-fonts.yaml`; empty without it.
    public var appleFonts: AppleSystemFonts = AppleSystemFonts()
    /// Signals left out because no part of their pattern runs here: the checks that read them see no hits.
    public var leftOut: [String] = []
    /// Signals that run without some of their top-level alternatives (each is named in a notice).
    public var partial: [String] = []

    public func strength(of signal: String) -> Strength? {
        signals.first { $0.id == signal }?.strength
    }

    /// Reads and checks both files; one problem rejects the folder.
    public static func load(directory: URL) -> Result<CodeRules, LoadError> {
        do {
            let (signals, leftOut) = try loadSignals(directory.appendingPathComponent(signalsFile))
            let (capabilities, options, modes) = try loadCapabilities(directory.appendingPathComponent(capabilitiesFile))
            let known = Set(signals.map(\.id))
            let unknown = modes.sorted { $0.key < $1.key }.flatMap { mode, def in def.signals.filter { !known.contains($0) }.map { "backgroundModes.\(mode).signals: \($0) is not in \(signalsFile)" } }
            if !unknown.isEmpty { throw LoadError(message: "\(capabilitiesFile) does not pass: \(unknown.joined(separator: "; "))") }
            let partial = signals.filter { $0.regex.skipped > 0 }.map(\.id)
            let privacyURL = directory.appendingPathComponent(privacyFile)
            let privacy = FileManager.default.fileExists(atPath: privacyURL.path) ? try loadPrivacy(privacyURL) : nil
            let sdksURL = directory.appendingPathComponent(commonlyUsedSDKsFile)
            let sdks = FileManager.default.fileExists(atPath: sdksURL.path) ? try loadCommonlyUsedSDKs(sdksURL) : []
            let fontsURL = directory.appendingPathComponent(AppleSystemFonts.fileName)
            let fonts = FileManager.default.fileExists(atPath: fontsURL.path) ? try AppleSystemFonts.load(fontsURL) : AppleSystemFonts()
            return .success(CodeRules(signals: signals, capabilities: capabilities, privacy: privacy, expoPluginOptions: options, backgroundModes: modes,
                                      commonlyUsedSDKs: sdks, appleFonts: fonts, leftOut: leftOut, partial: partial))
        } catch let error as LoadError {
            return .failure(error)
        } catch {
            return .failure(LoadError(message: "\(error)"))
        }
    }

    static func yaml(_ url: URL) throws -> Any? {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw LoadError(message: "\(url.lastPathComponent) was not found")
        }
        do {
            return try Yams.load(yaml: String(decoding: data, as: UTF8.self))
        } catch {
            throw LoadError(message: "\(url.lastPathComponent) is not valid YAML: \(error)")
        }
    }

    static let signalID = SourceText.regex(#"^(rm|hc|pw|call)-[a-z0-9]+(-[a-z0-9]+)*$"#)
    static let usageKey = SourceText.regex(#"^NS[A-Za-z]+UsageDescription$"#)

    static func strings(_ value: Any?) -> [String]? {
        guard let list = value as? [Any] else { return nil }
        let strings = list.compactMap { $0 as? String }
        return strings.count == list.count && strings.allSatisfy { !$0.isEmpty } ? strings : nil
    }

    /// The signals, and the ids of those no part of whose pattern runs here (left out, not an error:
    /// the pattern may be valid JavaScript that ICU does not support). A pattern ICU rejects whole
    /// runs through `SignalPattern`, alternative by alternative.
    static func loadSignals(_ url: URL) throws -> ([Signal], [String]) {
        let name = url.lastPathComponent
        guard let top = try yaml(url) as? [String: Any] else { throw LoadError(message: "\(name) does not pass: expected a mapping with signals") }
        if let extra = top.keys.first(where: { $0 != "signals" }) { throw LoadError(message: "\(name) does not pass: unknown key \(extra)") }
        guard let list = top["signals"] as? [Any], !list.isEmpty else { throw LoadError(message: "\(name) does not pass: signals must be a non-empty list") }
        var problems: [String] = []
        var out: [Signal] = []
        var seen: Set<String> = []
        var leftOut: [String] = []
        let allowed: Set<String> = ["id", "note", "langs", "pattern", "flags", "multiline", "paths", "strength"]
        for (index, item) in list.enumerated() {
            guard let entry = item as? [String: Any] else {
                problems.append("signals.\(index): expected a mapping")
                continue
            }
            let id = entry["id"] as? String
            let label = id ?? "signals.\(index)"
            func problem(_ text: String) { problems.append("\(label): \(text)") }
            if let extra = entry.keys.sorted().first(where: { !allowed.contains($0) }) { problem("unknown key \(extra)") }
            guard let id, SourceText.matches(signalID, id) else {
                problem("id must look like rm-, hc-, pw- or call- followed by lower-case words")
                continue
            }
            if !seen.insert(id).inserted { problem("duplicate id \(id)") }
            guard let note = entry["note"] as? String, note.count >= 3 else {
                problem("note must have at least 3 characters")
                continue
            }
            guard let languageNames = strings(entry["langs"]), !languageNames.isEmpty else {
                problem("langs must be a non-empty list")
                continue
            }
            let languages = languageNames.compactMap(CodeLanguage.init(rawValue:))
            if languages.count != languageNames.count {
                problem("langs may only hold \(CodeLanguage.allCases.map(\.rawValue).joined(separator: ", "))")
                continue
            }
            guard let pattern = entry["pattern"] as? String, !pattern.isEmpty else {
                problem("pattern must be a non-empty string")
                continue
            }
            let flags = entry["flags"] as? String ?? ""
            if entry["flags"] != nil, !(entry["flags"] is String) || flags.contains(where: { !"imsu".contains($0) }) {
                problem("flags: only i, m, s, u")
                continue
            }
            if let multiline = entry["multiline"], !(multiline is Bool) {
                problem("multiline must be true or false")
                continue
            }
            var include: [String]?
            var exclude: [String] = []
            if let paths = entry["paths"] {
                guard let paths = paths as? [String: Any], Set(paths.keys).isSubset(of: ["include", "exclude"]) else {
                    problem("paths may only hold include and exclude")
                    continue
                }
                if let value = paths["include"] {
                    guard let list = strings(value) else { problem("paths.include must be a list of globs"); continue }
                    include = list.isEmpty ? nil : list
                }
                if let value = paths["exclude"] {
                    guard let list = strings(value) else { problem("paths.exclude must be a list of globs"); continue }
                    exclude = list
                }
            }
            guard let strengthName = entry["strength"] as? String, let strength = Strength(rawValue: strengthName) else {
                problem("strength must be strong, medium or weak")
                continue
            }
            guard let regex = SignalPattern.compile(pattern, flags: flags) else {
                leftOut.append(id)
                continue
            }
            let includeRegexes = include?.compactMap(SourceText.globRegex)
            let excludeRegexes = exclude.compactMap(SourceText.globRegex)
            out.append(Signal(
                id: id, note: note, languages: languages, pattern: pattern, flags: flags,
                multiline: entry["multiline"] as? Bool ?? false, include: include, exclude: exclude, strength: strength,
                regex: regex, includeRegexes: includeRegexes, excludeRegexes: excludeRegexes
            ))
        }
        if !problems.isEmpty { throw LoadError(message: "\(name) does not pass: \(problems.joined(separator: "; "))") }
        if out.isEmpty { throw LoadError(message: "\(name) does not pass: no signal pattern compiles") }
        return (out, leftOut)
    }

    static let reasonCode = SourceText.regex(#"^[0-9A-F]{4}\.\d$"#)
    static let categoryName = SourceText.regex(#"^NSPrivacyAccessedAPICategory[A-Za-z]+$"#)

    /// `sdks:`, a list of names, and an optional `source:` saying where the list was copied from.
    static func loadCommonlyUsedSDKs(_ url: URL) throws -> [String] {
        let name = url.lastPathComponent
        guard let top = try yaml(url) as? [String: Any] else { throw LoadError(message: "\(name) does not pass: expected a mapping with sdks") }
        if let extra = top.keys.sorted().first(where: { $0 != "sdks" && $0 != "source" }) {
            throw LoadError(message: "\(name) does not pass: unknown key \(extra)")
        }
        guard let names = strings(top["sdks"]), !names.isEmpty else {
            throw LoadError(message: "\(name) does not pass: sdks must be a non-empty list of names")
        }
        return names
    }

    static func loadPrivacy(_ url: URL) throws -> PrivacyCatalog {
        let name = url.lastPathComponent
        func failure(_ text: String) -> LoadError { LoadError(message: "\(name) does not pass: \(text)") }
        guard let top = try yaml(url) as? [String: Any] else { throw failure("expected a mapping with categories and packages") }
        if let extra = top.keys.sorted().first(where: { $0 != "categories" && $0 != "packages" }) { throw failure("unknown key \(extra)") }
        guard let categories = top["categories"] as? [String: Any], let packages = top["packages"] as? [String: Any] else {
            throw failure("categories and packages must be mappings")
        }
        func codes(_ value: Any?, _ label: String, nonEmpty: Bool) throws -> [String] {
            guard let list = value as? [Any] else { throw failure("\(label) must be a list of reason codes") }
            let items = list.compactMap { $0 as? String }
            guard items.count == list.count, items.allSatisfy({ SourceText.matches(reasonCode, $0) }) else {
                throw failure("\(label) must hold reason codes like C617.1")
            }
            if nonEmpty, items.isEmpty { throw failure("\(label) must not be empty") }
            return items
        }
        var catalog = PrivacyCatalog(categories: [:], packages: [:])
        for (category, value) in categories.sorted(by: { $0.key < $1.key }) {
            guard SourceText.matches(categoryName, category) else { throw failure("categories.\(category) is not an NSPrivacyAccessedAPICategory name") }
            guard let fields = value as? [String: Any], Set(fields.keys) == ["app", "sdkOnly"] else {
                throw failure("categories.\(category) must hold app and sdkOnly")
            }
            catalog.categories[category] = .init(app: try codes(fields["app"], "categories.\(category).app", nonEmpty: true),
                                                 sdkOnly: try codes(fields["sdkOnly"], "categories.\(category).sdkOnly", nonEmpty: false))
        }
        for (package, value) in packages.sorted(by: { $0.key < $1.key }) {
            let label = "packages.\(package)"
            guard !package.isEmpty, let fields = value as? [String: Any], Set(fields.keys) == ["tier", "bundled", "source", "apis"] else {
                throw failure("\(label) must hold tier, bundled, source and apis")
            }
            guard let tier = fields["tier"] as? String, tier == "core" || tier == "library" else { throw failure("\(label).tier must be core or library") }
            guard let bundled = fields["bundled"] as? Bool else { throw failure("\(label).bundled must be true or false") }
            guard let source = fields["source"] as? String, source.hasPrefix("https://") || source.hasPrefix("http://") else {
                throw failure("\(label).source must be a URL")
            }
            guard let apis = fields["apis"] as? [String: Any] else { throw failure("\(label).apis must be a mapping") }
            var entries: [String: [String]] = [:]
            for (category, list) in apis {
                guard catalog.categories[category] != nil else { throw failure("\(label) names \(category), which is not in categories") }
                entries[category] = try codes(list, "\(label).apis.\(category)", nonEmpty: true)
            }
            catalog.packages[package] = .init(core: tier == "core", bundled: bundled, source: source, apis: entries)
        }
        return catalog
    }

    static func loadCapabilities(_ url: URL) throws -> ([String: Capability], [String: [String: String]], [String: BackgroundMode]) {
        let name = url.lastPathComponent
        guard let top = try yaml(url) as? [String: Any] else { throw LoadError(message: "\(name) does not pass: expected a mapping") }
        var problems: [String] = []
        if let extra = top.keys.sorted().first(where: { $0 != "capabilities" && $0 != "expoPluginOptions" && $0 != "backgroundModes" }) {
            problems.append("unknown key \(extra)")
        }
        var capabilities: [String: Capability] = [:]
        if let section = top["capabilities"] {
            guard let section = section as? [String: Any] else { throw LoadError(message: "\(name) does not pass: capabilities must be a mapping") }
            for (capability, value) in section.sorted(by: { $0.key < $1.key }) {
                guard capabilityNames.contains(capability) else {
                    problems.append("capabilities.\(capability): unknown capability")
                    continue
                }
                guard let fields = value as? [String: Any] else {
                    problems.append("capabilities.\(capability): expected a mapping")
                    continue
                }
                var def = Capability()
                for (key, list) in fields.sorted(by: { $0.key < $1.key }) {
                    guard let names = strings(list) else {
                        problems.append("capabilities.\(capability).\(key): expected a list of names")
                        continue
                    }
                    switch key {
                    case "npm": def.npm = names
                    case "pub": def.pub = names
                    case "pods": def.pods = names
                    case "plistKeys":
                        if let bad = names.first(where: { !SourceText.matches(usageKey, $0) }) {
                            problems.append("capabilities.\(capability).plistKeys: \(bad) is not an NS…UsageDescription key")
                        }
                        def.plistKeys = names
                    default: problems.append("capabilities.\(capability): unknown key \(key)")
                    }
                }
                capabilities[capability] = def
            }
        }
        var options: [String: [String: String]] = [:]
        if let section = top["expoPluginOptions"] {
            guard let section = section as? [String: Any] else { throw LoadError(message: "\(name) does not pass: expoPluginOptions must be a mapping") }
            for (plugin, value) in section {
                guard let map = value as? [String: Any] else {
                    problems.append("expoPluginOptions.\(plugin): expected a mapping")
                    continue
                }
                var keys: [String: String] = [:]
                for (option, key) in map {
                    guard let key = key as? String, SourceText.matches(usageKey, key) else {
                        problems.append("expoPluginOptions.\(plugin).\(option): expected an NS…UsageDescription key")
                        continue
                    }
                    keys[option] = key
                }
                options[plugin] = keys
            }
        }
        var modes: [String: BackgroundMode] = [:]
        if let section = top["backgroundModes"] {
            guard let section = section as? [String: Any] else { throw LoadError(message: "\(name) does not pass: backgroundModes must be a mapping") }
            for (mode, value) in section.sorted(by: { $0.key < $1.key }) {
                guard let fields = value as? [String: Any] else {
                    problems.append("backgroundModes.\(mode): expected a mapping")
                    continue
                }
                var def = BackgroundMode()
                for (key, list) in fields.sorted(by: { $0.key < $1.key }) {
                    guard let names = strings(list) else {
                        problems.append("backgroundModes.\(mode).\(key): expected a list of names")
                        continue
                    }
                    switch key {
                    case "npm": def.npm = names
                    case "pub": def.pub = names
                    case "pods": def.pods = names
                    case "signals": def.signals = names
                    default: problems.append("backgroundModes.\(mode): unknown key \(key)")
                    }
                }
                modes[mode] = def
            }
        }
        if !problems.isEmpty { throw LoadError(message: "\(name) does not pass: \(problems.joined(separator: "; "))") }
        return (capabilities, options, modes)
    }
}
