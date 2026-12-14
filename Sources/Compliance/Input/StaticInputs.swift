import Foundation

/// The files the guideline checks read: walked with their own prune list, size limits and
/// strict UTF-8, property lists parsed, and comments stripped from source. A file that cannot
/// be read becomes an input gap instead of a silent miss.
struct StaticInputs {
    /// Directory-name globs the walk skips, on top of the file-search prune names.
    static let pruned: [String] = [
        ".git", "Pods", "Carthage", ".build", "build", "DerivedData", "SourcePackages", "checkouts",
        ".swiftpm", ".claude", "worktrees", "node_modules", "vendor", ".planning", ".symlinks",
        "*.app", "*.xcarchive", "*.dSYM", "*.xcframework",
    ]
    static let sourceSuffixes: Set<String> = [".swift", ".m", ".mm", ".h", ".js", ".jsx", ".ts", ".tsx"]
    static let resourceSuffixes: Set<String> = [".strings", ".xcstrings"]
    static let manifestSuffixes: Set<String> = [".plist", ".entitlements"]
    static let dependencyNames: Set<String> = ["Podfile", "Package.swift", "Package.resolved"]

    /// A read failure, with the wording the input-gap message uses.
    struct ReadError: Error {
        enum Kind { case special, tooLarge, os(String), unicode, notDictionary, invalidPlist }
        let path: String
        let kind: Kind

        /// Why the file could not be read, as the input-gap message shows it.
        var reason: String {
            switch kind {
            case .special: return "not a regular file"
            case .tooLarge: return "exceeds the read limit"
            case .notDictionary: return "root is not a dictionary"
            case .os(let reason): return reason
            case .unicode: return "not valid UTF-8 or UTF-16 text"
            case .invalidPlist: return "not a valid property list"
            }
        }

        var isSpecial: Bool {
            if case .special = kind { return true }
            return false
        }
    }

    let root: URL
    /// The store assets folder (`<root>/apple`), and how the layout prints it.
    let storeAssets: URL
    let storeAssetsPrinted: String
    /// Every candidate file read, root-relative, in walk order (a directory's files before its subdirectories).
    var files: [(path: String, text: String)] = []
    var gaps: [String] = []
    /// Comment-stripped source.
    var src: [(path: String, text: String)] = []
    var resources: [(path: String, text: String)] = []
    var plists: [(path: String, value: [String: Any])] = []
    var main: [String: Any] = [:]
    var mainPath: String?
    var extensions: [(path: String, value: [String: Any])] = []

    // MARK: Building

    init(files index: FileIndex, storeAssets: String, mainPlist: URL, excludes: [String]) {
        root = index.root
        self.storeAssets = storeAssets.isEmpty ? URL(fileURLWithPath: "/nonexistent") : index.url(for: storeAssets).standardizedFileURL
        storeAssetsPrinted = storeAssets
        let prune = StaticInputs.pruned + excludes
        var collected: [(String, String)] = []
        var gaps: [String] = []
        let tree = StaticInputs.tree(index)
        StaticInputs.walk(index, tree: tree, directory: "", prune: prune) { entry, isDirectoryLink in
            if isDirectoryLink {
                gaps.append(entry.path)
                return
            }
            let name = String(entry.name)
            let suffix = StaticInputs.suffix(of: name)
            let wanted = StaticInputs.sourceSuffixes.contains(suffix) || StaticInputs.resourceSuffixes.contains(suffix)
                || StaticInputs.manifestSuffixes.contains(suffix) || suffix == ".pbxproj"
                || StaticInputs.dependencyNames.contains(name)
            guard wanted else { return }
            do {
                collected.append((entry.path, try StaticInputs.readCandidate(entry, root: index.root, index: index)))
            } catch let error as ReadError {
                gaps.append(error.path + (error.isSpecial ? " (special file skipped)" : ""))
            } catch {
                gaps.append(entry.path)
            }
        }
        self.files = collected
        for (path, text) in collected {
            let suffix = StaticInputs.suffix(of: path)
            if StaticInputs.sourceSuffixes.contains(suffix) { src.append((path, StaticInputs.uncomment(text))) }
            if StaticInputs.resourceSuffixes.contains(suffix) { resources.append((path, text)) }
            if StaticInputs.manifestSuffixes.contains(suffix), let value = StaticInputs.parsePlist(Data(text.utf8)) {
                plists.append((path, value))
            }
        }

        let mainURL = mainPlist.standardizedFileURL
        let mainRelative = StaticInputs.relative(mainURL, to: root)
        if let mainRelative, let found = plists.first(where: { $0.path == mainRelative }) {
            main = found.value
        } else if FileManager.default.fileExists(atPath: mainURL.path) {
            do {
                let data = try StaticInputs.checkedBytes(mainURL, display: mainRelative ?? mainURL.lastPathComponent, index: index)
                guard let value = StaticInputs.parsePlist(data) else {
                    throw ReadError(path: mainRelative ?? mainURL.lastPathComponent, kind: .invalidPlist)
                }
                main = value
            } catch let error as ReadError {
                gaps.append(error.path + (error.isSpecial ? " (special file skipped)" : ""))
            } catch {
                gaps.append(mainRelative ?? mainURL.lastPathComponent)
            }
        }
        mainPath = main.isEmpty ? nil : (mainRelative ?? mainURL.lastPathComponent)
        extensions = plists.filter { $0.value["NSExtension"] != nil || $0.value["NSAppClip"] != nil }
        self.gaps = gaps
    }

