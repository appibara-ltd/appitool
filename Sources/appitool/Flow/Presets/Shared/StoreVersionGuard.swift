import Foundation

/// Blocks a store flow before building when the version it would ship was already released.
///
/// - App Store: once a version is approved its "train" closes, and App Store Connect rejects new builds for that
///   version or any lower one. A version in an approved or released state that is the same as or higher than the
///   flow's version is a conflict.
/// - Google Play: Play itself accepts a reused versionName, but shipping a new build under a versionName that is
///   already live in production is treated as a mistake. A production release (completed, in progress, or halted)
///   named after the versionName is a conflict.
enum StoreVersionGuard {
    struct AppStoreVersion: Equatable, Sendable {
        let version: String
        let state: String
    }

    struct PlayRelease: Equatable, Sendable {
        let track: String
        let name: String?
        let status: String?
        let versionCodes: [String]
    }

    struct ConflictError: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    /// App Store version states after approval (`appVersionState` and the older `appStoreState` values).
    static let closedAppStoreStates: Set<String> = [
        // appVersionState
        "ACCEPTED",
        "PENDING_APPLE_RELEASE",
        "PENDING_DEVELOPER_RELEASE",
        "PROCESSING_FOR_DISTRIBUTION",
        "READY_FOR_DISTRIBUTION",
        "REPLACED_WITH_NEW_VERSION",
        // appStoreState
        "PROCESSING_FOR_APP_STORE",
        "READY_FOR_SALE",
        "PREORDER_READY_FOR_SALE",
        "REMOVED_FROM_SALE",
        "DEVELOPER_REMOVED_FROM_SALE",
    ]

    /// Google Play release statuses that mean the release reached users.
    static let releasedPlayStatuses: Set<String> = ["completed", "inProgress", "halted"]

    /// The check only applies to store releases (`-d appstore`); ad-hoc and development builds go to Firebase.
    static func applies(to distribution: BuildCommand.Distribution) -> Bool {
        distribution == .appstore
    }

    /// True for dotted numeric versions (`1`, `1.2`, `1.2.0`); unresolved values such as `$(MARKETING_VERSION)` are skipped.
    static func isNumericVersion(_ version: String) -> Bool {
        version.wholeMatch(of: #/\d+(\.\d+)*/#) != nil
    }

    // MARK: - App Store

    /// The highest approved/released version that is the same as or higher than `version`, or nil when none.
    static func appStoreConflict(version: String, storeVersions: [AppStoreVersion]) -> AppStoreVersion? {
        storeVersions
            .filter { closedAppStoreStates.contains($0.state) && compareVersions($0.version, version) != .orderedAscending }
            .max { compareVersions($0.version, $1.version) == .orderedAscending }
    }

    static func appStoreConflictMessage(version: String, conflict: AppStoreVersion) -> String {
        let reason = compareVersions(conflict.version, version) == .orderedSame
            ? "version \(version) was already approved on the App Store [\(conflict.state)], so App Store Connect accepts no new builds for it"
            : "version \(version) is lower than the approved App Store version \(conflict.version) [\(conflict.state)], so App Store Connect rejects it"
        return "Cannot release: \(reason). Raise the marketing version (MARKETING_VERSION, or --app-version) and run the flow again."
    }

    // MARK: - Google Play

    /// The production release already shipped under `versionName`, or nil when none.
    static func playConflict(versionName: String, releases: [PlayRelease]) -> PlayRelease? {
        releases.first { release in
            release.track.lowercased() == "production"
                && release.status.map(releasedPlayStatuses.contains) == true
                && release.name.map { releaseName($0, matches: versionName) } == true
        }
    }

    /// Matches release names set by appitool (`1.2.0`) and Play Console's default (`60 (1.2.0)`).
    static func releaseName(_ name: String, matches versionName: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed == versionName || trimmed.hasSuffix("(\(versionName))")
    }

    static func playConflictMessage(versionName: String, conflict: PlayRelease) -> String {
        let codes = conflict.versionCodes.isEmpty ? "" : " (versionCode \(conflict.versionCodes.joined(separator: ", ")))"
        return "Cannot release: versionName \(versionName) is already released on Google Play production [\(conflict.status ?? "-")]\(codes). Raise the versionName (build.gradle, or --app-version) and run the flow again."
    }

    // MARK: - Version comparison

    /// Compares dotted numeric versions (`1.2` == `1.2.0` < `1.10`). Non-numeric parts compare as 0.
    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs.split(separator: ".").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
        let right = rhs.split(separator: ".").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
