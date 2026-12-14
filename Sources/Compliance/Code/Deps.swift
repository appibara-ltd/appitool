import Foundation
import Yams

/// What the app depends on and what its Info.plist says: package names (no versions) from
/// package.json, pubspec.yaml, Podfile.lock and SwiftPM pins, plus permission texts and background
/// modes from Info.plist, app.json and app.config.*. Reading is textual: no JavaScript is evaluated,
/// no process is started, a binary plist is skipped.
struct CodeDeps: Sendable {
    struct PlistEntry: Sendable, Equatable {
        var value: String
        var path: String
        var line: Int
        /// Set by an expression (an identifier, a call, a template): check by hand.
        var dynamic = false
    }

    var npm: Set<String> = []
    var pub: Set<String> = []
    var pods: Set<String> = []
    var spm: Set<String> = []
    var expoPlugins: Set<String> = []
    var plist: [String: PlistEntry] = [:]
    /// Keys an Expo config switches off (`microphonePermission: false`), as `plugin|key`.
    var plistOff: Set<String> = []
    var backgroundModes: Set<String> = []
    var podLockPaths: [String] = []
    /// The app's own version and where it is written.
    var appVersion: Located?
    /// The app's own build number and where it is written.
    var appBuild: Located?

    static func read(_ inventory: CodeInventory, rules: CodeRules) -> CodeDeps {
        var deps = CodeDeps()
        let root = inventory.root
        readNPM(root, into: &deps.npm)
        readPub(root, into: &deps.pub)
        readPods(inventory, into: &deps)
        readSPM(inventory, into: &deps.spm)
        readInfoPlist(inventory, into: &deps) // the real plist wins over the Expo config
        for file in ["app.json", "app.config.ts", "app.config.js", "app.config.mjs", "app.config.cjs"] {
            readExpo(root, path: file, into: &deps, options: rules.expoPluginOptions)
        }
        deps.appVersion = appVersion(inventory, deps)
        deps.appBuild = appBuild(inventory, deps)
        return deps
    }

