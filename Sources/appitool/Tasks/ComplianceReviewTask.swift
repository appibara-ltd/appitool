import Compliance
import Foundation

/// Prepares the semantic review of a project (the evidence bundle and the review prompt for an
/// agent such as Claude Code), and optionally sends it to a model over an API for the answers.
/// The answers go into `compliance check --review-answers`, where they are reported as advisory.
struct ComplianceReviewTask: Task {
    struct Send: Sendable {
        var provider: ComplianceReviewProvider
        var model: String
        var endpoint: URL
        /// Read from the environment by the command.
        var apiKey: String?
        /// Write the request that would be sent, and send nothing.
        var dryRun: Bool = false
    }

    struct Input: Sendable {
        /// A project directory; nil reviews the enclosing git repository (or the working directory).
        var source: String?
        var workingDirectory: URL
        var includes: [String] = []
        var excludes: [String] = []
        var configFile: String?
        var storeAssets: StoreAssetsLocation = StoreAssetsLocation()
        /// The run folder; nil uses `~/.appitool/ios/<key>/compliance-review/<timestamp>`.
        var outputDirectory: String?
        /// Names the default run folder (the bundle id when known).
        var projectKey: String?
        var send: Send?
        var toolVersion: String
    }

    struct Output: Sendable {
        let directory: URL
        let project: URL
        let bundleFile: URL
        let promptFile: URL
        /// Where the answers go: written when sent, else for the agent to write.
        let answersFile: URL
        let answersWritten: Bool
        /// The request written by a dry run.
        let requestFile: URL?
        let evidenceCount: Int
        let gapCount: Int
        /// With a TypeSafe send, the checks actually asked.
        let askedCount: Int?
        let review: SemanticReview.Review?
        let notices: [String]
    }

    static let bundleName = "review-bundle.json"
    static let promptName = "review-prompt.md"
    static let answersName = "review-answers.json"
    static let requestName = "review-request.json"
    static let replyName = "review-reply.txt"

