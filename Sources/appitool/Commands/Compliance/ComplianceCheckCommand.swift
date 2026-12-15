import AppleServices
import AppStoreConnectAPI
import Compliance
import ArgumentParser
import Foundation
import Rainbow

extension ReportFormat: ExpressibleByArgument {}

struct ComplianceCheckCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Scans a project or a built app for App Store review rejection risks and reports a GREEN, YELLOW or RED verdict."
    )

    /// When the command exits non-zero.
    enum FailOn: String, ExpressibleByArgument, CaseIterable, Sendable {
        case red
        case yellow
        case never

        func fails(_ verdict: Verdict) -> Bool {
            switch self {
            case .red: return verdict == .red
            case .yellow: return verdict != .green
            case .never: return false
            }
        }
    }

    @Option(name: .long, help: "Project to scan: a directory or a git URL (cloned with full history). Defaults to the enclosing git repository, else the current directory.")
    var source: String?

    @Option(name: .long, help: "Built app to inspect: an .ipa, .app or .xcarchive. Read only, never run. Alone, only the built-app checks run; with --source, both run into one report.")
    var path: String?

    @Option(name: .long, help: "Simulator app (from `appitool build ios --simulator`) to run on iOS Simulators this run creates and deletes: launch health, first screen, dark mode, Dynamic Type, hosts contacted, idle CPU, permission alert timing and the shipped bundle. Needs macOS with Xcode, and Maestro for the accessibility tree.")
    var simulatorApp: String?

    @Option(name: .long, help: "With --simulator-app, how many times to launch the app, each on a freshly erased simulator (3 or more for a verdict).")
    var repeats: Int = 3

    @Flag(name: .long, help: "With --simulator-app, also judge the layout on an iPad simulator.")
    var ipad: Bool = false

    @Flag(name: .long, help: "With --simulator-app, sign in with a test or sandbox demo account on fresh launches: the demoLogin section of the config and APPLE_REVIEW_DEMO_PASSWORD. The password is never written to disk.")
    var demoLogin: Bool = false

    @Option(name: .long, help: "With --simulator-app, a transcript of the checks driven by hand on the simulator (paywall, Restore, permission prompts, demo sign-in, screenshot parity): DYNAMIC-PASS, DYNAMIC-FINDING or DYNAMIC-SKIP lines.")
    var runtimeTranscript: String?

    @Flag(name: .long, inversion: .prefixedNo, help: "With --path, ask the certificate's OCSP responder (and App Store Connect, when credentials are set) whether the signing certificate was revoked (--revocation / --no-revocation).")
    var revocation: Bool = true

    @OptionGroup
    var appleCredentials: AppleCredentialsOptions

    @Option(name: .shortAndLong, help: "Write the report to this file. The extension (.md, .json, .sarif) picks the format unless --format is given.")
    var output: String?

    @Option(name: .long, help: "Report format: md, json or sarif. Without -o, the report is printed to stdout.")
    var format: ReportFormat?

    @Option(name: .long, help: "Config file. Defaults to .compliance.json in the scanned project.")
    var config: String?

    @Option(name: .long, help: "Custom rules file. Defaults to .compliance-rules.json in the scanned project.")
    var rules: String?

    @Option(name: .long, help: "Store assets folder with <locale>/metadata/*.txt and <locale>/<display type>/ screenshots (defaults to $STORE_ASSETS_PATH/apple/, an apple/ folder in the project, or ~/.appitool/assets/<bundle id>/apple/).")
    var storeAssets: String?

    @Flag(name: .long, help: "Also review the store listing in the store assets folder: App Review notes, demo account, privacy policy and support URLs, category and screenshots.")
    var metadata: Bool = false

    @Flag(name: .long, help: "With --metadata (implied), send a HEAD request to each privacy policy and support URL. Only public addresses are contacted.")
    var checkUrls: Bool = false

    @Flag(name: .long, help: "With --metadata (implied), read the store listing from App Store Connect instead of the store assets folder. Adds age rating, in-app purchase review details, price and storefront checks. Needs App Store Connect credentials; only reads.")
    var appStoreConnect: Bool = false

    @Option(name: .long, help: "With --app-store-connect, the App Store Connect App ID (numeric; takes precedence over --bundle-id, which is looked up when it is not set).")
    var appId: String?

    // Avoid `--version` because root `appitool` defines `version:` which ArgumentParser intercepts.
    @Option(name: .customLong("app-version"), help: "The version being submitted (e.g. 1.2.0). With --app-store-connect, the App Store version to read (defaults to the editable version, else the newest); with --code-rules, the version the project's own is compared with.")
    var appVersion: String?

    @Option(name: .shortAndLong, help: "Bundle identifier that locates ~/.appitool/assets/<bundle id>/apple/ and, with --app-store-connect, the app (defaults to APPLE_BUNDLE_ID in .env, else the main target of the scanned project's Xcode project, in its root or ios/ folder, else ios.bundleIdentifier from its Expo config).")
    var bundleId: String?

    @Option(name: .long, help: "Answers of the semantic review (from `appitool compliance review`), reported in their own advisory section. They never change the verdict.")
    var reviewAnswers: String?

    @Option(name: .long, help: "Path glob to leave out of the scan. Repeatable, or comma-separated.")
    var exclude: [String] = []

    @Option(name: .long, help: "Extra directory to scan alongside the project. Repeatable. The layout is still detected from --source.")
    var include: [String] = []

    @Option(name: .long, help: "Rulebook folder, or a git URL to clone it from (a GitHub repository, or a tree or blob link to a folder in it, such as https://github.com/org/repo/tree/main/rulebook): one rule per .yaml, .yml or .json file, plus version.json. Adds each matching rule's severity, risk, fix and rejection history to the findings. Defaults to APPITOOL_COMPLIANCE_RULEBOOK, then `rulebook` in the config.")
    var rulebook: String?

    @Option(name: .customLong("code-rules"), help: "Code rules folder for the React Native, Expo and Flutter code checks, or a git URL to clone it from (a GitHub repository, or a tree or blob link to a folder in it): signals.yaml and capabilities.yaml, optionally privacy-manifest.yaml and commonly-used-sdks.yaml. Defaults to APPITOOL_COMPLIANCE_CODE_RULES, then `codeRules` in the config.")
    var codeRules: String?

    @Option(name: .customLong("gitleaks-report"), help: "A gitleaks JSON report of the repository's git history (gitleaks git --redact=100 --report-format json). Reports each leaked credential's file, commit and rule, never its value. Without it, gitleaks is run when installed.")
    var gitleaksReport: String?

    @Flag(name: .long, inversion: .prefixedNo, help: "Without --gitleaks-report, run gitleaks over the scanned repository's git history when it is installed (--gitleaks / --no-gitleaks).")
    var gitleaks: Bool = true

    @Option(name: .long, help: "Treat the findings in this --save-baseline file as accepted.")
    var baseline: String?

    @Option(name: .long, help: "Save this run's live failures and warnings as a baseline file.")
    var saveBaseline: String?

    @Option(name: .customLong("fail-on"), help: "Exit with a non-zero code at this verdict: red, yellow or never. Defaults to APPITOOL_COMPLIANCE_FAIL_ON, else never.")
    var failOnFlag: FailOn?

    /// `--fail-on` as given, else `never` (the environment is read in `execute`).
    var failOn: FailOn { failOnFlag ?? .never }

    @Flag(name: .long, help: "With a rulebook, keep only the findings of rules the rulebook names, so the verdict covers only what the rulebook checks. The others are listed once as left out.")
    var rulebookOnly: Bool = false

    @Flag(name: .long, help: "Post a short summary to Slack: the verdict, the blocking findings and the checks that could not run. Uses SLACK_BOT_TOKEN and SLACK_CHANNEL, else SLACK_URL. No report file is sent.")
    var slack: Bool = false

    @Option(name: .customLong("slack-on"), help: "With --slack, the verdicts that post: red, yellow (YELLOW or RED) or always. A run that does not complete always posts. Defaults to red.")
    var slackOn: ComplianceSlack.When?

    @Flag(name: .long, inversion: .prefixedNo, help: "Print only the verdict, not each failure and warning (--silent / --no-silent).")
    var silent: Bool = true

    func execute() async throws {
        if simulatorApp == nil, repeats != 3 || ipad || demoLogin || runtimeTranscript != nil {
            throw CommandError("--repeats, --ipad, --demo-login and --runtime-transcript need --simulator-app.", hint: "Build a simulator app with `appitool build ios --simulator` and pass it with --simulator-app.")
        }
        let failOnSetting = try Self.resolveFailOn(flag: failOnFlag, environment: EnvLoader.value(for: Self.failOnEnvironmentKey))
        if slackOn != nil, !slack {
            throw CommandError("--slack-on needs --slack.")
        }
        let slackDestination = slack ? try ComplianceSlack.destination(env: { EnvLoader.value(for: $0) }) : nil
        let slackSource = source ?? path ?? "the current repository"
        do {
            try await check(failOn: failOnSetting, slack: slackDestination, slackSource: slackSource)
        } catch let exit as ExitCode {
            throw exit
        } catch {
            if let slackDestination {
                await Self.postSlack(ComplianceSlack.incomplete(error, source: slackSource), to: slackDestination, toStandardError: format != nil && output == nil)
            }
            throw error
        }
    }

    /// The run itself; `execute` posts to Slack when it throws.
    private func check(failOn failOnSetting: FailOn, slack slackDestination: ComplianceSlack.Destination?, slackSource: String) async throws {
        let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        // App Store Connect is only the revocation fallback, so credentials are optional.
        var appleService: AppStoreService?
        if appStoreConnect {
            appleService = try appleCredentials.requireService()
        } else if path != nil, revocation {
            appleService = try appleCredentials.makeService()
        }
        let storeAssetsFolders = try await storeAssetsLocation(workingDirectory: workingDirectory)
        var storeConnect: StoreConnectListing?
        if appStoreConnect, let appleService {
            let appId = try await storeConnectAppId(service: appleService, workingDirectory: workingDirectory)
            storeConnect = await ComplianceStoreConnect(service: appleService, appId: appId, platform: .IOS, versionString: appVersion).read()
        }
        // The demo password lives only in the environment; the review needs to know it is set.
        let demoPasswordSet = CLIValues.trimmedNonEmpty(EnvLoader.value(for: appleReviewDemoPasswordKey)) != nil
        let metadataReview = metadata || checkUrls || appStoreConnect
            ? MetadataReview.Inputs(demoPasswordSet: demoPasswordSet, storeConnect: storeConnect)
            : nil
        let outcome = try await ComplianceCheckTask().run(.init(
            source: source,
            path: path,
            simulatorApp: simulatorApp,
            repeats: repeats,
            iPad: ipad,
            demoLogin: demoLogin,
            demoPassword: demoLogin ? EnvLoader.value(for: appleReviewDemoPasswordKey) : nil,
            runtimeTranscript: runtimeTranscript,
            reviewAnswers: reviewAnswers,
            checkRevocation: revocation,
            appleService: appleService,
            workingDirectory: workingDirectory,
            includes: include,
            excludes: exclude,
            configFile: config,
            rulesFile: rules,
            storeAssets: storeAssetsFolders,
            metadataReview: metadataReview,
            checkURLs: checkUrls,
            rulebook: Self.flagOrEnvironment(rulebook, environment: EnvLoader.value(for: Self.rulebookEnvironmentKey)),
            rulebookOnly: rulebookOnly,
            codeRules: Self.flagOrEnvironment(codeRules, environment: EnvLoader.value(for: Self.codeRulesEnvironmentKey)),
            appVersion: appVersion,
            gitleaksReport: gitleaksReport,
            runGitleaks: gitleaks,
            waiverApprovers: Self.waiverApprovers(environment: EnvLoader.value(for: Self.waiverApproversEnvironmentKey)),
            baselineFile: baseline,
            saveBaselineFile: saveBaseline,
            outputFile: output,
            format: format,
            toolVersion: appitool.configuration.version
        ))
        let report = outcome.result.report

        if let printed = outcome.printedReport {
            // stdout carries the report; notices go to stderr so the output stays parseable.
            for notice in outcome.notices {
                FileHandle.standardError.write(Data("🟡 \(notice)\n".utf8))
            }
            Log(printed, terminator: "")
        } else {
            for notice in outcome.notices {
                Log("🟡 \(notice)".yellow)
            }
            if let knowledge = report.knowledge, knowledge.wasGiven {
                for line in knowledge.lines { Log(line.dim) }
            }
            for line in ComplianceCheckCommand.summaryLines(report, layout: outcome.result.layout, source: outcome.sourceDescription, silent: silent, showLayout: !outcome.artifactOnly) {
                Log(line)
            }
            if let review = report.semanticReview {
                for line in ComplianceCheckCommand.semanticLines(review, silent: silent) {
                    Log(line)
                }
            }
            if let written = outcome.writtenReport {
                Log("🟢 Report written to \(written.path)".green)
            }
            if let runtimeOutput = outcome.runtimeOutput {
                Log("🟢 Simulator screenshots, logs and transcript in \(runtimeOutput.path)".green)
            }
        }
        if let baselineFile = outcome.writtenBaseline {
            let message = "🟢 Baseline saved to \(baselineFile.path)"
            if outcome.printedReport != nil {
                FileHandle.standardError.write(Data((message + "\n").utf8))
            } else {
                Log(message.green)
            }
        }

        if let slackDestination, (slackOn ?? .red).posts(report.verdict) {
            await Self.postSlack(ComplianceSlack.message(report, source: outcome.sourceDescription), to: slackDestination,
                                 toStandardError: outcome.printedReport != nil)
        }

        if failOnSetting.fails(report.verdict) {
            throw ExitCode(1)
        }
    }

    /// Posts to Slack; a failed post is reported and does not fail the run.
    static func postSlack(_ message: ComplianceSlack.Message, to destination: ComplianceSlack.Destination, toStandardError: Bool) async {
        let line: String
        do {
            try await ComplianceSlack.post(message, to: destination)
            line = "🟢 Slack summary sent."
        } catch {
            line = "🚧 Failed to send the Slack summary: \(error.localizedDescription)"
        }
        if toStandardError {
            FileHandle.standardError.write(Data((line + "\n").utf8))
        } else {
            Log(line.dim)
        }
    }

    /// The environment variable `--rulebook` falls back to.
    static let rulebookEnvironmentKey = "APPITOOL_COMPLIANCE_RULEBOOK"
    /// The flag, else the environment variable; nil leaves the setting to the config. Used for
    /// `--rulebook` and `--code-rules`, each a folder or a git URL.
    static func flagOrEnvironment(_ flag: String?, environment: String?) -> String? {
        flag ?? CLIValues.trimmedNonEmpty(environment)
    }
    /// The environment variable `--code-rules` falls back to.
    static let codeRulesEnvironmentKey = "APPITOOL_COMPLIANCE_CODE_RULES"
    /// The environment variable `--fail-on` falls back to, so an organisation variable can set it for every app.
    static let failOnEnvironmentKey = "APPITOOL_COMPLIANCE_FAIL_ON"
    /// Comma-separated emails allowed to approve a waiver; unset accepts any email.
    static let waiverApproversEnvironmentKey = "APPITOOL_WAIVER_APPROVERS"

    /// `--fail-on`, else the environment variable, else `never`.
    static func resolveFailOn(flag: FailOn?, environment: String?) throws -> FailOn {
        if let flag { return flag }
        guard let raw = CLIValues.trimmedNonEmpty(environment) else { return .never }
        guard let value = FailOn(rawValue: raw.lowercased()) else {
            throw CommandError("\(failOnEnvironmentKey) is \"\(raw)\"; expected red, yellow or never.")
        }
        return value
    }

    /// The approvers list from the environment: emails split on commas; nil when unset or empty.
    static func waiverApprovers(environment: String?) -> [String]? {
        guard let raw = CLIValues.trimmedNonEmpty(environment) else { return nil }
        let emails = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return emails.isEmpty ? nil : emails
    }

    /// The App Store Connect app to read: `--app-id`, else the app whose bundle id is `--bundle-id`,
    /// `APPLE_BUNDLE_ID` or the scanned project's Xcode project's.
    func storeConnectAppId(service: AppStoreService, workingDirectory: URL) async throws -> String {
        if let explicit = CLIValues.trimmedNonEmpty(appId) {
            return explicit
        }
        let projectRoot = Self.identityRoot(source: source, path: path, workingDirectory: workingDirectory)
        guard let resolvedBundleId = await Self.bundleId(bundleId, projectRoot: projectRoot) else {
            throw CommandError(
                "--app-store-connect needs the app to read.",
                hint: "Pass --app-id or --bundle-id, set APPLE_BUNDLE_ID in .env, or scan a project with an Xcode project (in its root or ios/ folder)."
            )
        }
        guard let found = try await service.resolveAppIds([resolvedBundleId]).first else {
            throw CommandError("App with bundle ID '\(resolvedBundleId)' was not found in App Store Connect.")
        }
        return found
    }

    /// Store assets outside the config file: `--store-assets`, then `STORE_ASSETS_PATH/apple`, then
    /// `~/.appitool/assets/<bundle id>/apple`. The bundle id is only looked up when neither of the first
    /// two is set.
    func storeAssetsLocation(workingDirectory: URL) async throws -> StoreAssetsLocation {
        try await Self.storeAssetsLocation(storeAssets, bundleId: bundleId,
                                           projectRoot: Self.identityRoot(source: source, path: path, workingDirectory: workingDirectory),
                                           workingDirectory: workingDirectory)
    }

    /// The local project the app's identity is read from when no option or `.env` variable gives it:
    /// `--source` when it is a directory, else (nothing but the repository scanned) the enclosing git
    /// repository or the working directory, as the scan itself picks. Nil for a git URL, which is not
    /// cloned yet, and for `--path` alone.
    static func identityRoot(source: String?, path: String?, workingDirectory: URL) -> URL? {
        if let source {
            return ComplianceCheckTask.isRemote(source) ? nil : ComplianceCheckTask.resolve(source, from: workingDirectory)
        }
        guard path == nil else { return nil }
        return ComplianceCheckTask.gitRoot(from: workingDirectory) ?? workingDirectory
    }

    /// `--bundle-id`, else `APPLE_BUNDLE_ID`, else the main target's bundle id in `projectRoot`'s Xcode
    /// project (its root or `ios/` folder), else `ios.bundleIdentifier` from its Expo config.
    static func bundleId(_ explicit: String?, projectRoot: URL?) async -> String? {
        if let projectRoot {
            return await AppIdentifierResolver.iosBundleId(explicit: explicit, projectRoot: projectRoot)
        }
        return await AppIdentifierResolver.iosBundleId(explicit: explicit, detectFromProject: false)
    }

    /// The store assets location for `compliance check` and `compliance review`.
    static func storeAssetsLocation(_ storeAssets: String?, bundleId: String?, projectRoot: URL?, workingDirectory: URL) async throws -> StoreAssetsLocation {
        if let storeAssets {
            let url = ComplianceCheckTask.resolve(storeAssets, from: workingDirectory)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw CommandError("--store-assets is not a directory: \(storeAssets)")
            }
            return StoreAssetsLocation(explicit: url)
        }
        if let customRoot = AppitoolPaths.customStoreAssetsRoot() {
            return StoreAssetsLocation(environment: AppitoolPaths.assetsDirectory(project: "", store: "apple", customRoot: customRoot))
        }
        guard let resolvedBundleId = await Self.bundleId(bundleId, projectRoot: projectRoot) else {
            return StoreAssetsLocation()
        }
        return StoreAssetsLocation(fallback: AppitoolPaths.assetsDirectory(project: resolvedBundleId, store: "apple", customRoot: nil))
    }

    /// The console summary: the scanned source, the layout, the verdict line and, unless silent,
    /// every live failure, warning and not-audited check.
    static func summaryLines(_ report: Report, layout: Layout, source: String, silent: Bool, showLayout: Bool = true) -> [String] {
        let summary = report.summary
        var lines: [String] = []
        lines.append("Scanned \(source)".dim)
        if showLayout { lines.append(layout.summary.dim) }
        if !silent {
            for finding in report.findings where !finding.suppressed && finding.waiver == nil {
                switch finding.severity {
                case .fail: lines.append("  🔴 " + describe(finding))
                case .warn: lines.append("  🟡 " + describe(finding))
                case .skip: lines.append("  💡 " + describe(finding))
                case .pass, .resolved: break
                }
            }
        }
        let counts = "\(summary.fail) fail, \(summary.warn) warn, \(summary.pass) pass, \(summary.notAudited) not audited, \(summary.suppressed) suppressed" + (summary.waived > 0 ? ", \(summary.waived) waived" : "")
        let line: String
        switch report.verdict {
        case .green: line = "🟢 Compliance verdict: GREEN (\(counts))".green
        case .yellow: line = "🟡 Compliance verdict: YELLOW (\(counts))".yellow
        case .red: line = "🔴 Compliance verdict: RED (\(counts))".red
        }
        lines.append(line)
        return lines
    }

    /// The semantic review's console lines: its findings unless silent, then its counts.
    static func semanticLines(_ review: SemanticReview.Review, silent: Bool) -> [String] {
        var lines: [String] = []
        if !silent {
            for result in review.findings {
                let at = result.evidence.first.map { " [\($0)]" } ?? ""
                lines.append("  💡 \(result.check.guideline) \(result.summary.isEmpty ? result.check.question : result.summary)\(at)")
            }
        }
        let others = review.results.count - review.findings.count
        lines.append("💡 Semantic review (advisory, not in the verdict): \(review.findings.count) finding(s), \(others) other check(s)")
        return lines
    }

    static func describe(_ finding: Finding) -> String {
        guard let location = finding.location else { return finding.message }
        return "\(finding.message) [\(location)]"
    }
}
