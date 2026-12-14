import Foundation

extension RuntimeReview {
    /// Contacted hosts that belong to known ad and attribution vendors, and whether the app's
    /// privacy manifest declares them in `NSPrivacyTrackingDomains`.
    public struct HostsParity: Sendable, Equatable {
        public struct Tracking: Sendable, Equatable {
            public let host: String
            public let vendor: String
            public let declared: Bool
        }

        public var contacted: [String]
        public var declared: [String]
        public var tracking: [Tracking]
        public var undeclared: [String] { tracking.filter { !$0.declared }.map(\.host) }
    }

    /// Ad and attribution vendors by domain suffix: a host matches when it is the suffix or ends in `.suffix`.
    public static let trackingDomains: [(vendor: String, suffix: String)] = [
        ("AppsFlyer", "appsflyer.com"),
        ("AppsFlyer", "appsflyersdk.com"),
        ("Adjust", "adjust.com"),
        ("Adjust", "adj.st"),
        ("Branch", "branch.io"),
        ("Branch", "app.link"),
        ("Google Ads", "doubleclick.net"),
        ("Google Ads", "googleadservices.com"),
        ("Google Ads", "googlesyndication.com"),
        ("Google Ads", "admob.com"),
        ("Meta Audience Network / FB SDK", "graph.facebook.com"),
        ("AppLovin", "applovin.com"),
        ("AppLovin", "applvn.com"),
        ("ironSource", "ironsrc.com"),
        ("ironSource", "ironsource.com"),
        ("Unity Ads", "unityads.unity3d.com"),
        ("Vungle", "vungle.com"),
        ("Chartboost", "chartboost.com"),
        ("InMobi", "inmobi.com"),
        ("Mintegral", "mintegral.com"),
        ("Pangle", "pangle.io"),
        ("Pangle", "pangleglobal.com"),
        ("Singular", "singular.net"),
        ("Kochava", "kochava.com"),
        ("Tenjin", "tenjin.io"),
        ("Tenjin", "tenjin.com"),
    ]

    /// Host names from a log stream run with CFNetwork diagnostics: request URLs and
    /// `connected to <host>` lines, lower-cased, de-duplicated and sorted. A host has a dot.
    public static func hosts(fromLog log: String) -> [String] {
        var hosts = Set<String>()
        for match in log.matches(of: #/https?://([A-Za-z0-9._-]+)/#) {
            hosts.insert(String(match.1).lowercased())
        }
        for match in log.matches(of: #/connected to ([A-Za-z0-9._-]+)/#) {
            hosts.insert(String(match.1).lowercased())
        }
        return hosts.filter { $0.contains(".") }.sorted()
    }

    /// The tracking domains a privacy manifest declares, lower-cased.
    public static func declaredTrackingDomains(_ privacyInfo: [String: Any]?) -> [String] {
        let values = privacyInfo?["NSPrivacyTrackingDomains"] as? [Any] ?? []
        return values.compactMap { $0 as? String }.map { $0.lowercased() }
    }

    static func hostMatches(_ host: String, _ suffix: String) -> Bool {
        host == suffix || host.hasSuffix("." + suffix)
    }

    public static func hostsParity(contacted: [String], declared: [String]) -> HostsParity {
        var tracking: [HostsParity.Tracking] = []
        for host in contacted {
            guard let vendor = trackingDomains.first(where: { hostMatches(host, $0.suffix) })?.vendor else { continue }
            let isDeclared = declared.contains { !$0.isEmpty && hostMatches(host, $0) }
            tracking.append(.init(host: host, vendor: vendor, declared: isDeclared))
        }
        return HostsParity(contacted: contacted, declared: declared, tracking: tracking)
    }

    /// The `dyn-hosts-contacted` record. `note` says where the hosts came from or why none were seen.
    public static func hostsRecord(_ parity: HostsParity, note: String?) -> Record {
        let suffix = note.map { " (\($0))" } ?? ""
        let count = parity.contacted.count
        if count == 0 {
            return Record(.skip, "5.1.2", "dyn-hosts-contacted", "no host observed in the capture window\(suffix)")
        }
        let undeclared = parity.tracking.filter { !$0.declared }
        if !undeclared.isEmpty {
            let list = undeclared.map { "\($0.host) (\($0.vendor))" }.joined(separator: ", ")
            return Record(.finding, "5.1.2", "dyn-hosts-contacted", "\(count) host(s) contacted; \(parity.tracking.count) belong to known ad/attribution vendors and \(undeclared.count) of those are NOT in NSPrivacyTrackingDomains: \(list)\(suffix)")
        }
        if !parity.tracking.isEmpty {
            return Record(.pass, "5.1.2", "dyn-hosts-contacted", "\(count) host(s) contacted; \(parity.tracking.count) known ad/attribution host(s), all declared in NSPrivacyTrackingDomains\(suffix)")
        }
        let shown = parity.contacted.prefix(6).joined(separator: ", ")
        return Record(.pass, "5.1.2", "dyn-hosts-contacted", "\(count) host(s) contacted, none matches a known ad/attribution vendor: \(shown)\(suffix)")
    }
}
