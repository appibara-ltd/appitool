import Foundation
import Yams

/// The privacy manifest of a React Native or Expo app with no committed ios/ folder (Expo's
/// continuous native generation), or with one whose app folder has no PrivacyInfo.xcprivacy yet (it
/// was prebuilt before `pod install` wrote one), under `privacy-manifest-parity`: the source check
/// reads ios/<App>/PrivacyInfo.xcprivacy and has nothing to read here. The manifest the build will ship is
/// worked out from the repository: what `ios.privacyManifests` in app.json / app.config.* declares,
/// plus, when React Native's pod install aggregates (0.73.9 / 0.74.1 and later, unless
/// expo-build-properties turns it off), React Native's own entries and those of every pod that bundles
/// its own manifest. Which categories the dependencies need comes from the code rules'
/// `privacy-manifest.yaml`. Nothing is evaluated.
enum PrivacyManifest {
    struct Entry: Equatable {
        var category: String
        var reasons: [String]
        var path: String
        var line: Int
    }

    struct Declared: Equatable {
        /// The config file and line of `privacyManifests`.
        var path: String
        var line: Int
        var entries: [Entry] = []
        /// Some part is an expression the textual read cannot follow.
        var dynamic = false
    }

    struct Version: Equatable, Comparable {
        var major: Int, minor: Int, patch: Int

        static func < (a: Version, b: Version) -> Bool { (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
        var text: String { "\(major).\(minor).\(patch)" }
    }

    static let configs = CodeChecker.expoConfigFiles
    static let fix = "Declare each Required Reason API category in ios.privacyManifests.NSPrivacyAccessedAPITypes (app.json / app.config.*) with a reason Apple approves, or keep pod-install aggregation on (React Native 0.73.9 / 0.74.1 or later, expo-build-properties ios.privacyManifestAggregationEnabled not false). Since May 1, 2024 App Store Connect refuses apps that use these APIs without describing the reason in their privacy manifest."

    static func lineAt(_ text: String, _ offset: Int) -> Int { CodeChecker.lineAt(text, offset) }

    // MARK: - The declared manifest

    static func fromJSON(_ text: String) -> Declared? {
        guard let parsed = CodeChecker.json(text) else { return nil }
        guard let manifest = parsed["expo"]?["ios"]?["privacyManifests"] ?? parsed["ios"]?["privacyManifests"], manifest != .null else { return nil }
        let ns = text as NSString
        let anchor = ns.range(of: "\"privacyManifests\"")
        var cursor = anchor.location == NSNotFound ? 0 : anchor.location
        var out = Declared(path: "app.json", line: lineAt(text, cursor))
        for item in manifest["NSPrivacyAccessedAPITypes"]?.arrayValue ?? [] {
            guard let category = item["NSPrivacyAccessedAPIType"]?.stringValue else { continue }
            let reasons = (item["NSPrivacyAccessedAPITypeReasons"]?.arrayValue ?? []).compactMap(\.stringValue)
            let found = ns.range(of: "\"\(category)\"", range: NSRange(location: cursor, length: ns.length - cursor))
            if found.location != NSNotFound { cursor = found.location + 1 }
            out.entries.append(Entry(category: category, reasons: reasons, path: "app.json",
                                     line: lineAt(text, found.location == NSNotFound ? cursor : found.location)))
        }
        return out
    }

    typealias Token = CodeDeps.Token

    /// The top-level items between the brackets at `open` and `end`, as token ranges.
    static func items(_ tokens: [Token], _ open: Int, _ end: Int) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        var start = open + 1
        var index = open + 1
        while index < end {
            if tokens[index].isPunctuation("[({") {
                index = CodeChecker.closing(tokens, index) + 1
                continue
            }
            if tokens[index].isPunctuation(",") {
                if index > start { out.append((start, index)) }
                start = index + 1
            }
            index += 1
        }
        if end > start { out.append((start, end)) }
        return out
    }

    /// The value of `key:` among an object's items, as a token range.
    static func field(_ tokens: [Token], _ items: [(Int, Int)], _ key: String) -> (at: Int, end: Int)? {
        for (start, end) in items where tokens[start].word == key && start + 1 < tokens.count && tokens[start + 1].isPunctuation(":") {
            return (start + 2, end)
        }
        return nil
    }

