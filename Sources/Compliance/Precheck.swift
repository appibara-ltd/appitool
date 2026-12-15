import Foundation

/// App Store review compliance scanner: static checks of a repository and read-only checks of a
/// built app against the App Review Guidelines.
///
/// The library never reads environment variables and makes no network calls; the caller
/// resolves every input and passes it in.
public enum Precheck {

    public struct Options: Sendable {
        /// Repository root to scan; nil runs only the artifact checks on `artifact`.
        public var sourceRoot: URL?
        /// A built `.ipa`, `.app` or `.xcarchive` to inspect.
        public var artifact: ArtifactInput?
        /// Extra scan roots (`--include`); the layout is still detected from `sourceRoot`.
        public var includeRoots: [URL]
        /// Path globs excluded from scanning (`--exclude`), on top of `.compliance-ignore`.
        public var excludeGlobs: [String]
        /// Config file; nil reads `<sourceRoot>/.compliance.json`.
        public var configFile: URL?
        /// Store assets folders found outside the config (flag, environment, home default).
        public var storeAssets: StoreAssetsLocation
        /// Runs the store listing review (`--metadata`); nil skips it.
        public var metadataReview: MetadataReview.Inputs?
        /// Asks whether a listing URL answers a HEAD request (`--check-urls`). Only the async `run` calls it.
        public var urlCheck: MetadataReview.URLCheck?
        /// The project's own checks (`.compliance-rules.json`), run after the built-in ones when
        /// a source root is scanned.
        public var customRules: [CustomRule]
        /// A `--save-baseline` file whose findings count as accepted.
        public var baselineFile: URL?
        /// Version written into the report envelope.
        public var toolVersion: String
        /// The time date checks compare with (provisioning profile expiry).
        public var now: Date
        /// Roots a built app's signature may chain to; Apple's by default.
        public var trustAnchors: TrustAnchors
        /// Looks up whether a signing certificate was revoked (used by the async `run` only).
        public var revocation: ArtifactReview.RevocationCheck?
        /// What a run on the iOS Simulator observed (`--simulator-app`); nil when the app was not run.
        public var runtime: RuntimeReview.Input?
        /// Without `runtime`, add the record saying the runtime checks did not run.
        public var reportRuntimeGap: Bool
        /// The imported semantic review (`--review-answers`); reported on its own, outside the verdict.
        public var semanticReview: SemanticReview.Review?
        /// A rulebook folder (`--rulebook`); nil reads `rulebook` from the config, if set.
        public var rulebookDirectory: URL?
        /// How the report names `rulebookDirectory` (the URL it was fetched from); nil names its path.
        public var rulebookLocation: String?
        /// Keep only the findings of rules the rulebook names (`--rulebook-only`).
        public var rulebookOnly: Bool
        /// Emails allowed to approve a waiver; nil accepts any (`APPITOOL_WAIVER_APPROVERS` unset).
        public var waiverApprovers: [String]?
        /// The code checker's rules folder (`--code-rules`: signals.yaml, capabilities.yaml); nil reads
        /// `codeRules` from the config, if set.
        public var codeRulesDirectory: URL?
        /// How notices name `codeRulesDirectory` (the URL it was fetched from); nil names its path.
        public var codeRulesLocation: String?
        /// The version the run is about (`--app-version`): the code checker compares the project's own
        /// version with it.
        public var appVersion: String?
        /// A gitleaks report of the repository's git history (`--gitleaks-report`); nil leaves the
        /// history out of the report.
        public var gitleaksReport: URL?

