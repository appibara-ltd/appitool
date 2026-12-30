import AppleServices
import ArgumentParser
import Foundation
import Rainbow

struct AppleUpdateBuildCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Sets the TestFlight \"What to Test\" notes of a build that is already uploaded."
    )

    @OptionGroup
    var app: AppleBuildAppOptions

    @Option(name: .long, help: "Build number, e.g. 42 (defaults to the latest uploaded build).")
    var buildNumber: String?

    @Option(name: .customLong("app-version"), help: "Version of the build, e.g. 1.2.0. Needed when several versions have the same build number.")
    var appVersion: String?

    @Option(name: .long, help: "The \"What to Test\" text. Replaces the text of the language, and leaves other languages alone.")
    var releaseNotes: String

    @Option(name: .long, help: "Locale of the text (e.g. en-US, tr).")
    var notesLocale: String = "en-US"

    @Flag(name: .long, inversion: .prefixedNo, help: "Wait if App Store Connect is still processing the build.")
    var waitProcessing: Bool = false

    @Option(name: .long, help: UpdateBuildNotesTask.processingTimeoutHelp)
    var processingTimeout: Int = UpdateBuildNotesTask.defaultProcessingTimeout

    @Flag(name: .long, help: "Show the build, its present text and the new one without changing anything.")
    var dryRun: Bool = false

    func validate() throws {
        guard CLIValues.trimmedNonEmpty(releaseNotes) != nil else { throw ValidationError("--release-notes is empty.") }
        guard CLIValues.trimmedNonEmpty(notesLocale) != nil else { throw ValidationError("--notes-locale is empty.") }
        try UpdateBuildNotesTask.validate(processingTimeout: processingTimeout)
    }

    func execute() async throws {
        let (service, appId, platform) = try await app.resolve()
        let locale = notesLocale.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = try await UpdateBuildNotesTask().run(.init(
            service: service, appId: appId, platform: platform,
            version: CLIValues.trimmedNonEmpty(appVersion), buildNumber: CLIValues.trimmedNonEmpty(buildNumber),
            notes: releaseNotes, locale: locale, waitForProcessing: waitProcessing,
            processingTimeout: TimeInterval(processingTimeout * 60), isDryRun: dryRun
        ))
        ReleaseNotesLog.show(
            name: result.build.name, locale: locale, previous: result.previous,
            new: releaseNotes, changed: result.changed, outcome: dryRun ? .dryRun : .saved
        )
    }
}

/// The same output for the notes of both stores.
enum ReleaseNotesLog {
    enum Outcome { case saved, dryRun, validated }

    static func show(name: String, locale: String, previous: String, new: String, changed: Bool, outcome: Outcome) {
        guard changed else {
            Log("🟢 \(name) already has these notes (\(locale)).".green)
            return
        }
        func block(_ title: String, _ text: String) {
            Log("   \(title)".dim)
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) { Log("     \(line)") }
        }
        if !previous.isEmpty { block("Before:", previous) }
        block("New:", new.trimmingCharacters(in: .whitespacesAndNewlines))
        switch outcome {
        case .saved: Log("🟢 Set the notes of \(name) (\(locale)).".green.bold)
        case .dryRun: Log("🟡 [Dry Run] Would set the notes of \(name) (\(locale)).".yellow)
        case .validated: Log("🟢 Google Play accepts the notes of \(name) (\(locale)). Nothing was changed.".green)
        }
    }
}
