import ArgumentParser
import Compliance
import Foundation
import Rainbow

struct ComplianceReviewCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "review",
        abstract: "Prepares the semantic review: the App Store checks a scan can't judge, for an agent to answer, or sends them to a model with --send.",
        discussion: """
        Without --send, writes review-prompt.md and review-bundle.json to the run folder. Give the prompt to an agent \
        that can read the project (Claude Code, for example); it writes review-answers.json. Nothing is sent anywhere.

        With --send, the bundle (a redacted extract of the project and its store listing) goes to the provider and the \
        answers are written for you. Then fold them into the report:

          appitool compliance check --review-answers <run folder>/review-answers.json

        The answers are advisory: they are reported in their own section and never change the verdict.
        """
    )

    @Option(name: .long, help: "Project to review: a local directory. Defaults to the enclosing git repository, else the current directory.")
    var source: String?

    @Option(name: .long, help: "Config file. Defaults to .compliance.json in the project.")
    var config: String?

    @Option(name: .long, help: "Store assets folder with <locale>/metadata/*.txt (defaults to $STORE_ASSETS_PATH/apple/, an apple/ folder in the project, or ~/.appitool/assets/<bundle id>/apple/).")
    var storeAssets: String?

    @Option(name: .shortAndLong, help: "Bundle identifier that locates ~/.appitool/assets/<bundle id>/apple/ and names the run folder (defaults to APPLE_BUNDLE_ID in .env, else the main target of the reviewed project's Xcode project, in its root or ios/ folder, else ios.bundleIdentifier from its Expo config).")
    var bundleId: String?

    @Option(name: .long, help: "Path glob to leave out. Repeatable, or comma-separated.")
    var exclude: [String] = []

    @Option(name: .long, help: "Extra directory to read alongside the project. Repeatable.")
    var include: [String] = []

    @Option(name: .shortAndLong, help: "Run folder for the prompt, bundle and answers (defaults to ~/.appitool/ios/<bundle id>/compliance-review/<timestamp>/).")
    var output: String?

    @Flag(name: .long, help: "Send the review to a model over its API and write review-answers.json. The key is read from ANTHROPIC_API_KEY, OPENAI_API_KEY or TYPESAFE_API_KEY.")
    var send: Bool = false

    @Option(name: .long, help: "With --send: anthropic (default), openai (any OpenAI-compatible chat completions endpoint) or typesafe.")
    var provider: ComplianceReviewProvider = .anthropic

    @Option(name: .long, help: "With --send, the model (anthropic: claude-opus-5-5; typesafe: jev-1.13.0; required for openai).")
    var model: String?

    @Option(name: .long, help: "With --send, the full request URL, e.g. http://localhost:11434/v1/chat/completions for a local server. https, or http to this computer only.")
    var endpoint: String?

    @Flag(name: .long, help: "With --send, write the request that would be sent to review-request.json and send nothing.")
    var dryRun: Bool = false

    func execute() async throws {
        if !send, endpoint != nil || model != nil || dryRun || provider != .anthropic {
            throw CommandError("--provider, --model, --endpoint and --dry-run need --send.")
        }
        let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        var sending: ComplianceReviewTask.Send?
        if send {
            sending = try sendSettings()
        }
        let projectRoot = ComplianceCheckCommand.identityRoot(source: source, path: nil, workingDirectory: workingDirectory)
        let storeAssetsFolders = try await ComplianceCheckCommand.storeAssetsLocation(
            storeAssets, bundleId: bundleId, projectRoot: projectRoot, workingDirectory: workingDirectory
        )
        let projectKey = await ComplianceCheckCommand.bundleId(bundleId, projectRoot: projectRoot)
        if let sending, !sending.dryRun {
            Log("🟡 Sending a redacted extract of the project and store listing to \(sending.provider.displayName) (\(sending.endpoint.host ?? "")).".yellow)
        }
        let outcome = try await ComplianceReviewTask().run(.init(
            source: source,
            workingDirectory: workingDirectory,
            includes: include,
            excludes: exclude,
            configFile: config,
            storeAssets: storeAssetsFolders,
            outputDirectory: output,
            projectKey: projectKey,
            send: sending,
            toolVersion: appitool.configuration.version
        ))
        for notice in outcome.notices {
            Log("🟡 \(notice)".yellow)
        }
        for line in Self.summaryLines(outcome, provider: sending?.provider) {
            Log(line)
        }
    }

    /// The provider, model, endpoint and key for `--send`. The key comes only from the environment.
    func sendSettings() throws -> ComplianceReviewTask.Send {
        guard let model = CLIValues.trimmedNonEmpty(model) ?? provider.defaultModel else {
            throw CommandError("--provider openai needs --model.", hint: "Pass the model name the endpoint serves, e.g. --model gpt-5.")
        }
        if provider == .typesafe, !TypeSafeReview.isPinnedModel(model) {
            throw CommandError("--model for typesafe must be a pinned Jev version, e.g. \(TypeSafeReview.defaultModel).")
        }
        let url: URL
        if let endpoint {
            guard let parsed = URL(string: endpoint), ComplianceReviewSender.isAllowedEndpoint(parsed) else {
                throw CommandError("--endpoint must be an https URL, or http to localhost: \(endpoint)")
            }
            url = parsed
        } else {
            url = provider.defaultEndpoint
        }
        let apiKey = CLIValues.trimmedNonEmpty(EnvLoader.value(for: provider.apiKeyVariable))
        // A local server usually needs no key; every hosted endpoint does.
        if apiKey == nil, !dryRun, !(provider == .openai && ComplianceReviewSender.isLocalHost(url.host ?? "")) {
            throw CommandError("\(provider.apiKeyVariable) is not set.", hint: "Set it in the environment or .env, or run without --send and give review-prompt.md to an agent.")
        }
        return .init(provider: provider, model: model, endpoint: url, apiKey: apiKey, dryRun: dryRun)
    }

    static func summaryLines(_ outcome: ComplianceReviewTask.Output, provider: ComplianceReviewProvider?) -> [String] {
        var lines: [String] = []
        lines.append("Reviewed \(outcome.project.path)".dim)
        lines.append("Evidence bundle: \(outcome.evidenceCount) file(s), \(outcome.gapCount) left out or cut".dim)
        if let asked = outcome.askedCount {
            lines.append("TypeSafe: \(asked) of \(ReviewCatalog.checks.count) checks had complete evidence; the rest are skipped without a request".dim)
        }
        lines.append("🟢 Review prompt and bundle in \(outcome.directory.path)".green)
        if let requestFile = outcome.requestFile {
            lines.append("💡 Dry run: nothing was sent. The request is in \(requestFile.path)")
        } else if outcome.answersWritten {
            if let review = outcome.review {
                let counts = SemanticReview.Outcome.allCases
                    .filter { review.count($0) > 0 }
                    .map { "\(review.count($0)) \($0.label.lowercased())" }
                    .joined(separator: ", ")
                lines.append("🟢 Answers from \(provider?.displayName ?? "the model"): \(counts)".green)
            }
            lines.append("💡 Add them to the report: appitool compliance check --review-answers \(outcome.answersFile.path)")
        } else {
            lines.append("💡 Give \(outcome.promptFile.path) to an agent that can read the project; it writes \(outcome.answersFile.path).")
            lines.append("💡 Then: appitool compliance check --review-answers \(outcome.answersFile.path)")
        }
        return lines
    }
}