        public init(
            sourceRoot: URL?,
            artifact: ArtifactInput? = nil,
            includeRoots: [URL] = [],
            excludeGlobs: [String] = [],
            configFile: URL? = nil,
            storeAssets: StoreAssetsLocation = StoreAssetsLocation(),
            metadataReview: MetadataReview.Inputs? = nil,
            urlCheck: MetadataReview.URLCheck? = nil,
            customRules: [CustomRule] = [],
            baselineFile: URL? = nil,
            toolVersion: String,
            now: Date = Date(),
            trustAnchors: TrustAnchors = .apple,
            revocation: ArtifactReview.RevocationCheck? = nil,
            runtime: RuntimeReview.Input? = nil,
            reportRuntimeGap: Bool = false,
            semanticReview: SemanticReview.Review? = nil,
            rulebookDirectory: URL? = nil,
            rulebookLocation: String? = nil,
            rulebookOnly: Bool = false,
            waiverApprovers: [String]? = nil,
            codeRulesDirectory: URL? = nil,
            codeRulesLocation: String? = nil,
            appVersion: String? = nil,
            gitleaksReport: URL? = nil
        ) {
            self.gitleaksReport = gitleaksReport
            self.appVersion = appVersion
            self.codeRulesDirectory = codeRulesDirectory
            self.codeRulesLocation = codeRulesLocation
            self.rulebookDirectory = rulebookDirectory
            self.rulebookLocation = rulebookLocation
            self.rulebookOnly = rulebookOnly
            self.waiverApprovers = waiverApprovers
            self.sourceRoot = sourceRoot
            self.artifact = artifact
            self.now = now
            self.trustAnchors = trustAnchors
            self.revocation = revocation
            self.runtime = runtime
            self.reportRuntimeGap = reportRuntimeGap
            self.semanticReview = semanticReview
            self.includeRoots = includeRoots
            self.excludeGlobs = excludeGlobs
            self.configFile = configFile
            self.storeAssets = storeAssets
            self.metadataReview = metadataReview
            self.urlCheck = urlCheck
            self.customRules = customRules
            self.baselineFile = baselineFile
            self.toolVersion = toolVersion
        }
    }

    public struct Result: Sendable {
        public let report: Report
        public let layout: Layout
        public let framework: FrameworkDetection
        public let config: PrecheckConfig
        /// Problems worth telling the user about (unreadable config or baseline, unknown ignore ids).
        public let notices: [String]
    }

    /// Runs the repository checks, then the artifact checks when an artifact is given, then the
    /// store listing review when `metadataReview` is set.
    /// Without a source root only the artifact checks (and the review) run, over an empty project.
    /// Signing certificates are not checked for revocation and listing URLs are not requested;
    /// the async overload does both.
    public static func run(_ options: Options, rules: [any PrecheckRule]? = nil) -> Result {
        let scan = Scan(options)
        defer { scan.cleanUp() }
        let knowledge = Loaded(options, scan: scan)
        let outcome = options.artifact.map {
            ArtifactReview.outcome(path: $0.path, now: options.now, anchors: options.trustAnchors, terms: knowledge.terms(Rulebook.bannedTermsRule),
                                   commonlyUsedSDKs: knowledge.commonlyUsedSDKs, appleFonts: knowledge.appleFonts)
        }
        return assemble(options, rules: rules, artifact: outcome, scan: scan, loaded: knowledge, reachable: nil)
    }

    /// As the synchronous `run`, but also asks `options.revocation` about each signing certificate
    /// and `options.urlCheck` about each listing URL.
    public static func run(_ options: Options, rules: [any PrecheckRule]? = nil) async -> Result {
        let scan = Scan(options)
        defer { scan.cleanUp() }
        let knowledge = Loaded(options, scan: scan)
        var outcome: ArtifactReview.Outcome?
        if let artifact = options.artifact {
            outcome = await ArtifactReview.review(
                path: artifact.path, now: options.now, anchors: options.trustAnchors, revocation: options.revocation,
                terms: knowledge.terms(Rulebook.bannedTermsRule), commonlyUsedSDKs: knowledge.commonlyUsedSDKs,
                appleFonts: knowledge.appleFonts
            )
        }
        var reachable: [String: Bool]?
        if let review = options.metadataReview, let urlCheck = options.urlCheck {
            var results: [String: Bool] = [:]
            for (_, url) in MetadataReview.listingURLs(layout: scan.layout, files: scan.files, inputs: review) where results[url] == nil {
                results[url] = await urlCheck(url)
            }
            reachable = results
        }
        return assemble(options, rules: rules, artifact: outcome, scan: scan, loaded: knowledge, reachable: reachable)
    }

    /// The rulebook and the project's `login` setting, read once per run before the checks.
    struct Loaded {
        let rulebook: Rulebook?
        let knowledge: Knowledge
        let login: MetadataReview.Login?
        /// The code checker's rules, when a folder was given and passed.
        let codeRules: CodeRules?
        /// Why a given code rules folder was not used.
        let codeRulesProblem: String?
        let notices: [String]