    /// Adds the app target's `INFOPLIST_KEY_*` build settings to the main Info.plist values
    /// (a key in the file wins). `YES`/`NO` become Booleans, as in the built plist.
    mutating func mergeBuildSettings(_ settings: [String: String]) {
        for (key, value) in settings where main[key] == nil {
            switch value {
            case "YES": main[key] = true
            case "NO": main[key] = false
            default: main[key] = value
            }
        }
    }

    /// Walks the index depth first, skipping pruned directories: a directory's files (in name
    /// order) come before its subdirectories. Symlinked directories are reported, not entered.
    static func walk(_ index: FileIndex, tree: [String: [FileIndex.Entry]], directory: String, prune: [String], visit: (FileIndex.Entry, Bool) -> Void) {
        let children = tree[directory] ?? []
        var directories: [FileIndex.Entry] = []
        var files: [FileIndex.Entry] = []
        for entry in children {
            if entry.isDirectory || (entry.isSymlink && index.isDirectory(entry.path)) {
                directories.append(entry)
            } else {
                files.append(entry)
            }
        }
        let kept = directories.filter { entry in
            !prune.contains { globMatch($0, String(entry.name)) }
        }
        for entry in kept where entry.isSymlink { visit(entry, true) }
        for entry in files { visit(entry, false) }
        for entry in kept where !entry.isSymlink {
            walk(index, tree: tree, directory: entry.path, prune: prune, visit: visit)
        }
    }

    // MARK: Reading

    /// The file name's extension including the dot (`.plist`), or "" when it has none
    /// (a name that only starts with a dot, like `.gitignore`, has none).
    static func suffix(of path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else { return "" }
        return String(name[dot...])
    }

    static func relative(_ url: URL, to root: URL) -> String? {
        let path = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        if path == rootPath { return "" }
        guard path.hasPrefix(rootPath + "/") else { return nil }
        return String(path.dropFirst(rootPath.count + 1))
    }

    /// The path printed for a finding: root-relative, else under the store assets folder as the
    /// layout prints it, else the file name.
    func display(_ url: URL) -> String {
        if let relative = StaticInputs.relative(url, to: root) { return relative }
        if let inStore = StaticInputs.relative(url, to: storeAssets) {
            return inStore.isEmpty ? storeAssetsPrinted : storeAssetsPrinted + "/" + inStore
        }
        return url.lastPathComponent
    }

