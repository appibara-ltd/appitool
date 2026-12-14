import Foundation
import Yams

/// A time-boxed, approved exception for one rule, from `.app-review/waivers.yml` (or `.yaml`,
/// `.json`) in the scanned project.
///
/// ```yaml
/// - rule: eula-link-missing
///   reason: The Terms link goes into the listing on Monday
///   approved_by: lead@example.com
///   expires: 2026-12-20
/// ```
///
/// A waived failure or warning stays in the report, under "Waived", but leaves the verdict until the
/// waiver expires. `rule` is an appitool rule id or the id of the rulebook rule a finding answers to.
public struct Waiver: Sendable, Equatable {
    public var rule: String
    public var reason: String
    public var approvedBy: String
    /// `YYYY-MM-DD`; the waiver holds through that day (UTC).
    public var expires: String

    public init(rule: String, reason: String, approvedBy: String, expires: String) {
        self.rule = rule
        self.reason = reason
        self.approvedBy = approvedBy
        self.expires = expires
    }

    /// Whether this waiver covers a finding: by its rule id or its rulebook rule's id.
    public func covers(_ finding: Finding) -> Bool {
        finding.ruleID == rule || finding.rulebook?.id == rule
    }

    public var json: JSONValue {
        .object([
            JSONMember("rule", .string(rule)),
            JSONMember("reason", .string(reason)),
            JSONMember("approved_by", .string(approvedBy)),
            JSONMember("expires", .string(expires)),
        ])
    }
}

/// The waivers file of a project: the entries in force and the ones left out, with why.
public struct WaiverFile: Sendable, Equatable {
    public static let directory = ".app-review"
    public static let fileNames = ["waivers.yml", "waivers.yaml", "waivers.json"]
    public static let defaultMaxDays = 30

    public struct Ignored: Sendable, Equatable {
        /// The rule the entry names, or `(entry n)` when it names none.
        public var entry: String
        public var why: String
    }

    /// The file read, relative to the project.
    public var path: String
    public var valid: [Waiver] = []
    public var ignored: [Ignored] = []

    /// Reads the first of `.app-review/waivers.yml`, `.yaml` or `.json` under `root`; nil when there is none.
    ///
    /// - Parameters:
    ///   - approvers: emails allowed in `approved_by` (case does not matter); nil accepts any email.
    ///   - maxDays: how far ahead `expires` may be.
    ///   - now: today, in UTC.
    public static func load(root: URL, approvers: [String]?, maxDays: Int = defaultMaxDays, now: Date) -> WaiverFile? {
        for name in fileNames {
            let relative = directory + "/" + name
            let url = root.appendingPathComponent(relative)
            guard let data = FileManager.default.contents(atPath: url.path) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            return parse(text, path: relative, json: name.hasSuffix(".json"), approvers: approvers, maxDays: maxDays, now: now)
        }
        return nil
    }

    public static func parse(_ text: String, path: String, json: Bool, approvers: [String]?, maxDays: Int, now: Date) -> WaiverFile {
        var file = WaiverFile(path: path)
        let entries: [Any]
        do {
            let parsed: Any?
            if json {
                parsed = try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
            } else {
                parsed = try Yams.load(yaml: text)
            }
            switch parsed {
            case nil, is NSNull: entries = []
            case let list as [Any]: entries = list
            case let single as [String: Any]: entries = [single]
            default:
                file.ignored.append(Ignored(entry: path, why: "not a list of waivers"))
                return file
            }
        } catch {
            file.ignored.append(Ignored(entry: path, why: "not valid \(json ? "JSON" : "YAML")"))
            return file
        }

        let allowed = approvers.map { Set($0.map { $0.lowercased() }) }
        let today = dayNumber(now)
        for (index, raw) in entries.enumerated() {
            let fields = raw as? [String: Any] ?? [:]
            let name = scalar(fields["rule"]) ?? "(entry \(index + 1))"
            func ignore(_ why: String) { file.ignored.append(Ignored(entry: name, why: why)) }

            var missing: [String] = []
            let rule = scalar(fields["rule"])
            let reason = scalar(fields["reason"])
            let approvedBy = scalar(fields["approved_by"])
            let expires = scalar(fields["expires"])
            if rule == nil { missing.append("rule") }
            if reason == nil { missing.append("reason") }
            if approvedBy == nil { missing.append("approved_by") }
            if expires == nil { missing.append("expires") }
            guard missing.isEmpty, let rule, let reason, let approvedBy, let expires else {
                ignore("missing \(missing.joined(separator: ", "))")
                continue
            }
            guard isEmail(approvedBy) else { ignore("approved_by \(approvedBy) is not an email"); continue }
            guard let day = dayNumber(expires) else { ignore("expires \(expires) is not a YYYY-MM-DD date"); continue }
            if let allowed, !allowed.contains(approvedBy.lowercased()) {
                ignore("approved_by \(approvedBy) is not in APPITOOL_WAIVER_APPROVERS")
            } else if day < today {
                ignore("expired on \(expires)")
            } else if day - today > maxDays {
                ignore("expires \(expires), more than \(maxDays) days out")
            } else {
                file.valid.append(Waiver(rule: rule, reason: reason, approvedBy: approvedBy, expires: expires))
            }
        }
        return file
    }

    /// A scalar as trimmed text; nil when absent or empty. YAML may read an unquoted date as a date.
    static func scalar(_ value: Any?) -> String? {
        let string: String?
        switch value {
        case let value as String: string = value
        case let value as Date: string = dateFormatter.string(from: value)
        case let value as Int: string = String(value)
        default: string = nil
        }
        guard let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func isEmail(_ value: String) -> Bool {
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else { return false }
        return !value.contains(where: \.isWhitespace)
    }

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// Days since 1970-01-01 (UTC) for a `YYYY-MM-DD` date, or nil.
    static func dayNumber(_ value: String) -> Int? {
        guard Rulebook.isDate(value), let date = dateFormatter.date(from: value), dateFormatter.string(from: date) == value else { return nil }
        return dayNumber(date)
    }

    static func dayNumber(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    /// Marks each live failure or warning a waiver covers. Suppressed findings are left alone.
    public func apply(to findings: [Finding]) -> [Finding] {
        guard !valid.isEmpty else { return findings }
        return findings.map { finding in
            guard !finding.suppressed, finding.severity == .fail || finding.severity == .warn,
                  let waiver = valid.first(where: { $0.covers(finding) })
            else { return finding }
            var waived = finding
            waived.waiver = waiver
            return waived
        }
    }

    public func json(applied: Int) -> JSONValue {
        .object([
            JSONMember("file", .string(path)),
            JSONMember("in_force", .array(valid.map(\.json))),
            JSONMember("waived_findings", .int(applied)),
            JSONMember("ignored", .array(ignored.map { .object([JSONMember("entry", .string($0.entry)), JSONMember("why", .string($0.why))]) })),
        ])
    }
}
