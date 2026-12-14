import Foundation

/// The language of a source file the code checker reads (`ts` covers .ts/.tsx, `js` .js/.jsx/.mjs/.cjs,
/// `objc` .m/.mm/.h).
public enum CodeLanguage: String, Sendable, CaseIterable, Codable {
    case ts, js, dart, swift, objc, json, plist, yaml

    static let byExtension: [String: CodeLanguage] = [
        "ts": .ts, "tsx": .ts, "js": .js, "jsx": .js, "mjs": .js, "cjs": .js, "dart": .dart, "swift": .swift,
        "m": .objc, "mm": .objc, "h": .objc, "json": .json, "plist": .plist, "yaml": .yaml, "yml": .yaml,
    ]

    /// The language of a file name, by its extension.
    static func of(_ name: String) -> CodeLanguage? {
        guard let dot = name.lastIndex(of: ".") else { return nil }
        return byExtension[name[name.index(after: dot)...].lowercased()]
    }

    /// Program source, as opposed to data and configuration.
    var isSource: Bool { [.ts, .js, .dart, .swift, .objc].contains(self) }
}

/// What kind of project the code checker found.
public enum CodeStack: String, Sendable {
    case native
    case reactNative = "react-native"
    case expo
    case flutter
    case unknown

    /// The stacks the parity checks cover.
    var isCrossPlatform: Bool { self == .reactNative || self == .expo || self == .flutter }

    var displayName: String {
        switch self {
        case .native: "native"
        case .reactNative: "React Native"
        case .expo: "Expo"
        case .flutter: "Flutter"
        case .unknown: "unknown"
        }
    }
}

/// A setting read from a file, with where it is.
struct Located: Sendable, Equatable {
    var value: String
    var path: String
    var line: Int
}

/// The code checker's first step: what kind of project this is, where the iOS app is, and which source
/// files are worth reading. A bounded walk: no network, no child processes, symbolic links never followed.
struct CodeInventory: Sendable {
    struct SourceFile: Sendable, Equatable {
        var path: String
        var language: CodeLanguage
        var size: Int
    }

    struct DeviceFamily: Sendable, Equatable {
        var value: String
        var path: String
        var line: Int
        var unresolved = false
    }

    struct Entitlements: Sendable, Equatable {
        var path: String?
    }

