import Foundation
import Rainbow

/// A stage handler responsible for executing a specific stage in the flow pipeline.
protocol FlowStageHandler: Sendable {
    func execute(context: inout FlowContext) async throws
}

/// The execution engine that orchestrates the 7-stage flow pipeline and handles error boundaries.
struct FlowRunner: Sendable {
    let platform: FlowContext.Platform?
    let distribution: BuildCommand.Distribution?
    let isDryRun: Bool
    let bundleId: String?
    let slackUrl: String?
    let kokonoUrl: String?
    let kokonoPublicKey: String?

    init(
        platform: FlowContext.Platform? = nil,
        distribution: BuildCommand.Distribution? = nil,
        isDryRun: Bool = false,
        bundleId: String? = nil,
        slackUrl: String? = nil,
        kokonoUrl: String? = nil,
        kokonoPublicKey: String? = nil
    ) {
        self.platform = platform
        self.distribution = distribution
        self.isDryRun = isDryRun
        self.bundleId = bundleId
        self.slackUrl = slackUrl
        self.kokonoUrl = kokonoUrl
        self.kokonoPublicKey = kokonoPublicKey
    }

    /// Runs the complete flow using an existing context, automatically resolving preset stage handlers.
    func run(
        context: inout FlowContext,
        stageHandlers: [FlowStage: any FlowStageHandler] = [:]
    ) async throws {
        printHeader(context: context)

        // Validate preset requirements before executing the flow pipeline
        if let preset = context.preset {
            try preset.requirements(context: context)
        }

        // Resolve handlers: context.preset handlers as baseline, overridden by any custom stageHandlers
        let effectiveHandlers = (context.preset?.stageHandlers ?? [:]).merging(stageHandlers) {
            _, custom in custom
        }

        defer {
            let restored = context.fileRestorer.restoreAll()
            if !restored.isEmpty {
                let names = restored.map(\.lastPathComponent).sorted().joined(separator: ", ")
                Log("🔙 Restored temporary workspace file(s): \(names)".dim)
            }

            let fm = FileManager.default
            if let tempUrl = context.androidSigningTempUrl {
                try? fm.removeItem(at: tempUrl)
            }

            if context.platform == .android {
                let keystoresDir = AppitoolPaths.androidKeystoresDirectory
                if let contents = try? fm.contentsOfDirectory(atPath: keystoresDir.path), contents.isEmpty {
                    try? fm.removeItem(at: keystoresDir)
                }
            }
        }

        do {
            for stage in FlowStage.allCases {
                try await runStage(stage, context: &context, handler: effectiveHandlers[stage])
            }
            printSuccessSummary(context: context)
        } catch {
            await handleFailure(error: error, context: context)
            throw error
        }
    }

    /// Runs the complete flow through its 7 sequential stages using context built from runner properties.
    func run(
        stageHandlers: [FlowStage: any FlowStageHandler] = [:]
    ) async throws {
        guard let platform, let distribution else {
            fatalError(
                "FlowRunner must be initialized with platform and distribution, or run(context:stageHandlers:) must be called."
            )
        }
        var context = FlowContext(
            platform: platform,
            distribution: distribution,
            isDryRun: isDryRun,
            bundleId: bundleId,
            slackUrl: slackUrl,
            kokonoUrl: kokonoUrl,
            kokonoPublicKey: kokonoPublicKey
        )
        try await run(context: &context, stageHandlers: stageHandlers)
    }

    // MARK: - Stage Execution

    private func runStage(
        _ stage: FlowStage,
        context: inout FlowContext,
        handler: (any FlowStageHandler)?
    ) async throws {
        guard let handler else { return }
        context.currentStage = stage
        let stageStart = Date()
        let presetName = context.preset.map { "(\($0.name)) ".dim } ?? ""

        Log(
            "\n\(stage.emoji) [\(stage.rawValue.uppercased())] ".cyan.bold + presetName
                + stage.displayName.bold)
        Log("   " + "─".repeated(50).dim)

        Log.depth += 3
        defer { Log.depth -= 3 }

        try await handler.execute(context: &context)

        let duration = Date().timeIntervalSince(stageStart)
        context.stageDurations[stage] = duration
        Log("\(stage.emoji) \(stage.displayName) completed in \(duration.formattedDuration)".green.dim)
    }

    // MARK: - Global Error Handling

    private func handleFailure(error: Error, context: FlowContext) async {
        let failingStage = context.currentStage ?? .setup
        Log("\n" + "=".repeated(60).red.bold)
        Log("💥 FLOW EXECUTION FAILED AT STAGE: [\(failingStage.rawValue.uppercased())]".red.bold)
        Log("   Reason: \(error.localizedDescription)".red)
        Log("=".repeated(60).red.bold)

        // Dispatch failure notifications to connected webhook services (Slack, KokoNo)
        await notifyFailureWebhooks(error: error, stage: failingStage, context: context)
    }