        init(_ options: Options, scan: Scan) {
            var notices: [String] = []
            (rulebook, knowledge) = Precheck.loadRulebook(options, scan: scan, notices: &notices)
            // A built app alone reads the code rules only when they are named, for the commonly used SDK list.
            (codeRules, codeRulesProblem) = options.sourceRoot == nil && options.codeRulesDirectory == nil
                ? (nil, nil) : Precheck.loadCodeRules(options, scan: scan, notices: &notices)
            if let notice = SDKRequirements.from(scan.config).notice { notices.append(notice) }
            if let value = scan.config.string("login") {
                login = MetadataReview.Login(rawValue: value)
                if login == nil {
                    notices.append("\(scan.config.displayName): ignored login \"\(value)\"; expected required, optional or none")
                }
            } else {
                login = nil
            }
            self.notices = notices
        }

        /// Apple's commonly used SDKs, from the code rules.
        var commonlyUsedSDKs: CommonlyUsedSDKs { CommonlyUsedSDKs(codeRules?.commonlyUsedSDKs ?? []) }

        /// Apple's system fonts list, from the code rules.
        var appleFonts: AppleSystemFonts { codeRules?.appleFonts ?? AppleSystemFonts() }

        /// A rulebook rule's word list, or nil.
        func terms(_ rule: String) -> [String]? {
            rulebook?.rule(rule)?.terms
        }
    }

    /// The scan root, its file index, config, ignore file and layout, read once per run.
    final class Scan {
        let root: URL
        let ignore: IgnoreFile
        let files: FileIndex
        let config: PrecheckConfig
        let layout: Layout
        let notices: [String]
        private let emptyRoot: URL?

        init(_ options: Options) {
            let fm = FileManager.default
            if let sourceRoot = options.sourceRoot {
                root = sourceRoot.standardizedFileURL
                emptyRoot = nil
            } else {
                let empty = fm.temporaryDirectory.appendingPathComponent("appitool-precheck-empty-\(UUID().uuidString)")
                try? fm.createDirectory(at: empty, withIntermediateDirectories: true)
                emptyRoot = empty
                root = empty
            }
            var notices: [String] = []
            ignore = IgnoreFile.load(root: root, customRules: Set(options.customRules.map(\.id)))
            notices += ignore.notices
            files = FileIndex(
                root: root,
                extraRoots: options.includeRoots,
                excludedGlobs: ignore.pathGlobs + Precheck.splitGlobs(options.excludeGlobs)
            )
            let configURL = options.configFile ?? root.appendingPathComponent(PrecheckConfig.defaultFileName)
            var loaded = PrecheckConfig.load(from: configURL)
            loaded.config.displayName = options.configFile?.path ?? PrecheckConfig.defaultFileName
            // Only a config the user named may send the scan outside the project.
            loaded.config.allowsPathsOutsideProject = options.configFile != nil
            if let notice = loaded.notice { notices.append(notice) }
            config = loaded.config
            layout = Layout.detect(files: files, config: loaded.config, storeAssets: options.storeAssets)
            for setting in layout.ignoredConfigPaths {
                notices.append("\(loaded.config.displayName): ignored \(setting), which points outside the scanned project (pass the config with --config to allow it)")
            }
            self.notices = notices
        }

        /// Removes the empty stand-in root of an artifact-only run.
        func cleanUp() {
            if let emptyRoot { try? FileManager.default.removeItem(at: emptyRoot) }
        }
    }

