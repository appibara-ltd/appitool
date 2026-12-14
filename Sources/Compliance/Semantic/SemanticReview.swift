import Foundation

/// One semantic review check.
public struct ReviewCheck: Sendable, Equatable {
    /// Stable id, used in the answers file.
    public let key: String
    public let number: Int
    /// `A` (a concrete evidence check), `B` (needs contextual judgement) or `C` (needs images).
    public let tier: String
    public let guideline: String
    public let title: String
    public let question: String
    /// Only a reviewer that looks at the screenshots or icon can answer it.
    public let requiresVision: Bool
    /// The inputs a bounded check reads (`metadata`, `source`, `screenshots`, …); empty for an open check.
    public let evidenceInputs: [String]
    /// Facts the reviewer must establish first (`storefront`, `age_rating`, …), or skip.
    public let requiredContext: [String]
    /// When a bounded check must skip.
    public let abstainWhen: [String]
    /// How to answer it.
    public let procedure: String

    public init(
        key: String, number: Int, tier: String, guideline: String, title: String, question: String,
        requiresVision: Bool, evidenceInputs: [String] = [], requiredContext: [String] = [],
        abstainWhen: [String] = [], procedure: String
    ) {
        self.key = key
        self.number = number
        self.tier = tier
        self.guideline = guideline
        self.title = title
        self.question = question
        self.requiresVision = requiresVision
        self.evidenceInputs = evidenceInputs
        self.requiredContext = requiredContext
        self.abstainWhen = abstainWhen
        self.procedure = procedure
    }

    /// A bounded check answers only finding, no signal or skip: it never passes an app.
    public var isBounded: Bool { !evidenceInputs.isEmpty }

    /// The outcomes an answer may give.
    public var allowedOutcomes: [SemanticReview.Outcome] {
        isBounded ? [.finding, .noSignal, .skip] : [.finding, .pass, .notApplicable, .needsReview, .unsupported]
    }
}

/// The semantic review: the `ReviewCatalog` checks answered by a person or a model, outside the
/// scan. Its results are advisory. They are reported in their own section and never change the
/// verdict, and a missing or doubtful answer is never read as a pass.
public enum SemanticReview {
    public static let answersVersion = 1

    public enum Outcome: String, Sendable, CaseIterable {
        /// A concrete problem, with an evidence pointer.
        case finding
        /// The subject is there and the evidence shows it is fine.
        case pass
        /// Enough evidence shows the subject is absent.
        case notApplicable = "not_applicable"
        /// The reviewed scope showed no concern; not a pass.
        case noSignal = "no_signal"
        /// Evidence is missing, conflicting or needs a look at the running app.
        case needsReview = "needs_review"
        /// The reviewer could not inspect what the check needs (images, a URL).
        case unsupported
        /// A bounded check's required input or context is missing.
        case skip
        /// No answer was given.
        case notRun = "not_run"

        public var label: String {
            switch self {
            case .finding: return "Finding"
            case .pass: return "Pass"
            case .notApplicable: return "Not applicable"
            case .noSignal: return "No signal"
            case .needsReview: return "Needs review"
            case .unsupported: return "Unsupported"
            case .skip: return "Skipped"
            case .notRun: return "Not run"
            }
        }
    }

    /// One check's imported answer.
    public struct Result: Sendable, Equatable {
        public let check: ReviewCheck
        public var outcome: Outcome
        /// One line.
        public var summary: String
        /// A few sentences: why Apple cares, what was found, what to fix or verify.
        public var explanation: String
        /// `path:line` pointers or fetched URLs that support the answer.
        public var evidence: [String]
        /// Why the import changed or doubted the answer.
        public var note: String?
    }

    /// An imported answers file.
    public struct Review: Sendable, Equatable {
        /// Who answered (`claude-code`, a model name), as the file says.
        public var reviewer: String?
        /// One result per catalog check, in catalog order.
        public var results: [Result]
        /// Problems with the file that didn't stop the import.
        public var notices: [String]

        public func count(_ outcome: Outcome) -> Int {
            results.filter { $0.outcome == outcome }.count
        }

        public var findings: [Result] { results.filter { $0.outcome == .finding } }
    }

    public struct ImportError: Error, Sendable, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    static let summaryLimit = 300
    static let explanationLimit = 1500
    static let evidenceLimit = 10

