import Foundation

/// A gitleaks report of the repository's whole git history (`--gitleaks-report`), read as
/// `gitleaks git --redact=100 --report-format json` writes it: a JSON list with one object per leak.
///
/// From each leak only the rule, the file, the commit (cut to 7 characters), the date and the name
/// of the variable or key the credential was assigned to are kept. The name is taken from the start
/// of `Match` (`NAME=…`, `name: …`, `"name": …`) and nothing after it is read; `Secret`,
/// `Fingerprint` and every other field are never read, so no credential value reaches the report,
/// even when the scan was run without `--redact`.
///
/// appitool leaves nothing out on its own: the project lists what is not a secret (public client
/// keys, lock files) under `historyIgnore` in `.compliance.json`.
public enum HistoryReport {
    /// One leak, as far as it is kept.
    public struct Leak: Sendable, Equatable {
        /// The gitleaks rule, lowercased; `unknown` when the report's value is not a plain rule id.
        public var rule: String
        /// The file the leak was found in, as the report spells it.
        public var path: String
        /// The commit's first 7 characters, lowercased.
        public var commit: String
        /// The commit date as the report gives it, at most 40 characters. Read for later use; not reported.
        public var date: String
        /// The variable or key the credential was assigned to, when `Match` starts with one.
        public var variable: String?

        public init(rule: String, path: String, commit: String, date: String = "", variable: String? = nil) {
            self.rule = rule
            self.path = path
            self.commit = commit
            self.date = date
            self.variable = variable
        }
    }

    /// What reading the report found.
    public struct Read: Sendable, Equatable {
        /// False when the report could not be used; `reason` says why.
        public var searched: Bool
        /// A fixed sentence. The content of a bad file never reaches it.
        public var reason: String?
        /// The leaks, deduplicated by rule, file and commit, in the report's order.
        public var leaks: [Leak]
        /// Entries that could not be used (no usable file or commit, an over-long path). Not reported.
        public var skipped: Int
        /// Leaks left out by `historyIgnore`.
        public var ignored: Int

        public static func notSearched(_ reason: String) -> Read {
            Read(searched: false, reason: reason, leaks: [], skipped: 0, ignored: 0)
        }

        /// The number of distinct files the leaks are in.
        public var fileCount: Int { Set(leaks.map(\.path)).count }
    }

    /// The most leaks listed under the finding; the message counts the rest.
    public static let maxListed = 30
    /// Larger reports are not read.
    public static let maxBytes = 20 * 1024 * 1024
    /// Longer paths are not kept.
    public static let maxPathLength = 500

    /// The fixed reasons a report was not used.
    public enum Reason {
        public static let unreadable = "The history report could not be read."
        public static let tooBig = "The history report was over 20 MB."
        public static let notJSON = "The history report was not valid JSON."
        public static let notList = "The history report was not a list of leaks."
        public static let nothingReadable = "The history report held no entry with a file and a commit."
    }

    /// What the project says is not a secret (`historyIgnore` in `.compliance.json`). Each list holds
    /// shell-style globs (`*`, `?`, `[…]`); a leak matching any entry of any list is left out.
    public struct Ignore: Sendable, Equatable {
        /// The variable or key name the credential was assigned to, e.g. `EXPO_PUBLIC_*`.
        public var variables: [String]
        /// The file, matched against the whole path and its last component, e.g. `*.lock`.
        public var paths: [String]
        /// The gitleaks rule id, e.g. `gcp-api-key`.
        public var rules: [String]

        public init(variables: [String] = [], paths: [String] = [], rules: [String] = []) {
            self.variables = variables
            self.paths = paths
            self.rules = rules
        }

        public var isEmpty: Bool { variables.isEmpty && paths.isEmpty && rules.isEmpty }

        public func matches(_ leak: Leak) -> Bool {
            if let variable = leak.variable, variables.contains(where: { globMatch($0, variable) }) { return true }
            let name = leak.path.split(separator: "/").last.map(String.init) ?? leak.path
            if paths.contains(where: { globMatch($0, leak.path) || globMatch($0, name) }) { return true }
            return rules.contains { globMatch($0, leak.rule) }
        }

        /// `historyIgnore` from the config, with a notice for each entry that is not a list of text.
        public static func from(_ config: PrecheckConfig) -> (ignore: Ignore, notices: [String]) {
            var ignore = Ignore()
            var notices: [String] = []
            guard let block = config.lookup(["historyIgnore"]), block != .null else { return (ignore, notices) }
            func list(_ key: String) -> [String] {
                guard let value = block[key], value != .null else { return [] }
                guard let items = value.arrayValue else {
                    notices.append("\(config.displayName): ignored historyIgnore.\(key); expected a list of patterns")
                    return []
                }
                var patterns: [String] = []
                for item in items {
                    if case .string(let text) = item, !text.isEmpty { patterns.append(text) } else {
                        notices.append("\(config.displayName): ignored an entry of historyIgnore.\(key) that is not a pattern")
                    }
                }
                return patterns
            }
            ignore.variables = list("variables")
            ignore.paths = list("paths")
            ignore.rules = list("rules")
            return (ignore, notices)
        }
    }

    static let fix = "Rotate each credential where it was issued, then remove it from the repository's history (git filter-repo or BFG) and force-push the new history."