    /// Capability → the packages and pods behind it, sorted; a capability with none has no entry.
    func capabilities(_ rules: CodeRules) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for (name, def) in rules.capabilities {
            var hits: Set<String> = []
            hits.formUnion(def.npm.filter(npm.contains))
            hits.formUnion(def.pub.filter(pub.contains))
            hits.formUnion(def.pods.filter(pods.contains))
            if !hits.isEmpty { out[name] = hits.sorted() }
        }
        return out
    }

    // MARK: - Helpers

    static func join(_ parts: String...) -> String {
        let kept = parts.filter { !$0.isEmpty && $0 != "." }
        return kept.joined(separator: "/")
    }

    static func subdirectories(_ root: URL, _ path: String) -> [String] {
        let url = path.isEmpty ? root : root.appendingPathComponent(path)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return [] }
        return names.filter { name in
            var directory: ObjCBool = false
            return !name.hasPrefix(".") && FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path, isDirectory: &directory) && directory.boolValue
        }.sorted()
    }

    static func lineAt(_ text: String, _ offset: Int) -> Int {
        CodeInventory.lineCount(text, upTo: offset) + 1
    }

    // MARK: - package.json and npm workspaces

    static func readPackage(_ root: URL, _ dir: String) -> (name: String?, deps: [String], workspaces: [String])? {
        guard let text = CodeInventory.read(root, join(dir, "package.json")),
              let json = try? JSONValue.parse(Data(text.utf8))
        else { return nil }
        var deps: [String] = []
        for section in ["dependencies", "devDependencies", "peerDependencies", "optionalDependencies"] {
            if case .object(let members)? = json[section] { deps += members.map(\.key) }
        }
        var workspaces: [String] = []
        if case .array(let list)? = json["workspaces"] {
            workspaces = list.compactMap { if case .string(let value) = $0 { value } else { nil } }
        } else if case .array(let list)? = json["workspaces"]?["packages"] {
            workspaces = list.compactMap { if case .string(let value) = $0 { value } else { nil } }
        }
        var name: String?
        if case .string(let value)? = json["name"] { name = value }
        return (name, deps, workspaces)
    }

    static func workspaceDirectories(_ root: URL, _ patterns: [String]) -> [String] {
        var out: [String] = []
        for raw in patterns {
            var pattern = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            while pattern.hasSuffix("/") { pattern.removeLast() }
            if pattern.isEmpty || pattern.hasPrefix("!") || pattern.contains("..") { continue }
            if pattern.hasSuffix("/*") {
                let base = String(pattern.dropLast(2))
                out += subdirectories(root, base).map { base + "/" + $0 }
            } else if !pattern.contains("*") {
                out.append(pattern)
            }
        }
        return out
    }

    static func readNPM(_ root: URL, into out: inout Set<String>) {
        guard let top = readPackage(root, "") else { return }
        var own: Set<String> = []
        var names = Set(top.deps)
        for dir in workspaceDirectories(root, top.workspaces) {
            guard let workspace = readPackage(root, dir) else { continue }
            if let name = workspace.name { own.insert(name) }
            names.formUnion(workspace.deps)
        }
        out.formUnion(names.subtracting(own))
    }

    // MARK: - pubspec.yaml: root, app/, modules/*, packages/*

    static func readPub(_ root: URL, into out: inout Set<String>) {
        let dirs = ["", "app"] + subdirectories(root, "modules").map { "modules/" + $0 } + subdirectories(root, "packages").map { "packages/" + $0 }
        var own: Set<String> = []
        var local: Set<String> = []
        var names: Set<String> = []
        for dir in dirs {
            guard let text = CodeInventory.read(root, join(dir, "pubspec.yaml")),
                  let doc = (try? Yams.load(yaml: text)) as? [String: Any]
            else { continue }
            if let name = doc["name"] as? String { own.insert(name) }
            for section in ["dependencies", "dev_dependencies"] {
                guard let map = doc[section] as? [String: Any] else { continue }
                for (name, spec) in map {
                    if let spec = spec as? [String: Any], spec["path"] != nil || spec["sdk"] != nil {
                        if spec["path"] != nil { local.insert(name) }
                        continue
                    }
                    names.insert(name)
                }
            }
        }
        out.formUnion(names.subtracting(local).subtracting(own))
    }

    // MARK: - Podfile.lock and SwiftPM

    static func lockDirectories(_ inventory: CodeInventory) -> [String] {
        var out = [""]
        func add(_ dir: String) { if !out.contains(dir) { out.append(dir) } }
        if let app = inventory.iosAppDir {
            add(app == "." ? "" : app)
            let parent = CodeInventory.directory(of: app)
            add(parent == "." ? "" : parent)
        }
        add("ios")
        add("app/ios")
        return out
    }

    static let podEntry = SourceText.regex(#"^ {2}- ["']?([^\s"'(]+)"#)

    static func readPods(_ inventory: CodeInventory, into deps: inout CodeDeps) {
        for dir in lockDirectories(inventory) {
            let path = join(dir, "Podfile.lock")
            guard let text = inventory.read(path) else { continue }
            deps.podLockPaths.append(path)
            var inPods = false
            for line in normalize(text).components(separatedBy: "\n") {
                if line.trimmingCharacters(in: .whitespaces) == "PODS:", line.hasPrefix("PODS") {
                    inPods = true
                    continue
                }
                guard inPods else { continue }
                if let first = line.first, !first.isWhitespace { break }
                let ns = line as NSString
                if let match = podEntry.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                    let name = ns.substring(with: match.range(at: 1))
                    deps.pods.insert(String(name.split(separator: "/").first ?? Substring(name)))
                }
            }
        }
    }

    static func normalize(_ text: String) -> String { Signals.normalizeNewlines(text) }

    static let packageURL = SourceText.regex(#"\.package\(\s*url:\s*"[^"]*?/([^/"]+?)(?:\.git)?""#)

    static func readSPM(_ inventory: CodeInventory, into out: inout Set<String>) {
        var paths: [String] = []
        for dir in lockDirectories(inventory) {
            paths.append(join(dir, "Package.resolved"))
            for name in subdirectories(inventory.root, dir) where name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace") {
                paths.append(join(dir, name, "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"))
                paths.append(join(dir, name, "xcshareddata/swiftpm/Package.resolved"))
            }
        }
        for path in paths {
            guard let text = inventory.read(path), let json = try? JSONValue.parse(Data(text.utf8)) else { continue }
            if case .array(let pins)? = json["pins"] {
                for pin in pins { if case .string(let identity)? = pin["identity"] { out.insert(identity.lowercased()) } }
            }
            if case .array(let pins)? = json["object"]?["pins"] {
                for pin in pins {
                    if case .string(let name)? = pin["package"] {
                        out.insert(name.lowercased())
                    } else if case .string(let url)? = pin["repositoryURL"], let last = url.split(separator: "/").last {
                        let name = last.hasSuffix(".git") ? String(last.dropLast(4)) : String(last)
                        out.insert(name.lowercased())
                    }
                }
            }
        }
        if let manifest = inventory.read("Package.swift") {
            let ns = manifest as NSString
            for match in packageURL.matches(in: manifest, range: NSRange(location: 0, length: ns.length)) {
                out.insert(ns.substring(with: match.range(at: 1)).lowercased())
            }
        }
    }

    // MARK: - Info.plist (XML only)

    static func readInfoPlist(_ inventory: CodeInventory, into deps: inout CodeDeps) {
        guard let app = inventory.iosAppDir else { return }
        let path = inventory.infoPlist ?? join(app, "Info.plist")
        guard let text = inventory.read(path), text.drop(while: \.isWhitespace).hasPrefix("<"),
              let parsed = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [String: Any]
        else { return }
        for (key, value) in parsed.sorted(by: { $0.key < $1.key }) {
            if key == "UIBackgroundModes", let modes = value as? [Any] {
                for mode in modes { if let mode = mode as? String { deps.backgroundModes.insert(mode) } }
                continue
            }
            if let value = value as? String, deps.plist[key] == nil {
                deps.plist[key] = PlistEntry(value: value, path: path, line: lineOfKey(text, key))
            }
        }
    }

    static func lineOfKey(_ text: String, _ key: String) -> Int {
        let range = (text as NSString).range(of: "<key>\(key)</key>")
        return range.location == NSNotFound ? 1 : lineAt(text, range.location)
    }

    // MARK: - Expo config, read as text

    enum Token: Equatable {
        case string(String, line: Int, dynamic: Bool)
        case identifier(String, line: Int)
        case punctuation(Character, line: Int)

        var text: String {
            switch self {
            case .string(let value, _, _), .identifier(let value, _): value
            case .punctuation(let character, _): String(character)
            }
        }

        var line: Int {
            switch self {
            case .string(_, let line, _), .identifier(_, let line), .punctuation(_, let line): line
            }
        }

        func isPunctuation(_ set: String) -> Bool {
            if case .punctuation(let character, _) = self { return set.contains(character) }
            return false
        }

        /// An identifier or a plain string literal.
        var word: String? {
            switch self {
            case .identifier(let value, _): value
            case .string(let value, _, let dynamic): dynamic ? nil : value
            case .punctuation: nil
            }
        }

        var plainString: String? {
            if case .string(let value, _, false) = self { return value }
            return nil
        }
    }

    static func tokenize(_ source: String) -> [Token] {
        let characters = Array(source)
        var out: [Token] = []
        var line = 1
        var index = 0
        func isIdentifierStart(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c == "_" || c == "$") }
        func isIdentifierPart(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "$") }
        while index < characters.count {
            let c = characters[index]
            let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil
            if c == "\n" { line += 1; index += 1; continue }
            if c.isWhitespace { index += 1; continue }
            if c == "/", next == "/" {
                while index < characters.count, characters[index] != "\n" { index += 1 }
                continue
            }
            if c == "/", next == "*" {
                index += 2
                while index < characters.count, !(characters[index] == "*" && index + 1 < characters.count && characters[index + 1] == "/") {
                    if characters[index] == "\n" { line += 1 }
                    index += 1
                }
                index += 2
                continue
            }
            if c == "\"" || c == "'" || c == "`" {
                let startLine = line
                var value = ""
                var dynamic = false
                index += 1
                while index < characters.count, characters[index] != c {
                    let current = characters[index]
                    if current == "\\", index + 1 < characters.count {
                        let escaped = characters[index + 1]
                        value.append(escaped == "n" ? "\n" : escaped == "t" ? "\t" : escaped)
                        if escaped == "\n" { line += 1 }
                        index += 2
                        continue
                    }
                    if c == "`", current == "$", index + 1 < characters.count, characters[index + 1] == "{" { dynamic = true }
                    if current == "\n" {
                        line += 1
                        if c != "`" { break }
                    }
                    value.append(current)
                    index += 1
                }
                index += 1
                out.append(.string(value, line: startLine, dynamic: dynamic))
                continue
            }
            if isIdentifierStart(c) {
                var end = index + 1
                while end < characters.count, isIdentifierPart(characters[end]) { end += 1 }
                out.append(.identifier(String(characters[index..<end]), line: line))
                index = end
                continue
            }
            out.append(.punctuation(c, line: line))
            index += 1
        }
        return out
    }

    static let packageName = SourceText.regex(#"^(@[\w.-]+/)?[a-z0-9][\w.-]*$"#)

    static func readExpo(_ root: URL, path: String, into deps: inout CodeDeps, options: [String: [String: String]]) {
        guard let source = CodeInventory.read(root, path) else { return }
        let tokens = tokenize(source)
        // The value after `key:` up to the next top-level comma or closing bracket. Only string
        // literals joined by + are text; anything else is dynamic, to be checked by hand.
        func set(_ key: String, at start: Int, owner: String = "") {
            guard deps.plist[key] == nil, start < tokens.count else { return }
            var expression: [Token] = []
            var depth = 0
            for token in tokens[start...] {
                if token.isPunctuation("[({") {
                    depth += 1
                } else if token.isPunctuation("])}") {
                    if depth == 0 { break }
                    depth -= 1
                } else if token.isPunctuation(","), depth == 0 {
                    break
                }
                expression.append(token)
            }
            guard let first = expression.first else { return }
            if expression.count == 1, case .identifier(let word, _) = first, ["false", "null", "undefined"].contains(word) {
                deps.plistOff.insert("\(owner)|\(key)")
                return
            }
            let literal = expression.count % 2 == 1 && expression.enumerated().allSatisfy { offset, token in
                offset % 2 == 0 ? token.plainString != nil : token.isPunctuation("+")
            }
            if literal {
                deps.plist[key] = PlistEntry(value: expression.compactMap(\.plainString).joined(), path: path, line: first.line)
            } else {
                deps.plist[key] = PlistEntry(value: "", path: path, line: first.line, dynamic: true)
            }
        }
        // Pass 1: every `NS…UsageDescription: "text"`, wherever it sits; UIBackgroundModes.
        var index = 0
        while index + 2 < tokens.count {
            if let key = tokens[index].word, tokens[index + 1].isPunctuation(":") {
                if SourceText.matches(CodeRules.usageKey, key) { set(key, at: index + 2) }
                if key == "UIBackgroundModes", tokens[index + 2].isPunctuation("[") {
                    var cursor = index + 3
                    while cursor < tokens.count, !tokens[cursor].isPunctuation("]") {
                        if case .string(let mode, _, _) = tokens[cursor] { deps.backgroundModes.insert(mode) }
                        cursor += 1
                    }
                }
            }
            index += 1
        }
        // Pass 2: the plugins array. A string is a plugin; [name, { option: "text" }] has options.
        index = 0
        while index + 2 < tokens.count {
            defer { index += 1 }
            guard tokens[index].word == "plugins", tokens[index + 1].isPunctuation(":"), tokens[index + 2].isPunctuation("[") else { continue }
            var depth = 1
            var plugin: String?
            var tupleDepth = -1
            var first = false
            var cursor = index + 3
            while cursor < tokens.count, depth > 0 {
                let token = tokens[cursor]
                if token.isPunctuation("[({") {
                    depth += 1
                    if token.isPunctuation("["), depth == 2 {
                        tupleDepth = 2
                        plugin = nil
                        first = true
                    }
                } else if token.isPunctuation("])}") {
                    if depth == tupleDepth {
                        tupleDepth = -1
                        plugin = nil
                    }
                    depth -= 1
                } else if let value = token.plainString {
                    if depth == 1, SourceText.matches(packageName, value) {
                        deps.expoPlugins.insert(value)
                    } else if depth == 2, tupleDepth == 2, first {
                        first = false
                        if SourceText.matches(packageName, value) {
                            plugin = value
                            deps.expoPlugins.insert(value)
                        }
                    }
                }
                if let plugin, depth >= 3, cursor + 1 < tokens.count, tokens[cursor + 1].isPunctuation(":") {
                    let option: String? = switch token {
                    case .identifier(let value, _), .string(let value, _, _): value
                    case .punctuation: nil
                    }
                    if let option, let key = options[plugin]?[option] { set(key, at: cursor + 2, owner: plugin) }
                }
                cursor += 1
            }
            break
        }
    }

    // MARK: - The app's own version and build

    static let version = SourceText.regex(#"^\d+(?:\.\d+){0,3}$"#)
    static let configFiles = ["app.config.ts", "app.config.js", "app.config.mjs", "app.config.cjs"]

    static func firstMatch(_ pattern: String, _ text: String, _ options: NSRegularExpression.Options = []) -> (groups: [String?], offset: Int)? {
        let regex = SourceText.regex(pattern, options)
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let groups = (0..<match.numberOfRanges).map { index -> String? in
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : ns.substring(with: range)
        }
        return (groups, match.range.location)
    }

    static func appVersion(_ inventory: CodeInventory, _ deps: CodeDeps) -> Located? {
        if let entry = deps.plist["CFBundleShortVersionString"], entry.path.hasSuffix(".plist") {
            let value = entry.value.trimmingCharacters(in: .whitespaces)
            if SourceText.matches(version, value) { return Located(value: value, path: entry.path, line: entry.line) }
        }
        if let marketing = inventory.marketingVersion { return marketing }
        if let text = inventory.read("app.json"), let json = try? JSONValue.parse(Data(text.utf8)) {
            var value: String?
            if case .string(let expo)? = json["expo"]?["version"] { value = expo } else if case .string(let top)? = json["version"] { value = top }
            if let value, SourceText.matches(version, value) {
                let offset = firstMatch(#""version"\s*:"#, text)?.offset ?? 0
                return Located(value: value, path: "app.json", line: lineAt(text, offset))
            }
        }
        for file in configFiles {
            guard let text = inventory.read(file),
                  let match = firstMatch(#"^[ \t]*version\s*:\s*['"`](\d+(?:\.\d+){0,3})['"`]"#, text, .anchorsMatchLines),
                  let value = match.groups[1]
            else { continue }
            let offset = match.offset + ((match.groups[0] ?? "") as NSString).range(of: "version").location
            return Located(value: value, path: file, line: lineAt(text, offset))
        }
        for dir in ["", "app"] {
            let path = join(dir, "pubspec.yaml")
            guard let text = inventory.read(path),
                  let match = firstMatch(#"^version:\s*['"]?(\d+(?:\.\d+){0,3})(?:[+-][^\s'"]*)?['"]?\s*$"#, text, .anchorsMatchLines),
                  let value = match.groups[1]
            else { continue }
            return Located(value: value, path: path, line: lineAt(text, match.offset))
        }
        return nil
    }

    static func appBuild(_ inventory: CodeInventory, _ deps: CodeDeps) -> Located? {
        if let entry = deps.plist["CFBundleVersion"], entry.path.hasSuffix(".plist") {
            let value = entry.value.trimmingCharacters(in: .whitespaces)
            if !value.isEmpty, value.allSatisfy(\.isASCII), value.allSatisfy(\.isNumber) {
                return Located(value: value, path: entry.path, line: entry.line)
            }
        }
        if let build = inventory.buildNumber { return build }
        if let text = inventory.read("app.json"), let json = try? JSONValue.parse(Data(text.utf8)) {
            let raw = json["expo"]?["ios"]?["buildNumber"] ?? json["ios"]?["buildNumber"]
            var value: String?
            switch raw {
            case .string(let string)?: value = string
            case .int(let number)?: value = String(number)
            default: value = nil
            }
            if let value, !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }) {
                let offset = firstMatch(#""buildNumber"\s*:"#, text)?.offset ?? 0
                return Located(value: value, path: "app.json", line: lineAt(text, offset))
            }
        }
        for file in configFiles {
            guard let text = inventory.read(file),
                  let match = firstMatch(#"\bbuildNumber\s*:\s*['"`]?(\d+)['"`]?"#, text),
                  let value = match.groups[1]
            else { continue }
            return Located(value: value, path: file, line: lineAt(text, match.offset))
        }
        for dir in ["", "app"] {
            let path = join(dir, "pubspec.yaml")
            guard let text = inventory.read(path),
                  let match = firstMatch(#"^version:\s*['"]?\d+(?:\.\d+){0,3}\+(\d+)['"]?\s*$"#, text, .anchorsMatchLines),
                  let value = match.groups[1]
            else { continue }
            return Located(value: value, path: path, line: lineAt(text, match.offset))
        }
        return nil
    }
}
