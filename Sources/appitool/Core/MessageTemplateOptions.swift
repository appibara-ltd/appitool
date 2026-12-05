import ArgumentParser
import Foundation
import Rainbow

/// `{{variables}}` for the `slack` and `kokono` commands, which run outside a flow: `status`,
/// Git values, values read from the local project (`-p`), and `--var key=value`.
struct MessageTemplateOptions: ParsableArguments, Sendable {
    enum Platform: String, ExpressibleByArgument, CaseIterable, Sendable {
        case ios
        case android
    }

    @Option(name: .shortAndLong, help: "Read {{version}}, {{build_number}}, {{bundle_id}} ... from the local project (ios, android).")
    var platform: Platform?

    @Option(name: .shortAndLong, help: "Xcode scheme for -p ios (defaults to XCODE_SCHEME in .env, then the project's main scheme).")
    var scheme: String?

    @Option(name: .shortAndLong, help: "Xcode configuration for -p ios (defaults to XCODE_CONFIGURATION in .env).")
    var configuration: String?

    @Option(name: .long, help: "Android product flavor for -p android version info.")
    var flavor: String?

    @Option(name: .long, help: "Path to project root directory (defaults to current directory).")
    var projectDir: String?

    @Option(name: .customLong("var"), help: "Template variable as key=value (repeatable); overrides a built-in variable of the same name.")
    var variables: [String] = []

    /// Default title when `--title` is not given.
    static let defaultTitle = "appitool"

    /// Variables these commands can fill themselves (besides `--var`).
    static let variableNames: Set<String> = [
        "status", "git_branch", "git_commit", "git_commit_message", "git_tag",
        "platform", "version", "build_number", "bundle_id", "scheme", "configuration", "flavor",
    ]

    /// The title and message to send, with `{{variables}}` replaced. Explicit `--title` / `-m`
    /// win; otherwise `<PREFIX>_SUCCESS_*` or `<PREFIX>_FAILURE_*` (by `status`) is used, with
    /// the title template appended to `appitool`.
    func render(
        title: String?,
        message: String?,
        status: NotifyTask.Status,
        envPrefix: String,
        escape: (String) -> String,
        env: (String) -> String? = { EnvLoader.value(for: $0) }
    ) async throws -> (title: String, message: String) {
        let prefix = "\(envPrefix)_\(status == .success ? "SUCCESS" : "FAILURE")"
        let titleTemplate: String
        if let title {
            titleTemplate = title
        } else if let envTitle = env("\(prefix)_TITLE") {
            titleTemplate = "\(Self.defaultTitle) \(envTitle)"
        } else {
            titleTemplate = Self.defaultTitle
        }
        guard let messageTemplate = message ?? env("\(prefix)_MESSAGE") else {
            throw CommandError("Missing message. Provide -m/--message or configure \(prefix)_MESSAGE in .env.")
        }

        let custom = try parseVariables()
        let referenced = Self.referencedNames(in: titleTemplate + messageTemplate)
        var values: [String: String] = ["status": status.rawValue]
        if referenced.contains(where: { $0.hasPrefix("git_") }) {
            values.merge(await Self.gitVariables(in: projectDir), uniquingKeysWith: { _, new in new })
        }
        if let platform {
            values.merge(try await projectVariables(platform, env: env), uniquingKeysWith: { _, new in new })
        }
        values.merge(custom, uniquingKeysWith: { _, new in new })

        // Flow-only names (e.g. {{duration}} in a template shared with flow) render empty here.
        let known = FlowNotificationTemplate.knownNames.union(Self.variableNames).union(custom.keys)
        let renderedTitle = FlowNotificationTemplate.render(titleTemplate, variables: values, known: known, escape: escape)
        let renderedMessage = FlowNotificationTemplate.render(messageTemplate, variables: values, known: known, escape: escape)
        let unknown = renderedTitle.unknown + renderedMessage.unknown.filter { !renderedTitle.unknown.contains($0) }
        if !unknown.isEmpty {
            Log("🟡 Unknown template variable(s) left as written: \(unknown.map { "{{\($0)}}" }.joined(separator: ", "))".yellow)
        }
        return (renderedTitle.text, renderedMessage.text)
    }

    /// `--var key=value` pairs. Keys use letters, digits and `_`; the value may contain `=`.
    func parseVariables() throws -> [String: String] {
        var result: [String: String] = [:]
        for pair in variables {
            guard let separator = pair.firstIndex(of: "=") else {
                throw ValidationError("--var expects key=value, got \"\(pair)\".")
            }
            let key = pair[..<separator].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
                throw ValidationError("--var key must use letters, digits and _, got \"\(key)\".")
            }
            result[key] = String(pair[pair.index(after: separator)...])
        }
        return result
    }

    /// Names inside `{{ }}` in a template.
    static func referencedNames(in template: String) -> Set<String> {
        var names = Set<String>()
        var rest = Substring(template)
        while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
            names.insert(rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces))
            rest = rest[close.upperBound...]
        }
        return names
    }

    /// Current branch, short commit, commit subject and latest tag; empty outside a Git repository.
    static func gitVariables(in directory: String?) async -> [String: String] {
        func git(_ arguments: [String]) async -> String {
            guard let output = try? await ProcessRunner.git(arguments, in: directory), output.isSuccess else { return "" }
            return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return [
            "git_branch": await git(["rev-parse", "--abbrev-ref", "HEAD"]),
            "git_commit": await git(["rev-parse", "--short", "HEAD"]),
            "git_commit_message": await git(["log", "-1", "--format=%s"]),
            "git_tag": await git(["describe", "--tags", "--abbrev=0"]),
        ]
    }

    /// Version, build number and identifiers read from the local project, like `inspect`.
    func projectVariables(_ platform: Platform, env: (String) -> String? = { EnvLoader.value(for: $0) }) async throws -> [String: String] {
        let root = URL(fileURLWithPath: projectDir ?? FileManager.default.currentDirectoryPath)
        switch platform {
        case .ios:
            guard XCodeTasks.hasIosProject(in: root) else {
                throw ValidationError("iOS project not found (\(root.appendingPathComponent("ios").path)).")
            }
            let resolvedScheme = scheme ?? env("XCODE_SCHEME")
            let resolvedConfiguration = configuration ?? env("XCODE_CONFIGURATION")
            let result: XCodeTasks.IosIdentifiersResult
            if let resolvedScheme, !resolvedScheme.isEmpty {
                result = try await XCodeTasks.getIosIdentifiers(workspaceRoot: root, workspaceName: nil, scheme: resolvedScheme, configuration: resolvedConfiguration)
            } else {
                result = try await XCodeTasks.inspectAllIosSchemes(workspaceRoot: root, workspaceName: nil, configuration: resolvedConfiguration)
            }
            return [
                "platform": "ios",
                "version": result.version ?? "",
                "build_number": result.buildNumber ?? "",
                "bundle_id": result.bundleId ?? "",
                "scheme": result.scheme,
                "configuration": result.configuration,
            ]
        case .android:
            guard AndroidTasks.hasAndroidProject(in: root) else {
                throw ValidationError("Android project not found (\(root.appendingPathComponent("android").path)).")
            }
            let result = try await AndroidTasks.inspectAndroidProject(in: root, flavor: flavor)
            return [
                "platform": "android",
                "version": result.versionName ?? "",
                "build_number": result.versionCode ?? "",
                "bundle_id": result.applicationId ?? result.packageName ?? "",
                "flavor": flavor ?? "",
            ]
        }
    }
}
