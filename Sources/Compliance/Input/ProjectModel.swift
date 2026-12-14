import Foundation

/// Resolves the primary app target's source directory and Info.plist from `.pbxproj` files.
///
/// This reads the project file as text, line by line. A full parser (XcodeProj) would reject
/// partial or hand-edited `.pbxproj` files, and it would see the same targets on a real
/// project, so the text reader gives nothing up.
public enum ProjectModel {
    public struct Resolution: Sendable, Equatable {
        /// Root-relative source directory of the app target.
        public let sourceDirectory: String
        /// Root-relative Info.plist, or empty when the target generates it.
        public let infoPlist: String
        /// Info.plist keys the target sets as `INFOPLIST_KEY_<key>` build settings, which Xcode
        /// writes into the generated (or merged) Info.plist: key → raw build-setting value.
        public let infoPlistKeys: [String: String]

        public init(sourceDirectory: String, infoPlist: String, infoPlistKeys: [String: String] = [:]) {
            self.sourceDirectory = sourceDirectory
            self.infoPlist = infoPlist
            self.infoPlistKeys = infoPlistKeys
        }
    }

    static let applicationProductType = "com.apple.product-type.application"

    /// Projects under a `ThirdParty`, `Vendor` or `Vendored` folder: they
    /// directories only win when nothing else does.
    static func isSamplePath(_ projectDirectory: String) -> Bool {
        projectDirectory.split(separator: "/", omittingEmptySubsequences: false)
            .contains { $0 == "ThirdParty" || $0 == "Vendor" || $0 == "Vendored" }
    }

    /// Projects inside dependency or build folders, which are never the app.
    static func isPrunedProject(_ path: String) -> Bool {
        ["node_modules", "Pods", "Carthage", ".build", "DerivedData", ".git"].contains { path.contains("/\($0)/") }
    }

    // MARK: Text readers

    /// Names of native targets whose product type is an application.
    public static func appTargets(in text: String) -> [String] {
        var names: [String] = []
        var inTarget = false
        var name = ""
        var productType = ""
        for line in lines(text) {
            if line.contains("isa = PBXNativeTarget;") {
                inTarget = true
                name = ""
                productType = ""
                continue
            }
            guard inTarget else { continue }
            if let value = settingValue(line, key: "name") {
                name = unquote(value)
            } else if let value = settingValue(line, key: "productType") {
                productType = unquote(value)
            } else if isBlockEnd(line) {
                if productType == applicationProductType, !name.isEmpty { names.append(name) }
                inTarget = false
            }
        }
        return names
    }

