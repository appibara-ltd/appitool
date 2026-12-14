import Foundation

/// The iOS SDK App Store Connect requires for an upload, and from when. Apple announces each step
/// months ahead ("Starting April 2027, iOS and iPadOS apps must be built with the iOS 27 SDK or later,
/// included in Xcode 27 or later"); an upload built with an older SDK is refused (ITMS-90725).
///
/// The built-in schedule holds Apple's announced steps. `sdkRequirements` in `.compliance.json`
/// replaces it, so a new announcement needs no new appitool:
///
/// ```json
/// { "sdkRequirements": [{ "sdk": 26, "from": "2026-04-01" }, { "sdk": 27, "from": "2027-04-01" }] }
/// ```
public struct SDKRequirements: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        /// The lowest iOS SDK major version accepted.
        public var sdk: Int
        /// The first day it applies, `YYYY-MM-DD` (UTC).
        public var from: String

        public init(sdk: Int, from: String) {
            self.sdk = sdk
            self.from = from
        }

        /// "April 2027".
        public var month: String {
            let parts = from.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, (1...12).contains(parts[1]) else { return from }
            let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
            return "\(names[parts[1] - 1]) \(parts[0])"
        }
    }

    /// Sorted by date.
    public let entries: [Entry]

    public init(_ entries: [Entry]) {
        self.entries = entries.sorted { ($0.from, $0.sdk) < ($1.from, $1.sdk) }
    }

    /// Apple's announced steps. Apple names only the month, so each date is the month's first day:
    /// the earliest the step can apply.
    public static let builtIn = SDKRequirements([
        Entry(sdk: 26, from: "2026-04-01"),
        Entry(sdk: 27, from: "2027-04-01"),
    ])

    /// `sdkRequirements` from the config, else the built-in schedule. An invalid setting is ignored
    /// with a notice.
    public static func from(_ config: PrecheckConfig) -> (requirements: SDKRequirements, notice: String?) {
        guard let value = config.lookup(["sdkRequirements"]), value != .null else { return (builtIn, nil) }
        let problem = "\(config.displayName): ignored sdkRequirements; expected a list of { \"sdk\": 27, \"from\": \"2027-04-01\" }, so the built-in schedule is used"
        guard let items = value.arrayValue, !items.isEmpty else { return (builtIn, problem) }
        var entries: [Entry] = []
        for item in items {
            guard let sdk = item["sdk"]?.intValue, sdk > 0, let from = item["from"]?.stringValue,
                  from.wholeMatch(of: #/\d{4}-\d{2}-\d{2}/#) != nil, Entry(sdk: sdk, from: from).month != from
            else { return (builtIn, problem) }
            entries.append(Entry(sdk: sdk, from: from))
        }
        return (SDKRequirements(entries), nil)
    }

    /// `now` as `YYYY-MM-DD` in UTC.
    static func day(_ now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: now)
    }

    /// The step App Store Connect applies on `now`: the highest SDK of the steps already started.
    public func inForce(at now: Date) -> Entry? {
        let today = Self.day(now)
        return entries.filter { $0.from <= today }.max { $0.sdk < $1.sdk }
    }

    /// The next announced step above the one in force, if any.
    public func upcoming(at now: Date) -> Entry? {
        let today = Self.day(now)
        let floor = inForce(at: now)?.sdk ?? 0
        return entries.filter { $0.from > today && $0.sdk > floor }.min { ($0.from, $0.sdk) < ($1.from, $1.sdk) }
    }

    public enum Verdict: Sendable, Equatable {
        /// Below the SDK in force: App Store Connect refuses the upload.
        case refused(Entry)
        /// Accepted today, but not from a coming step.
        case upcoming(Entry)
        /// Meets every announced step (or there is none).
        case meets
    }

    /// How an app built with SDK `major` fares on `now`.
    public func judge(sdk major: Int, at now: Date) -> Verdict {
        if let current = inForce(at: now), major < current.sdk { return .refused(current) }
        if let next = upcoming(at: now), major < next.sdk { return .upcoming(next) }
        return .meets
    }

    /// One sentence for a verdict, naming the SDK the app was built with (`built`, e.g. "iOS 26.2 SDK").
    public static func sentence(_ verdict: Verdict, built: String) -> String {
        switch verdict {
        case .refused(let entry):
            return "built with the \(built); App Store Connect has refused uploads below the iOS \(entry.sdk) SDK (Xcode \(entry.sdk)) since \(entry.month) (ITMS-90725)"
        case .upcoming(let entry):
            return "built with the \(built); starting \(entry.month), uploads must be built with the iOS \(entry.sdk) SDK (Xcode \(entry.sdk)) or later"
        case .meets:
            return "built with the \(built), which meets every announced App Store SDK requirement"
        }
    }
}
