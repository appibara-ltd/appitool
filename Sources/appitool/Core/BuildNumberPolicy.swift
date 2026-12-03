import Foundation
import Rainbow

/// Single rule for the next build number / `versionCode` used by every flow preset (iOS and Android).
enum BuildNumberPolicy {
    /// Result of computing the next build number.
    struct Next: Equatable, Sendable {
        /// The new build number (`max(remote, local) + 1`).
        let value: String
        /// The value it was incremented from (the higher of `remote` and `local`).
        let base: Int
    }

    /// Returns `max(remote, local) + 1`, ignoring values that are missing or not plain integers.
    /// Using the maximum ensures the next build never goes below a local build number that was
    /// bumped manually but never uploaded, nor below the latest remote build.
    /// Returns `nil` when neither value is a valid integer.
    static func next(remote: String?, local: String?) -> Next? {
        let candidates = [remote, local].compactMap { raw -> Int? in
            guard let trimmed = CLIValues.trimmedNonEmpty(raw) else { return nil }
            return Int(trimmed)
        }
        guard let base = candidates.max() else { return nil }
        return Next(value: String(base + 1), base: base)
    }

    /// The build number to use for an explicit `--build-number`: the value itself, or `remote + 1` when it is
    /// not above the latest remote build (the store would reject it). Values that are not plain integers
    /// (e.g. iOS `1.0.42`) or an unknown remote are used as given.
    static func resolveExplicit(_ explicit: String, remote: String?) -> (value: String, adjusted: Bool) {
        guard let value = Int(explicit),
              let remoteValue = CLIValues.trimmedNonEmpty(remote).flatMap({ Int($0) }),
              value <= remoteValue else {
            return (explicit, false)
        }
        return (String(remoteValue + 1), true)
    }

    /// `resolveExplicit` with the log line for the flow output.
    static func explicit(_ explicit: String, remote: String?, label: String, sourceLabel: String) -> String {
        let resolved = resolveExplicit(explicit, remote: remote)
        if resolved.adjusted {
            Log("🟡 --build-number \(explicit) is not above the latest \(sourceLabel) \(label) \(remote ?? "-"); using \(resolved.value) instead.".yellow)
        } else {
            Log("🔢 Using \(label) \(resolved.value) from --build-number (automatic increment skipped).".dim)
        }
        return resolved.value
    }
}