    static func assemble(
        _ options: Options,
        rules: [any PrecheckRule]?,
        artifact: ArtifactReview.Outcome?,
        scan: Scan,
        loaded: Loaded,
        reachable: [String: Bool]?
    ) -> Result {
        var notices = scan.notices + loaded.notices
        var defaultRules: [any PrecheckRule] = []
        if options.sourceRoot != nil { defaultRules += RuleRegistry.source }
        if options.artifact != nil { defaultRules += RuleRegistry.artifact }
        if options.metadataReview != nil { defaultRules += RuleRegistry.metadata }
        let selectedRules = rules ?? defaultRules

        var baseline: Baseline?
        if let baselineFile = options.baselineFile {
            let result = Baseline.load(from: baselineFile)
            baseline = result.baseline
            if let notice = result.notice { notices.append(notice) }
        }

        let files = scan.files
        let layout = scan.layout
        let framework = FrameworkDetection.detect(files: files)
        // The listing review also reads the rulebook's word lists, the project's login setting and
        // the built app's signs of a login, unless the caller set them.
        let metadataReview = options.metadataReview.map { review -> MetadataReview.Inputs in
            var review = review
            review.bannedTerms = review.bannedTerms ?? loaded.terms(Rulebook.bannedTermsRule)
            review.aiBrandTerms = review.aiBrandTerms ?? loaded.terms(Rulebook.aiBrandTermsRule)
            review.login = review.login ?? loaded.login
            review.loginSignal = review.loginSignal ?? artifact?.login
            return review
        }
        let metadataRecords = metadataReview.map {
            MetadataReview.run(layout: layout, files: files, inputs: $0, reachable: reachable)
        }
        let context = ScanContext(
            files: files,
            config: scan.config,
            layout: layout,
            framework: framework,
            suppressor: Suppressor(ignore: scan.ignore, baseline: baseline, files: files),
            artifact: options.artifact,
            now: options.now,
            artifactRecords: artifact?.records,
            artifactTextRecords: artifact?.textRecords,
            metadataReview: metadataReview,
            metadataRecords: metadataRecords,
            commonlyUsedSDKs: loaded.commonlyUsedSDKs,
            appleFonts: loaded.appleFonts
        )
        var findings = RuleRegistry.evaluate(selectedRules, context: context)
        if options.sourceRoot != nil {
            findings += CustomRules.evaluate(options.customRules, context: context)
        }
        if options.sourceRoot != nil {
            findings = addCodeChecks(findings, loaded: loaded, scan: scan, framework: framework, context: context, version: options.appVersion)
        }
        if options.sourceRoot != nil, let artifact {
            let notice = ArtifactReview.reconcile(
                &findings,
                records: artifact.records,
                artifactBundleID: artifact.bundleIdentifier,
                sourceBundleIDs: ProjectModel.bundleIdentifiers(files: files, infoPlist: layout.infoPlist)
            )
            if let notice { notices.append(notice) }
        }
        if let runtime = options.runtime {
            findings = addRuntime(runtime, to: findings, options: options, context: context, notices: &notices)
        } else if options.reportRuntimeGap {
            findings += RuntimeReview.gap(context: context)
        }
        var history: HistoryReport.Read?
        if let report = options.gitleaksReport {
            let (ignore, ignoreNotices) = HistoryReport.Ignore.from(scan.config)
            notices += ignoreNotices
            history = HistoryReport.read(report, ignore: ignore)
        }
        if let history {
            findings.append(HistoryReport.finding(history, context: context))
            if let reason = history.reason, let path = options.gitleaksReport?.path {
                notices.append("\(path): \(reason) The git history was not searched.")
            }
        }
        let rulebook = loaded.rulebook
        let knowledge = loaded.knowledge
        if let rulebook { findings = rulebook.annotate(findings) }
        var leftOut: [String]?
        if options.rulebookOnly {
            if let rulebook {
                let restricted = rulebook.restrict(findings)
                findings = restricted.kept
                leftOut = restricted.leftOut
                if !restricted.leftOut.isEmpty {
                    notices.append("--rulebook-only left out \(restricted.leftOut.count) rule(s) the rulebook does not name: \(restricted.leftOut.joined(separator: ", "))")
                }
            } else {
                notices.append("--rulebook-only had no effect: no rulebook was used, so every check ran")
            }
        }
        var waivers: WaiverFile?
        if let sourceRoot = options.sourceRoot {
            let maxDays = scan.config.string("waivers", "maxDays").flatMap(Int.init) ?? WaiverFile.defaultMaxDays
            waivers = WaiverFile.load(root: sourceRoot, approvers: options.waiverApprovers, maxDays: maxDays, now: options.now)
            if let waivers {
                findings = waivers.apply(to: findings)
                for ignored in waivers.ignored {
                    notices.append("\(waivers.path): ignored the waiver for \(ignored.entry): \(ignored.why)")
                }
            }
        }
        let gaps = context.coverage.all
        var report = Report(
            findings: findings,
            version: options.toolVersion,
            coverageSections: Coverage.sections(findings: findings, gaps: gaps, runtimeRan: options.runtime != nil, semanticRan: options.semanticReview != nil)
        )
        report.semanticReview = options.semanticReview
        report.knowledge = knowledge
        report.waivers = waivers
        report.leftOutByRulebookOnly = leftOut
        report.history = history
        // Gap records count as not audited; the summary record of the guideline checks does not.
        report.summary.notAudited = Coverage.legacySkipCount(findings) + gaps.count
        notices += artifact?.notices ?? []
        return Result(
            report: report,
            layout: layout,
            framework: framework,
            config: scan.config,
            notices: notices
        )
    }

