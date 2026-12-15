import AppleServices
import Compliance
import Foundation

/// Runs the App Store compliance checks on a directory or a cloned git URL, and on a built
/// `.ipa`, `.app` or `.xcarchive`, and renders the report.
struct ComplianceCheckTask: Task {
    struct Input: Sendable {
        /// A directory or a git URL; nil scans the enclosing git repository (or the working directory),
        /// unless `path` is given, which then runs only the artifact checks.
        var source: String?
        /// A built `.ipa`, `.app` or `.xcarchive` to inspect.
        var path: String? = nil
        /// A simulator `.app` to run on iOS Simulators for the runtime checks (`--simulator-app`).
        var simulatorApp: String? = nil
        /// With `simulatorApp`, launches on a freshly erased simulator.
        var repeats: Int = 3
        /// With `simulatorApp`, also judge the layout on an iPad simulator.
        var iPad: Bool = false
        /// With `simulatorApp`, sign in with the demo account in the config's `demoLogin` section.
        var demoLogin: Bool = false
        /// The demo account password (`APPLE_REVIEW_DEMO_PASSWORD`), read by the command.
        var demoPassword: String? = nil
        /// With `simulatorApp`, a transcript of the checks driven by hand on the simulator.
        var runtimeTranscript: String? = nil
        /// Answers of the semantic review (`--review-answers`).
        var reviewAnswers: String? = nil
        /// Check the built app's signing certificates for revocation (OCSP, then App Store Connect).
        var checkRevocation: Bool = true
        /// App Store Connect access for the revocation fallback; nil skips it.
        var appleService: AppStoreService? = nil
        var workingDirectory: URL
        var includes: [String] = []
        var excludes: [String] = []
        var configFile: String?
        /// Custom rules file (`--rules`); nil reads `.compliance-rules.json` in the scanned project.
        var rulesFile: String? = nil
        /// Store assets folders resolved by the command (flag, environment, home default).
        var storeAssets: StoreAssetsLocation = StoreAssetsLocation()
        /// Run the store listing review (`--metadata`); nil skips it.
        var metadataReview: MetadataReview.Inputs? = nil
        /// Send a HEAD request to each listing URL (`--check-urls`).
        var checkURLs: Bool = false
        /// Rulebook folder (`--rulebook` or its environment variable); nil reads the config's `rulebook`.
        var rulebook: String? = nil
        /// `--rulebook-only`.
        var rulebookOnly: Bool = false
        /// Code rules folder or git URL (`--code-rules` or its environment variable); nil reads the config's `codeRules`.
        var codeRules: String? = nil
        /// `--app-version`: the version the code checker compares the project's own with.
        var appVersion: String? = nil
        /// `--gitleaks-report`: a gitleaks report of the git history; nil leaves the history out.
        var gitleaksReport: String? = nil
        /// Without `gitleaksReport`, run gitleaks over a scanned git repository when it is on `searchPath`.
        var runGitleaks: Bool = true
        /// Where gitleaks is looked for; nil reads `PATH`.
        var searchPath: String? = nil
        /// `APPITOOL_WAIVER_APPROVERS`, split; nil accepts any approver.
        var waiverApprovers: [String]? = nil
        var baselineFile: String?
        var saveBaselineFile: String?
        /// Report file; nil with a format prints the report to stdout.
        var outputFile: String?
        var format: ReportFormat?
        var toolVersion: String
    }

    struct Output: Sendable {
        let result: Precheck.Result
        /// What was scanned, as the user gave it.
        let sourceDescription: String
        /// True when only a built artifact was inspected (no repository scan).
        let artifactOnly: Bool
        /// The rendered report, when it goes to stdout.
        let printedReport: String?
        let writtenReport: URL?
        let writtenBaseline: URL?
        /// Problems worth telling the user about: the simulator run's, then the checks'.
        let notices: [String]
        /// The simulator run's screenshots, logs and transcript, when the app was run.
        let runtimeOutput: URL?
    }