    static let brandAsset = SourceText.regex(#"(?:^|[^A-Za-z])[Aa]pple(?:[-_ ]|(?=[A-Z]))"#)
    static let brandSecurity = SourceText.regex(#"secur|privacy|lock"#, .caseInsensitive)
    static let brandExtension = SourceText.regex(#"\.(?:png|jpe?g|webp|svg|gif|json|lottie|riv|mp4|pdf)$"#, .caseInsensitive)

    struct Skipped: Sendable, Equatable {
        var tooLarge = 0
        var overBudget = 0
        var timedOut = false
        /// JSON files over the size limit, left out as data (animations, datasets): not a gap.
        var dataJSON = 0

        var isGap: Bool { tooLarge > 0 || overBudget > 0 || timedOut }
    }

    struct Limits: Sendable {
        var maxFiles = 20_000
        var maxBytes = 1024 * 1024
        /// Seconds for the walk and the reading of files together.
        var seconds: TimeInterval = 90
    }

    var root: URL
    var stack: CodeStack
    /// The iOS app's folder, repo-relative; nil when there is none.
    var iosAppDir: String?
    /// The Info.plist the release build ships, repo-relative (it may sit below the app folder).
    var infoPlist: String?
    /// MARKETING_VERSION of the app target's release configuration, where written as a value.
    var marketingVersion: Located?
    /// CURRENT_PROJECT_VERSION of the same configuration, where written as a number.
    var buildNumber: Located?
    /// TARGETED_DEVICE_FAMILY of the same configuration (`unresolved` when it is a build variable).
    var deviceFamily: DeviceFamily?
    /// CODE_SIGN_ENTITLEMENTS of the same configuration: the file it names (nil when that file is not
    /// in the repository); nil when the configuration names none.
    var appEntitlements: Entitlements?
    /// Every `*.entitlements` file and every `Podfile` of the walk (not source files the checks read).
    var entitlements: [String] = []
    var podfiles: [String] = []
    /// Image and animation files named like Apple branding with a security word (`apple-secure-badge.png`).
    var brandAssets: [String] = []
    var files: [SourceFile]
    var skipped: Skipped

    static let excludedDirectories: Set<String> = [
        "node_modules", "Pods", "build", ".build", "DerivedData", ".dart_tool", ".expo", ".git", "android",
        "__tests__", "test", "tests", "__mocks__",
    ]
    /// Lockfiles, declaration files, generated Dart, minified and bundled JavaScript, source maps and tests.
    static let excludedFile = SourceText.regex(
        #"(^package-lock\.json|\.d\.ts|\.abi\.json|\.g\.dart|\.freezed\.dart|\.min\.js|\.bundle|\.map|_test\.dart|\.test\.(ts|tsx|js)|\.spec\.[^/]+)$"#
    )

    /// Walks `root` in name order, depth first.
    static func take(root: URL, limits: Limits = Limits(), deadline: Date, now: () -> Date = Date.init) -> CodeInventory {
        let fm = FileManager.default
        var files: [SourceFile] = []
        var skipped = Skipped()
        var plists: [String] = []
        var xcodeprojs: [String] = []
        var entitlements: [String] = []
        var podfiles: [String] = []
        var brandAssets: [String] = []
        var stack: [String] = [""]
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        walk: while let relative = stack.popLast() {
            let directory = relative.isEmpty ? root : root.appendingPathComponent(relative)
            guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: []) else { continue }
            var subdirectories: [String] = []
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if now() > deadline {
                    skipped.timedOut = true
                    break walk
                }
                let name = entry.lastPathComponent
                let path = relative.isEmpty ? name : relative + "/" + name
                guard let values = try? entry.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    if name.hasSuffix(".xcodeproj") { xcodeprojs.append(path) }
                    // Tests, prebuilt frameworks and dot-folders (tooling and notes) are not the app's code.
                    if !excludedDirectories.contains(name), !name.hasPrefix("."), !name.hasSuffix("Tests"),
                       !name.hasSuffix(".framework"), !name.hasSuffix(".xcframework") {
                        subdirectories.append(path)
                    }
                    continue
                }
                guard values.isRegularFile == true else { continue }
                if name.hasSuffix(".entitlements") {
                    entitlements.append(path)
                } else if name == "Podfile" {
                    podfiles.append(path)
                }
                if SourceText.matches(brandAsset, name), SourceText.matches(brandSecurity, name), SourceText.matches(brandExtension, name) {
                    brandAssets.append(path)
                }
                guard !SourceText.matches(excludedFile, name), let language = CodeLanguage.of(name) else { continue }
                if name == "Info.plist" { plists.append(path) }
                if files.count >= limits.maxFiles {
                    skipped.overBudget += 1
                    continue
                }
                let size = values.fileSize ?? 0
                if size > limits.maxBytes {
                    if language == .json { skipped.dataJSON += 1 } else { skipped.tooLarge += 1 }
                    continue
                }
                files.append(SourceFile(path: path, language: language, size: size))
            }
            stack += subdirectories.reversed()
        }
        let kind = detectStack(root: root, hasXcodeproj: !xcodeprojs.isEmpty)
        let app = pickApp(stack: kind, plists: plists, xcodeprojs: xcodeprojs, files: files, root: root)
        return CodeInventory(
            root: root, stack: kind, iosAppDir: app.appDir, infoPlist: app.infoPlist,
            marketingVersion: app.marketingVersion, buildNumber: app.buildNumber, deviceFamily: app.deviceFamily,
            appEntitlements: app.entitlements, entitlements: entitlements, podfiles: podfiles, brandAssets: brandAssets,
            files: files, skipped: skipped
        )
    }

    /// Text of a repo-relative file, or nil.
    func read(_ path: String) -> String? {
        CodeInventory.read(root, path)
    }

