import Foundation

/// One walk of the scan root, shared by every rule.
///
/// Checks look at the tree in three ways: path searches that skip build and dependency folders
/// by path glob (`find`), file searches that skip them by directory name (`grepFiles`), and a
/// few unfiltered walks (project model, framework detection). This index keeps every entry and
/// answers all three. Paths are printed relative to the query start: a query from `.` yields
/// `./ios/App/File.swift`, a query from `ios/App` yields `ios/App/File.swift`.
///
/// Only `.git` and `node_modules` contents are skipped while walking: no check reads them.
public final class FileIndex: Sendable {
    public struct Entry: Sendable, Equatable {
        /// Path relative to the root, without `./`.
        public let path: String
        public let isDirectory: Bool
        public let isSymlink: Bool
        public let isRegularFile: Bool

        public var name: Substring {
            path.split(separator: "/").last ?? Substring(path)
        }
    }

    /// Build, dependency and tool folders that neither path nor file searches look into.
    public static let defaultPrunedDirectories = [
        ".git", "Pods", "Carthage", ".build", "build", "DerivedData", "SourcePackages",
        "checkouts", ".swiftpm", ".claude", "worktrees", "node_modules", "vendor",
    ]

    /// Directories whose contents are never walked.
    static let unwalkedDirectories: Set<String> = [".git", "node_modules"]

    public let root: URL
    /// Every entry under the root, in byte order of path.
    public let entries: [Entry]
    /// Extra scan roots (`--include`), absolute paths.
    public let extraRoots: [String]
    /// Entries under the extra roots, with absolute paths.
    public let extraEntries: [Entry]
    /// User path globs (`.compliance-ignore` paths and `--exclude`), trailing `/` stripped.
    public let excludedGlobs: [String]
    /// Path globs whose matches, and everything under them, are left out of searches.
    public let findPruneGlobs: [String]
    /// Directory-name globs that file searches skip.
    public let grepExcludedDirectories: [String]

    private let textCache = TextCache()

    public init(root: URL, extraRoots: [URL] = [], excludedGlobs: [String] = []) {
        let standardizedRoot = root.standardizedFileURL
        self.root = standardizedRoot
        var collected: [Entry] = []
        FileIndex.walk(standardizedRoot, prefix: "", into: &collected)
        self.entries = collected.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }

        var extras: [Entry] = []
        var extraPaths: [String] = []
        for url in extraRoots {
            let absolute = url.standardizedFileURL.path
            extraPaths.append(absolute)
            var found: [Entry] = []
            FileIndex.walk(URL(fileURLWithPath: absolute), prefix: absolute, into: &found)
            extras += found.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        }
        self.extraRoots = extraPaths
        self.extraEntries = extras