    func run(_ input: Input) async throws -> Output {
        let fm = FileManager.default
        var cloneDirectory: URL?
        defer {
            if let cloneDirectory { try? fm.removeItem(at: cloneDirectory) }
        }

        var artifact: ArtifactInput?
        if let path = input.path {
            let url = ComplianceCheckTask.resolve(path, from: input.workingDirectory)
            guard fm.fileExists(atPath: url.path) else {
                throw CommandError("--path does not exist: \(path)", hint: "Pass a built .ipa, .app or .xcarchive.")
            }
            artifact = ArtifactInput(path: url)
        }

        let root: URL?
        var description: String
        if let source = input.source, ComplianceCheckTask.isRemote(source) {
            // A URL that starts with "-" would be read by git as an option (--upload-pack=…).
            guard !source.hasPrefix("-") else {
                throw CommandError("--source is not a valid git URL: \(source)")
            }
            let destination = fm.temporaryDirectory.appendingPathComponent("appitool-compliance-\(UUID().uuidString)")
            cloneDirectory = destination
            // "--" ends git's options, so the URL and destination are only ever read as arguments.
            let clone = try await ProcessRunner.git(ComplianceCheckTask.cloneArguments(source: source, destination: destination))
            guard clone.isSuccess else {
                let reason = clone.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw CommandError("Could not clone \(source).", hint: reason.isEmpty ? nil : reason)
            }
            root = destination
            description = source
        } else if let source = input.source {
            let url = ComplianceCheckTask.resolve(source, from: input.workingDirectory)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw CommandError("--source is not a directory: \(source)")
            }
            root = url
            description = url.path
        } else if let artifact {
            root = nil
            description = artifact.display
        } else {
            let gitRoot = ComplianceCheckTask.gitRoot(from: input.workingDirectory) ?? input.workingDirectory
            root = gitRoot
            description = gitRoot.path
        }
        if let artifact, root != nil {
            description += " and \(artifact.display)"
        }
        let customRules = try ComplianceCheckTask.customRules(input, root: root)

        // The rulebook and the code rules are folders, or git URLs to clone them from. A URL from the
        // flag or its environment variable, else from the config, is cloned here and the clone is
        // deleted when the run ends. A folder in the config is left to the scan, which keeps it
        // inside the project.
        var clones: [URL] = []
        defer {
            for clone in clones { try? fm.removeItem(at: clone) }
        }
        var rulebookDirectory = input.rulebook.map { ComplianceCheckTask.resolve($0, from: input.workingDirectory) }
        var rulebookLocation: String?
        if let remote = ComplianceCheckTask.remoteFolder(input.rulebook, flag: "--rulebook", configKey: "rulebook", input: input, root: root) {
            let destination = fm.temporaryDirectory.appendingPathComponent("appitool-rulebook-\(UUID().uuidString)")
            clones.append(destination)
            rulebookDirectory = try await ComplianceCheckTask.fetchFolder(remote.url, setting: remote.setting, into: destination)
            rulebookLocation = remote.url
        }
        var codeRulesDirectory = input.codeRules.map { ComplianceCheckTask.resolve($0, from: input.workingDirectory) }
        var codeRulesLocation: String?
        if let remote = ComplianceCheckTask.remoteFolder(input.codeRules, flag: "--code-rules", configKey: "codeRules", input: input, root: root) {
            let destination = fm.temporaryDirectory.appendingPathComponent("appitool-code-rules-\(UUID().uuidString)")
            clones.append(destination)
            codeRulesDirectory = try await ComplianceCheckTask.fetchFolder(remote.url, setting: remote.setting, what: "code rules", into: destination)
            codeRulesLocation = remote.url
        }

        var historyNotices: [String] = []
        var gitleaksReport = input.gitleaksReport.map { ComplianceCheckTask.resolve($0, from: input.workingDirectory) }
        var gitleaksOutput: URL?
        defer {
            if let gitleaksOutput { try? fm.removeItem(at: gitleaksOutput) }
        }
        if gitleaksReport == nil, input.runGitleaks, let root,
           fm.fileExists(atPath: root.appendingPathComponent(".git").path),
           let gitleaks = ComplianceCheckTask.executable("gitleaks", searchPath: input.searchPath ?? ProcessInfo.processInfo.environment["PATH"]) {
            let report = fm.temporaryDirectory.appendingPathComponent("appitool-gitleaks-\(UUID().uuidString).json")
            gitleaksOutput = report
            if let problem = await ComplianceCheckTask.runGitleaks(gitleaks, repository: root, report: report) {
                historyNotices.append(problem)
            } else {
                gitleaksReport = report
            }
        }

