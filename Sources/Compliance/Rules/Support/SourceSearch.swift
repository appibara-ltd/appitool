import Foundation

/// A pattern the checks search with: a regex literal (`#/…/#`) or a pattern assembled at run
/// time with `SourceSearch.pattern(_:)`. Plain strings do not conform, so a string can never be
/// matched by accident as literal text.
public protocol SearchPattern {
    /// The regex with the matching options every check uses applied.
    func compiled(ignoreCase: Bool) -> CompiledPattern
}

/// A regex ready to match: simple (ASCII-style) word boundaries, so `\bUIWebView\b` matches in
/// `UIWebView.load(…)`, and Unicode scalar semantics, so `.` and `[^;]` step over one scalar
/// at a time instead of a whole grapheme cluster.
///
/// Compile a pattern once with `compiled(ignoreCase:)` before matching it against many lines.
public struct CompiledPattern: SearchPattern, @unchecked Sendable {
    let regex: Regex<AnyRegexOutput>
    let ignoreCase: Bool

    init(_ regex: Regex<AnyRegexOutput>, ignoreCase: Bool) {
        self.regex = regex
            .wordBoundaryKind(.simple)
            .matchingSemantics(.unicodeScalar)
            .ignoresCase(ignoreCase)
        self.ignoreCase = ignoreCase
    }

    public func compiled(ignoreCase: Bool) -> CompiledPattern {
        assert(ignoreCase == self.ignoreCase, "the pattern was compiled with ignoreCase: \(self.ignoreCase)")
        return self
    }
}

extension Regex: SearchPattern {
    public func compiled(ignoreCase: Bool) -> CompiledPattern {
        CompiledPattern(Regex<AnyRegexOutput>(self), ignoreCase: ignoreCase)
    }
}

/// A pattern built from a string at run time (one that interpolates other patterns or values).
/// An invalid pattern never matches.
public struct DynamicPattern: SearchPattern, Sendable {
    public let source: String

    public func compiled(ignoreCase: Bool) -> CompiledPattern {
        SourceSearch.cache.compiled(source, ignoreCase: ignoreCase)
    }
}

/// Regex searches over text and over the files of the scanned repository.
///
/// File searches read a file line by line (lines end at `\n` or `\r\n`), so a pattern never
/// spans two lines; whole-text searches see the text as one string, where `(?m)` makes `^` and
/// `$` match at line breaks.
public enum SourceSearch {
    public struct Hit: Sendable, Equatable {
        public let file: String
        /// 1-based line number.
        public let line: Int
        public let text: String

        /// `file:line:text`, the form evidence lines are printed in.
        public var formatted: String { "\(file):\(line):\(text)" }
    }

    static let cache = PatternCache()

    /// A pattern assembled at run time.
    public static func pattern(_ source: String) -> DynamicPattern {
        DynamicPattern(source: source)
    }

    /// `text` with every regex metacharacter escaped, for embedding a literal in a pattern.
    public static func escape(_ text: String) -> String {
        NSRegularExpression.escapedPattern(for: text)
    }

    // MARK: Text

    /// True when `pattern` matches anywhere in `text`.
    public static func matches(_ pattern: any SearchPattern, in text: some StringProtocol, ignoreCase: Bool = false) -> Bool {
        Substring(text).contains(pattern.compiled(ignoreCase: ignoreCase).regex)
    }

    /// True when `pattern` matches all of `text`.
    public static func wholeMatch(_ pattern: any SearchPattern, _ text: some StringProtocol, ignoreCase: Bool = false) -> Bool {
        (try? pattern.compiled(ignoreCase: ignoreCase).regex.wholeMatch(in: String(text))) != nil
    }

    /// The text of the first match.
    public static func firstMatch(_ pattern: any SearchPattern, in text: some StringProtocol, ignoreCase: Bool = false) -> String? {
        Substring(text).firstMatch(of: pattern.compiled(ignoreCase: ignoreCase).regex).map { String($0.output[0].substring ?? "") }
    }

    /// The range of the first match, in `text`'s own indices.
    public static func firstMatchRange(_ pattern: any SearchPattern, in text: Substring, ignoreCase: Bool = false) -> Range<Substring.Index>? {
        text.firstMatch(of: pattern.compiled(ignoreCase: ignoreCase).regex)?.range
    }

    /// The text of every non-overlapping match.
    public static func allMatches(_ pattern: any SearchPattern, in text: some StringProtocol, ignoreCase: Bool = false) -> [String] {
        let substring = Substring(text)
        return substring.matches(of: pattern.compiled(ignoreCase: ignoreCase).regex).map { String(substring[$0.range]) }
    }