        let globs = excludedGlobs.map(FileIndex.stripTrailingSlash).filter { !$0.isEmpty }
        self.excludedGlobs = globs
        var findGlobs = FileIndex.defaultPrunedDirectories.map { "*/\($0)/*" }
        var grepDirs = FileIndex.defaultPrunedDirectories
        for glob in globs {
            findGlobs.append("*/\(glob)/*")
            findGlobs.append("\(glob)/*")
            grepDirs.append(String(glob.split(separator: "/").last ?? Substring(glob)))
        }
        self.findPruneGlobs = findGlobs
        self.grepExcludedDirectories = grepDirs
    }

    // MARK: Walking

    private static func walk(_ directory: URL, prefix: String, into out: inout [Entry]) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        for name in names {
            let url = directory.appendingPathComponent(name)
            let path = prefix.isEmpty ? name : (prefix.hasSuffix("/") ? prefix + name : prefix + "/" + name)
            let values = try? url.resourceValues(forKeys: keys)
            let isLink = values?.isSymbolicLink ?? false
            let isDirectory = !isLink && (values?.isDirectory ?? false)
            let isRegular = !isLink && (values?.isRegularFile ?? false)
            out.append(Entry(path: path, isDirectory: isDirectory, isSymlink: isLink, isRegularFile: isRegular))
            if isDirectory, !unwalkedDirectories.contains(name) {
                walk(url, prefix: path, into: &out)
            }
        }
    }

    // MARK: Path helpers

    static func stripTrailingSlash(_ path: String) -> String {
        var value = path
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value
    }

    /// The root-relative form of a printed path (`./a/b` → `a/b`, `.` → ``), or nil when it lies outside the root.
    public func relativePath(_ path: String) -> String? {
        var value = FileIndex.stripTrailingSlash(path)
        if value.hasPrefix("/") {
            let rootPath = root.path
            if value == rootPath { return "" }
            guard value.hasPrefix(rootPath + "/") else { return nil }
            value = String(value.dropFirst(rootPath.count + 1))
        }
        while value.hasPrefix("./") { value.removeFirst(2) }
        if value == "." { return "" }
        return value
    }

    /// The file URL for a printed path (relative paths resolve against the root, `~/` against the home folder).
    public func url(for path: String) -> URL {
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        if path == "~" || path.hasPrefix("~/") { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
        return root.appendingPathComponent(path)
    }

    /// How a path outside the walk is printed: `./…` inside the root, `~/…` under the home folder,
    /// else absolute. Findings hash the printed path, so `~/` keeps them the same on every machine.
    public func printedPath(for url: URL) -> String {
        let path = FileIndex.stripTrailingSlash(url.standardizedFileURL.path)
        if let relative = relativePath(path) { return relative.isEmpty ? "." : "./" + relative }
        let home = FileIndex.stripTrailingSlash(FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path)
        if path == home { return "~" }
        if home != "/", path.hasPrefix(home + "/") { return "~/" + path.dropFirst(home.count + 1) }
        return path
    }

    /// True when a printed path, after `~` expansion, `..` and symlinks are resolved, stays
    /// inside the scan root.
    public func isInsideRoot(_ path: String) -> Bool {
        let rootPath = FileIndex.stripTrailingSlash(root.resolvingSymlinksInPath().standardizedFileURL.path)
        let target = FileIndex.stripTrailingSlash(url(for: path).standardizedFileURL.resolvingSymlinksInPath().path)
        return target == rootPath || target.hasPrefix(rootPath + "/")
    }

    public func exists(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: url(for: path).path)
    }

    /// True for a regular file, following symlinks.
    public func isFile(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url(for: path).path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// True for a directory, following symlinks.
    public func isDirectory(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url(for: path).path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    // MARK: Views

    /// True when a path search skips this printed path (a pruned folder or a user path glob).
    public func isFindPruned(_ printedPath: String) -> Bool {
        findPruneGlobs.contains { globMatch($0, printedPath) }
    }

    /// True when a file search skips this printed path:
    /// one of its directories matches an excluded directory name.
    public func isGrepPruned(_ printedPath: String) -> Bool {
        let parts = printedPath.split(separator: "/").dropLast()
        return parts.contains { part in
            part != "." && part != ".." && grepExcludedDirectories.contains { globMatch($0, String(part)) }
        }
    }

    /// Every entry under a start path (the start itself excluded), with its path joined onto the start and its depth.
    /// A start that names a file yields that file at depth 0.
    public func walk(from start: String = ".") -> [(entry: Entry, printed: String, depth: Int)] {
        let cleanStart = FileIndex.stripTrailingSlash(start)
        guard let relative = relativePath(cleanStart) else {
            return walkOutside(cleanStart)
        }
        if !relative.isEmpty, let entry = entries.first(where: { $0.path == relative }), !entry.isDirectory {
            return [(entry, cleanStart, 0)]
        }
        let prefix = relative.isEmpty ? "" : relative + "/"
        let startDepth = relative.isEmpty ? 0 : relative.split(separator: "/").count
        var result: [(entry: Entry, printed: String, depth: Int)] = []
        for entry in entries where prefix.isEmpty || entry.path.hasPrefix(prefix) {
            let rest = entry.path.dropFirst(prefix.count)
            let printed = cleanStart + "/" + rest
            let depth = entry.path.split(separator: "/").count - startDepth
            result.append((entry, printed, depth))
        }
        return result
    }

    /// Paths under a start path whose file name matches any of the globs, skipping excluded paths
    /// when `pruned` is true, sorted in byte order.
    public func find(
        from start: String = ".",
        pruned: Bool = true,
        maxDepth: Int? = nil,
        type: EntryType? = nil,
        name: String? = nil,
        path pathGlob: String? = nil,
        includeExtraRoots: Bool = false
    ) -> [String] {
        var matches: [String] = []
        let candidates = walk(from: start) + (includeExtraRoots ? extraWalk() : [])
        for (entry, printed, depth) in candidates {
            if let maxDepth, depth > maxDepth { continue }
            if let type, !type.matches(entry) { continue }
            if let name, !globMatch(name, String(entry.name)) { continue }
            if let pathGlob, !globMatch(pathGlob, printed) { continue }
            if pruned, isFindPruned(printed) { continue }
            matches.append(printed)
        }
        return matches
    }

    /// The files a recursive search from `starts` reads: regular, non-symlink files
    /// whose name matches one of `includes` (all files when empty), in byte order.
    public func grepFiles(from starts: [String] = ["."], includes: [String] = [], includeExtraRoots: Bool = false) -> [String] {
        var files: [String] = []
        for start in starts {
            for (entry, printed, _) in walk(from: start) where entry.isRegularFile {
                if !includes.isEmpty, !includes.contains(where: { globMatch($0, String(entry.name)) }) { continue }
                if isGrepPruned(printed) { continue }
                files.append(printed)
            }
        }
        if includeExtraRoots {
            for (entry, printed, _) in extraWalk() where entry.isRegularFile {
                if !includes.isEmpty, !includes.contains(where: { globMatch($0, String(entry.name)) }) { continue }
                if isGrepPruned(printed) { continue }
                files.append(printed)
            }
        }
        return files
    }

    private func extraWalk() -> [(entry: Entry, printed: String, depth: Int)] {
        extraEntries.map { entry in
            let root = extraRoots.first(where: { entry.path.hasPrefix($0 + "/") }) ?? ""
            let depth = entry.path.dropFirst(root.count).split(separator: "/").count
            return (entry, entry.path, depth)
        }
    }

    /// A start outside the root (an absolute or `~/` path, such as the store assets folder): walk the disk directly.
    private func walkOutside(_ start: String) -> [(entry: Entry, printed: String, depth: Int)] {
        let diskURL = url(for: start)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: diskURL.path, isDirectory: &isDirectory) else { return [] }
        if !isDirectory.boolValue {
            return [(Entry(path: start, isDirectory: false, isSymlink: false, isRegularFile: true), start, 0)]
        }
        var found: [Entry] = []
        FileIndex.walk(diskURL, prefix: start, into: &found)
        found.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        return found.map { ($0, $0.path, $0.path.dropFirst(start.count).split(separator: "/").count) }
    }

    public enum EntryType: Sendable {
        case file
        case directory

        func matches(_ entry: Entry) -> Bool {
            switch self {
            case .file: return entry.isRegularFile
            case .directory: return entry.isDirectory
            }
        }
    }

    // MARK: Reading

    /// Raw bytes of a regular file, cached for reuse across `FileIndex` and `StaticInputs`.
    public func rawData(_ path: String) -> Data? {
        let key = url(for: path).path
        if let cached = textCache.getData(key) { return cached }
        guard let data = FileManager.default.contents(atPath: key) else { return nil }
        textCache.setData(key, data)
        return data
    }

    /// File contents decoded as UTF-8 (invalid bytes replaced), cached for every rule.
    public func text(_ path: String) -> String? {
        let key = url(for: path).path
        if let cached = textCache.get(key) { return cached }
        guard let data = rawData(path) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        textCache.set(key, text)
        return text
    }

    /// The file's lines, split at `\n` or `\r\n` (a trailing line break does not add a line).
    public func lines(_ path: String) -> [Substring]? {
        guard let text = text(path) else { return nil }
        var lines = text.lineSlices()
        if text.last?.isLineBreak == true { lines.removeLast() }
        return lines
    }

    /// Swift and Objective-C sources. JavaScript and TypeScript are not stripped: `uncomment`
    /// does not know template or regex literals, so `` `https://${host}` `` would lose its tail.
    static let sourceCodeSuffixes: Set<String> = [
        ".swift", ".m", ".mm", ".h",
    ]

    /// The file's lines with `//` / `/* */` comments and `#if DEBUG` blocks blanked out,
    /// keeping 1-to-1 line numbers with `lines(_:)` so inline `compliance:ignore` comments on the
    /// raw lines stay aligned. Other files return `lines(_:)` unchanged.
    public func codeLines(_ path: String) -> [Substring]? {
        let suffix = StaticInputs.suffix(of: path)
        guard FileIndex.sourceCodeSuffixes.contains(suffix) else { return lines(path) }
        let key = url(for: path).path
        let stripped: String
        if let cached = textCache.getCode(key) {
            stripped = cached
        } else {
            guard let raw = text(path) else { return nil }
            stripped = FileIndex.stripDebugBlocks(StaticInputs.uncomment(raw))
            textCache.setCode(key, stripped)
        }
        var result = stripped.lineSlices()
        if stripped.last?.isLineBreak == true { result.removeLast() }
        return result
    }

    /// A conditional-compilation directive: `#if`, `#ifdef`, `#ifndef`, `#elseif`, `#elif`,
    /// `#else` or `#endif` (also `# if` in C), with its condition.
    struct Directive: Equatable {
        enum Kind: Equatable { case open, alternative, otherwise, close }
        let kind: Kind
        /// For `.open` and `.alternative`: only compiled in DEBUG builds (`DEBUG`, `(DEBUG)`,
        /// `defined(DEBUG)`, `#ifdef DEBUG`). `DEBUG || X` is not: it also ships.
        let debugOnly: Bool
        /// For `.open`: only compiled outside DEBUG builds (`!DEBUG`, `!defined(DEBUG)`, `#ifndef DEBUG`).
        let releaseOnly: Bool

        static func parse(_ trimmed: String) -> Directive? {
            guard trimmed.hasPrefix("#") else { return nil }
            let body = trimmed.dropFirst().drop { $0 == " " || $0 == "\t" }
            let word = String(body.prefix { $0.isLetter })
            var condition = String(body.dropFirst(word.count))
            for marker in ["//", "/*"] {
                if let range = condition.range(of: marker) { condition = String(condition[..<range.lowerBound]) }
            }
            let compact = condition.filter { !$0.isWhitespace }
            let isDebug = ["DEBUG", "(DEBUG)", "defined(DEBUG)", "(defined(DEBUG))", "definedDEBUG"].contains(compact)
            let isNotDebug = ["!DEBUG", "!(DEBUG)", "!defined(DEBUG)", "!(defined(DEBUG))", "!definedDEBUG"].contains(compact)
            switch word {
            case "if": return Directive(kind: .open, debugOnly: isDebug, releaseOnly: isNotDebug)
            case "ifdef": return Directive(kind: .open, debugOnly: compact == "DEBUG", releaseOnly: false)
            case "ifndef": return Directive(kind: .open, debugOnly: false, releaseOnly: compact == "DEBUG")
            case "elseif", "elif": return Directive(kind: .alternative, debugOnly: isDebug, releaseOnly: false)
            case "else": return Directive(kind: .otherwise, debugOnly: false, releaseOnly: false)
            case "endif": return Directive(kind: .close, debugOnly: false, releaseOnly: false)
            default: return nil
            }
        }
    }

    /// Blanks out lines that only DEBUG builds compile: `#if DEBUG` / `#ifdef DEBUG` branches,
    /// and every branch after the first of `#if !DEBUG` / `#ifndef DEBUG`. Other conditions are
    /// tracked only so that their `#endif` closes the right block. Line counts and numbers are kept.
    static func stripDebugBlocks(_ text: String) -> String {
        struct Frame {
            /// The current branch is compiled only in DEBUG builds.
            var suppressCurrent: Bool
            /// The block opened with `!DEBUG`, so every later branch is DEBUG-only.
            let releaseFirst: Bool
        }
        let hadTrailingBreak = text.last?.isLineBreak == true
        var rawLines = text.lineSlices()
        if hadTrailingBreak { rawLines.removeLast() }

        var stack: [Frame] = []
        var out: [String] = []
        out.reserveCapacity(rawLines.count)

        for slice in rawLines {
            let line = String(slice)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let directive = Directive.parse(trimmed) else {
                out.append(stack.contains(where: \.suppressCurrent) ? "" : line)
                continue
            }
            switch directive.kind {
            case .open:
                let outerSuppressed = stack.contains(where: \.suppressCurrent)
                stack.append(Frame(suppressCurrent: directive.debugOnly, releaseFirst: directive.releaseOnly))
                out.append(outerSuppressed ? "" : line)
            case .alternative, .otherwise:
                if let frame = stack.last {
                    stack[stack.count - 1].suppressCurrent = frame.releaseFirst || directive.debugOnly
                }
                out.append(stack.dropLast().contains(where: \.suppressCurrent) ? "" : line)
            case .close:
                if !stack.isEmpty { stack.removeLast() }
                out.append(stack.contains(where: \.suppressCurrent) ? "" : line)
            }
        }
        let joined = out.joined(separator: "\n")
        return hadTrailingBreak ? joined + "\n" : joined
    }
}

/// A lock-protected cache; rules read files concurrently.
private final class TextCache: @unchecked Sendable {
    private let lock = NSLock()
    private var dataStorage: [String: Data] = [:]
    private var storage: [String: String] = [:]
    private var codeStorage: [String: String] = [:]

    func getData(_ key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return dataStorage[key]
    }

    func setData(_ key: String, _ value: Data) {
        lock.lock()
        defer { lock.unlock() }
        dataStorage[key] = value
    }

    func get(_ key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func set(_ key: String, _ value: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = value
    }

    func getCode(_ key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return codeStorage[key]
    }

    func setCode(_ key: String, _ value: String) {
        lock.lock()
        defer { lock.unlock() }
        codeStorage[key] = value
    }
}

extension Character {
    /// `\n` or `\r\n`. Swift reads `\r\n` as one `Character`, so comparing with `"\n"` alone
    /// misses Windows line endings.
    var isLineBreak: Bool { self == "\n" || self == "\r\n" }
}

extension StringProtocol {
    /// The text split at every `\n` or `\r\n`, empty lines kept.
    func lineSlices() -> [SubSequence] {
        split(omittingEmptySubsequences: false, whereSeparator: \.isLineBreak)
    }
}