    static func read(_ root: URL, _ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: root.appendingPathComponent(path).path) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func isFile(_ root: URL, _ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &directory) && !directory.boolValue
    }

    // MARK: - Stack

    static func detectStack(root: URL, hasXcodeproj: Bool) -> CodeStack {
        if isFile(root, "pubspec.yaml") || isFile(root, "app/pubspec.yaml") { return .flutter }
        if let text = read(root, "package.json"), let json = try? JSONValue.parse(Data(text.utf8)) {
            var names: Set<String> = []
            for section in ["dependencies", "devDependencies"] {
                if case .object(let members)? = json[section] { names.formUnion(members.map(\.key)) }
            }
            if names.contains("expo") { return .expo }
            if names.contains("react-native") { return .reactNative }
            // A native app may carry a tooling package.json: the Xcode project decides.
        }
        return hasXcodeproj ? .native : .unknown
    }

    // MARK: - Environment words

    static let prodWords: Set<String> = ["prod", "production", "release", "appstore", "app-store", "live"]
    static let devWords: Set<String> = ["dev", "develop", "development", "debug", "staging", "stage", "test", "testing", "qa", "beta", "profile", "sandbox"]

    /// A name cut at `-`, `_`, space and `.`, and between a lower-case and an upper-case letter.
    static func words(_ name: String) -> [String] {
        var out: [String] = []
        var current = ""
        var previous: Character?
        for character in name {
            if "-_ .".contains(character) {
                if !current.isEmpty { out.append(current) }
                current = ""
            } else {
                if let previous, previous.isLowercase, character.isUppercase, !current.isEmpty {
                    out.append(current)
                    current = ""
                }
                current.append(character)
            }
            previous = character
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// 0 for a release / prod name, 2 for a dev / debug / staging / test one, 1 otherwise.
    static func environmentRank(_ path: String) -> Int {
        let all = path.split(separator: "/").flatMap { words(String($0)) }.map { $0.lowercased() }
        if all.contains(where: devWords.contains) { return 2 }
        return all.contains(where: prodWords.contains) ? 0 : 1
    }

    static func isEnvironmentFolder(_ name: String) -> Bool {
        ["environment", "environments", "env", "envs", "config", "configs", "configuration", "configurations", "plist", "plists"]
            .contains(name.lowercased())
    }

    /// Folders of app extensions, widgets, App Clips and tests: never the app itself.
    static let notTheApp = SourceText.regex(#"^(?:NotificationService|NotificationContent|Intents|IntentsUI)$|Extension|Widget|Tests|Clip"#)

    static func directory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "." }
        return String(path[..<slash])
    }

    static func depth(_ path: String) -> Int { path.split(separator: "/", omittingEmptySubsequences: false).count }

    static func inside(_ directory: String, _ path: String) -> Bool {
        directory == "." || path.hasPrefix(directory + "/")
    }

    /// `a/./b/../c` → `a/c`; a path climbing above its start keeps its leading `..`.
    static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == "..", let last = parts.last, last != ".." {
                parts.removeLast()
            } else {
                parts.append(part)
            }
        }
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    // MARK: - Xcode project

    struct Release: Sendable, Equatable {
        var infoPlist: String
        var marketingVersion: Located?
        var buildNumber: Located?
        var deviceFamily: DeviceFamily?
        var entitlements: Entitlements?
    }

    struct PBXObject {
        var body: String
        /// 1-based line of the object's opening line.
        var line: Int
    }

    static let objectStart = SourceText.regex(#"^(\s*)([0-9A-Fa-f]{24})\b[^=]*=\s*\{\s*$"#)
    static let objectEnd = SourceText.regex(#"^\s*\};\s*$"#)

    static func pbxObjects(_ text: String) -> [String: PBXObject] {
        var out: [String: PBXObject] = [:]
        let lines = text.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let ns = line as NSString
            guard let match = objectStart.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
                index += 1
                continue
            }
            let indent = ns.substring(with: match.range(at: 1))
            let id = ns.substring(with: match.range(at: 2))
            var end = index + 1
            while end < lines.count {
                let candidate = lines[end]
                if candidate.hasPrefix(indent), SourceText.matches(objectEnd, candidate),
                   let brace = candidate.firstIndex(of: "}"), candidate.distance(from: candidate.startIndex, to: brace) == indent.count {
                    break
                }
                end += 1
            }
            guard end < lines.count else {
                index += 1
                continue
            }
            out[id] = PBXObject(body: lines[(index + 1)..<end].joined(separator: "\n"), line: index + 1)
            index = end + 1
        }
        return out
    }

    /// A build setting's value and its UTF-16 offset in `body`.
    static func setting(_ body: String, _ name: String) -> (value: String, offset: Int)? {
        let regex = SourceText.regex(#"^\s*"# + NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;\s]+))\s*;"#, .anchorsMatchLines)
        let ns = body as NSString
        guard let match = regex.firstMatch(in: body, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let range = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
        return (ns.substring(with: range).trimmingCharacters(in: .whitespaces), match.range.location)
    }

    static func lineCount(_ text: String, upTo offset: Int) -> Int {
        (text as NSString).substring(to: offset).reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
    }

    static let rootVariable = SourceText.regex(#"^\$[({](?:SRCROOT|PROJECT_DIR|SOURCE_ROOT)[)}]/?"#)

    /// The Info.plist of an application target's release configuration, with its MARKETING_VERSION
    /// and CURRENT_PROJECT_VERSION. Among several application targets the prod-named one wins, then
    /// the one named like the project; among configurations a release / prod one, never debug, dev or
    /// staging. Nil when the project cannot be read or names no readable plist.
    static func xcodeRelease(root: URL, xcodeproj: String) -> Release? {
        let pbxPath = xcodeproj + "/project.pbxproj"
        guard let text = read(root, pbxPath) else { return nil }
        let objects = pbxObjects(text)
        let projectDir = directory(of: xcodeproj)
        let projectName = String((xcodeproj.split(separator: "/").last ?? "").dropLast(".xcodeproj".count))
        var found: [(release: Release, rank: [Int])] = []
        let nativeTarget = SourceText.regex(#"\bisa\s*=\s*PBXNativeTarget;"#)
        let application = SourceText.regex(#"productType\s*=\s*"com\.apple\.product-type\.application""#)
        let listID = SourceText.regex(#"buildConfigurationList\s*=\s*([0-9A-Fa-f]{24})"#)
        let configurations = SourceText.regex(#"buildConfigurations\s*=\s*\(([\s\S]*?)\)"#)
        let objectID = SourceText.regex("[0-9A-Fa-f]{24}")
        for object in objects.values.sorted(by: { $0.line < $1.line }) {
            guard SourceText.matches(nativeTarget, object.body), SourceText.matches(application, object.body) else { continue }
            let name = setting(object.body, "name")?.value ?? ""
            let body = object.body as NSString
            guard let listMatch = listID.firstMatch(in: object.body, range: NSRange(location: 0, length: body.length)),
                  let list = objects[body.substring(with: listMatch.range(at: 1))]
            else { continue }
            let listBody = list.body as NSString
            guard let configurationsMatch = configurations.firstMatch(in: list.body, range: NSRange(location: 0, length: listBody.length)) else { continue }
            let ids = listBody.substring(with: configurationsMatch.range(at: 1))
            for idMatch in objectID.matches(in: ids, range: NSRange(location: 0, length: (ids as NSString).length)) {
                guard let configuration = objects[(ids as NSString).substring(with: idMatch.range)] else { continue }
                let configurationName = setting(configuration.body, "name")?.value ?? ""
                let configurationWords = words(configurationName).map { $0.lowercased() }
                if configurationWords.contains(where: devWords.contains) || !configurationWords.contains(where: prodWords.contains) { continue }
                guard let plist = setting(configuration.body, "INFOPLIST_FILE")?.value else { continue }
                let resolved = SourceText.replace(rootVariable, in: plist) { _ in "" }
                if resolved.contains("$") { continue }
                let path = normalize(projectDir == "." ? resolved : projectDir + "/" + resolved)
                if path.hasPrefix("..") { continue }
                guard isFile(root, path) else { continue }
                func located(_ key: String, _ valid: String) -> Located? {
                    guard let value = setting(configuration.body, key),
                          SourceText.matches(SourceText.regex(valid), value.value)
                    else { return nil }
                    return Located(value: value.value, path: pbxPath, line: configuration.line + lineCount(configuration.body, upTo: value.offset) + 1)
                }
                // A family that is a build variable is kept as such: the check must not guess then.
                let family = setting(configuration.body, "TARGETED_DEVICE_FAMILY").map { found in
                    DeviceFamily(value: found.value, path: pbxPath, line: configuration.line + lineCount(configuration.body, upTo: found.offset) + 1,
                                 unresolved: !SourceText.matches(SourceText.regex(#"^[\d,\s]+$"#), found.value))
                }
                let entitlements = setting(configuration.body, "CODE_SIGN_ENTITLEMENTS").map { found -> Entitlements in
                    let resolved = SourceText.replace(rootVariable, in: found.value) { _ in "" }
                    let entitlementsPath = resolved.contains("$") ? "" : normalize(projectDir == "." ? resolved : projectDir + "/" + resolved)
                    let usable = !entitlementsPath.isEmpty && !entitlementsPath.hasPrefix("..") && isFile(root, entitlementsPath)
                    return Entitlements(path: usable ? entitlementsPath : nil)
                }
                let release = Release(
                    infoPlist: path,
                    marketingVersion: located("MARKETING_VERSION", #"^\d+(?:\.\d+)*$"#),
                    buildNumber: located("CURRENT_PROJECT_VERSION", #"^\d+$"#),
                    deviceFamily: family,
                    entitlements: entitlements
                )
                let rank = [
                    environmentRank(name), environmentRank(path), name == projectName ? 0 : 1,
                    configurationName.lowercased() == "release" ? 0 : 1,
                ]
                found.append((release, rank))
            }
        }
        return found.min { $0.rank.lexicographicallyPrecedes($1.rank) }?.release
    }

    // MARK: - The app

    struct App {
        var appDir: String?
        var infoPlist: String?
        var marketingVersion: Located?
        var buildNumber: Located?
        var deviceFamily: DeviceFamily?
        var entitlements: Entitlements?
    }

    static let appDelegate = SourceText.regex(#"(?:^|/)AppDelegate\.(?:swift|m|mm)$"#)
    static let appEntry = SourceText.regex(#"^\s*@(?:main|UIApplicationMain)\b"#, .anchorsMatchLines)

    /// The app's own folder and the Info.plist its release build ships: the plist the Xcode project's
    /// release configuration names, else among the Info.plist files the one in the app folder, release /
    /// prod names first. The app folder: the folder named like an .xcodeproj that holds the plist, else
    /// the plist's folder less any environment folders; among candidates, the one named like an
    /// .xcodeproj, else (leaving out extensions) one holding the AppDelegate or an `@main` entry, else
    /// the shallowest.
    static func pickApp(stack: CodeStack, plists: [String], xcodeprojs: [String], files: [SourceFile], root: URL) -> App {
        let allowed = { (path: String) in stack == .native || path.hasPrefix("ios/") || path.hasPrefix("app/ios/") }
        let candidates = plists.filter(allowed)
        let named = xcodeprojs.map { String($0.dropLast(".xcodeproj".count)) }
        func appDir(of plist: String) -> String {
            let dir = directory(of: plist)
            if let owner = named.filter({ inside($0, dir) || $0 == dir }).max(by: { depth($0) < depth($1) }) { return owner }
            var segments = dir.split(separator: "/").map(String.init)
            while segments.count > 1, let last = segments.last, environmentRank(last) != 1 || isEnvironmentFolder(last) {
                segments.removeLast()
            }
            return segments.isEmpty ? "." : segments.joined(separator: "/")
        }
        func byPlist(_ a: String, _ b: String) -> Bool {
            let left = (environmentRank(a), depth(a)), right = (environmentRank(b), depth(b))
            return left != right ? left < right : a < b
        }
        func isAppSegment(_ path: String) -> Bool {
            !path.split(separator: "/").contains { SourceText.matches(notTheApp, String($0)) }
        }
        // Only the shallowest projects: a deeper one is a vendored library's example app.
        if let top = xcodeprojs.map(depth).min() {
            for project in xcodeprojs.filter({ depth($0) == top }).sorted() {
                if let release = xcodeRelease(root: root, xcodeproj: project), allowed(release.infoPlist), isAppSegment(release.infoPlist) {
                    return App(appDir: appDir(of: release.infoPlist), infoPlist: release.infoPlist,
                               marketingVersion: release.marketingVersion, buildNumber: release.buildNumber,
                               deviceFamily: release.deviceFamily, entitlements: release.entitlements)
                }
            }
        }
        guard !candidates.isEmpty else { return App() }
        let directories = Array(Set(candidates.map(appDir(of:)))).sorted(by: byPlist)
        func shallowest(_ list: [String]) -> String? {
            list.reduce(nil) { best, next in best.map { depth(next) < depth($0) ? next : $0 } ?? next }
        }
        var chosen: String?
        let own = directories.filter(named.contains)
        if !own.isEmpty {
            chosen = shallowest(own)
        } else {
            let apps = directories.filter(isAppSegment)
            let withEntry = apps.filter { dir in
                files.contains { file in
                    guard inside(dir, file.path) else { return false }
                    if SourceText.matches(appDelegate, file.path) { return true }
                    return file.language == .swift && (read(root, file.path).map { SourceText.matches(appEntry, $0) } ?? false)
                }
            }
            chosen = shallowest(withEntry.isEmpty ? apps : withEntry)
        }
        guard let chosen else { return App() }
        let plist = candidates.filter { appDir(of: $0) == chosen }.sorted(by: byPlist).first
        return App(appDir: chosen, infoPlist: plist)
    }
}
