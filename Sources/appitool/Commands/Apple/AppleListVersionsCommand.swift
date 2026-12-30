import AppleServices
import AppStoreConnectAPI
import ArgumentParser
import Foundation
import Rainbow

/// Apple's `AppVersionState`, written as `metadata-rejected`.
struct AppVersionStatus: ExpressibleByArgument, Equatable {
    let state: Components.Schemas.AppVersionState

    init?(argument: String) {
        guard let state = Components.Schemas.AppVersionState.allCases.first(where: { StoreState.name($0.rawValue) == argument }) else { return nil }
        self.state = state
    }

    static var allValueStrings: [String] { Components.Schemas.AppVersionState.allCases.map { StoreState.name($0.rawValue) } }
}

/// How the lists show a state of the stores.
enum StoreState {
    static func name(_ state: String) -> String { state.lowercased().replacingOccurrences(of: "_", with: "-") }

    static func label(_ state: String) -> String {
        let name = name(state)
        if name.contains("rejected") || ["not-approved", "invalid-binary", "unresolved-issues"].contains(name) { return name.red }
        if ["ready-for-distribution", "published", "accepted", "approved", "complete"].contains(name) { return name.green }
        return name.contains("review") || name.hasPrefix("pending") || name.hasPrefix("approved") || name == "queued" ? name.yellow : name.dim
    }
}

struct AppleListVersionsCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Lists App Store versions with their build, their state, and what was sent to App Review."
    )

    @OptionGroup
    var app: AppleBuildAppOptions

    @Option(name: .customLong("app-version"), help: "Only this version (e.g. 1.2.0).")
    var appVersion: String?

    @Option(name: .long, help: "Only versions with this status now.")
    var status: AppVersionStatus?

    @Option(name: .shortAndLong, help: "Maximum number of versions to return (1-200).")
    var limit: Int = 10

    func validate() throws {
        guard (1...200).contains(limit) else { throw ValidationError("--limit must be between 1 and 200.") }
    }

    func matching(_ versions: [StoreVersion]) -> [StoreVersion] {
        Array(versions.filter { status == nil || $0.state == status?.state.rawValue }.prefix(limit))
    }

    /// Apple needs an answer or a new submission. Only its website has the message.
    static func isRejected(_ version: StoreVersion, submissions: [StoreReviewSubmission]) -> Bool {
        ["REJECTED", "METADATA_REJECTED"].contains(version.state) || submissions.contains { $0.state == "UNRESOLVED_ISSUES" }
    }

    /// `1 rejected, 2 approved`
    static func items(_ submission: StoreReviewSubmission) -> String {
        let counts = Dictionary(grouping: submission.items) { $0 }.mapValues(\.count)
        return counts.sorted { $0.key > $1.key }.map { "\($0.value) \(StoreState.name($0.key))" }.joined(separator: ", ")
    }

    func execute() async throws {
        let (service, appId, platform) = try await app.resolve()
        Log("🔍 Fetching versions from App Store Connect...".dim)
        async let allVersions = service.fetchStoreVersions(appId: appId, platform: platform, version: CLIValues.trimmedNonEmpty(appVersion))
        async let allSubmissions = service.fetchReviewSubmissions(appId: appId, platform: platform)
        let (versions, submissions) = try await (matching(allVersions), allSubmissions)
        guard !versions.isEmpty else {
            Log("🟡 No versions found.".yellow)
            return
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        func date(_ date: Date?) -> String { date.map(formatter.string) ?? "not sent yet" }
        func line(_ submission: StoreReviewSubmission) -> String {
            let items = Self.items(submission)
            return "\(date(submission.submittedDate))  ".dim + StoreState.label(submission.state) + (items.isEmpty ? "" : "  items: \(items)").dim
        }
        Log("\nFound \(versions.count) version(s):".bold)
        for version in versions {
            let sent = submissions.filter { $0.versionId == version.id }
            Log("  • ".cyan + version.version.bold + "  build \(version.buildNumber ?? "none")  ".dim + StoreState.label(version.state))
            for submission in sent { Log("      review " + line(submission)) }
            if Self.isRejected(version, submissions: sent) {
                Log("      Apple's API gives no reason. See its email, or App Store Connect → App Review.".dim)
            }
        }
        let others = submissions.filter { $0.versionId == nil }
        if status == nil, CLIValues.trimmedNonEmpty(appVersion) == nil, !others.isEmpty {
            Log("\nReviews without a version, e.g. of product pages:".bold)
            for submission in others.prefix(limit) { Log("  • ".cyan + line(submission)) }
        }
        Log("")
    }
}