    static func spreads(_ tokens: [Token], _ items: [(Int, Int)]) -> Bool {
        items.contains { start, _ in tokens[start].isPunctuation(".") && start + 1 < tokens.count && tokens[start + 1].isPunctuation(".") }
    }

    static func fromScript(_ text: String, path: String) -> Declared? {
        let tokens = CodeDeps.tokenize(text)
        func at(_ index: Int) -> Token? { index >= 0 && index < tokens.count ? tokens[index] : nil }
        for index in tokens.indices where tokens[index].word == "privacyManifests" {
            var out = Declared(path: path, line: tokens[index].line)
            let next = at(index + 1)
            // `config.ios.privacyManifests = …`: set by code.
            if at(index - 1)?.isPunctuation(".") == true {
                if next?.isPunctuation("=") == true, at(index + 2)?.isPunctuation("=") != true {
                    out.dynamic = true
                    return out
                }
                continue
            }
            // `privacyManifests,` (shorthand) or `privacyManifests: manifest`: an expression.
            guard next?.isPunctuation(":") == true, at(index + 2)?.isPunctuation("{") == true else {
                if next?.isPunctuation(":,}") == true {
                    out.dynamic = true
                    return out
                }
                continue
            }
            let objectEnd = CodeChecker.closing(tokens, index + 2)
            let object = items(tokens, index + 2, objectEnd)
            if spreads(tokens, object) { out.dynamic = true }
            guard let list = field(tokens, object, "NSPrivacyAccessedAPITypes") else { return out }
            guard at(list.at)?.isPunctuation("[") == true, CodeChecker.closing(tokens, list.at) == list.end - 1 else {
                out.dynamic = true
                return out
            }
            for (start, end) in items(tokens, list.at, list.end - 1) {
                guard tokens[start].isPunctuation("{"), CodeChecker.closing(tokens, start) == end - 1 else {
                    out.dynamic = true
                    continue
                }
                let entry = items(tokens, start, end - 1)
                if spreads(tokens, entry) { out.dynamic = true }
                guard let type = field(tokens, entry, "NSPrivacyAccessedAPIType"), type.end - type.at == 1,
                      let category = tokens[type.at].plainString
                else {
                    out.dynamic = true
                    continue
                }
                var reasons: [String] = []
                if let list = field(tokens, entry, "NSPrivacyAccessedAPITypeReasons"), at(list.at)?.isPunctuation("[") == true,
                   CodeChecker.closing(tokens, list.at) == list.end - 1 {
                    for (a, b) in items(tokens, list.at, list.end - 1) {
                        if b - a == 1, let reason = tokens[a].plainString { reasons.append(reason) } else { out.dynamic = true }
                    }
                } else {
                    out.dynamic = true
                }
                out.entries.append(Entry(category: category, reasons: reasons, path: path, line: tokens[type.at].line))
            }
            return out
        }
        return nil
    }

    /// `ios.privacyManifests` from app.json, else app.config.*; nil when no config declares one.
    static func declared(_ inventory: CodeInventory) -> Declared? {
        for path in configs {
            guard let text = inventory.read(path) else { continue }
            if let found = path == "app.json" ? fromJSON(text) : fromScript(text, path: path) { return found }
        }
        return nil
    }

    // MARK: - Does pod install aggregate?

    enum Aggregation: Equatable {
        case on(why: String)
        case off(known: Bool, why: String, at: CodeEvidence?)

        var isOn: Bool { if case .on = self { return true } else { return false } }
        var isKnown: Bool {
            switch self {
            case .on: true
            case .off(let known, _, _): known
            }
        }
        var why: String {
            switch self {
            case .on(let why), .off(_, let why, _): why
            }
        }
        var evidence: CodeEvidence? {
            if case .off(_, _, let at) = self { return at }
            return nil
        }
    }