    /// Every `INFOPLIST_FILE` value, unquoted, deduplicated, byte-sorted.
    public static func infoPlistFiles(in text: String) -> [String] {
        var values = Set<String>()
        for line in lines(text) {
            if let value = settingValue(line, key: "INFOPLIST_FILE") {
                values.insert(unquote(value))
            }
        }
        return values.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// The first non-empty `INFOPLIST_FILE` among a target's
    /// build configurations, following target → configuration list → configurations.
    public static func targetInfoPlist(in text: String, target: String) -> String? {
        let all = lines(text)
        let configurations = configurationUUIDs(lines: all, target: target)
        guard !configurations.isEmpty else { return nil }

        // First configuration with an INFOPLIST_FILE.
        for uuid in configurations {
            var inConfiguration = false
            var value = ""
            for line in all {
                if opensBlock(line, uuid: uuid) { inConfiguration = true }
                guard inConfiguration else { continue }
                if let setting = settingValue(line, key: "INFOPLIST_FILE") {
                    value = unquote(setting)
                    break
                }
                if isBlockEnd(line) { break }
            }
            if !value.isEmpty { return value }
        }
        return nil
    }

    /// `INFOPLIST_KEY_<key>` build settings of a target, across all of its build configurations
    /// (the first configuration that sets a key wins): Info.plist key → unquoted value. Modern
    /// Xcode templates keep purpose strings, ATT text and `ITSAppUsesNonExemptEncryption` here
    /// instead of in an Info.plist file. Keys with an SDK or architecture condition
    /// (`INFOPLIST_KEY_X[sdk=iphoneos*]`) count as set too.
    public static func infoPlistBuildSettings(in text: String, target: String) -> [String: String] {
        let all = lines(text)
        var result: [String: String] = [:]
        for uuid in configurationUUIDs(lines: all, target: target) {
            var inConfiguration = false
            var depth = 0
            for line in all {
                if !inConfiguration {
                    if opensBlock(line, uuid: uuid) { inConfiguration = true }
                    continue
                }
                // buildSettings = { … }; nests one block inside the configuration.
                if line.contains("= {") { depth += 1 }
                if isBlockEnd(line) {
                    if depth == 0 { break }
                    depth -= 1
                    continue
                }
                guard let setting = infoPlistKeySetting(line), result[setting.key] == nil else { continue }
                result[setting.key] = setting.value
            }
        }
        return result
    }

    /// `INFOPLIST_KEY_NSCameraUsageDescription = "Scan receipts";` → `("NSCameraUsageDescription", "Scan receipts")`.
    static func infoPlistKeySetting(_ line: String) -> (key: String, value: String)? {
        let trimmed = String(line.drop(while: isSpace))
        guard let match = trimmed.firstMatch(of: #/^"?INFOPLIST_KEY_([A-Za-z0-9_]+)(?:\[[^\]]*\])?"?\s*=\s*(.*?);?\s*$/#) else { return nil }
        var value = String(match.2)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
            value = value.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        }
        return (String(match.1), value)
    }

    /// The UUIDs of a target's build configurations: target → its configuration list → the list's entries.
    static func configurationUUIDs(lines all: [String], target: String) -> [String] {
        // Target block → its buildConfigurationList UUID.
        var configurationList = ""
        var inTarget = false
        var name = ""
        var candidate = ""
        for line in all {
            if line.contains("isa = PBXNativeTarget;") {
                inTarget = true
                name = ""
                candidate = ""
                continue
            }
            guard inTarget else { continue }
            if let value = settingValue(line, key: "name") {
                name = unquote(value)
            } else if let value = settingValue(line, key: "buildConfigurationList") {
                candidate = String(value.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            } else if isBlockEnd(line) {
                if name == target, !candidate.isEmpty {
                    configurationList = candidate
                    break
                }
                inTarget = false
            }
        }
        guard !configurationList.isEmpty else { return [] }

        // Configuration list block → its configuration UUIDs.
        var configurations: [String] = []
        var inBlock = false
        var inList = false
        for line in all {
            if opensBlock(line, uuid: configurationList) { inBlock = true }
            if inBlock, !inList, line.contains("buildConfigurations = (") {
                inList = true
                continue
            }
            if inBlock, inList {
                if line.contains(")") { break }
                var item = line
                if let comment = item.range(of: "/*") { item = String(item[..<comment.lowerBound]) }
                item = item.filter { !isSpace($0) }
                if item.hasSuffix(",") { item.removeLast() }
                if !item.isEmpty { configurations.append(item) }
            }
        }
        return configurations
    }

    // MARK: Bundle identifiers

    /// Bundle identifiers the project declares: every literal `PRODUCT_BUNDLE_IDENTIFIER` in its
    /// `.pbxproj` files, plus a literal `CFBundleIdentifier` in `infoPlist`. Values with build
    /// setting references (`$(…)`, `${…}`) are skipped.
    public static func bundleIdentifiers(files: FileIndex, infoPlist: String) -> Set<String> {
        var result = Set<String>()
        for project in projectFiles(in: files) {
            for line in files.lines(project) ?? [] {
                guard let match = line.firstMatch(of: #/PRODUCT_BUNDLE_IDENTIFIER\s*=\s*"?([^";]+?)"?\s*;/#) else { continue }
                result.insert(String(match.1))
            }
        }
        if files.isFile(infoPlist), let lines = files.lines(infoPlist) {
            for (index, line) in lines.enumerated() where line.contains("<key>CFBundleIdentifier</key>") {
                let candidates = [line] + (index + 1 < lines.count ? [lines[index + 1]] : [])
                for candidate in candidates {
                    let afterKey = candidate.range(of: "</key>").map { candidate[$0.upperBound...] } ?? candidate
                    if let match = afterKey.firstMatch(of: #/<string>([^<]+)</string>/#) {
                        result.insert(String(match.1))
                        break
                    }
                }
            }
        }
        return result.filter { !$0.contains("$(") && !$0.contains("${") }
    }

    // MARK: Resolution

    /// Every `*.xcodeproj/project.pbxproj`, outside vendored dirs, byte-sorted.
    public static func projectFiles(in files: FileIndex) -> [String] {
        files.find(from: ".", pruned: false, name: "project.pbxproj", path: "*.xcodeproj/*")
            .filter { !isPrunedProject($0) }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// The primary app target across every project. Each target is
    /// resolved against its own project directory, and the one with the most Swift files wins
    /// (first seen on a tie). Targets of projects under ThirdParty/Vendor only win when no
    /// other app target exists.
    public static func resolve(files: FileIndex) -> Resolution? {
        var best: Resolution?
        var bestCount = -1
        var alternative: Resolution?
        var alternativeCount = -1
        var found = false

        for project in projectFiles(in: files) {
            guard let text = files.text(project) else { continue }
            let apps = appTargets(in: text)
            if apps.isEmpty { continue }
            found = true

            // `./ios/App.xcodeproj/project.pbxproj` → `ios`; a root-level project → ``.
            let relative = files.relativePath(project) ?? project
            var projectDirectory = parentDirectory(parentDirectory(relative))
            if projectDirectory.hasPrefix("./") { projectDirectory.removeFirst(2) }
            if projectDirectory == "." { projectDirectory = "" }
            let plists = infoPlistFiles(in: text)

            for app in apps {
                var plist = plists.first(where: { $0.split(separator: "/", omittingEmptySubsequences: false).first.map(String.init) == app }) ?? ""
                var directory: String
                if !plist.isEmpty {
                    directory = sourceDirectory(forPlist: plist, app: app, projectDirectory: projectDirectory, files: files)
                } else if let generated = generatedSourceDirectory(app: app, projectDirectory: projectDirectory, files: files) {
                    directory = generated
                } else {
                    plist = targetInfoPlist(in: text, target: app) ?? ""
                    // An unexpanded build variable such as $(SRCROOT) never names a file on disk.
                    if plist.contains("$(") { plist = "" }
                    guard !plist.isEmpty else { continue }
                    directory = sourceDirectory(forPlist: plist, app: app, projectDirectory: projectDirectory, files: files)
                }

                let count = swiftFileCount(in: directory, projectDirectory: projectDirectory, files: files)
                let prefix = projectDirectory.isEmpty ? "" : projectDirectory + "/"
                let resolution = Resolution(
                    sourceDirectory: prefix + directory,
                    infoPlist: plist.isEmpty ? "" : prefix + plist,
                    infoPlistKeys: infoPlistBuildSettings(in: text, target: app)
                )
                if isSamplePath(projectDirectory) {
                    if count > alternativeCount {
                        alternativeCount = count
                        alternative = resolution
                    }
                } else if count > bestCount {
                    bestCount = count
                    best = resolution
                }
            }
        }
        guard found else { return nil }
        return best ?? alternative
    }

    /// GENERATE_INFOPLIST_FILE: the shortest directory named after the target under the project directory.
    static func generatedSourceDirectory(app: String, projectDirectory: String, files: FileIndex) -> String? {
        let start = projectDirectory.isEmpty ? "." : projectDirectory
        let candidates = files.walk(from: start)
            .filter { $0.entry.isDirectory && globMatch(app, String($0.entry.name)) }
            .map { item -> String in
                // Path relative to the project directory, with no leading `./`.
                let prefix = start + "/"
                return item.printed.hasPrefix(prefix) ? String(item.printed.dropFirst(prefix.count)) : item.printed
            }
        return candidates.min { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count < rhs.count }
            return lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
        }
    }

    /// The app's source directory for its Info.plist, relative to the project directory.
    ///
    /// The plist often sits in a subfolder of the sources (`MyApp/Supporting Files/Info.plist`,
    /// `MyApp/Resources/Info.plist`). Its own folder is used when it holds Swift or Objective-C
    /// sources; otherwise the nearest ancestor (below the project directory) that does, then a
    /// folder named after the target, and only then the plist's folder.
    static func sourceDirectory(forPlist plist: String, app: String, projectDirectory: String, files: FileIndex) -> String {
        let plistDirectory = parentDirectory(plist)
        var candidate = plistDirectory
        while !candidate.isEmpty, candidate != ".", candidate != "/", !candidate.hasPrefix("..") {
            if sourceFileCount(in: candidate, projectDirectory: projectDirectory, files: files) > 0 { return candidate }
            candidate = parentDirectory(candidate)
        }
        if let named = generatedSourceDirectory(app: app, projectDirectory: projectDirectory, files: files),
           sourceFileCount(in: named, projectDirectory: projectDirectory, files: files) > 0 {
            return named
        }
        return plistDirectory
    }

    /// Swift and Objective-C source files under `<projdir>/<dir>`, unpruned.
    static func sourceFileCount(in directory: String, projectDirectory: String, files: FileIndex) -> Int {
        let start = projectDirectory.isEmpty ? directory : projectDirectory + "/" + directory
        guard files.exists(start) else { return 0 }
        return files.find(from: start, pruned: false, type: .file)
            .filter { $0.hasSuffix(".swift") || $0.hasSuffix(".m") || $0.hasSuffix(".mm") }
            .count
    }

    /// Number of `.swift` files anywhere under `<projdir>/<dir>`, ignoring the exclude globs.
    static func swiftFileCount(in directory: String, projectDirectory: String, files: FileIndex) -> Int {
        let start = projectDirectory.isEmpty ? directory : projectDirectory + "/" + directory
        guard files.exists(start) else { return 0 }
        return files.find(from: start, pruned: false, name: "*.swift").count
    }

    // MARK: Line helpers

    static func lines(_ text: String) -> [String] {
        text.lineSlices().map(String.init)
    }

    static func isSpace(_ c: Character) -> Bool {
        c == " " || c == "\t" || c == "\r" || c == "\n" || c == "\u{0B}" || c == "\u{0C}"
    }

    /// For a line of the form `<key> = <value>;` (leading whitespace allowed), the value without the
    /// trailing `;` and whitespace; `nil` when the line sets another key.
    static func settingValue(_ line: String, key: String) -> String? {
        let trimmed = line.drop(while: isSpace)
        let prefix = key + " = "
        guard trimmed.hasPrefix(prefix) else { return nil }
        var value = String(trimmed.dropFirst(prefix.count))
        var end = value.endIndex
        while end > value.startIndex, isSpace(value[value.index(before: end)]) {
            end = value.index(before: end)
        }
        if end > value.startIndex, value[value.index(before: end)] == ";" {
            value = String(value[..<value.index(before: end)])
        }
        return value
    }

    /// The value without one leading and one trailing double quote.
    static func unquote(_ value: String) -> String {
        var result = value
        if result.hasPrefix("\"") { result.removeFirst() }
        if result.hasSuffix("\"") { result.removeLast() }
        return result
    }

    /// True when the line is only `};`, ignoring surrounding whitespace: the end of a pbxproj block.
    static func isBlockEnd(_ line: String) -> Bool {
        let trimmed = line.drop(while: isSpace)
        var rest = Substring(trimmed)
        while let last = rest.last, isSpace(last) { rest.removeLast() }
        return rest == "};"
    }

    /// True when the line starts (after whitespace) with `uuid` followed by whitespace and ends
    /// with `{`: the opening line of that object's pbxproj block.
    static func opensBlock(_ line: String, uuid: String) -> Bool {
        let trimmed = line.drop(while: isSpace)
        guard trimmed.hasPrefix(uuid) else { return false }
        let after = trimmed.dropFirst(uuid.count)
        guard let next = after.first, isSpace(next) else { return false }
        var rest = Substring(line)
        while let last = rest.last, isSpace(last) { rest.removeLast() }
        return rest.hasSuffix("{")
    }

    /// The parent of a path, ignoring trailing slashes: `a/b/c` → `a/b`, `a` → `.`, `/a` → `/`.
    public static func parentDirectory(_ path: String) -> String {
        var value = path
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        guard let slash = value.lastIndex(of: "/") else { return "." }
        var head = String(value[..<slash])
        while head.count > 1, head.hasSuffix("/") { head.removeLast() }
        return head.isEmpty ? "/" : head
    }
}