    /// Reads a file's bytes only if it is a regular file, not a symlink, within the size limit (8 MB for string resources, else 2 MB).
    static func checkedBytes(_ url: URL, display: String, index: FileIndex? = nil) throws -> Data {
        let limit = (resourceSuffixes.contains(suffix(of: url.path)) ? 8 : 2) * 1024 * 1024
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            throw ReadError(path: display, kind: .os("file not found"))
        }
        let type = attributes[.type] as? FileAttributeType
        if type == .typeSymbolicLink { throw ReadError(path: display, kind: .os("symbolic link not followed")) }
        if type != .typeRegular { throw ReadError(path: display, kind: .special) }
        if let size = (attributes[.size] as? NSNumber)?.intValue, size > limit {
            throw ReadError(path: display, kind: .tooLarge)
        }
        guard let data = index?.rawData(url.path) ?? FileManager.default.contents(atPath: url.path) else {
            throw ReadError(path: display, kind: .os("permission denied"))
        }
        if data.count > limit { throw ReadError(path: display, kind: .tooLarge) }
        return data
    }

    /// Decodes a file as strict UTF-8, or as UTF-16 for a `.strings` file with a byte-order mark.
    static func checkedText(_ url: URL, display: String, index: FileIndex? = nil) throws -> String {
        let data = try checkedBytes(url, display: display, index: index)
        if suffix(of: url.path) == ".strings", data.count >= 2,
           (data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xFE) || (data[data.startIndex] == 0xFE && data[data.startIndex + 1] == 0xFF) {
            guard let text = String(data: data, encoding: .utf16) else { throw ReadError(path: display, kind: .unicode) }
            return text
        }
        guard let text = String(data: data, encoding: .utf8) else { throw ReadError(path: display, kind: .unicode) }
        return text
    }

    static func readCandidate(_ entry: FileIndex.Entry, root: URL, index: FileIndex? = nil) throws -> String {
        let url = root.appendingPathComponent(entry.path)
        if !entry.isRegularFile, !entry.isSymlink { throw ReadError(path: entry.path, kind: .special) }
        if manifestSuffixes.contains(suffix(of: entry.path)) {
            let data = try checkedBytes(url, display: entry.path, index: index)
            guard let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
                throw ReadError(path: entry.path, kind: .invalidPlist)
            }
            guard let value = raw as? [String: Any] else { throw ReadError(path: entry.path, kind: .notDictionary) }
            // Re-serialize the parsed value as XML so checks see one text format, binary plists included.
            if let xml = try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) {
                return String(decoding: xml, as: UTF8.self)
            }
            return String(decoding: data, as: UTF8.self)
        }
        return try checkedText(url, display: entry.path, index: index)
    }

    static func parsePlist(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    // MARK: Comments

    /// The text with `//` and `/* */` comments removed (a block comment leaves its line breaks
    /// behind, so line numbers stay put); string and character literals are kept as written.
    static func uncomment(_ text: String) -> String {
        let regex = commentOrLiteral.compiled(ignoreCase: false).regex
        var out = ""
        var cursor = text.startIndex
        for match in text.matches(of: regex) {
            out += text[cursor..<match.range.lowerBound]
            let token = text[match.range]
            if token.hasPrefix("/") {
                out += String(repeating: "\n", count: token.filter(\.isLineBreak).count)
            } else {
                out += token
            }
            cursor = match.range.upperBound
        }
        out += text[cursor...]
        return out
    }

    /// A string literal, a character literal, a line comment or a block comment.
    private static var commentOrLiteral: some SearchPattern {
        #/(?s)"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\/\/[^\n]*|\/\*.*?\*\//#
    }

    // MARK: Property list values

    /// True for a property list value that is set: non-zero, non-empty, or `true`.
    static func truthy(_ value: Any?) -> Bool {
        guard let value else { return false }
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.doubleValue != 0 }
        if let string = value as? String { return !string.isEmpty }
        if let array = value as? [Any] { return !array.isEmpty }
        if let dictionary = value as? [String: Any] { return !dictionary.isEmpty }
        if let data = value as? Data { return !data.isEmpty }
        return true
    }

    /// Text form of a plist scalar for the checks to compare; Booleans read as `True` / `False`.
    static func string(_ value: Any?) -> String {
        guard let value else { return "" }
        if let string = value as? String { return string }
        if let bool = value as? Bool { return bool ? "True" : "False" }
        if let number = value as? NSNumber { return number.stringValue }
        return "\(value)"
    }

    /// A property list value as JSON-like text, so a pattern can search its keys and strings.
    static func flatten(_ value: Any?) -> String {
        guard let value else { return "{}" }
        if let dictionary = value as? [String: Any] {
            return dictionary.keys.sorted().map { "\"\($0)\": " + flatten(dictionary[$0]) }.joined(separator: ", ")
        }
        if let array = value as? [Any] { return array.map { flatten($0) }.joined(separator: ", ") }
        return "\"" + string(value) + "\""
    }
}

extension StaticInputs {
    /// Entries grouped by parent directory ("" for the root), each group in byte order.
    static func tree(_ index: FileIndex) -> [String: [FileIndex.Entry]] {
        var tree: [String: [FileIndex.Entry]] = [:]
        for entry in index.entries {
            let parent = entry.path.lastIndex(of: "/").map { String(entry.path[..<$0]) } ?? ""
            tree[parent, default: []].append(entry)
        }
        return tree
    }
}
