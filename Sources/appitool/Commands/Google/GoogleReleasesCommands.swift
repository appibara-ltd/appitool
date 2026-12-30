import ArgumentParser
import Foundation
import GooglePlayStoreAPI
import GoogleServices
import Rainbow

/// Google Play's names for the status of a release.
enum PlayReleaseStatus: String, CaseIterable, ExpressibleByArgument {
    case draft, inProgress, halted, completed
}

struct GoogleListReleasesCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Lists the releases of all Google Play tracks with their status and the languages of their notes."
    )

    @OptionGroup
    var app: GooglePlayAppOptions

    @Option(name: .long, help: "Only this track (e.g. internal, alpha, beta, production).")
    var track: String?

    @Option(name: .long, help: "Only the release with this version code (e.g. 42).")
    var versionCode: String?

    @Option(name: .long, help: "Only releases with this status.")
    var status: PlayReleaseStatus?

    /// The tracks that have a matching release, with only those releases.
    func matching(_ tracks: [Components.Schemas.Track]) throws -> [Components.Schemas.Track] {
        let name = CLIValues.trimmedNonEmpty(track), code = CLIValues.trimmedNonEmpty(versionCode)
        if let name, !tracks.contains(where: { $0.track == name }) {
            throw UpdatePlayReleaseNotesTask.Failure.noTrack(name, tracks: tracks.compactMap(\.track))
        }
        return tracks.filter { name == nil || $0.track == name }.compactMap { track in
            var track = track
            track.releases = track.releases?.filter { release in
                (code.map { release.versionCodes?.contains($0) == true } ?? true) && (status.map { release.status?.rawValue == $0.rawValue } ?? true)
            }
            return track.releases?.isEmpty == false ? track : nil
        }
    }

    func execute() async throws {
        let packageName = try app.requirePackageName()
        let service = try app.requireService()
        Log("🔍 Fetching releases of '\(packageName)' from Google Play...".dim)
        let tracks = try await service.withEditSession(packageName: packageName, commit: false) { editId in
            try await service.fetchTracks(packageName: packageName, editId: editId)
        }
        let filled = try matching(tracks)
        guard !filled.isEmpty else {
            Log("🟡 No releases found.".yellow)
            return
        }
        for track in filled {
            Log("\n\(track.track ?? "-")".bold)
            for release in track.releases ?? [] {
                let share = release.userFraction.map { " (\(($0 * 100).formatted())% of users)" } ?? ""
                let languages = (release.releaseNotes ?? []).compactMap(\.language).sorted()
                Log("  • ".cyan + UpdatePlayReleaseNotesTask.name(release).bold + "  \(release.status?.rawValue ?? "-")\(share)".dim
                    + "  notes: \(languages.isEmpty ? "none" : languages.joined(separator: ", "))".dim)
            }
        }
        Log("")
    }
}

struct GoogleUpdateReleaseCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "update",
        abstract: "Sets the release notes of a release that is already on a Google Play track."
    )

    @OptionGroup
    var app: GooglePlayAppOptions

    @Option(name: .long, help: "Track of the release (e.g. internal, alpha, beta, production).")
    var track: String = "internal"

    @Option(name: .long, help: "Version code of the release, e.g. 42 (defaults to the highest one on the track).")
    var versionCode: String?

    @Option(name: .long, help: "The release notes. Replaces the text of the language, and leaves other languages alone.")
    var releaseNotes: String

    @Option(name: .long, help: "Language of the text (e.g. en-US, tr-TR).")
    var notesLocale: String = "en-US"

    @Flag(name: .long, help: "Let Google Play check the change without saving it.")
    var validateOnly: Bool = false

    @Flag(name: .long, help: "Commit changes without automatically sending them for review.")
    var changesNotSentForReview: Bool = false

    @Flag(name: .long, help: "Show the release, its present text and the new one without changing anything.")
    var dryRun: Bool = false

    func validate() throws {
        guard CLIValues.trimmedNonEmpty(releaseNotes) != nil else { throw ValidationError("--release-notes is empty.") }
        guard CLIValues.trimmedNonEmpty(track) != nil else { throw ValidationError("--track is empty.") }
        guard GoogleMetadataUploadCommand.isLanguageTag(notesLocale.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ValidationError("--notes-locale '\(notesLocale)' is not a valid BCP-47 language code (e.g. en-US, tr-TR, fr-FR).")
        }
    }

    func execute() async throws {
        let track = track.trimmingCharacters(in: .whitespacesAndNewlines)
        let locale = notesLocale.trimmingCharacters(in: .whitespacesAndNewlines)
        let packageName = try app.requirePackageName()
        let service = try app.requireService()
        Log("🔍 Fetching releases of '\(packageName)' from Google Play...".dim)
        let result = try await UpdatePlayReleaseNotesTask().run(.init(
            service: service, packageName: packageName, track: track, versionCode: CLIValues.trimmedNonEmpty(versionCode),
            notes: releaseNotes, language: locale, isDryRun: dryRun, validateOnly: validateOnly,
            changesNotSentForReview: changesNotSentForReview
        ))
        ReleaseNotesLog.show(
            name: "\(result.release) on '\(track)'", locale: locale, previous: result.previous, new: releaseNotes,
            changed: result.changed, outcome: dryRun ? .dryRun : validateOnly ? .validated : .saved
        )
    }
}
