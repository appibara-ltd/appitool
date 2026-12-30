import Foundation
import GooglePlayStoreAPI
import GoogleServices

/// Sets the release notes of a release that is already on a Google Play track.
struct UpdatePlayReleaseNotesTask: Task {
    typealias Release = Components.Schemas.TrackRelease

    struct Input: Sendable {
        let service: GooglePlayService
        let packageName: String
        var track = "internal"
        /// The release with the highest version code when `nil`.
        var versionCode: String?
        let notes: String
        var language = "en-US"
        var isDryRun = false
        var validateOnly = false
        var changesNotSentForReview = false
    }

    struct Output: Sendable, Equatable {
        /// `1.2.0 (42)`
        let release: String
        let previous: String
        let changed: Bool
    }

    enum Failure: LocalizedError, Equatable {
        case emptyNotes
        case noTrack(String, tracks: [String])
        case noRelease(track: String)
        case notFound(versionCode: String, track: String, releases: [String])

        var errorDescription: String? {
            switch self {
            case .emptyNotes:
                "The release notes are empty. Nothing was changed."
            case .noTrack(let track, let tracks):
                "The app has no track '\(track)'. Its tracks are: \(tracks.joined(separator: ", "))."
            case .noRelease(let track):
                "The track '\(track)' has no release."
            case .notFound(let code, let track, let releases):
                "No release with version code \(code) on the track '\(track)'. Its releases are: \(releases.joined(separator: ", "))."
            }
        }
    }

    init() {}

    @discardableResult
    func run(_ input: Input) async throws -> Output {
        let notes = input.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !notes.isEmpty else { throw Failure.emptyNotes }
        return try await input.service.withEditSession(
            packageName: input.packageName,
            validateOnly: input.validateOnly,
            changesNotSentForReview: input.changesNotSentForReview ? true : nil,
            operation: { editId in
                let tracks = try await input.service.fetchTracks(packageName: input.packageName, editId: editId)
                guard let track = tracks.first(where: { $0.track == input.track }) else {
                    throw Failure.noTrack(input.track, tracks: tracks.compactMap(\.track))
                }
                let (releases, output) = try Self.apply(
                    notes, language: input.language, versionCode: input.versionCode, to: track.releases ?? [], track: input.track
                )
                if output.changed, !input.isDryRun {
                    // An update replaces the track, so it gets all its releases.
                    _ = try await input.service.updateTrack(
                        packageName: input.packageName, editId: editId, track: input.track, releases: releases
                    )
                }
                return output
            },
            shouldCommit: { $0.changed && !input.isDryRun }
        )
    }

    /// The releases of a track with new notes in one language of one release. All else stays as it is.
    static func apply(
        _ notes: String, language: String, versionCode: String?, to releases: [Release], track: String
    ) throws -> (releases: [Release], output: Output) {
        func latestCode(_ release: Release) -> Int64 { (release.versionCodes ?? []).compactMap { Int64($0) }.max() ?? 0 }
        guard !releases.isEmpty else { throw Failure.noRelease(track: track) }
        let index: Int
        if let versionCode {
            guard let found = releases.firstIndex(where: { $0.versionCodes?.contains(versionCode) == true }) else {
                throw Failure.notFound(versionCode: versionCode, track: track, releases: releases.map(name))
            }
            index = found
        } else {
            index = releases.indices.max { latestCode(releases[$0]) < latestCode(releases[$1]) } ?? 0
        }

        var releases = releases
        var texts = releases[index].releaseNotes ?? []
        let position = texts.firstIndex { $0.language?.caseInsensitiveCompare(language) == .orderedSame }
        let previous = position.flatMap { texts[$0].text } ?? ""
        if let position { texts[position].text = notes } else { texts.append(.init(language: language, text: notes)) }
        releases[index].releaseNotes = texts
        return (releases, Output(release: name(releases[index]), previous: previous, changed: previous != notes))
    }

    /// `1.2.0 (42)`
    static func name(_ release: Release) -> String {
        let codes = (release.versionCodes ?? []).joined(separator: ", ")
        guard let name = release.name, !name.isEmpty, name != codes else { return codes.isEmpty ? "draft" : codes }
        // Play's own names have the code already: `42 (1.2.0)`.
        let words = Set(name.split { " (),".contains($0) }.map(String.init))
        return (release.versionCodes ?? []).allSatisfy(words.contains) ? name : "\(name) (\(codes))"
    }
}