    /// A folder named by a config key: relative to the scanned project, and inside it unless the config
    /// was named with `--config`.
    static func configFolder(_ key: String, flag: String, scan: Scan, notices: inout [String]) -> (url: URL, setting: String)? {
        guard let setting = scan.config.string(key) else { return nil }
        let expanded = (setting as NSString).expandingTildeInPath
        let resolved = (expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded)
            : scan.root.appendingPathComponent(expanded)).standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = scan.root.standardizedFileURL.resolvingSymlinksInPath().path
        let inside = resolved.path == rootPath || resolved.path.hasPrefix(rootPath + "/")
        guard inside || scan.config.allowsPathsOutsideProject else {
            notices.append("\(scan.config.displayName): ignored \(key), which points outside the scanned project (pass the config with --config, or use \(flag))")
            return nil
        }
        return (resolved, setting)
    }

    /// The rulebook folder: `options.rulebookDirectory`, else `rulebook` in the config (relative to the
    /// scanned project, and inside it unless the config was named with `--config`).
    static func loadRulebook(_ options: Options, scan: Scan, notices: inout [String]) -> (Rulebook?, Knowledge) {
        var directory = options.rulebookDirectory
        var location = options.rulebookLocation ?? directory?.path
        if directory == nil, let found = configFolder("rulebook", flag: "--rulebook", scan: scan, notices: &notices) {
            directory = found.url
            location = found.setting
        }
        guard let directory, let location else { return (nil, Knowledge(source: .none)) }
        switch Rulebook.load(directory: directory, location: location) {
        case .success(let rulebook):
            notices += rulebook.notices
            return (rulebook, Knowledge(rulebook: rulebook))
        case .failure(let error):
            notices.append("Rulebook \(location) was not used: \(error.message)")
            return (nil, Knowledge(source: .rejected(location, reason: error.message)))
        }
    }

    /// The code checker's rules folder: `options.codeRulesDirectory` (named by `codeRulesLocation`
    /// when it was cloned from a URL), else `codeRules` in the config.
    /// Returns the rules, or why a folder that was named could not be used.
    static func loadCodeRules(_ options: Options, scan: Scan, notices: inout [String]) -> (CodeRules?, String?) {
        var directory = options.codeRulesDirectory
        var location = options.codeRulesLocation ?? directory?.path
        if directory == nil, let found = configFolder("codeRules", flag: "--code-rules", scan: scan, notices: &notices) {
            directory = found.url
            location = found.setting
        }
        guard let directory, let location else { return (nil, nil) }
        switch CodeRules.load(directory: directory) {
        case .success(let rules):
            if !rules.leftOut.isEmpty {
                notices.append("Code rules \(location): left out \(rules.leftOut.count) signal(s) whose pattern this regular expression engine cannot run, so the checks that read them see no hits: \(rules.leftOut.joined(separator: ", "))")
            }
            if !rules.partial.isEmpty {
                notices.append("Code rules \(location): \(rules.partial.count) signal(s) run without the alternatives of their pattern this regular expression engine cannot run, so those shapes are not found: \(rules.partial.joined(separator: ", "))")
            }
            return (rules, nil)
        case .failure(let error):
            notices.append("Code rules \(location) were not used: \(error.message)")
            return (nil, "code rules \(location) were not used: \(error.message)")
        }
    }

    /// The React Native, Expo and Flutter code checks (and the review-mode check on every stack),
    /// folded into the source findings, with their gap records where `framework-not-audited` was.
    static func addCodeChecks(_ findings: [Finding], loaded: Loaded, scan: Scan, framework: FrameworkDetection, context: ScanContext, version: String? = nil) -> [Finding] {
        var findings = findings
        let frameworkGap = RuleID.frameworkNotAudited.rawValue
        let crossPlatform = framework.framework == .reactNative || framework.framework == .flutter
        var gaps: [Finding] = []
        if let rules = loaded.codeRules {
            let limits = CodeInventory.Limits()
            let result = CodeChecker.run(root: scan.root, rules: rules, limits: limits, version: version)
            var decides: Set<RuleID> = []
            // The code checker traces the review-mode switch to the values that turn it on, so its warning
            // replaces the source check's identifier search instead of adding a second one. On React
            // Native, Expo and Flutter it also reads the purpose texts of the Expo config and the release
            // plist, so its finding replaces the source check's there too.
            // Background modes there are mostly used through packages, which the source check's Swift-only
            // search cannot see; the code checker also counts the packages, pods and signals the code
            // rules list for each mode, so its answer replaces the source check's.
            var supersedes: Set<RuleID> = [.reviewMode]
            if result.stack.isCrossPlatform { supersedes.formUnion([.genericPurposeString, .backgroundModesUnused]) }
            if result.stack.isCrossPlatform {
                decides = CodeFindings.codeDecides
                decides.insert(.backgroundModesUnused)
                // Without a manifest of the app's own, React Native's pod install builds one: the code
                // checker reads what it will hold, so its pass resolves the source check's "no manifest".
                if scan.layout.privacyManifest.isEmpty { decides.insert(.privacyManifestParity) }
                // The release plist below the app folder: the source checks read the app folder's own.
                if let plist = result.infoPlist, let app = result.iosAppDir, CodeInventory.directory(of: plist) != app {
                    decides.insert(.attUsage)
                }
                findings.removeAll { $0.ruleID == frameworkGap }
            }
            findings = CodeFindings.merge(result.verdicts, into: findings, context: context, decides: decides, supersedes: supersedes)
            if result.stack == .unknown {
                gaps.append(CodeFindings.gap(.codeChecksNotAudited, "code — the code check did not recognise this app's stack (no React Native, Expo, Flutter or Xcode project found), so its checks did not run. Check the app's code by hand.", context: context))
            }
            if let budget = CodeFindings.budgetGap(result.skipped, limits: limits, context: context) { gaps.append(budget) }
        } else if crossPlatform {
            let why = loaded.codeRulesProblem.map { "the \($0)" }
                ?? "no code rules were given (--code-rules <folder> with signals.yaml and capabilities.yaml, APPITOOL_COMPLIANCE_CODE_RULES, or codeRules in \(PrecheckConfig.defaultFileName))"
            gaps.append(CodeFindings.gap(.codeChecksNotAudited, "code — the React Native, Expo and Flutter code checks did not run: \(why).", detail: CodeFindings.parityRules, context: context))
        }
        guard !gaps.isEmpty else { return findings }
        let at = findings.firstIndex { $0.ruleID == frameworkGap }.map { $0 + 1 } ?? 0
        findings.insert(contentsOf: gaps, at: min(at, findings.count))
        return findings
    }

    /// The runtime findings: the run's records with the shipped-bundle checks of the simulator app
    /// after the install step, folded into the static findings when the app was built from the
    /// scanned project (its bundle identifier is one the project declares).
    static func addRuntime(
        _ runtime: RuntimeReview.Input,
        to findings: [Finding],
        options: Options,
        context: ScanContext,
        notices: inout [String]
    ) -> [Finding] {
        let project = options.sourceRoot == nil ? nil : context.effectiveInfoPlist
        let bundle = RuntimeReview.bundleRecords(
            app: runtime.app, project: project?.isAvailable == true ? project?.values : nil,
            requirements: SDKRequirements.from(context.config).requirements, now: options.now
        )
        var records = runtime.records
        let insertAt = records.prefix { $0.base == "dyn-install" }.count
        records.insert(contentsOf: bundle, at: insertAt)
        let observed = RuntimeReview.findings(records, context: context.forRuntime(target: runtime.target, buildConfig: runtime.buildConfig))
        guard options.sourceRoot != nil else { return findings + observed }
        let appBundleID = ArtifactReview.bundleIdentifier(runtime.app)
        let projectBundleIDs = ProjectModel.bundleIdentifiers(files: context.files, infoPlist: context.layout.infoPlist)
        guard let appBundleID, projectBundleIDs.contains(appBundleID) else {
            notices.append("Source findings were not reconciled with the simulator app: its bundle identifier (\(appBundleID ?? "unknown")) is not one the project declares")
            return findings + observed
        }
        return RuntimeReview.reconcile(static: findings, runtime: observed, buildConfig: runtime.buildConfig, target: runtime.target)
    }

    /// `--exclude a,b --exclude c` → `[a, b, c]`.
    public static func splitGlobs(_ values: [String]) -> [String] {
        values
            .flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
