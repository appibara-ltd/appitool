import AppleServices
import AppStoreConnectAPI
import ArgumentParser
import Foundation
import Rainbow

/// Sets the TestFlight "What to Test" notes of a build that is already uploaded.
struct UpdateBuildNotesTask: Task {
    struct Input: Sendable {
        let service: AppStoreService
        let appId: String
        var platform: Components.Schemas.Platform = .IOS
        var version: String?
        /// The latest upload when `nil`.
        var buildNumber: String?
        let notes: String
        var locale = "en-US"
        var waitForProcessing = false
        var pollInterval: TimeInterval = 15
        var processingTimeout: TimeInterval = TimeInterval(UpdateBuildNotesTask.defaultProcessingTimeout * 60)
        var isDryRun = false
    }

    struct Output: Sendable, Equatable {
        let build: StoreBuild
        let previous: String
        let changed: Bool
    }

    enum Failure: LocalizedError, Equatable {
        case emptyNotes
        case notFound(wanted: String, latest: [String])
        case severalBuilds([String])
        case stillProcessing(String)
        case timedOut(String)
        case rejected(String, errors: [String])

        var errorDescription: String? {
            switch self {
            case .emptyNotes:
                "The release notes are empty. Nothing was changed."
            case .notFound(let wanted, let latest):
                latest.isEmpty
                    ? "The app has no builds in App Store Connect yet."
                    : "No build \(wanted) in App Store Connect. The latest builds are: \(latest.joined(separator: ", "))."
            case .severalBuilds(let names):
                "Several versions have this build number: \(names.joined(separator: ", ")). Add --app-version."
            case .stillProcessing(let name):
                "App Store Connect is still processing \(name), so it can't have notes yet. Try again later, or add --wait-processing."
            case .timedOut(let name):
                "App Store Connect is still processing \(name). Try again later, or wait longer with --processing-timeout."
            case .rejected(let name, let errors):
                "App Store Connect rejected \(name)" + (errors.isEmpty ? "." : ": \(errors.joined(separator: "; "))")
            }
        }
    }

    /// Minutes.
    static let defaultProcessingTimeout = 30
    static let processingTimeoutHelp: ArgumentHelp = "Minutes to wait for App Store Connect to process the build."

    static func validate(processingTimeout minutes: Int) throws {
        guard (1...1440).contains(minutes) else { throw ValidationError("--processing-timeout must be between 1 and 1440 minutes.") }
    }

    /// The command that sets the notes later.
    static func command(bundleId: String?, version: String, buildNumber: String, locale: String) -> String {
        "appitool apple builds update" + (bundleId.map { " -b \($0)" } ?? "")
            + " --app-version \(version) --build-number \(buildNumber)"
            + (locale == "en-US" ? "" : " --notes-locale \(locale)") + " --release-notes \"…\""
    }

    init() {}

    @discardableResult
    func run(_ input: Input) async throws -> Output {
        let notes = input.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !notes.isEmpty else { throw Failure.emptyNotes }

        var build = try await find(input)
        Log("🔍 Build: \(build.name.bold)")
        if build.state == .processing, input.waitForProcessing {
            build = try await wait(for: build, input)
        }
        switch build.state {
        case .processing: throw Failure.stillProcessing(build.name)
        case .failed: throw Failure.rejected(build.name, errors: build.errors)
        case .ready: break
        }
        guard let id = build.id else { throw Failure.stillProcessing(build.name) }

        let previous = try await input.service.fetchWhatsNew(buildId: id)[input.locale] ?? ""
        guard previous != notes else { return Output(build: build, previous: previous, changed: false) }
        if !input.isDryRun {
            try await input.service.setWhatsNew(buildId: id, whatsNew: notes, locale: input.locale)
        }
        return Output(build: build, previous: previous, changed: true)
    }

    private func find(_ input: Input) async throws -> StoreBuild {
        func fetch(_ version: String?, _ buildNumber: String?) async throws -> [StoreBuild] {
            try await input.service.fetchStoreBuilds(
                appId: input.appId, platform: input.platform, version: version, buildNumber: buildNumber
            )
        }
        let builds = try await fetch(input.version, input.buildNumber)
        if input.buildNumber != nil {
            guard builds.count < 2 else { throw Failure.severalBuilds(builds.map(\.name)) }
            if let build = builds.first { return build }
        } else if let latest = builds.first(where: { $0.state != .failed }) {
            return latest
        }
        let wanted = switch (input.version, input.buildNumber) {
        case (let version?, let number?): "\(version) (\(number))"
        case (let version, let number): version ?? number ?? "to update"
        }
        throw Failure.notFound(wanted: wanted, latest: try await fetch(nil, nil).prefix(5).map(\.name))
    }

    private func wait(for build: StoreBuild, _ input: Input) async throws -> StoreBuild {
        Log("⏳ Waiting for App Store Connect to process the build...".dim)
        let deadline = Date().addingTimeInterval(input.processingTimeout)
        var failures = 0
        while Date() < deadline {
            do {
                let found = try await input.service.fetchStoreBuilds(
                    appId: input.appId, platform: input.platform, version: build.version, buildNumber: build.buildNumber
                ).first
                failures = 0
                if let found, found.state != .processing { return found }
            } catch {
                // The wait takes minutes, so a short network problem must not end it.
                failures += 1
                if failures == 5 { throw error }
            }
            try await _Concurrency.Task.sleep(for: .seconds(input.pollInterval))
        }
        throw Failure.timedOut(build.name)
    }
}
