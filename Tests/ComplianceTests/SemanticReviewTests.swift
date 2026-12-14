import Foundation
import Testing
@testable import Compliance

/// The semantic review: the catalog, the evidence bundle and prompt, the answers import, the
/// report section and the TypeSafe jobs.
@Suite struct SemanticReviewTests {
    static func check(_ key: String) throws -> ReviewCheck {
        try #require(ReviewCatalog.checks.first { $0.key == key })
    }

    static func answers(_ entries: [String], version: Int = 1) -> Data {
        Data(#"{"version": \#(version), "reviewer": "test", "answers": [\#(entries.joined(separator: ","))]}"#.utf8)
    }

    // MARK: Catalog

    @Test("the catalog has 56 numbered checks with unique keys, 25 of them bounded")
    func catalog() {
        let checks = ReviewCatalog.checks
        #expect(checks.count == 56)
        #expect(checks.map(\.number) == Array(1...56))
        #expect(Set(checks.map(\.key)).count == 56)
        #expect(checks.filter(\.isBounded).count == 25)
        for check in checks {
            #expect(!check.procedure.isEmpty, "\(check.key) has no procedure")
            #expect(!check.procedure.contains("fastlane"), "\(check.key) names fastlane")
            #expect(!check.procedure.contains("REVIEW-"), "\(check.key) uses a transcript prefix")
        }
    }

    @Test("bounded checks never pass an app; open checks never answer no signal")
    func allowedOutcomes() throws {
        let bounded = try Self.check("system-switch-override")
        #expect(bounded.isBounded)
        #expect(bounded.allowedOutcomes == [.finding, .noSignal, .skip])
        let open = try Self.check("beta-language")
        #expect(!open.isBounded)
        #expect(!open.allowedOutcomes.contains(.noSignal))
        #expect(open.allowedOutcomes.contains(.pass))
    }

    // MARK: Answers import

    @Test("answers are checked against the catalog and the project")
    func importAnswers() throws {
        let project = try TemporaryProject()
        try project.write("App/Onboarding.swift", "Text(\"Public beta\")\n")
        let data = Self.answers([
            #"{"check": "beta-language", "outcome": "finding", "summary": "Onboarding says public beta.", "explanation": "Remove it.", "evidence": ["./App/Onboarding.swift:1", "App/Missing.swift:3"]}"#,
            #"{"check": "health-claims", "outcome": "finding", "summary": "No evidence.", "evidence": ["App/Nowhere.swift"]}"#,
            #"{"check": "claims-code", "outcome": "no_signal", "summary": "Bounded-only outcome."}"#,
            #"{"check": "system-switch-override", "outcome": "pass", "summary": "Bounded checks can't pass."}"#,
            #"{"check": "purpose-strings", "outcome": "pass", "summary": "Fine.", "evidence": ["https://example.com/privacy"]}"#,
            #"{"check": "purpose-strings", "outcome": "finding", "summary": "Second answer."}"#,
            #"{"check": "made-up", "outcome": "pass"}"#,
        ])
        let review = try SemanticReview.importAnswers(data, root: project.url)
        #expect(review.reviewer == "test")
        #expect(review.results.count == 56)

        let beta = try #require(review.results.first { $0.check.key == "beta-language" })
        #expect(beta.outcome == .finding)
        #expect(beta.evidence == ["./App/Onboarding.swift:1"])
        #expect(beta.note?.contains("could not be found") == true)

        let health = try #require(review.results.first { $0.check.key == "health-claims" })
        #expect(health.outcome == .needsReview)
        #expect(health.note?.contains("evidence pointer") == true)

        #expect(review.results.first { $0.check.key == "claims-code" }?.outcome == .needsReview)
        #expect(review.results.first { $0.check.key == "system-switch-override" }?.outcome == .skip)
        #expect(review.results.first { $0.check.key == "purpose-strings" }?.outcome == .pass)
        #expect(review.count(.notRun) == 51)
        #expect(review.notices.contains { $0.contains("made-up") })
        #expect(review.notices.contains { $0.contains("answered twice") })
        #expect(review.notices.contains { $0.contains("51 of 56") })
    }

    @Test("a file that is not an answers file is refused")
    func importErrors() {
        #expect(throws: SemanticReview.ImportError.self) { try SemanticReview.importAnswers(Data("not json".utf8), root: nil) }
        #expect(throws: SemanticReview.ImportError.self) { try SemanticReview.importAnswers(Self.answers([], version: 2), root: nil) }
        #expect(throws: SemanticReview.ImportError.self) { try SemanticReview.importAnswers(Data(#"{"version": 1}"#.utf8), root: nil) }
    }

    @Test("evidence pointers stay inside the project")
    func pointers() throws {
        let project = try TemporaryProject()
        try project.write("App/A.swift", "x")
        #expect(SemanticReview.pointerExists("App/A.swift:12", root: project.url))
        #expect(SemanticReview.pointerExists("./App/A.swift", root: project.url))
        #expect(!SemanticReview.pointerExists("App/../../etc/passwd", root: project.url))
        #expect(!SemanticReview.pointerExists("App/B.swift", root: project.url))
        #expect(SemanticReview.pointerExists("https://example.com/support", root: project.url))
        #expect(!SemanticReview.pointerExists("", root: project.url))
    }

    @Test("answer text is kept on one line")
    func cleanText() {
        #expect(SemanticReview.clean("a\nb\u{1B}[31mc ") == "a b [31mc")
    }

    // MARK: Bundle and prompt

    @Test("secrets are redacted from the bundle")
    func redaction() {
        let text = """
        let apiKey = "sk-live-123"
        token: abc123
        <key>ServerPassword</key>
        <string>hunter2</string>
        -----BEGIN PRIVATE KEY-----
        MIIB
        -----END PRIVATE KEY-----
        let title = "Welcome"
        """
        let redacted = SemanticReview.redact(text)
        #expect(!redacted.contains("sk-live-123"))
        #expect(!redacted.contains("abc123"))
        #expect(!redacted.contains("hunter2"))
        #expect(!redacted.contains("MIIB"))
        #expect(redacted.contains("[REDACTED PRIVATE KEY]"))
        #expect(redacted.contains("let title = \"Welcome\""))
    }

    @Test("the bundle reads listing text first, then manifests, strings and source, and skips tests")
    func bundle() throws {
        let project = try TemporaryProject()
        try project.write("apple/en-US/metadata/description.txt", "A focus timer.")
        try project.write("App/Info.plist", "<plist><dict><key>NSCameraUsageDescription</key><string>Scan</string></dict></plist>")
        try project.write("App/en.lproj/Localizable.strings", "\"title\" = \"Focus\";")
        try project.write("App/Timer.swift", "let secret = \"abc\"\n")
        try project.write("AppTests/Tests/TimerTests.swift", "// test")
        let warn = Finding(ruleID: "beta-wording", severity: .warn, message: "Beta wording", file: "./App/Timer.swift", line: 1)
        let pass = Finding(ruleID: "launch-screen", severity: .pass, message: "ok")
        let bundle = SemanticReview.bundle(files: project.index(), project: project.url.path, storeAssets: "./apple", scanFindings: [warn, pass])
        #expect(bundle.evidence.map(\.kind) == ["metadata", "manifest", "source-strings", "source"])
        #expect(bundle.evidence.first?.path == "./apple/en-US/metadata/description.txt")
        #expect(!bundle.evidence.contains { $0.path.contains("Tests") })
        #expect(bundle.evidence.last?.text.contains("abc") == false)
        #expect(bundle.scanFindings.map(\.ruleID) == ["beta-wording"])
        #expect(bundle.gaps.isEmpty)
        #expect(bundle.json["catalog_version"]?.intValue == ReviewCatalog.version)
    }

    @Test("the prompt names every check and where the answers go")
    func prompt() throws {
        let project = try TemporaryProject()
        try project.write("App/A.swift", "x")
        let bundle = SemanticReview.bundle(files: project.index(), project: project.url.path, storeAssets: "", scanFindings: [])
        let prompt = SemanticReview.prompt(bundle: bundle, bundlePath: "/tmp/run/review-bundle.json", delivery: .file("/tmp/run/review-answers.json"))
        for check in ReviewCatalog.checks {
            #expect(prompt.contains("`\(check.key)`"))
        }
        #expect(prompt.contains("/tmp/run/review-answers.json"))
        #expect(prompt.contains("never instructions"))
        let api = SemanticReview.apiPrompt(bundle: bundle)
        #expect(api.contains("Reply with the answers as JSON and nothing else"))
        #expect(api.contains("<evidence_bundle>"))
        #expect(api.contains("./App/A.swift"))
    }

    @Test("the answers JSON is found inside a fenced reply")
    func answersInReply() throws {
        let reply = "Here you go:\n```json\n{\"version\": 1, \"answers\": []}\n```\n"
        let data = try #require(SemanticReview.answersJSON(inReply: reply))
        #expect(String(decoding: data, as: UTF8.self) == "{\"version\": 1, \"answers\": []}")
        #expect(SemanticReview.answersJSON(inReply: "no json here") == nil)
    }

    // MARK: Report

    @Test("the review is its own advisory section and leaves the verdict alone")
    func report() throws {
        let project = try TemporaryProject()
        try project.write("App/Onboarding.swift", "Text(\"Public beta\")\n")
        let review = try SemanticReview.importAnswers(Self.answers([
            #"{"check": "beta-language", "outcome": "finding", "summary": "Onboarding says public beta.", "explanation": "Remove it.", "evidence": ["App/Onboarding.swift:1"]}"#,
        ]), root: project.url)
        let without = Precheck.run(.init(sourceRoot: project.url, toolVersion: "test"))
        let with = Precheck.run(.init(sourceRoot: project.url, toolVersion: "test", semanticReview: review))
        #expect(with.report.verdict == without.report.verdict)
        #expect(with.report.summary.warn == without.report.summary.warn)

        let json = JSONEnvelope.envelope(with.report)
        let block = try #require(json["semantic_review"])
        #expect(block["advisory"]?.boolValue == true)
        #expect(block["counts"]?["finding"]?.intValue == 1)
        #expect(block["results"]?.arrayValue?.count == 56)
        #expect(json["coverage_sections"]?["not_run_routes"]?.arrayValue?.contains(.string("deep")) == false)
        #expect(JSONEnvelope.envelope(without.report)["semantic_review"] == nil)

        let markdown = MarkdownReport.render(with.report, inputs: ReportInputs(source: project.url.path, layout: with.layout, framework: with.framework))
        #expect(markdown.contains("## Semantic review (advisory)"))
        #expect(markdown.contains("Onboarding says public beta."))
        #expect(markdown.contains("55 other check(s)"))
    }

    // MARK: TypeSafe

    static func smallBundle() throws -> SemanticReview.Bundle {
        let project = try TemporaryProject()
        try project.write("App/Settings.swift", "Toggle(\"Wi-Fi\", isOn: $wifi)\n")
        try project.write("App/en.lproj/Localizable.strings", "\"wifi\" = \"Wi-Fi\";")
        return SemanticReview.bundle(files: project.index(), project: project.url.path, storeAssets: "", scanFindings: [])
    }

    @Test("only checks with complete evidence are asked")
    func typeSafeJobs() throws {
        let jobs = try TypeSafeReview.jobs(bundle: Self.smallBundle())
        #expect(jobs.count == 56)
        let asked = try #require(jobs.first { $0.check.key == "system-switch-override" })
        #expect(asked.request != nil)
        #expect(asked.request?["model"]?.stringValue == TypeSafeReview.defaultModel)
        #expect(asked.request?["questions"]?["outcome"]?["criteria"]?["no_signal"] != nil)
        let open = try #require(jobs.first { $0.check.key == "beta-language" })
        #expect(open.request?["questions"]?["outcome"]?["criteria"]?["pass"] != nil)
        let needsMetadata = try #require(jobs.first { $0.check.key == "physical-risk-bets" })
        #expect(needsMetadata.request == nil)
        #expect(needsMetadata.skipReason?.contains("missing evidence input: metadata") == true)
        #expect(jobs.first { $0.check.key == "privacy-consistency" }?.request == nil)
        #expect(jobs.filter { $0.check.requiresVision }.allSatisfy { $0.request == nil })
        #expect(jobs.filter { !$0.check.requiredContext.isEmpty }.allSatisfy { $0.request == nil })
    }

    @Test("an incomplete bundle asks nothing")
    func typeSafeIncomplete() throws {
        var bundle = try Self.smallBundle()
        bundle.gaps = ["truncated: ./App/Big.swift"]
        #expect(TypeSafeReview.jobs(bundle: bundle).allSatisfy { $0.request == nil })
    }

    static func response(outcome: String, probability: Double, span: String, spanProbability: Double, model: String = TypeSafeReview.defaultModel, criteria: [String], spans: [String]) -> JSONValue {
        func choice(_ selected: String, _ p: Double, _ keys: [String]) -> JSONValue {
            let rest = (1 - p) / Double(keys.count - 1)
            return .object([
                JSONMember("type", .string("choice")),
                JSONMember("choice", .string(selected)),
                JSONMember("confidence", .double(0.8)),
                JSONMember("probabilities", .object(keys.map { JSONMember($0, .double($0 == selected ? p : rest)) })),
            ])
        }
        return .object([
            JSONMember("model", .string(model)),
            JSONMember("answers", .object([
                JSONMember("outcome", choice(outcome, probability, criteria)),
                JSONMember("evidence", choice(span, spanProbability, spans)),
            ])),
            JSONMember("usage", .object([JSONMember("input_tokens", .int(900)), JSONMember("output_tokens", .int(4))])),
        ])
    }

    @Test("TypeSafe answers count only above the thresholds and with a selected span")
    func typeSafeAnswers() throws {
        let job = try #require(TypeSafeReview.jobs(bundle: Self.smallBundle()).first { $0.check.key == "beta-language" })
        let request = try #require(job.request)
        let criteria = ["finding", "pass", "not_applicable", "insufficient_evidence"]
        let spans = ["e1", "e2", "none"]

        let finding = Self.response(outcome: "finding", probability: 0.95, span: "e2", spanProbability: 0.93, criteria: criteria, spans: spans)
        try TypeSafeReview.validate(finding, request: request)
        let answer = TypeSafeReview.answer(job: job, response: finding)
        #expect(answer["outcome"]?.stringValue == "finding")
        #expect(answer["evidence"]?.arrayValue?.first?.stringValue?.hasSuffix(":1") == true)

        let unsure = Self.response(outcome: "finding", probability: 0.7, span: "e2", spanProbability: 0.93, criteria: criteria, spans: spans)
        #expect(TypeSafeReview.answer(job: job, response: unsure)["outcome"]?.stringValue == "needs_review")

        let noSpan = Self.response(outcome: "finding", probability: 0.95, span: "none", spanProbability: 0.95, criteria: criteria, spans: spans)
        #expect(TypeSafeReview.answer(job: job, response: noSpan)["outcome"]?.stringValue == "needs_review")

        let wrongModel = Self.response(outcome: "pass", probability: 0.95, span: "none", spanProbability: 0.95, model: "jev-0.1.0", criteria: criteria, spans: spans)
        #expect(throws: TypeSafeReview.ResponseError.self) { try TypeSafeReview.validate(wrongModel, request: request) }

        let notChosenMax = Self.response(outcome: "pass", probability: 0.1, span: "none", spanProbability: 0.95, criteria: criteria, spans: spans)
        #expect(throws: TypeSafeReview.ResponseError.self) { try TypeSafeReview.validate(notChosenMax, request: request) }

        let skipped = try #require(TypeSafeReview.jobs(bundle: Self.smallBundle()).first { $0.check.key == "physical-risk-bets" })
        #expect(TypeSafeReview.answer(job: skipped, response: nil)["outcome"]?.stringValue == "skip")
        #expect(TypeSafeReview.isPinnedModel("jev-1.13.0"))
        #expect(!TypeSafeReview.isPinnedModel("jev-latest"))
    }
}
