import Foundation

extension RuntimeReview {
    /// The checks a person or an agent drives by hand on the simulator (with Maestro) and reports
    /// as transcript lines: they need judgement about which screen is the paywall or which button
    /// requests a permission, so the simulator run doesn't make them itself.
    public static let agentChecks: Set<String> = [
        "dyn-paywall-visible", "dyn-restore-tap", "dyn-permission-prompt", "dyn-demo-login", "dyn-screenshot-parity",
    ]

    /// The longest message kept from a transcript line.
    static let transcriptMessageLimit = 1000

    /// What a transcript held.
    public struct TranscriptImport: Sendable, Equatable {
        /// The agent-driven observations, in order.
        public var records: [Record]
        /// `DYNAMIC-*` lines that were not imported: no check id, or a check the simulator run makes itself.
        public var ignored: [String]
    }

    /// One `DYNAMIC-PASS:`, `DYNAMIC-FINDING:` or `DYNAMIC-SKIP:` line at the start of a line:
    /// `DYNAMIC-PASS: 3.1.2 [dyn-restore-tap] — Restore opened the purchase sheet`. The check id
    /// may carry a key (`[dyn-permission-prompt:NSCameraUsageDescription]`). Any other line,
    /// including an indented one, is not a record.
    public static func parseTranscriptLine(_ raw: Substring) -> Record? {
        var line = raw
        if line.hasSuffix("\r") { line = line.dropLast() }
        let status: Status
        if line.hasPrefix("DYNAMIC-PASS:") {
            status = .pass
        } else if line.hasPrefix("DYNAMIC-FINDING:") {
            status = .finding
        } else if line.hasPrefix("DYNAMIC-SKIP:") {
            status = .skip
        } else {
            return nil
        }
        var rest = trimmed(line[line.index(after: line.firstIndex(of: ":")!)...])
        let guideline: Substring
        if let space = rest.firstIndex(where: { $0 == " " || $0 == "\t" }) {
            guideline = rest[..<space]
            rest = trimmed(rest[space...])
        } else {
            guideline = rest
            rest = ""
        }
        var check: Substring = ""
        if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
            check = rest[rest.index(after: rest.startIndex)..<close]
            rest = trimmed(rest[rest.index(after: close)...])
        }
        if rest.hasPrefix("— ") || rest.hasPrefix("- ") {
            rest = trimmed(rest.dropFirst(2))
        }
        return Record(status, String(guideline), String(check), String(rest.prefix(transcriptMessageLimit)))
    }

    /// The agent-driven observations in a transcript. Lines for the checks the simulator run makes
    /// itself are ignored, so a transcript can't stand in for an observation this run didn't make.
    public static func importTranscript(_ text: String) -> TranscriptImport {
        var result = TranscriptImport(records: [], ignored: [])
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let record = parseTranscriptLine(line) else { continue }
            if agentChecks.contains(record.base) {
                result.records.append(record)
            } else {
                result.ignored.append(record.check.isEmpty ? "a line without a check id" : record.check)
            }
        }
        return result
    }

    static func trimmed(_ text: Substring) -> Substring {
        let blank: (Character) -> Bool = { $0 == " " || $0 == "\t" }
        guard let start = text.firstIndex(where: { !blank($0) }) else { return "" }
        let end = text.lastIndex(where: { !blank($0) })!
        return text[start...end]
    }
}
