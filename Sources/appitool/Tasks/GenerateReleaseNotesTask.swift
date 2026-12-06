import Foundation

/// A task that generates formatted Markdown or plain-text release notes from git commits between two tags or revisions.
public struct GenerateReleaseNotesTask: Task, Sendable {
    public struct Input: Sendable {
        /// Starting tag or commit reference (exclusive).
        public let from: String?
        /// Ending tag or commit reference (inclusive). Defaults to `HEAD` when `from` or auto-tag detection is used.
        public let to: String?
        /// Working directory of the git repository.
        public let workingDirectory: String?
        /// Optional path to write the generated release notes file.
        public let outputPath: String?
        /// Automatically resolve the latest matching tag at or before `to` (or `HEAD`) when `from` is omitted.
        public let autoDetectLatestTag: Bool
        /// Optional prefix to filter tags when `autoDetectLatestTag` is enabled (e.g. `v`, `ios-v`, `android-`).
        public let tagPrefix: String?
        /// Optional tag glob patterns to exclude when `autoDetectLatestTag` is enabled (e.g. `*_adhoc`).
        public let excludeTagPatterns: [String]
        /// Maximum number of recent commits to include when `from` is omitted and no Git tag is found.
        public let fallbackMaxCommits: Int?
        /// Format output as clean plain text (without Markdown headings, bold markers, or URL links) for store uploads.
        public let plainText: Bool
        /// Whether to append commit hash / web link suffixes. Defaults to `!plainText`.
        public let includeCommitLinks: Bool?
        /// Optional maximum character length; truncates cleanly at line boundaries when exceeded.
        public let maxLength: Int?
        /// Append a `**Full Changelog**` compare link (Markdown only) when the range starts at a tag or
        /// `from` and `remote.origin.url` resolves to a web host. Never truncated by `maxLength`.
        public let compareLink: Bool

        public init(
            from: String? = nil,
            to: String? = nil,
            workingDirectory: String? = nil,
            outputPath: String? = nil,
            autoDetectLatestTag: Bool = true,
            tagPrefix: String? = nil,
            excludeTagPatterns: [String] = [],
            fallbackMaxCommits: Int? = 20,
            plainText: Bool = false,
            includeCommitLinks: Bool? = nil,
            maxLength: Int? = nil,
            compareLink: Bool = false
        ) {
            self.from = from
            self.to = to
            self.workingDirectory = workingDirectory
            self.outputPath = outputPath
            self.autoDetectLatestTag = autoDetectLatestTag
            self.tagPrefix = tagPrefix
            self.excludeTagPatterns = excludeTagPatterns
            self.fallbackMaxCommits = fallbackMaxCommits
            self.plainText = plainText
            self.includeCommitLinks = includeCommitLinks
            self.maxLength = maxLength
            self.compareLink = compareLink
        }
    }

    public enum ReleaseNotesError: LocalizedError, Sendable {
        case gitExecutionFailed(exitCode: Int32, message: String)
        case emptyCommitHistory
        case fileWriteFailed(path: String, error: String)

        public var errorDescription: String? {
            switch self {
            case .gitExecutionFailed(let exitCode, let message):
                return "git log failed with exit code \(exitCode): \(message)"
            case .emptyCommitHistory:
                return "No commits found for the specified range."
            case .fileWriteFailed(let path, let error):
                return "Failed to write release notes to \(path): \(error)"
            }
        }
    }

    public enum Source: Sendable, Equatable {
        case explicitFrom(String)
        case tag(String)
        case fallback(limit: Int?)
        case explicitToOnly(String)
        case fullHistory
    }

    public struct Output: Sendable, Equatable {
        public let notes: String
        public let source: Source

        public init(notes: String, source: Source) {
            self.notes = notes
            self.source = source
        }
    }

    public init() {}