        var runtime: RuntimeReview.Input?
        var runtimeNotices: [String] = []
        var runtimeOutput: URL?
        if let simulatorApp = input.simulatorApp {
            let app = try ComplianceCheckTask.simulatorApp(simulatorApp, from: input.workingDirectory)
            guard input.repeats >= 1 else {
                throw CommandError("--repeats must be 1 or more.")
            }
            let imported = try input.runtimeTranscript.map { try ComplianceCheckTask.runtimeTranscript($0, from: input.workingDirectory) }
            var demo: RuntimeReview.DemoLogin?
            if input.demoLogin {
                demo = try ComplianceCheckTask.demoLogin(input, root: root)
            }
            let files = root.map { FileIndex(root: $0) }
            let framework = files.map { FrameworkDetection.detect(files: $0).framework } ?? .native
            let run = try await ComplianceRuntimeTask().run(.init(
                app: app,
                framework: framework,
                repeats: input.repeats,
                iPad: input.iPad,
                miniAppSource: files.map(RuntimeReview.miniAppSourceSignal) ?? false,
                demoLogin: demo,
                outputDirectory: ComplianceCheckTask.runtimeDirectory(app: app),
                progressToStandardError: input.outputFile == nil && input.format != nil
            ))
            runtime = run.runtime
            runtimeNotices = run.notices
            if let imported {
                runtime?.records += imported.records
                runtimeNotices += ComplianceCheckTask.transcriptNotices(imported, path: input.runtimeTranscript ?? "")
            }
            runtimeOutput = run.transcript.deletingLastPathComponent()
            description += " (run on the iOS Simulator: \(app.lastPathComponent))"
        }

        var reviewNotices: [String] = []
        var semanticReview: SemanticReview.Review?
        if let reviewAnswers = input.reviewAnswers {
            semanticReview = try ComplianceCheckTask.reviewAnswers(reviewAnswers, from: input.workingDirectory, root: root)
            reviewNotices = semanticReview?.notices.map { "\(reviewAnswers): \($0)" } ?? []
        }

        let options = Precheck.Options(
            sourceRoot: root,
            artifact: artifact,
            includeRoots: input.includes.map { ComplianceCheckTask.resolve($0, from: input.workingDirectory) },
            excludeGlobs: input.excludes,
            configFile: input.configFile.map { ComplianceCheckTask.resolve($0, from: input.workingDirectory) },
            storeAssets: input.storeAssets,
            metadataReview: input.metadataReview,
            urlCheck: input.checkURLs ? ComplianceCheckTask.urlCheck() : nil,
            customRules: customRules,
            baselineFile: input.baselineFile.map { ComplianceCheckTask.resolve($0, from: input.workingDirectory) },
            toolVersion: input.toolVersion,
            revocation: revocationCheck(input),
            runtime: runtime,
            reportRuntimeGap: true,
            semanticReview: semanticReview,
            rulebookDirectory: rulebookDirectory,
            rulebookLocation: rulebookLocation,
            rulebookOnly: input.rulebookOnly,
            waiverApprovers: input.waiverApprovers,
            codeRulesDirectory: codeRulesDirectory,
            codeRulesLocation: codeRulesLocation,
            appVersion: input.appVersion,
            gitleaksReport: gitleaksReport
        )
        let result = await Precheck.run(options)

        let inputs = ReportInputs(
            source: description,
            includeRoots: options.includeRoots.map(\.path),
            excludeGlobs: Precheck.splitGlobs(input.excludes),
            configFile: result.config.path,
            ignoreFileFound: root.map { fm.fileExists(atPath: $0.appendingPathComponent(IgnoreFile.fileName).path) } ?? false,
            baselineFile: options.baselineFile?.path,
            layout: result.layout,
            framework: result.framework
        )