    /// Reads the report at `url`, leaving out what `ignore` matches. `maxBytes` is lowered only by tests.
    public static func read(_ url: URL, ignore: Ignore = Ignore(), maxBytes: Int = maxBytes) -> Read {
        let data: Data
        do {
            let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
            if size > maxBytes { return .notSearched(Reason.tooBig) }
            data = try Data(contentsOf: url)
        } catch {
            return .notSearched(Reason.unreadable)
        }
        if data.count > maxBytes { return .notSearched(Reason.tooBig) }
        return parse(data, ignore: ignore)
    }

    /// Reads a report's bytes. A list that is not empty but has no usable entry was not searched; a
    /// list with some usable entries was, and the unusable ones are only counted.
    public static func parse(_ data: Data, ignore: Ignore = Ignore()) -> Read {
        guard let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return .notSearched(Reason.notJSON)
        }
        guard let list = parsed as? [Any] else { return .notSearched(Reason.notList) }
        var seen: Set<String> = []
        var leaks: [Leak] = []
        var skipped = 0
        var ignored = 0
        for raw in list {
            guard let leak = leak(raw) else {
                skipped += 1
                continue
            }
            if ignore.matches(leak) {
                ignored += 1
                continue
            }
            let key = "\(leak.rule)\u{0}\(leak.path)\u{0}\(leak.commit)"
            guard seen.insert(key).inserted else { continue }
            leaks.append(leak)
        }
        if !list.isEmpty, leaks.isEmpty, ignored == 0 { return .notSearched(Reason.nothingReadable) }
        return Read(searched: true, reason: nil, leaks: leaks, skipped: skipped, ignored: ignored)
    }

    static func leak(_ raw: Any) -> Leak? {
        guard let object = raw as? [String: Any],
              let path = object["File"] as? String, !path.isEmpty, path.count <= maxPathLength,
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let commit = (object["Commit"] as? String)?.lowercased(),
              (7...40).contains(commit.count), commit.allSatisfy(\.isHexDigit)
        else { return nil }
        let rule = (object["RuleID"] as? String)?.lowercased() ?? ""
        let plainRule = (1...64).contains(rule.count) && rule.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        let date = (object["Date"] as? String) ?? ""
        return Leak(rule: plainRule ? rule : "unknown", path: path, commit: String(commit.prefix(7)), date: String(date.prefix(40)),
                    variable: (object["Match"] as? String).flatMap(variableName))
    }

    /// The name a match starts with, before its `=` or `:`: `export NAME=`, `NAME =`, `name:`,
    /// `"name":`. Only those leading characters are looked at; nil when the match starts any other way.
    static func variableName(_ match: String) -> String? {
        var rest = Substring(match.prefix(200))
        rest = rest.drop { $0 == " " || $0 == "\t" }
        if rest.hasPrefix("export ") { rest = rest.dropFirst(7).drop { $0 == " " } }
        let quote = rest.first.flatMap { $0 == "\"" || $0 == "'" ? $0 : nil }
        if quote != nil { rest = rest.dropFirst() }
        guard let first = rest.first, first.isASCII, first.isLetter || first == "_" else { return nil }
        let name = rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-") }
        guard name.count <= 100 else { return nil }
        var after = rest.dropFirst(name.count)
        if let quote {
            guard after.first == quote else { return nil }
            after = after.dropFirst()
        }
        after = after.drop { $0 == " " || $0 == "\t" }
        guard let separator = after.first, separator == "=" || separator == ":" else { return nil }
        return String(name)
    }

    static let title = "1.6 Credentials in history"

    /// The finding for one read: a WARN listing the leaks, a PASS when the history is clean, or a
    /// SKIP with the reason when the report could not be used.
    static func finding(_ read: Read, context: ScanContext) -> Finding {
        var out = RuleOutput(rule: RuleID.credentialsInHistory.rawValue, context: context)
        guard read.searched else {
            out.skip("\(title) — not checked: \(read.reason ?? Reason.unreadable)")
            return out.findings[0]
        }
        guard !read.leaks.isEmpty else {
            out.pass("\(title) — no credential was found in the repository's history.")
            return out.findings[0]
        }
        let count = read.leaks.count
        let files = read.fileCount
        var message = "\(title) — \(count) \(count == 1 ? "credential was" : "credentials were") found in \(files) \(files == 1 ? "file" : "files") of the repository's history. Rotate each one, then remove it from the history."
        if count > maxListed { message += " The first \(maxListed) are listed, and \(count - maxListed) more." }
        out.warn(message)
        var lines = read.leaks.prefix(maxListed).map { "\($0.path) @\($0.commit) (\($0.rule))" }
        lines.append("Fix: \(fix)")
        out.detail(lines.joined(separator: "\n"))
        var finding = out.findings[0]
        finding.armed = true
        return finding
    }

    /// The `history` block of the JSON report.
    static func json(_ read: Read) -> JSONValue {
        .object([
            JSONMember("searched", .bool(read.searched)),
            JSONMember("reason", read.reason.map(JSONValue.string) ?? .null),
            JSONMember("leaks", .int(read.leaks.count)),
            JSONMember("files", .int(read.fileCount)),
            JSONMember("ignored", .int(read.ignored)),
        ])
    }

    /// The line the Markdown report shows under the verdict.
    static func line(_ read: Read) -> String {
        guard read.searched else { return "Git history: not searched. \(read.reason ?? Reason.unreadable)" }
        let left = read.ignored > 0 ? " \(read.ignored) left out by historyIgnore." : ""
        if read.leaks.isEmpty { return "Git history: searched, no credential found.\(left)" }
        return "Git history: searched, \(read.leaks.count) credential(s) found in \(read.fileCount) file(s).\(left)"
    }
}