    private func notifyFailureWebhooks(error: Error, stage: FlowStage, context: FlowContext) async {
        let totalDuration = Date().timeIntervalSince(context.startTime)
        var metadata: [String: String] = [
            "Platform": context.platform.rawValue.uppercased(),
            "Distribution": context.distribution.rawValue,
            "Failing Stage": "\(stage.emoji) \(stage.displayName)",
            "Elapsed Time": totalDuration.formattedDuration,
        ]
        if let bundleId = context.bundleId {
            let key = context.platform == .ios ? "Bundle ID" : "Package Name"
            metadata[key] = bundleId
        }

        let title = "💥 AppiFlow \(context.platform.icon) \(context.distribution.icon)"
        let message = error.localizedDescription
        let slackText = context.slackNotificationText(
            status: .failure, defaultTitle: title, defaultMessage: message, failingStage: stage, error: error
        )
        let kokonoText = context.kokonoNotificationText(
            status: .failure, defaultTitle: title, defaultMessage: message, failingStage: stage, error: error
        )
        let unknown = (slackText?.unknown ?? []) + (kokonoText?.unknown ?? []).filter { !(slackText?.unknown ?? []).contains($0) }
        if !unknown.isEmpty {
            Log("   🟡 Unknown template variable(s) left as written: \(unknown.map { "{{\($0)}}" }.joined(separator: ", "))".yellow)
        }

        guard !context.isDryRun else {
            Log("   🟡 Skipping failure notifications (dry-run mode).".yellow)
            Log("     Title:   \(title)".dim)
            Log("     Message: \(message)".dim)
            if let slackText {
                Log("     Slack title:   \(slackText.title)".dim)
                Log("     Slack message: \(slackText.message)".dim)
            }
            if let kokonoText {
                Log("     KokoNo title:   \(kokonoText.title)".dim)
                Log("     KokoNo message: \(kokonoText.message)".dim)
            }
            for (key, value) in metadata.sorted(by: { $0.key < $1.key }) {
                Log("     • \(key): \(value)".dim)
            }
            return
        }

        await NotifyTask().notifyAllConfigured(
            status: .failure,
            title: title,
            message: message,
            metadata: metadata,
            slackUrl: context.slackUrl,
            slackText: slackText.map { ($0.title, $0.message) },
            kokonoUrl: context.kokonoUrl,
            kokonoText: kokonoText.map { ($0.title, $0.message) },
            kokonoPublicKey: context.kokonoPublicKey,
            kokonoFormat: context.kokonoFormat
        )
    }

    // MARK: - Presentation Helpers

    private func printHeader(context: FlowContext) {
        Log(
            "\n"
                + "🌊 Starting AppiFlow: \(context.platform.rawValue.uppercased()) (\(context.distribution.rawValue))"
                .cyan.bold)
        if let preset = context.preset {
            Log("   Preset: \(preset.name)".magenta.bold + " - \(preset.description)".dim)
        }
        Log("   Working Directory: \(context.projectDirectory.path)".dim)
        if context.isDryRun {
            Log("   Mode: DRY RUN (No mutations will be performed)".yellow.bold)
        }
    }

    private func printSuccessSummary(context: FlowContext) {
        let totalDuration = Date().timeIntervalSince(context.startTime)
        Log("\n" + "=".repeated(60).green.bold)
        Log("🎉 FLOW COMPLETED SUCCESSFULLY".green.bold)
        Log("   Platform:     \(context.platform.rawValue.uppercased())")
        Log("   Distribution: \(context.distribution.rawValue)")
        Log("   Total Time:   \(totalDuration.formattedDuration)")
        Log("─".repeated(60).dim)
        Log("   Stage Durations:")
        for stage in FlowStage.allCases {
            let duration = context.stageDurations[stage] ?? 0.0
            let name = stage.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0)
            Log("   • \(stage.emoji) \(name): \(duration.formattedDuration)".dim)
        }
        Log("=".repeated(60).green.bold + "\n")
    }
}

extension String {
    fileprivate func repeated(_ count: Int) -> String {
        String(repeating: self, count: count)
    }
}

extension TimeInterval {
    /// Human-readable duration: `12.34s` below a minute, `1m 5s` below an hour, `1h 2m 5s` otherwise.
    /// Zero-valued trailing units are omitted (e.g. `1m`, `1h`).
    var formattedDuration: String {
        guard self >= 60 else { return String(format: "%.2fs", self) }

        let total = Int(self.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60

        var parts: [String] = []
        if hours > 0 { parts.append("\(hours)h") }
        if minutes > 0 { parts.append("\(minutes)m") }
        if seconds > 0 { parts.append("\(seconds)s") }
        return parts.joined(separator: " ")
    }
}