    static let versionPattern = SourceText.regex(#"(\d+)\.(\d+)(?:\.(\d+))?"#)

    static func parse(_ text: String) -> Version? {
        let ns = text as NSString
        guard let match = versionPattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func part(_ index: Int) -> Int { match.range(at: index).location == NSNotFound ? 0 : Int(ns.substring(with: match.range(at: index))) ?? 0 }
        return Version(major: part(1), minor: part(2), patch: part(3))
    }

    /// React Native's pod install aggregates from 0.73.9 and 0.74.1 on (and in every later minor).
    static func aggregates(_ v: Version) -> Bool {
        v.major > 0 || v.minor >= 75 || (v.minor == 74 && v.patch >= 1) || (v.minor == 73 && v.patch >= 9)
    }

    /// The installed version of a package from package-lock.json, yarn.lock, pnpm-lock.yaml or bun.lock.
    static func lockedVersion(_ inventory: CodeInventory, _ name: String) -> (version: String, path: String)? {
        if let text = inventory.read("package-lock.json"), let parsed = CodeChecker.json(text) {
            let value = parsed["packages"]?["node_modules/\(name)"]?["version"]?.stringValue ?? parsed["dependencies"]?[name]?["version"]?.stringValue
            if let value, parse(value) != nil { return (value, "package-lock.json") }
        }
        if let text = inventory.read("yarn.lock") {
            let lines = text.components(separatedBy: "\n")
            let head = SourceText.regex(#"(?:^|,\s*)"?"# + NSRegularExpression.escapedPattern(for: name) + "@")
            let version = SourceText.regex(#"^\s+version:?\s+"?([^"\s]+)"?"#)
            for (index, line) in lines.enumerated() where !(line.first?.isWhitespace ?? true) && SourceText.matches(head, line) {
                var cursor = index + 1
                while cursor < lines.count, lines[cursor].first?.isWhitespace == true {
                    let ns = lines[cursor] as NSString
                    if let match = version.firstMatch(in: lines[cursor], range: NSRange(location: 0, length: ns.length)) {
                        let value = ns.substring(with: match.range(at: 1))
                        if parse(value) != nil { return (value, "yarn.lock") }
                    }
                    cursor += 1
                }
            }
        }
        if let text = inventory.read("pnpm-lock.yaml"), let parsed = (try? Yams.load(yaml: text)) as? [String: Any] {
            let importers = (parsed["importers"] as? [String: Any])?["."] as? [String: Any]
            let entry = (importers?["dependencies"] as? [String: Any])?[name] ?? (parsed["dependencies"] as? [String: Any])?[name]
            let value = (entry as? String) ?? ((entry as? [String: Any])?["version"] as? String)
            if let value, value.first?.isNumber == true, parse(value) != nil {
                return (value.split(separator: "(").first.map(String.init) ?? value, "pnpm-lock.yaml")
            }
        }
        if let text = inventory.read("bun.lock") {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            let regex = SourceText.regex(#"""# + escaped + #""\s*:\s*\[\s*""# + escaped + #"@(\d+\.\d+\.\d+[^"]*)""#)
            let ns = text as NSString
            if let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                return (ns.substring(with: match.range(at: 1)), "bun.lock")
            }
        }
        return nil
    }

    enum PackageVersion {
        case exact(Version, source: String)
        case spec(String, line: Int)
    }

    static let exactSpec = SourceText.regex(#"^=?v?\d+\.\d+\.\d+$"#)
    static let npmAlias = SourceText.regex(#"^npm:[^@]+@"#)

    /// A package's version for the build: the lockfile's when there is one, else package.json's spec.
    static func version(_ inventory: CodeInventory, _ name: String) -> PackageVersion? {
        if let locked = lockedVersion(inventory, name), let parsed = parse(locked.version) {
            return .exact(parsed, source: "\(locked.version), \(locked.path)")
        }
        guard let text = inventory.read("package.json"), let parsed = CodeChecker.json(text),
              let raw = (parsed["dependencies"]?[name] ?? parsed["devDependencies"]?[name])?.stringValue
        else { return nil }
        let spec = SourceText.replace(npmAlias, in: raw.trimmingCharacters(in: .whitespaces)) { _ in "" }
        if SourceText.matches(exactSpec, spec), let exact = parse(spec) { return .exact(exact, source: "\(raw), package.json") }
        let found = (text as NSString).range(of: "\"\(name)\"")
        return .spec(raw, line: lineAt(text, found.location == NSNotFound ? 0 : found.location))
    }

    static let complexRange = SourceText.regex(#"\|\||\s-\s|[<]"#)
    static let bounded = [
        SourceText.regex(#"^[~^]\s*0\.\d+(?:\.\d+)?$"#), SourceText.regex(#"^0\.\d+(?:\.(?:x|\*))?$"#, .caseInsensitive),
        SourceText.regex(#"^~\s*\d+\.\d+(?:\.\d+)?$"#),
    ]

    enum RangeAnswer { case on, off, unknown }

    /// On when the range's lowest version aggregates, off when no version it allows can.
    static func rangeAggregates(_ spec: String) -> RangeAnswer {
        let trimmed = spec.trimmingCharacters(in: .whitespaces)
        if SourceText.matches(complexRange, trimmed) { return .unknown }
        guard let low = parse(trimmed) else { return .unknown }
        if aggregates(low) { return .on }
        guard bounded.contains(where: { SourceText.matches($0, trimmed) }), low.major == 0 else { return .unknown }
        // Bounded to 0.<minor>.x: 0.73 and 0.74 reach an aggregating patch, older minors never do.
        return low.minor == 73 || low.minor == 74 ? .unknown : .off
    }

    static let merges = "merges React Native's own entries and every pod's bundled manifest into the app's PrivacyInfo.xcprivacy at pod install (aggregation, on by default since 0.73.9 / 0.74.1)"
    static let unknown = "so whether pod install merges React Native's and the pods' entries is unknown"

    /// expo-build-properties' `privacyManifestAggregationEnabled`.
    static func aggregationFlag(_ inventory: CodeInventory) -> Aggregation?? {
        for path in configs {
            guard let text = inventory.read(path) else { continue }
            let tokens = CodeDeps.tokenize(text)
            var index = 0
            while index + 2 < tokens.count {
                defer { index += 1 }
                guard tokens[index].word == "privacyManifestAggregationEnabled", tokens[index + 1].isPunctuation(":") else { continue }
                let value = tokens[index + 2]
                let alone = index + 3 >= tokens.count || tokens[index + 3].isPunctuation(",}")
                let at = CodeEvidence(path: path, line: value.line, quote: Redact.clip("privacyManifestAggregationEnabled: \(value.text)"))
                if case .identifier("true", _) = value, alone { return .some(nil) }
                if case .identifier("false", _) = value, alone {
                    return .off(known: true, why: "expo-build-properties sets ios.privacyManifestAggregationEnabled: false (\(path)), so pod install does not merge React Native's or the pods' entries", at: at)
                }
                return .off(known: false, why: "expo-build-properties sets ios.privacyManifestAggregationEnabled by an expression (\(path)), \(unknown)", at: at)
            }
        }
        return nil
    }

    static func aggregation(_ inventory: CodeInventory) -> Aggregation {
        // The flag set to true leaves the decision to the version, as when it is absent.
        if case .some(.some(let flag)) = aggregationFlag(inventory) { return flag }
        switch version(inventory, "react-native") {
        case .exact(let exact, let source)?:
            if aggregates(exact) { return .on(why: "React Native \(exact.text) (\(source)) \(merges)") }
            return .off(known: true, why: "React Native \(exact.text) (\(source)) predates pod-install aggregation (0.73.9 / 0.74.1), so the build adds no React Native entries of its own", at: nil)
        case .spec(let spec, let line)?:
            let at = CodeEvidence(path: "package.json", line: line, quote: Redact.clip("\"react-native\": \"\(spec)\""))
            switch rangeAggregates(spec) {
            case .on: return .on(why: "React Native \(spec) (package.json, every version it allows) \(merges)")
            case .off: return .off(known: true, why: "React Native \(spec) (package.json) predates pod-install aggregation (0.73.9 / 0.74.1), so the build adds no React Native entries of its own", at: at)
            case .unknown:
                if parse(spec) != nil {
                    return .off(known: false, why: "React Native \(spec) (package.json) is a range and no lockfile pins it, \(unknown)", at: at)
                }
            }
        case nil:
            break
        }
        // react-native unreadable: Expo SDK 51 and later turn aggregation on by default.
        let sdk: Version? = switch version(inventory, "expo") {
        case .exact(let exact, _)?: exact
        case .spec(let spec, _)?: parse(spec)
        case nil: nil
        }
        if let sdk, sdk.major >= 51 {
            return .on(why: "Expo SDK \(sdk.major) (React Native's version not readable in package.json) \(merges)")
        }
        return .off(known: false, why: "the React Native version in package.json could not be read, \(unknown)", at: nil)
    }

    // MARK: - The check

    /// Whether the iOS app folder holds its own PrivacyInfo.xcprivacy.
    static func hasOwnManifest(_ inventory: CodeInventory) -> Bool {
        guard let app = inventory.iosAppDir else { return false }
        return FileManager.default.fileExists(atPath: inventory.root.appendingPathComponent(app).appendingPathComponent("PrivacyInfo.xcprivacy").path)
    }

    static func short(_ category: String) -> String {
        category.hasPrefix("NSPrivacyAccessedAPICategory") ? String(category.dropFirst("NSPrivacyAccessedAPICategory".count)) : category
    }

    static func packageEvidence(_ inventory: CodeInventory, _ name: String, _ what: String) -> CodeEvidence {
        let text = inventory.read("package.json") ?? ""
        let found = (text as NSString).range(of: "\"\(name)\"")
        return CodeEvidence(path: "package.json", line: found.location == NSNotFound ? 1 : lineAt(text, found.location),
                            quote: Redact.clip("\(name) in package.json needs \(what)"))
    }

    /// The verdict for a React Native or Expo app whose iOS app folder has no PrivacyInfo.xcprivacy: no
    /// iOS folder at all, or one prebuilt before `pod install` writes the manifest. Nil when the app
    /// folder has its own manifest, which the source check reads.
    static func verdict(_ facts: CodeFacts) -> CodeVerdict? {
        let inventory = facts.inventory, deps = facts.deps
        guard inventory.stack == .expo || inventory.stack == .reactNative, !hasOwnManifest(inventory),
              deps.npm.contains("react-native") || deps.npm.contains("expo")
        else { return nil }
        guard let catalog = facts.rules.privacy else {
            return CodeVerdict(rule: .privacyManifestParity, status: .notChecked,
                               message: "the code rules folder has no \(CodeRules.privacyFile), so the privacy manifest the build ships was not worked out")
        }
        let declared = declared(inventory)
        let aggregation = aggregation(inventory)

        // The manifest the build ships: what the config declares, plus what aggregation adds.
        var shipped: [String: (reasons: Set<String>, byBuild: Bool)] = [:]
        func add(_ category: String, _ reasons: [String], byBuild: Bool) {
            var entry = shipped[category] ?? ([], false)
            entry.reasons.formUnion(reasons)
            entry.byBuild = entry.byBuild || byBuild
            shipped[category] = entry
        }
        for entry in declared?.entries ?? [] { add(entry.category, entry.reasons, byBuild: false) }
        let present = catalog.packages.sorted { $0.key < $1.key }
            .filter { name, _ in deps.npm.contains(name) || (name == "react-native" && deps.npm.contains("expo")) }
        if aggregation.isOn {
            for (_, package) in present where package.bundled {
                for (category, reasons) in package.apis { add(category, reasons, byBuild: true) }
            }
        }

        var problems: [String] = []
        var evidence: [CodeEvidence] = []
        var high = false
        let firstConfig = configs.first { inventory.read($0) != nil }
        let place: CodeEvidence = declared.map { declared in
            let listed = declared.entries.map { "\(short($0.category)) [\($0.reasons.joined(separator: ", "))]" }.joined(separator: "; ")
            return CodeEvidence(path: declared.path, line: declared.line,
                                quote: Redact.clip("ios.privacyManifests in \(declared.path): \(listed.isEmpty ? "no NSPrivacyAccessedAPITypes entries" : listed)"))
        } ?? CodeEvidence(path: firstConfig ?? "package.json", line: 1,
                          quote: "no ios.privacyManifests in \(firstConfig ?? "the repository (no app.json or app.config.*)")")

        // Every category a dependency needs must ship; a core entry with one of the reasons it names.
        var needs: [(category: String, packages: [String], core: Bool, reasons: [String])] = []
        for (name, package) in present {
            for (category, reasons) in package.apis.sorted(by: { $0.key < $1.key }) {
                if let index = needs.firstIndex(where: { $0.category == category }) {
                    needs[index].packages.append(name)
                    if package.core {
                        needs[index].core = true
                        needs[index].reasons += reasons
                    }
                } else {
                    needs.append((category, [name], package.core, package.core ? reasons : []))
                }
            }
        }
        var missing: [String] = []
        for need in needs {
            guard let ships = shipped[need.category] else {
                missing.append("\(need.category) (needed by \(need.packages.joined(separator: ", ")))")
                high = high || need.core
                evidence.append(packageEvidence(inventory, need.packages[0], short(need.category)))
                continue
            }
            let appReasons = catalog.categories[need.category]?.app ?? []
            var seen: Set<String> = []
            let own = need.reasons.filter { appReasons.contains($0) && seen.insert($0).inserted }
            let accepted = own.isEmpty ? appReasons : own
            if need.core, !ships.byBuild, !ships.reasons.contains(where: accepted.contains) {
                let corePackages = need.packages.filter { catalog.packages[$0]?.core == true }.joined(separator: ", ")
                let reasons = ships.reasons.sorted().joined(separator: ", ")
                problems.append("\(need.category) is declared with \(reasons.isEmpty ? "no reason" : reasons), but \(corePackages) uses it for \(accepted.joined(separator: " / ")): add \(accepted.count == 1 ? "that reason" : "the one that fits")")
                if let entry = declared?.entries.first(where: { $0.category == need.category }) {
                    evidence.append(CodeEvidence(path: entry.path, line: entry.line, quote: Redact.clip("\(need.category): [\(entry.reasons.joined(separator: ", "))]")))
                }
            }
        }
        // What the config declares must be a category and reasons Apple lists for an app's own manifest.
        for entry in declared?.entries ?? [] {
            let at = CodeEvidence(path: entry.path, line: entry.line, quote: Redact.clip("\(entry.category): [\(entry.reasons.joined(separator: ", "))]"))
            guard let definition = catalog.categories[entry.category] else {
                problems.append("\(entry.category) is not a Required Reason API category Apple lists")
                evidence.append(at)
                continue
            }
            if entry.reasons.isEmpty {
                problems.append("\(entry.category) has no reason")
                evidence.append(at)
                continue
            }
            let sdk = entry.reasons.filter(definition.sdkOnly.contains)
            let bad = entry.reasons.filter { !definition.app.contains($0) && !definition.sdkOnly.contains($0) }
            if !bad.isEmpty {
                problems.append("\(entry.category) declares \(bad.joined(separator: ", ")), which Apple does not list for this category (\(definition.app.joined(separator: ", ")))")
                evidence.append(at)
            }
            if !sdk.isEmpty {
                problems.append("\(entry.category) declares \(sdk.joined(separator: ", ")), which only a third-party SDK may declare in its own manifest")
                evidence.append(at)
            }
        }

        let dynamic = declared?.dynamic == true
            ? " Part of ios.privacyManifests in \(declared!.path) is set by an expression the check cannot read: check by hand." : ""
        func verdict(_ status: CodeVerdict.Status, medium: Bool, _ message: String, _ proof: [CodeEvidence]) -> CodeVerdict {
            CodeVerdict(rule: .privacyManifestParity, status: status, message: message, evidence: CodeChecker.cap(proof), medium: medium, fix: status == .fail ? fix : nil)
        }
        if !missing.isEmpty {
            let plural = missing.count == 1 ? "category" : "categories"
            let head = declared != nil
                ? "The app's privacy manifest misses Required Reason API \(plural) its dependencies use: \(missing.joined(separator: "; "))"
                : "No privacy manifest is declared in the app config (no ios.privacyManifests), and the build \(aggregation.isOn || aggregation.isKnown ? "adds none" : "may add none"): missing \(missing.joined(separator: "; "))"
            let why = aggregation.isOn ? "" : " (\(aggregation.why))"
            let rest = problems.isEmpty ? "" : " Also: \(problems.joined(separator: "; "))."
            let sure = high && declared?.dynamic != true && aggregation.isKnown
            let extra = !aggregation.isOn ? aggregation.evidence.map { [$0] } ?? [] : []
            return verdict(.fail, medium: !sure, "\(head)\(why).\(rest)\(dynamic)", evidence + [place] + extra)
        }
        if !problems.isEmpty {
            return verdict(.fail, medium: true, "Privacy manifest problem: \(problems.joined(separator: "; ")).\(dynamic)", evidence + [place])
        }
        let count = needs.count
        if aggregation.isOn {
            var valid = ""
            if let declared, !declared.entries.isEmpty {
                let one = declared.entries.count == 1
                valid = ", and the \(declared.entries.count) \(one ? "entry" : "entries") in \(declared.path) \(one ? "is" : "are") valid"
            }
            return verdict(.pass, medium: true, "Every Required Reason API category the known dependencies use (\(count)) ships: \(aggregation.why)\(valid).\(dynamic)", declared == nil ? [] : [place])
        }
        return verdict(.pass, medium: declared?.dynamic == true,
                       "ios.privacyManifests in \(declared?.path ?? "the app config") declares every Required Reason API category the known dependencies use (\(count)).\(dynamic)",
                       declared == nil ? [] : [place])
    }
}