        var printed: String?
        var written: URL?
        if let outputFile = input.outputFile {
            let format = input.format ?? ReportFormat.forPath(outputFile) ?? .markdown
            let url = ComplianceCheckTask.resolve(outputFile, from: input.workingDirectory)
            try ComplianceCheckTask.render(result.report, inputs: inputs, format: format)
                .write(to: url, atomically: true, encoding: .utf8)
            written = url
        } else if let format = input.format {
            printed = ComplianceCheckTask.render(result.report, inputs: inputs, format: format)
        }

        var baselineURL: URL?
        if let saveBaselineFile = input.saveBaselineFile {
            let url = ComplianceCheckTask.resolve(saveBaselineFile, from: input.workingDirectory)
            let text = Baseline.render(findings: result.report.findings, tool: result.report.tool, version: result.report.version)
            try text.write(to: url, atomically: true, encoding: .utf8)
            baselineURL = url
        }

        return Output(
            result: result,
            sourceDescription: description,
            artifactOnly: root == nil,
            printedReport: printed,
            writtenReport: written,
            writtenBaseline: baselineURL,
            notices: runtimeNotices + reviewNotices + historyNotices + result.notices,
            runtimeOutput: runtimeOutput
        )
    }

    /// `--simulator-app` as an existing `.app` folder with an Info.plist.
    static func simulatorApp(_ path: String, from base: URL) throws -> URL {
        let url = resolve(path, from: base)
        var isDirectory: ObjCBool = false
        guard url.pathExtension == "app",
              FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.fileExists(atPath: url.appendingPathComponent("Info.plist").path)
        else {
            throw CommandError("--simulator-app is not a simulator .app: \(path)", hint: "Build one with `appitool build ios --simulator`.")
        }
        return url
    }

    /// The largest transcript read.
    static let transcriptByteLimit = 1_048_576

    /// The agent-driven observations in `--runtime-transcript`.
    static func runtimeTranscript(_ path: String, from base: URL) throws -> RuntimeReview.TranscriptImport {
        let url = resolve(path, from: base)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.intValue
        else {
            throw CommandError("--runtime-transcript does not exist: \(path)")
        }
        guard size <= transcriptByteLimit else {
            throw CommandError("--runtime-transcript is larger than 1 MB: \(path)", hint: "Keep only the DYNAMIC-PASS, DYNAMIC-FINDING and DYNAMIC-SKIP lines.")
        }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw CommandError("--runtime-transcript could not be read: \(path)")
        }
        return RuntimeReview.importTranscript(String(decoding: data, as: UTF8.self))
    }

    /// The largest answers file read.
    static let answersByteLimit = 2_097_152

    /// `--review-answers`, checked against the review catalog. Evidence paths are read relative to
    /// the scanned project.
    static func reviewAnswers(_ path: String, from base: URL, root: URL?) throws -> SemanticReview.Review {
        let url = resolve(path, from: base)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.intValue
        else {
            throw CommandError("--review-answers does not exist: \(path)", hint: "Write it with `appitool compliance review`.")
        }
        guard size <= answersByteLimit else {
            throw CommandError("--review-answers is larger than 2 MB: \(path)")
        }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw CommandError("--review-answers could not be read: \(path)")
        }
        do {
            return try SemanticReview.importAnswers(data, root: root)
        } catch let error as SemanticReview.ImportError {
            throw CommandError("--review-answers: \(error.message).", hint: "See review-prompt.md for the format.")
        }
    }

    /// What the import did, when it did less than the user may expect.
    static func transcriptNotices(_ imported: RuntimeReview.TranscriptImport, path: String) -> [String] {
        var notices: [String] = []
        if imported.records.isEmpty {
            notices.append("\(path) has no DYNAMIC-* line for a hand-driven check (\(RuntimeReview.agentChecks.sorted().joined(separator: ", "))).")
        }
        if !imported.ignored.isEmpty {
            let names = Array(Set(imported.ignored)).sorted().prefix(5).joined(separator: ", ")
            notices.append("\(imported.ignored.count) line(s) of \(path) were ignored (\(names)): only hand-driven checks are imported; the simulator run makes the others itself.")
        }
        return notices
    }

    /// The demo account from the config's `demoLogin` section (`--config`, else `.compliance.json`
    /// in the scanned project) and the password from the environment.
    static func demoLogin(_ input: Input, root: URL?) throws -> RuntimeReview.DemoLogin {
        let url: URL
        if let configFile = input.configFile {
            url = resolve(configFile, from: input.workingDirectory)
        } else if let root {
            url = root.appendingPathComponent(PrecheckConfig.defaultFileName)
        } else {
            throw CommandError("--demo-login needs a config with a demoLogin section.", hint: "Pass --config, or --source with a .compliance.json.")
        }
        var loaded = PrecheckConfig.load(from: url)
        loaded.config.displayName = input.configFile ?? PrecheckConfig.defaultFileName
        if let notice = loaded.notice {
            throw CommandError("--demo-login could not read the config.", hint: notice)
        }
        do {
            return try RuntimeReview.DemoLogin.from(config: loaded.config, password: input.demoPassword)
        } catch let error as RuntimeReview.SetupError {
            throw CommandError("--demo-login: \(error.message).", hint: "See the demo sign-in section of docs/commands/compliance.md.")
        }
    }

    /// `~/.appitool/ios/<bundle id>/compliance-runtime/<timestamp>`, outside the scanned project.
    static func runtimeDirectory(app: URL, now: Date = Date()) -> URL {
        let bundleId = ArtifactBundle.info(app)?["CFBundleIdentifier"] as? String
        let key = AppitoolPaths.projectKey(identifier: bundleId, fallback: app.deletingPathExtension().lastPathComponent)
        return AppitoolPaths.platformDirectory("ios")
            .appendingPathComponent(key)
            .appendingPathComponent("compliance-runtime")
            .appendingPathComponent(now.appitoolTimestamp)
    }

    /// A folder setting given as a git URL, with where it came from (for errors): the flag's value
    /// (`--rulebook` or its environment variable) when set, else the config's `configKey`. Nil when
    /// the setting is a folder or not set.
    static func remoteFolder(_ flagValue: String?, flag: String, configKey: String, input: Input, root: URL?) -> (url: String, setting: String)? {
        if let flagValue {
            return isRemote(flagValue) ? (flagValue, flag) : nil
        }
        guard let configured = configSetting(configKey, input: input, root: root), isRemote(configured.value) else { return nil }
        return (configured.value, "\(configured.configName): \(configKey)")
    }

    /// A string setting of the config (`--config`, else `.compliance.json` in the scanned project)
    /// and the config's name, or nil when there is no config or it does not set the key.
    static func configSetting(_ key: String, input: Input, root: URL?) -> (value: String, configName: String)? {
        let url: URL
        if let configFile = input.configFile {
            url = resolve(configFile, from: input.workingDirectory)
        } else if let root {
            url = root.appendingPathComponent(PrecheckConfig.defaultFileName)
        } else {
            return nil
        }
        guard let value = PrecheckConfig.load(from: url).config.string(key) else { return nil }
        return (value, input.configFile ?? PrecheckConfig.defaultFileName)
    }

    /// The revocation lookup for a built app, or nil when there is none to inspect or it is turned off.
    func revocationCheck(_ input: Input) -> ArtifactReview.RevocationCheck? {
        guard input.path != nil, input.checkRevocation else { return nil }
        let revocation = ComplianceRevocation(service: input.appleService)
        return { chain in await revocation.check(chain) }
    }

    /// The project's custom rules: `--rules`, else `.compliance-rules.json` in the scanned project.
    /// A rules file with any problem stops the run, so a broken rule is never skipped silently.
    static func customRules(_ input: Input, root: URL?) throws -> [CustomRule] {
        let url: URL
        if let rulesFile = input.rulesFile {
            url = resolve(rulesFile, from: input.workingDirectory)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw CommandError("--rules does not exist: \(rulesFile)")
            }
            guard root != nil else {
                throw CommandError("--rules needs a project to scan.", hint: "Pass --source, or run inside the project.")
            }
        } else if let root {
            url = root.appendingPathComponent(CustomRuleFile.fileName)
        } else {
            return []
        }
        do {
            return try CustomRuleFile.load(from: url)
        } catch let error as CustomRuleFile.LoadError {
            throw CommandError("\(error.file) has invalid rules.", hint: error.problems.joined(separator: "\n"))
        }
    }

    /// The `--check-urls` probe.
    static func urlCheck() -> MetadataReview.URLCheck {
        let probe = ComplianceURLCheck()
        return { url in await probe.reachable(url) }
    }

    static func render(_ report: Report, inputs: ReportInputs, format: ReportFormat) -> String {
        switch format {
        case .markdown: return MarkdownReport.render(report, inputs: inputs)
        case .json: return JSONEnvelope.render(report)
        case .sarif: return SARIFReport.render(report)
        }
    }

    /// `git clone` for an untrusted URL: quiet, and `--` before the URL so it is never an option.
    static func cloneArguments(source: String, destination: URL) -> [String] {
        ["clone", "--quiet", "--", source, destination.path]
    }

    /// Where a folder URL (`--rulebook`, `--code-rules`) points: the repository to clone, and for a GitHub `tree` or `blob` link
    /// the rest of its path, which holds the branch, tag or commit and then the folder (a branch name
    /// may itself contain "/", so the two are told apart only after cloning).
    struct FolderURL: Equatable {
        var repository: String
        var refAndPath: [String] = []
    }

    /// A GitHub page (`https://github.com/owner/repo`, `…/tree/<ref>/<folder>`, `…/blob/<ref>/<file>`)
    /// becomes its repository and path; any other git URL is a repository whose root is the folder.
    static func folderURL(_ value: String) -> FolderURL {
        guard let url = URL(string: value), let host = url.host?.lowercased(), host == "github.com" || host == "www.github.com",
              url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http"
        else { return FolderURL(repository: value) }
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard parts.count >= 2 else { return FolderURL(repository: value) }
        let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        let repository = "https://github.com/\(parts[0])/\(repo).git"
        guard parts.count >= 4, parts[2] == "tree" || parts[2] == "blob" else { return FolderURL(repository: repository) }
        return FolderURL(repository: repository, refAndPath: Array(parts[3...]))
    }

    /// Clones the repository of a rulebook or code rules URL into `destination` and returns the
    /// folder: the repository root, or the folder a GitHub link names (a file's folder, for a `blob`
    /// link). The folder is then loaded exactly like a local one. `setting` names where the URL came
    /// from (`--rulebook`, or the config's `codeRules`) and `what` what it holds, in errors.
    static func fetchFolder(_ value: String, setting: String = "--rulebook", what: String = "rulebook", into destination: URL) async throws -> URL {
        guard !value.hasPrefix("-") else { throw CommandError("\(setting) is not a valid git URL: \(value)") }
        return try await fetchFolder(folderURL(value), named: value, setting: setting, what: what, into: destination)
    }

    static func fetchFolder(_ target: FolderURL, named value: String, setting: String = "--rulebook", what: String = "rulebook", into destination: URL) async throws -> URL {
        guard !target.refAndPath.contains(where: { $0 == ".." || $0.hasPrefix("-") }) else {
            throw CommandError("\(setting) has a path this command does not follow: \(value)")
        }
        // "transport::address" would have git run a remote helper instead of cloning.
        guard !target.repository.contains("::") else {
            throw CommandError("\(setting) is not a valid git URL: \(value)")
        }
        let clone = try await ProcessRunner.git(["clone", "--quiet", "--no-checkout", "--filter=blob:none", "--", target.repository, destination.path])
        guard clone.isSuccess else {
            let reason = clone.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandError("Could not clone the \(what) from \(target.repository) (\(setting)).", hint: reason.isEmpty ? nil : reason)
        }
        var commit = "HEAD"
        var folder: [String] = []
        if !target.refAndPath.isEmpty {
            var found: (String, Int)?
            for count in 1...target.refAndPath.count {
                let name = target.refAndPath[..<count].joined(separator: "/")
                if let sha = try await resolveCommit(name, in: destination) {
                    found = (sha, count)
                    break
                }
            }
            guard let (sha, count) = found else {
                throw CommandError("No branch, tag or commit in \(value) was found in \(target.repository).")
            }
            commit = sha
            folder = Array(target.refAndPath[count...])
        }
        let checkout = try await ProcessRunner.git(["-C", destination.path, "-c", "advice.detachedHead=false", "checkout", "--quiet", "--detach", commit, "--"])
        guard checkout.isSuccess else {
            let reason = checkout.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandError("Could not check out the \(what) from \(value) (\(setting)).", hint: reason.isEmpty ? nil : reason)
        }
        let root = destination.standardizedFileURL.resolvingSymlinksInPath()
        var url = folder.reduce(root) { $0.appendingPathComponent($1) }.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            url = url.deletingLastPathComponent()
        }
        guard url.path == root.path || url.path.hasPrefix(root.path + "/") else {
            throw CommandError("\(setting) points outside its repository: \(value)")
        }
        return url
    }

    /// The commit a branch, tag or commit id names in a fresh clone, or nil.
    static func resolveCommit(_ name: String, in repository: URL) async throws -> String? {
        var candidates = ["refs/remotes/origin/\(name)", "refs/tags/\(name)"]
        if name.count >= 7, name.count <= 40, name.allSatisfy(\.isHexDigit) { candidates.append(name) }
        for candidate in candidates {
            let result = try await ProcessRunner.git(["-C", repository.path, "rev-parse", "--verify", "--quiet", "--end-of-options", candidate + "^{commit}"])
            let sha = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isSuccess, !sha.isEmpty { return sha }
        }
        return nil
    }

    /// `https://…`, `ssh://…`, `git://…`, `file://…` or scp-style `git@host:owner/repo.git`.
    static func isRemote(_ source: String) -> Bool {
        if source.contains("://") { return true }
        guard let at = source.firstIndex(of: "@"), let colon = source.firstIndex(of: ":") else { return false }
        return at < colon && !source.hasPrefix("/") && !source.hasPrefix(".")
    }

    static func resolve(_ path: String, from base: URL) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded).standardizedFileURL }
        return base.appendingPathComponent(expanded).standardizedFileURL
    }

    /// The first executable file called `name` in a `PATH`-style list of folders.
    static func executable(_ name: String, searchPath: String?) -> URL? {
        guard let searchPath else { return nil }
        for folder in searchPath.split(separator: ":") where !folder.isEmpty {
            let candidate = URL(fileURLWithPath: String(folder)).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), !isDirectory.boolValue,
               FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    /// gitleaks over the repository's whole history, redacted, writing JSON to `report`. It exits 0 when
    /// it finds leaks too, so only a failure to scan is non-zero.
    static func gitleaksArguments(repository: URL, report: URL) -> [String] {
        ["git", "--redact=100", "--report-format", "json", "--report-path", report.path,
         "--exit-code", "0", "--no-banner", "--log-level", "error", repository.path]
    }

    /// Runs gitleaks; nil when the report was written, else a notice saying why the history was not searched.
    static func runGitleaks(_ gitleaks: URL, repository: URL, report: URL) async -> String? {
        do {
            let result = try await ProcessRunner.run(gitleaks.path, arguments: gitleaksArguments(repository: repository, report: report))
            guard result.isSuccess, FileManager.default.fileExists(atPath: report.path) else {
                let reason = result.stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
                return "gitleaks could not scan the git history (exit \(result.exitCode))\(reason.isEmpty ? "" : ": " + reason). Pass a report with --gitleaks-report, or update gitleaks (8.19 or later)."
            }
            return nil
        } catch {
            return "gitleaks could not be started: \(error.localizedDescription). The git history was not searched."
        }
    }

    /// The nearest directory at or above `start` that holds `.git` (the scan starts at the repository root).
    static func gitRoot(from start: URL) -> URL? {
        var path = start.standardizedFileURL.path
        while true {
            if FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) {
                return URL(fileURLWithPath: path)
            }
            if path == "/" || path.isEmpty { return nil }
            path = (path as NSString).deletingLastPathComponent
        }
    }
}