    @discardableResult
    public func run(_ input: Input) async throws -> Output {
        let shouldIncludeLinks = input.includeCommitLinks ?? !input.plainText
        let wantsCompareLink = input.compareLink && !input.plainText
        let repositoryURL = (shouldIncludeLinks || wantsCompareLink)
            ? await Self.resolveWebRepositoryURL(workingDirectory: input.workingDirectory)
            : nil
        let commitBaseURL = shouldIncludeLinks ? repositoryURL.map { "\($0)/commit" } : nil

        // Fields: short hash, subject, body (for BREAKING CHANGE footers); records end with RS.
        var args = ["--no-pager", "log", "--no-merges", "--pretty=format:%h%x1f%s%x1f%b%x1e"]
        let explicitTo = input.to.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let targetRef = explicitTo ?? "HEAD"
        let source: Source

        if let from = input.from?.trimmingCharacters(in: .whitespacesAndNewlines), !from.isEmpty {
            args.append("\(from)..\(targetRef)")
            source = .explicitFrom(from)
        } else if input.autoDetectLatestTag {
            let matchArgs = Self.describeMatchArguments(tagPrefix: input.tagPrefix, excludeTagPatterns: input.excludeTagPatterns)
            // An explicit `to` that is itself a matching tag (e.g. `--to v1.2.0`) is a release: its notes
            // start at the previous matching tag. Without `to`, HEAD on a tag still means "nothing new".
            var tagSearchRef = targetRef
            if explicitTo != nil,
               await Self.isExactlyTagged(targetRef, matchArgs: matchArgs, workingDirectory: input.workingDirectory) {
                tagSearchRef = "\(targetRef)^"
            }
            if let latestTag = await Self.resolveLatestTag(
                for: tagSearchRef,
                matchArgs: matchArgs,
                workingDirectory: input.workingDirectory
            ) {
                args.append("\(latestTag)..\(targetRef)")
                source = .tag(latestTag)
            } else {
                let appliedLimit: Int? = (input.fallbackMaxCommits ?? 0) > 0 ? input.fallbackMaxCommits : nil
                if let maxCommits = appliedLimit {
                    args.append(contentsOf: ["-n", String(maxCommits)])
                }
                args.append(targetRef)
                source = .fallback(limit: appliedLimit)
            }
        } else if let to = input.to, !to.isEmpty {
            args.append(to)
            source = .explicitToOnly(to)
        } else {
            source = .fullHistory
        }

        let gitResult = try await Self.runGit(arguments: args, workingDirectory: input.workingDirectory)
        guard gitResult.exitCode == 0 else {
            let errorMsg = gitResult.stderr.isEmpty ? "Unknown git error" : gitResult.stderr
            throw ReleaseNotesError.gitExecutionFailed(exitCode: gitResult.exitCode, message: errorMsg)
        }

        let records = gitResult.stdout.components(separatedBy: "\u{1e}")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var breaking = CategoryBucket()
        var features = CategoryBucket()
        var bugFixes = CategoryBucket()
        var performance = CategoryBucket()
        var documentation = CategoryBucket()
        var others = CategoryBucket()

        for record in records {
            let fields = record.components(separatedBy: "\u{1f}")
            guard fields.count >= 2 else { continue }
            let hash = fields[0].trimmingCharacters(in: .whitespaces)
            let subject = fields[1].trimmingCharacters(in: .whitespaces)
            let body = fields.count > 2 ? fields[2] : ""

            let commit = Self.parseCommit(subject)
            let isBreaking = commit.breaking || Self.hasBreakingFooter(body)

            let fullDescription: String
            if shouldIncludeLinks {
                let hashFormatted = commitBaseURL.map { "([\(hash)](\($0)/\(hash)))" } ?? "(\(hash))"
                fullDescription = "\(commit.description) \(hashFormatted)"
            } else {
                fullDescription = commit.description
            }

            if isBreaking {
                breaking.add(scope: commit.scope, description: fullDescription)
                continue
            }
            switch commit.type {
            case "feat": features.add(scope: commit.scope, description: fullDescription)
            case "fix": bugFixes.add(scope: commit.scope, description: fullDescription)
            case "perf": performance.add(scope: commit.scope, description: fullDescription)
            case "docs": documentation.add(scope: commit.scope, description: fullDescription)
            default: others.add(scope: commit.scope, description: fullDescription)
            }
        }

        var sections: [String] = []
        let categoryDefinitions: [(bucket: CategoryBucket, title: String)] = [
            (breaking, "⚠️ Breaking Changes"),
            (features, "🚀 Features"),
            (bugFixes, "🐛 Bug Fixes"),
            (performance, "⚡ Performance"),
            (documentation, "📝 Documentation"),
            (others, "🔧 Other Changes"),
        ]

        for category in categoryDefinitions {
            let title = input.plainText ? category.title : "### \(category.title)"
            if let rendered = category.bucket.render(title: title, plainText: input.plainText) {
                sections.append(rendered)
            }
        }

        var formattedNotes = sections.joined(separator: "\n\n")
        if let maxLength = input.maxLength {
            formattedNotes = Self.truncate(formattedNotes, maxLength: maxLength)
        }

        if wantsCompareLink, !formattedNotes.isEmpty, let repositoryURL {
            let startRef: String? = switch source {
            case .explicitFrom(let ref), .tag(let ref): ref
            default: nil
            }
            if let startRef {
                var endRef = targetRef
                if let explicitTo {
                    endRef = explicitTo
                } else if let hash = await Self.shortHash(of: targetRef, workingDirectory: input.workingDirectory) {
                    endRef = hash
                }
                formattedNotes += "\n\n**Full Changelog**: \(repositoryURL)/compare/\(startRef)...\(endRef)"
            }
        }

        if let outputPath = input.outputPath {
            let fileURL: URL
            if outputPath.hasPrefix("/") {
                fileURL = URL(fileURLWithPath: outputPath)
            } else {
                let baseDir = input.workingDirectory ?? FileManager.default.currentDirectoryPath
                fileURL = URL(fileURLWithPath: baseDir).appendingPathComponent(outputPath)
            }

            do {
                // Files end with a newline, so text appended to them starts on its own line.
                try (formattedNotes.isEmpty ? "" : formattedNotes + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
            } catch {
                throw ReleaseNotesError.fileWriteFailed(path: fileURL.path, error: error.localizedDescription)
            }
        }

        return Output(notes: formattedNotes, source: source)
    }

    // MARK: - Git Helpers

    private static func runGit(
        arguments: [String],
        workingDirectory: String?
    ) async throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let result = try await ProcessRunner.git(arguments, in: workingDirectory)
        return (
            result.exitCode,
            result.stdout,
            result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// `git describe` `--match` / `--exclude` arguments for the tag prefix and exclude patterns.
    private static func describeMatchArguments(tagPrefix: String?, excludeTagPatterns: [String]) -> [String] {
        var matchArgs: [String] = []
        if let rawPrefix = tagPrefix?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPrefix.isEmpty {
            let glob = rawPrefix.hasSuffix("*") ? rawPrefix : "\(rawPrefix)*"
            matchArgs.append(contentsOf: ["--match", glob])
        }
        for rawPattern in excludeTagPatterns {
            let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pattern.isEmpty {
                matchArgs.append(contentsOf: ["--exclude", pattern])
            }
        }
        return matchArgs
    }

    /// Whether `ref` itself carries a tag matching `matchArgs`.
    private static func isExactlyTagged(_ ref: String, matchArgs: [String], workingDirectory: String?) async -> Bool {
        let result = try? await runGit(arguments: ["describe", "--tags", "--exact-match"] + matchArgs + [ref], workingDirectory: workingDirectory)
        return result?.exitCode == 0
    }

    private static func shortHash(of ref: String, workingDirectory: String?) async -> String? {
        guard let result = try? await runGit(arguments: ["rev-parse", "--short", ref], workingDirectory: workingDirectory),
              result.exitCode == 0 else { return nil }
        let hash = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return hash.isEmpty ? nil : hash
    }

    /// Resolves the latest tag matching `matchArgs` at or before `targetRef`.
    /// If `targetRef` itself sits on a matching tag, that tag is returned so `<tag>..<targetRef>` yields no commits.
    private static func resolveLatestTag(
        for targetRef: String,
        matchArgs: [String],
        workingDirectory: String?
    ) async -> String? {
        guard let latest = try? await runGit(
            arguments: ["describe", "--tags", "--abbrev=0"] + matchArgs + [targetRef],
            workingDirectory: workingDirectory
        ), latest.exitCode == 0 else {
            return nil
        }

        let tag = latest.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return tag.isEmpty ? nil : tag
    }

    // MARK: - Remote URL Resolution

    /// Web URL of `remote.origin.url` (e.g. `https://github.com/owner/repo`), nil for local or unknown remotes.
    private static func resolveWebRepositoryURL(workingDirectory: String?) async -> String? {
        guard let result = try? await runGit(arguments: ["config", "--get", "remote.origin.url"], workingDirectory: workingDirectory),
              result.exitCode == 0 else {
            return nil
        }

        var raw = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        if raw.hasSuffix(".git") {
            raw = String(raw.dropLast(4))
        }

        if raw.hasPrefix("git@") {
            let withoutPrefix = String(raw.dropFirst(4))
            if let colonIndex = withoutPrefix.firstIndex(of: ":") {
                let host = String(withoutPrefix[..<colonIndex])
                let path = String(withoutPrefix[withoutPrefix.index(after: colonIndex)...])
                return "https://\(host)/\(path)"
            }
        }

        if raw.hasPrefix("ssh://git@") {
            let withoutPrefix = String(raw.dropFirst("ssh://git@".count))
            return "https://\(withoutPrefix)"
        }

        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return raw
        }

        return nil
    }

    // MARK: - Formatting & Truncation

    private static func truncate(_ text: String, maxLength: Int) -> String {
        guard maxLength > 0 else { return "" }
        guard text.count > maxLength else { return text }
        guard maxLength > 3 else { return String(text.prefix(maxLength)) }

        let suffix = "\n..."
        let lines = text.components(separatedBy: .newlines)
        var kept: [String] = []
        var currentLength = 0

        for line in lines {
            let separatorCost = kept.isEmpty ? 0 : 1
            let nextLength = currentLength + separatorCost + line.count
            if nextLength + suffix.count <= maxLength {
                kept.append(line)
                currentLength = nextLength
            } else {
                break
            }
        }

        if !kept.isEmpty {
            return kept.joined(separator: "\n") + suffix
        }

        return String(text.prefix(maxLength - 3)) + "..."
    }

    // MARK: - Internal Grouping & Parsing

    private struct CategoryBucket {
        var unscoped: [String] = []
        var scoped: [String: [String]] = [:]
        var scopeOrder: [String] = []

        mutating func add(scope: String?, description: String) {
            if let scope = scope, !scope.isEmpty {
                if scoped[scope] == nil {
                    scopeOrder.append(scope)
                    scoped[scope] = []
                }
                scoped[scope]?.append(description)
            } else {
                unscoped.append(description)
            }
        }

        func render(title: String, plainText: Bool) -> String? {
            guard !unscoped.isEmpty || !scoped.isEmpty else { return nil }
            var lines: [String] = [title]

            for item in unscoped {
                lines.append("- \(item)")
            }

            for scope in scopeOrder {
                guard let items = scoped[scope], !items.isEmpty else { continue }
                lines.append(plainText ? "- \(scope):" : "- **\(scope)**:")
                for item in items {
                    lines.append("  - \(item)")
                }
            }

            return lines.joined(separator: "\n")
        }
    }

    private static func parseCommit(_ line: String) -> (type: String, scope: String?, breaking: Bool, description: String) {
        guard let regex = try? NSRegularExpression(pattern: #"^([a-zA-Z0-9_-]+)(?:\(([^)]+)\))?(!)?:[ \t]*(.*)$"#),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)) else {
            return ("other", nil, false, line)
        }

        func substring(at index: Int) -> String? {
            guard index < match.numberOfRanges else { return nil }
            let nsRange = match.range(at: index)
            guard nsRange.location != NSNotFound, let range = Range(nsRange, in: line) else { return nil }
            return String(line[range])
        }

        let type = substring(at: 1)?.lowercased() ?? "other"
        let scope = substring(at: 2)
        let breaking = substring(at: 3) != nil
        let description = substring(at: 4) ?? line

        return (type, scope, breaking, description)
    }

    /// A Conventional Commits `BREAKING CHANGE:` (or `BREAKING-CHANGE:`) footer in the commit body.
    private static func hasBreakingFooter(_ body: String) -> Bool {
        body.components(separatedBy: .newlines).contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.hasPrefix("BREAKING CHANGE:") || trimmed.hasPrefix("BREAKING-CHANGE:")
        }
    }
}