    func run(_ input: Input) async throws -> Output {
        let fm = FileManager.default
        let root = try ComplianceReviewTask.projectRoot(input)
        var notices: [String] = []

        let options = Precheck.Options(
            sourceRoot: root,
            includeRoots: input.includes.map { ComplianceCheckTask.resolve($0, from: input.workingDirectory) },
            excludeGlobs: input.excludes,
            configFile: input.configFile.map { ComplianceCheckTask.resolve($0, from: input.workingDirectory) },
            storeAssets: input.storeAssets,
            toolVersion: input.toolVersion
        )
        // No URL check or revocation lookup is set, so the scan makes no network call.
        let result = await Precheck.run(options)
        notices += result.notices
        let files = FileIndex(
            root: root,
            extraRoots: options.includeRoots,
            excludedGlobs: IgnoreFile.load(root: root).pathGlobs + Precheck.splitGlobs(input.excludes)
        )
        let bundle = SemanticReview.bundle(
            files: files,
            project: root.path,
            storeAssets: result.layout.storeAssetsDirectory,
            scanFindings: result.report.findings
        )

        let directory = input.outputDirectory.map { ComplianceCheckTask.resolve($0, from: input.workingDirectory) }
            ?? ComplianceReviewTask.defaultDirectory(key: input.projectKey, root: root)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let bundleFile = directory.appendingPathComponent(Self.bundleName)
        let promptFile = directory.appendingPathComponent(Self.promptName)
        let answersFile = directory.appendingPathComponent(Self.answersName)
        try (bundle.json.serialized(pretty: true) + "\n").write(to: bundleFile, atomically: true, encoding: .utf8)
        let prompt = SemanticReview.prompt(bundle: bundle, bundlePath: bundleFile.path, delivery: .file(answersFile.path))
        try prompt.write(to: promptFile, atomically: true, encoding: .utf8)

        var requestFile: URL?
        var answersWritten = false
        var askedCount: Int?
        var review: SemanticReview.Review?
        if let send = input.send {
            let sender = ComplianceReviewSender(settings: .init(provider: send.provider, model: send.model, endpoint: send.endpoint, apiKey: send.apiKey))
            switch send.provider {
            case .anthropic, .openai:
                let apiPrompt = SemanticReview.apiPrompt(bundle: bundle)
                if send.dryRun {
                    let body = send.provider == .anthropic
                        ? ComplianceReviewSender.anthropicBody(model: send.model, prompt: apiPrompt)
                        : ComplianceReviewSender.openAIBody(model: send.model, prompt: apiPrompt)
                    requestFile = try Self.writeRequest(body, in: directory)
                } else {
                    let reply = try await sender.sendPrompt(apiPrompt)
                    guard let data = SemanticReview.answersJSON(inReply: reply) else {
                        let replyFile = directory.appendingPathComponent(Self.replyName)
                        try reply.write(to: replyFile, atomically: true, encoding: .utf8)
                        throw CommandError("The model's reply has no answers JSON.", hint: "The reply is in \(replyFile.path).")
                    }
                    try data.write(to: answersFile, options: .atomic)
                    answersWritten = true
                }
            case .typesafe:
                let jobs = TypeSafeReview.jobs(bundle: bundle, model: send.model)
                let asked = jobs.filter { $0.request != nil }
                askedCount = asked.count
                if send.dryRun {
                    requestFile = try Self.writeRequest(.object([
                        JSONMember("requests", .array(asked.compactMap(\.request))),
                        JSONMember("skipped", .object(jobs.compactMap { job in
                            job.skipReason.map { JSONMember(job.check.key, .string($0)) }
                        })),
                    ]), in: directory)
                } else {
                    var answers: [JSONValue] = []
                    for job in jobs {
                        guard let request = job.request else {
                            answers.append(TypeSafeReview.answer(job: job, response: nil))
                            continue
                        }
                        do {
                            let response = try await sender.sendTypeSafe(request)
                            answers.append(TypeSafeReview.answer(job: job, response: response))
                        } catch let error as ComplianceReviewSender.SendError {
                            answers.append(TypeSafeReview.answer(job: job, response: nil, error: error.message))
                        }
                    }
                    let file: JSONValue = .object([
                        JSONMember("version", .int(SemanticReview.answersVersion)),
                        JSONMember("reviewer", .string("typesafe \(send.model)")),
                        JSONMember("answers", .array(answers)),
                    ])
                    try (file.serialized(pretty: true) + "\n").write(to: answersFile, atomically: true, encoding: .utf8)
                    answersWritten = true
                }
            }
            if answersWritten {
                // Read back the way `compliance check` will, so problems show up now.
                do {
                    let imported = try SemanticReview.importAnswers(try Data(contentsOf: answersFile), root: root)
                    review = imported
                    notices += imported.notices
                } catch let error as SemanticReview.ImportError {
                    notices.append("\(answersFile.path): \(error.message).")
                }
            }
        }

        return Output(
            directory: directory,
            project: root,
            bundleFile: bundleFile,
            promptFile: promptFile,
            answersFile: answersFile,
            answersWritten: answersWritten,
            requestFile: requestFile,
            evidenceCount: bundle.evidence.count,
            gapCount: bundle.gaps.count,
            askedCount: askedCount,
            review: review,
            notices: notices
        )
    }

    static func writeRequest(_ body: JSONValue, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(requestName)
        try (body.serialized(pretty: true) + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// `--source` as a local directory, else the enclosing git repository, else the working directory.
    /// A git URL is refused: the reviewer reads the project in place, so a clone would be gone.
    static func projectRoot(_ input: Input) throws -> URL {
        guard let source = input.source else {
            return ComplianceCheckTask.gitRoot(from: input.workingDirectory) ?? input.workingDirectory
        }
        if ComplianceCheckTask.isRemote(source) {
            throw CommandError("compliance review needs a local project, not a git URL: \(source)", hint: "Clone it first and pass the folder with --source.")
        }
        let url = ComplianceCheckTask.resolve(source, from: input.workingDirectory)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CommandError("--source is not a directory: \(source)")
        }
        return url
    }

    /// `~/.appitool/ios/<bundle id or folder name>/compliance-review/<timestamp>`, outside the project.
    static func defaultDirectory(key: String?, root: URL, now: Date = Date()) -> URL {
        AppitoolPaths.platformDirectory("ios")
            .appendingPathComponent(AppitoolPaths.projectKey(identifier: key, fallback: root.lastPathComponent))
            .appendingPathComponent("compliance-review")
            .appendingPathComponent(now.appitoolTimestamp)
    }
}