    /// The number of non-overlapping matches.
    public static func matchCount(_ pattern: any SearchPattern, in text: some StringProtocol, ignoreCase: Bool = false) -> Int {
        Substring(text).matches(of: pattern.compiled(ignoreCase: ignoreCase).regex).count
    }

    /// The capture groups of every match ("" for a group that did not take part).
    public static func groups(_ pattern: any SearchPattern, in text: some StringProtocol, ignoreCase: Bool = false) -> [[String]] {
        Substring(text).matches(of: pattern.compiled(ignoreCase: ignoreCase).regex).map { match in
            (1..<max(match.output.count, 1)).map { match.output[$0].substring.map(String.init) ?? "" }
        }
    }

    // MARK: Files

    /// True when a file holds a NUL byte, the usual test for a binary file.
    public static func isBinary(_ files: FileIndex, _ path: String) -> Bool {
        files.text(path)?.contains("\u{0}") ?? false
    }

    /// The lines of one file that match (or, with `invert`, do not match) `pattern`.
    public static func hits(_ pattern: any SearchPattern, file path: String, files: FileIndex, ignoreCase: Bool = false, skipBinary: Bool = false, invert: Bool = false, codeOnly: Bool = false) -> [Hit] {
        guard let lines = codeOnly ? files.codeLines(path) : files.lines(path) else { return [] }
        if skipBinary, isBinary(files, path) { return [] }
        let regex = pattern.compiled(ignoreCase: ignoreCase).regex
        var result: [Hit] = []
        for (index, line) in lines.enumerated() where line.contains(regex) != invert {
            result.append(Hit(file: path, line: index + 1, text: String(line)))
        }
        return result
    }

    /// Every matching line of `paths`, files in the order given.
    public static func hits(_ pattern: any SearchPattern, in paths: [String], files: FileIndex, ignoreCase: Bool = false, skipBinary: Bool = false, codeOnly: Bool = false) -> [Hit] {
        let compiled = pattern.compiled(ignoreCase: ignoreCase)
        return paths.flatMap { hits(compiled, file: $0, files: files, ignoreCase: ignoreCase, skipBinary: skipBinary, codeOnly: codeOnly) }
    }

    /// True when any line of the file matches.
    public static func fileContains(_ pattern: any SearchPattern, file path: String, files: FileIndex, ignoreCase: Bool = false, codeOnly: Bool = false) -> Bool {
        guard let lines = codeOnly ? files.codeLines(path) : files.lines(path) else { return false }
        let regex = pattern.compiled(ignoreCase: ignoreCase).regex
        return lines.contains { $0.contains(regex) }
    }

    /// The number of matching lines (0 when the file cannot be read).
    public static func lineCount(_ pattern: any SearchPattern, file path: String, files: FileIndex, ignoreCase: Bool = false, codeOnly: Bool = false) -> Int {
        hits(pattern, file: path, files: files, ignoreCase: ignoreCase, codeOnly: codeOnly).count
    }

    /// True when any line of the file contains `literal`.
    public static func fileContainsLiteral(_ literal: String, file path: String, files: FileIndex) -> Bool {
        guard let lines = files.lines(path) else { return false }
        return lines.contains { $0.contains(literal) }
    }

    /// The files of `paths` with at least one matching line, in the order given.
    public static func filesMatching(_ pattern: any SearchPattern, in paths: [String], files: FileIndex, ignoreCase: Bool = false, skipBinary: Bool = false, codeOnly: Bool = false) -> [String] {
        let compiled = pattern.compiled(ignoreCase: ignoreCase)
        return paths.filter { path in
            if skipBinary, isBinary(files, path) { return false }
            return fileContains(compiled, file: path, files: files, ignoreCase: ignoreCase, codeOnly: codeOnly)
        }
    }
}

/// Run-time patterns, compiled once; rules run concurrently.
final class PatternCache: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: CompiledPattern] = [:]

    func compiled(_ source: String, ignoreCase: Bool) -> CompiledPattern {
        let key = (ignoreCase ? "i:" : "s:") + source
        lock.lock()
        defer { lock.unlock() }
        if let cached = storage[key] { return cached }
        // `(?!)` never matches: an invalid pattern finds nothing instead of stopping the scan.
        let regex = (try? Regex<AnyRegexOutput>(source)) ?? (try! Regex<AnyRegexOutput>("(?!)"))
        let compiled = CompiledPattern(regex, ignoreCase: ignoreCase)
        storage[key] = compiled
        return compiled
    }
}