    /// Reads an answers file:
    ///
    /// ```json
    /// {"version": 1, "reviewer": "claude-code", "answers": [
    ///   {"check": "beta-language", "outcome": "finding", "summary": "…", "explanation": "…",
    ///    "evidence": ["App/Onboarding.swift:42"]}
    /// ]}
    /// ```
    ///
    /// Each answer is checked against its catalog entry: an outcome the check can't give becomes
    /// `needs_review` (or `skip` for a bounded check), and a finding keeps only the evidence pointers
    /// that exist (relative to `root`, or absolute, or an http(s) URL); a finding left with none is
    /// doubted the same way. A check with no answer is `not_run`.
    public static func importAnswers(_ data: Data, root: URL?) throws -> Review {
        guard let json = try? JSONValue.parse(data) else {
            throw ImportError("the answers file is not valid JSON")
        }
        guard json["version"]?.intValue == answersVersion, let answers = json["answers"]?.arrayValue else {
            throw ImportError("the answers file needs \"version\": \(answersVersion) and an \"answers\" array")
        }
        var notices: [String] = []
        var byKey: [String: Result] = [:]
        let checks = Dictionary(uniqueKeysWithValues: ReviewCatalog.checks.map { ($0.key, $0) })
        var unknown: [String] = []
        var duplicate: [String] = []
        for answer in answers {
            guard let key = answer["check"]?.stringValue, let check = checks[key] else {
                unknown.append(answer["check"]?.stringValue ?? "an answer without a check")
                continue
            }
            guard byKey[key] == nil else {
                duplicate.append(key)
                continue
            }
            byKey[key] = result(check: check, answer: answer, root: root)
        }
        if !unknown.isEmpty {
            notices.append("\(unknown.count) answer(s) name no catalog check and were ignored: \(unknown.prefix(5).map(clean).joined(separator: ", "))")
        }
        if !duplicate.isEmpty {
            notices.append("\(duplicate.count) check(s) were answered twice; the first answer was kept: \(duplicate.prefix(5).joined(separator: ", "))")
        }
        let results = ReviewCatalog.checks.map { check in
            byKey[check.key] ?? Result(check: check, outcome: .notRun, summary: "no answer", explanation: "", evidence: [], note: nil)
        }
        let missing = results.filter { $0.outcome == .notRun }.count
        if missing > 0 {
            notices.append("\(missing) of \(ReviewCatalog.checks.count) semantic review checks have no answer.")
        }
        let reviewer = json["reviewer"]?.stringValue.map { String(clean($0).prefix(80)) }
        return Review(reviewer: reviewer, results: results, notices: notices)
    }

    static func result(check: ReviewCheck, answer: JSONValue, root: URL?) -> Result {
        let doubtful: Outcome = check.isBounded ? .skip : .needsReview
        var result = Result(
            check: check,
            outcome: doubtful,
            summary: String(clean(answer["summary"]?.stringValue ?? "").prefix(summaryLimit)),
            explanation: String(clean(answer["explanation"]?.stringValue ?? "").prefix(explanationLimit)),
            evidence: [],
            note: nil
        )
        let given = answer["outcome"]?.stringValue ?? ""
        guard let outcome = Outcome(rawValue: given), check.allowedOutcomes.contains(outcome) else {
            result.note = "\"\(clean(given))\" is not an outcome this check can give (\(check.allowedOutcomes.map(\.rawValue).joined(separator: ", ")))"
            return result
        }
        let pointers = (answer["evidence"]?.arrayValue ?? []).compactMap(\.stringValue).map(clean).prefix(evidenceLimit)
        let found = pointers.filter { pointerExists($0, root: root) }
        result.evidence = Array(found)
        if found.count < pointers.count {
            result.note = "\(pointers.count - found.count) evidence pointer(s) could not be found and were dropped"
        }
        if outcome == .finding && found.isEmpty {
            result.note = "a finding needs at least one evidence pointer that exists"
            return result
        }
        result.outcome = outcome
        return result
    }

    /// `path`, `path:line` or an http(s) URL. A path is read relative to `root` unless absolute;
    /// without a root, only its form is checked.
    static func pointerExists(_ pointer: String, root: URL?) -> Bool {
        if pointer.hasPrefix("https://") || pointer.hasPrefix("http://") { return pointer.count > 8 }
        var path = Substring(pointer)
        if let colon = path.lastIndex(of: ":"), !path[path.index(after: colon)...].isEmpty,
           path[path.index(after: colon)...].allSatisfy(\.isNumber) {
            path = path[..<colon]
        }
        guard !path.isEmpty else { return false }
        let expanded = (String(path) as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return FileManager.default.fileExists(atPath: expanded) }
        guard !expanded.split(separator: "/").contains("..") else { return false }
        guard let root else { return true }
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(expanded).path)
    }

    /// Control characters become spaces, so untrusted text stays on one line.
    static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map {
            $0.value < 0x20 || $0.value == 0x7F ? " " : $0
        })).trimmingCharacters(in: .whitespaces)
    }
}
