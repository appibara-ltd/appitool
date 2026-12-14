import Compliance
import ArgumentParser
import Foundation
import Testing
@testable import appitool

@Suite("Compliance command")
struct ComplianceCommandTests {
    @Test("compliance check parses every option")
    func parsesOptions() throws {
        let command = try #require(try appitool.parseAsRoot([
            "compliance", "check",
            "--source", "https://github.com/example/app.git",
            "-o", "report.md",
            "--format", "json",
            "--config", "custom.json",
            "--rules", "rules.json",
            "--exclude", "Legacy,Generated", "--exclude", "vendor",
            "--include", "../Shared",
            "--baseline", "base.json",
            "--save-baseline", "next.json",
            "-b", "com.example.app",
            "--fail-on", "yellow",
            "--no-silent",
        ]) as? ComplianceCheckCommand)
        #expect(command.source == "https://github.com/example/app.git")
        #expect(command.output == "report.md")
        #expect(command.format == .json)
        #expect(command.config == "custom.json")
        #expect(command.rules == "rules.json")
        #expect(command.exclude == ["Legacy,Generated", "vendor"])
        #expect(command.include == ["../Shared"])
        #expect(command.baseline == "base.json")
        #expect(command.saveBaseline == "next.json")
        #expect(command.bundleId == "com.example.app")
        #expect(command.failOn == .yellow)
        #expect(command.silent == false)
    }

    @Test("defaults: never fail, silent, no format")
    func defaults() throws {
        let command = try #require(try appitool.parseAsRoot(["compliance", "check"]) as? ComplianceCheckCommand)
        #expect(command.failOn == .never)
        #expect(command.silent)
        #expect(command.format == nil)
        #expect(command.output == nil)
    }

    @Test("--fail-on decides the exit code")
    func failOn() {
        #expect(ComplianceCheckCommand.FailOn.red.fails(.red))
        #expect(!ComplianceCheckCommand.FailOn.red.fails(.yellow))
        #expect(ComplianceCheckCommand.FailOn.yellow.fails(.yellow))
        #expect(!ComplianceCheckCommand.FailOn.yellow.fails(.green))
        #expect(!ComplianceCheckCommand.FailOn.never.fails(.red))
    }

    @Test("--fail-on wins over APPITOOL_COMPLIANCE_FAIL_ON; a bad value in the variable stops the run")
    func failOnEnvironment() throws {
        #expect(try ComplianceCheckCommand.resolveFailOn(flag: nil, environment: nil) == .never)
        #expect(try ComplianceCheckCommand.resolveFailOn(flag: nil, environment: "  RED ") == .red)
        #expect(try ComplianceCheckCommand.resolveFailOn(flag: .never, environment: "red") == .never)
        #expect(throws: CommandError.self) { try ComplianceCheckCommand.resolveFailOn(flag: nil, environment: "orange") }
    }

    @Test("APPITOOL_WAIVER_APPROVERS is a comma-separated list; empty means anyone")
    func waiverApprovers() {
        #expect(ComplianceCheckCommand.waiverApprovers(environment: nil) == nil)
        #expect(ComplianceCheckCommand.waiverApprovers(environment: " , ") == nil)
        #expect(ComplianceCheckCommand.waiverApprovers(environment: "a@example.com, b@example.com,") == ["a@example.com", "b@example.com"])
    }

    @Test("--rulebook-only parses with --rulebook")
    func rulebookOnly() throws {
        let command = try #require(try appitool.parseAsRoot(["compliance", "check", "--rulebook", "rules", "--rulebook-only"]) as? ComplianceCheckCommand)
        #expect(command.rulebookOnly)
        #expect(command.rulebook == "rules")
    }

    @Test("git URLs are cloned, paths are not")
    func remoteSources() {
        #expect(ComplianceCheckTask.isRemote("https://github.com/example/app.git"))
        #expect(ComplianceCheckTask.isRemote("git@github.com:example/app.git"))
        #expect(ComplianceCheckTask.isRemote("ssh://git@host/app.git"))
        #expect(!ComplianceCheckTask.isRemote("./app"))
        #expect(!ComplianceCheckTask.isRemote("/Users/me/app"))
        #expect(!ComplianceCheckTask.isRemote("apps/my:app"))
    }

    @Test("the task scans a directory, writes the report and saves a baseline")
    func runsTask() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("compliance-task-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("App"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try "@main struct App {}".write(to: root.appendingPathComponent("App/App.swift"), atomically: true, encoding: .utf8)

        let output = try await ComplianceCheckTask().run(.init(
            source: root.path,
            workingDirectory: root,
            saveBaselineFile: "base.json",
            outputFile: "report.json",
            toolVersion: "test"
        ))
        // An app with no PrivacyInfo.xcprivacy fails the privacy manifest check.
        #expect(output.result.report.verdict == .red)
        #expect(output.writtenReport?.lastPathComponent == "report.json")
        let json = try String(contentsOf: root.appendingPathComponent("report.json"), encoding: .utf8)
        #expect(json.contains("\"verdict\": \"RED\""))
        #expect(fm.fileExists(atPath: root.appendingPathComponent("base.json").path))
        #expect(output.printedReport == nil)
    }

    @Test("the project's .compliance-rules.json runs, and a broken one stops the run")
    func customRules() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("compliance-rules-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("App"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try "@main struct App { let title = \"Beta\" }".write(to: root.appendingPathComponent("App/App.swift"), atomically: true, encoding: .utf8)
        let rules = #"{"rules": [{"id": "beta-wording", "guideline": "2.2", "message": "Beta wording", "pattern": "beta", "ignoreCase": true, "in": "repo"}]}"#
        try rules.write(to: root.appendingPathComponent(CustomRuleFile.fileName), atomically: true, encoding: .utf8)

        let output = try await ComplianceCheckTask().run(.init(source: root.path, workingDirectory: root, toolVersion: "test"))
        #expect(output.result.report.findings.contains { $0.ruleID == "beta-wording" && $0.severity == .warn })

        try #"{"rules": [{"id": "private-api", "guideline": "2.5.1", "message": "m", "pattern": "x"}]}"#
            .write(to: root.appendingPathComponent("broken.json"), atomically: true, encoding: .utf8)
        await #expect(throws: CommandError.self) {
            _ = try await ComplianceCheckTask().run(.init(source: root.path, workingDirectory: root, rulesFile: "broken.json", toolVersion: "test"))
        }
        await #expect(throws: CommandError.self) {
            _ = try await ComplianceCheckTask().run(.init(source: root.path, workingDirectory: root, rulesFile: "missing.json", toolVersion: "test"))
        }
    }

    @Test("--simulator-app takes --repeats and --ipad")
    func parsesSimulatorApp() throws {
        let command = try #require(try appitool.parseAsRoot([
            "compliance", "check", "--simulator-app", "Release-iphonesimulator/App.app", "--repeats", "5", "--ipad", "--demo-login",
        ]) as? ComplianceCheckCommand)
        #expect(command.simulatorApp == "Release-iphonesimulator/App.app")
        #expect(command.repeats == 5)
        #expect(command.ipad)
        #expect(command.demoLogin)
        let plain = try #require(try appitool.parseAsRoot(["compliance", "check"]) as? ComplianceCheckCommand)
        #expect(plain.simulatorApp == nil)
        #expect(plain.repeats == 3)
        #expect(!plain.ipad)
        #expect(!plain.demoLogin)
    }

    @Test("--runtime-transcript needs --simulator-app and an existing file")
    func runtimeTranscriptOption() throws {
        let command = try #require(try appitool.parseAsRoot([
            "compliance", "check", "--simulator-app", "App.app", "--runtime-transcript", "drive.txt",
        ]) as? ComplianceCheckCommand)
        #expect(command.runtimeTranscript == "drive.txt")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("compliance-transcript-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        #expect(throws: CommandError.self) { try ComplianceCheckTask.runtimeTranscript("drive.txt", from: root) }
        try "DYNAMIC-PASS: 2.1 [dyn-demo-login] — signed in\nDYNAMIC-PASS: 2.1 [dyn-launch] — x\n"
            .write(to: root.appendingPathComponent("drive.txt"), atomically: true, encoding: .utf8)
        let imported = try ComplianceCheckTask.runtimeTranscript("drive.txt", from: root)
        #expect(imported.records.map(\.check) == ["dyn-demo-login"])
        let notices = ComplianceCheckTask.transcriptNotices(imported, path: "drive.txt")
        #expect(notices.count == 1)
        #expect(notices[0].hasPrefix("1 line(s) of drive.txt were ignored (dyn-launch)"))
    }

    @Test("--demo-login reads the config's demoLogin section and the password it is given")
    func demoLoginConfig() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("compliance-demo-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func input(password: String?, config: String? = nil) -> ComplianceCheckTask.Input {
            .init(source: root.path, demoLogin: true, demoPassword: password, workingDirectory: root, configFile: config, toolVersion: "test")
        }
        #expect(throws: CommandError.self) { try ComplianceCheckTask.demoLogin(input(password: "secret"), root: root) }
        #expect(throws: CommandError.self) { try ComplianceCheckTask.demoLogin(input(password: "secret"), root: nil) }
        let section = #"{"demoLogin": {"user": "review@example.com", "successText": "Welcome", "failureText": "Wrong password", "environment": "test"}}"#
        try section.write(to: root.appendingPathComponent(".compliance.json"), atomically: true, encoding: .utf8)
        #expect(try ComplianceCheckTask.demoLogin(input(password: "secret"), root: root).user == "review@example.com")
        #expect(throws: CommandError.self) { try ComplianceCheckTask.demoLogin(input(password: nil), root: root) }
        try section.write(to: root.appendingPathComponent("review.json"), atomically: true, encoding: .utf8)
        #expect(try ComplianceCheckTask.demoLogin(input(password: "secret", config: "review.json"), root: nil).successText == "Welcome")
    }

    @Test("--simulator-app must be an .app folder with an Info.plist")
    func simulatorAppValidation() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("compliance-sim-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Release-iphonesimulator/App.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        #expect(throws: CommandError.self) { try ComplianceCheckTask.simulatorApp("Release-iphonesimulator/App.app", from: root) }
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.app"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        #expect(try ComplianceCheckTask.simulatorApp("Release-iphonesimulator/App.app", from: root).path == app.standardizedFileURL.path)
        #expect(throws: CommandError.self) { try ComplianceCheckTask.simulatorApp("missing.app", from: root) }

        let folder = ComplianceCheckTask.runtimeDirectory(app: app, now: Date(timeIntervalSince1970: 0))
        #expect(folder.deletingLastPathComponent().lastPathComponent == "compliance-runtime")
        #expect(folder.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "com.example.app")
    }

    @Test("the simulator run picks the newest iOS runtime and numbered iPhone, and reads the launched pid")
    func simulatorPicks() throws {
        let runtimes = try JSONValue.parse(Data(#"""
        {"runtimes": [
          {"platform": "iOS", "isAvailable": true, "version": "18.6", "identifier": "iOS-18-6"},
          {"platform": "iOS", "isAvailable": true, "version": "26.1", "identifier": "iOS-26-1"},
          {"platform": "iOS", "isAvailable": false, "version": "27.0", "identifier": "iOS-27-0"},
          {"platform": "watchOS", "isAvailable": true, "version": "30.0", "identifier": "watchOS-30"}
        ]}
        """#.utf8))
        #expect(ComplianceRuntimeTask.Session.newestRuntime(runtimes) == "iOS-26-1")

        let types = try JSONValue.parse(Data(#"""
        {"devicetypes": [
          {"productFamily": "iPhone", "name": "iPhone 9", "identifier": "iPhone-9"},
          {"productFamily": "iPhone", "name": "iPhone 17", "identifier": "iPhone-17"},
          {"productFamily": "iPhone", "name": "iPhone 17 Pro", "identifier": "iPhone-17-Pro"},
          {"productFamily": "iPad", "name": "iPad Pro 11-inch (M4)", "identifier": "iPad-Pro-11-M4"},
          {"productFamily": "iPad", "name": "iPad Air 13-inch (M3)", "identifier": "iPad-Air-13"}
        ]}
        """#.utf8))
        #expect(ComplianceRuntimeTask.Session.deviceType(types, iPad: false) == "iPhone-17")
        #expect(ComplianceRuntimeTask.Session.deviceType(types, iPad: true) == "iPad-Pro-11-M4")
        #expect(ComplianceRuntimeTask.Session.launchedPID("com.example.app: 41231\n") == 41231)
        #expect(ComplianceRuntimeTask.Session.launchedPID("") == nil)
    }

    @Test("console summary shows the verdict and, unless silent, each live issue")
    func summaryLines() {
        let report = Report(findings: [
            Finding(ruleID: "private-api", severity: .fail, message: "2.5.1 bad", file: "a.swift", line: 2),
            Finding(ruleID: "mdm", severity: .warn, message: "5.4 hidden", suppressionReason: "rule:mdm"),
        ], version: "t")
        let layout = Layout.detect(files: FileIndex(root: FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)")), config: PrecheckConfig())
        let silent = ComplianceCheckCommand.summaryLines(report, layout: layout, source: "/x", silent: true)
        let verbose = ComplianceCheckCommand.summaryLines(report, layout: layout, source: "/x", silent: false)
        #expect(silent.last?.contains("Compliance verdict: RED") == true)
        #expect(!silent.contains { $0.contains("2.5.1 bad") })
        #expect(verbose.contains { $0.contains("🔴 2.5.1 bad [a.swift:2]") })
        #expect(!verbose.contains { $0.contains("5.4 hidden") })
    }

    // MARK: Semantic review

    @Test("compliance review parses every option")
    func reviewOptions() throws {
        let command = try #require(try appitool.parseAsRoot([
            "compliance", "review",
            "--source", "App",
            "--config", "custom.json",
            "--store-assets", "store/apple",
            "-b", "com.example.app",
            "--exclude", "Legacy", "--include", "../Shared",
            "-o", "review-run",
            "--send", "--provider", "openai", "--model", "local-model",
            "--endpoint", "http://localhost:11434/v1/chat/completions",
            "--dry-run",
        ]) as? ComplianceReviewCommand)
        #expect(command.source == "App")
        #expect(command.config == "custom.json")
        #expect(command.storeAssets == "store/apple")
        #expect(command.bundleId == "com.example.app")
        #expect(command.exclude == ["Legacy"])
        #expect(command.include == ["../Shared"])
        #expect(command.output == "review-run")
        #expect(command.send)
        #expect(command.provider == .openai)
        #expect(command.model == "local-model")
        #expect(command.endpoint == "http://localhost:11434/v1/chat/completions")
        #expect(command.dryRun)

        let defaults = try #require(try appitool.parseAsRoot(["compliance", "review"]) as? ComplianceReviewCommand)
        #expect(!defaults.send)
        #expect(defaults.provider == .anthropic)
        #expect(throws: (any Error).self) { try appitool.parseAsRoot(["compliance", "review", "--send", "--provider", "gemini"]) }

        let check = try #require(try appitool.parseAsRoot(["compliance", "check", "--review-answers", "run/review-answers.json"]) as? ComplianceCheckCommand)
        #expect(check.reviewAnswers == "run/review-answers.json")
    }

    @Test("send settings: a model for openai, a pinned Jev model, a safe endpoint")
    func reviewSendSettings() throws {
        let openai = try #require(try appitool.parseAsRoot(["compliance", "review", "--send", "--provider", "openai", "--dry-run"]) as? ComplianceReviewCommand)
        #expect(throws: CommandError.self) { try openai.sendSettings() }

        let typesafe = try #require(try appitool.parseAsRoot(["compliance", "review", "--send", "--provider", "typesafe", "--model", "jev-latest", "--dry-run"]) as? ComplianceReviewCommand)
        #expect(throws: CommandError.self) { try typesafe.sendSettings() }

        let remoteHTTP = try #require(try appitool.parseAsRoot(["compliance", "review", "--send", "--endpoint", "http://example.com/v1/messages", "--dry-run"]) as? ComplianceReviewCommand)
        #expect(throws: CommandError.self) { try remoteHTTP.sendSettings() }

        let anthropic = try #require(try appitool.parseAsRoot(["compliance", "review", "--send", "--dry-run"]) as? ComplianceReviewCommand)
        let settings = try anthropic.sendSettings()
        #expect(settings.model == "claude-opus-5-5")
        #expect(settings.endpoint.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(settings.dryRun)

        #expect(ComplianceReviewSender.isAllowedEndpoint(URL(string: "https://llm.example.com/v1/chat/completions")!))
        #expect(ComplianceReviewSender.isAllowedEndpoint(URL(string: "http://127.0.0.1:8080/v1/chat/completions")!))
        #expect(!ComplianceReviewSender.isAllowedEndpoint(URL(string: "http://192.168.1.5/v1/chat/completions")!))
        #expect(!ComplianceReviewSender.isAllowedEndpoint(URL(string: "https://user@example.com/v1")!))
        #expect(!ComplianceReviewSender.isAllowedEndpoint(URL(string: "file:///etc/passwd")!))
    }

    @Test("request bodies carry the prompt and the key goes only in the header")
    func reviewRequests() throws {
        let body = ComplianceReviewSender.anthropicBody(model: "claude-opus-5-5", prompt: "PROMPT")
        #expect(body["model"]?.stringValue == "claude-opus-5-5")
        #expect(body["max_tokens"]?.intValue == ComplianceReviewSender.anthropicMaxTokens)
        #expect(body["fallbacks"]?.stringValue == "default")
        #expect(body["messages"]?.arrayValue?.first?["content"]?.stringValue == "PROMPT")
        #expect(ComplianceReviewSender.anthropicBody(model: "claude-haiku-4-5", prompt: "x")["fallbacks"] == nil)

        let chat = ComplianceReviewSender.openAIBody(model: "local", prompt: "PROMPT")
        #expect(chat["messages"]?.arrayValue?.map { $0["role"]?.stringValue } == ["system", "user"])

        let sender = ComplianceReviewSender(settings: .init(provider: .anthropic, model: "claude-opus-5-5", endpoint: ComplianceReviewProvider.anthropic.defaultEndpoint, apiKey: "sk-test"))
        let request = sender.urlRequest(body: body)
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == ComplianceReviewSender.fallbackBeta)
        #expect(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("sk-test") == false)

        let bearer = ComplianceReviewSender(settings: .init(provider: .typesafe, model: "jev-1.13.0", endpoint: ComplianceReviewProvider.typesafe.defaultEndpoint, apiKey: "ts-key"))
        #expect(bearer.urlRequest(body: .object([])).value(forHTTPHeaderField: "Authorization") == "Bearer ts-key")
    }

    @Test("replies: text is read, refusals and cut-off answers are errors")
    func reviewReplies() throws {
        let ok = Data(#"{"stop_reason": "end_turn", "content": [{"type": "thinking", "thinking": ""}, {"type": "text", "text": "{\"version\": 1}"}]}"#.utf8)
        #expect(try ComplianceReviewSender.anthropicReply(ok) == #"{"version": 1}"#)
        #expect(throws: ComplianceReviewSender.SendError.self) {
            try ComplianceReviewSender.anthropicReply(Data(#"{"stop_reason": "refusal", "content": []}"#.utf8))
        }
        #expect(throws: ComplianceReviewSender.SendError.self) {
            try ComplianceReviewSender.anthropicReply(Data(#"{"stop_reason": "max_tokens", "content": [{"type": "text", "text": "{"}]}"#.utf8))
        }
        let chat = Data(#"{"choices": [{"finish_reason": "stop", "message": {"role": "assistant", "content": "{}"}}]}"#.utf8)
        #expect(try ComplianceReviewSender.openAIReply(chat) == "{}")
        #expect(throws: ComplianceReviewSender.SendError.self) {
            try ComplianceReviewSender.openAIReply(Data(#"{"choices": [{"finish_reason": "length", "message": {"content": "{"}}]}"#.utf8))
        }
    }

    @Test("compliance review writes the prompt and bundle, and a dry run sends nothing")
    func reviewTask() async throws {
        let fm = FileManager.default
        let project = fm.temporaryDirectory.appendingPathComponent("compliance-review-\(UUID().uuidString)")
        let run = project.appendingPathComponent("run")
        try fm.createDirectory(at: project.appendingPathComponent("App"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: project) }
        try "Text(\"Hello\")\n".write(to: project.appendingPathComponent("App/Home.swift"), atomically: true, encoding: .utf8)

        let prepared = try await ComplianceReviewTask().run(.init(source: project.path, workingDirectory: project, outputDirectory: run.path, toolVersion: "test"))
        #expect(fm.fileExists(atPath: prepared.promptFile.path))
        #expect(fm.fileExists(atPath: prepared.bundleFile.path))
        #expect(!prepared.answersWritten)
        #expect(prepared.evidenceCount == 1)
        let prompt = try String(contentsOf: prepared.promptFile, encoding: .utf8)
        #expect(prompt.contains(prepared.answersFile.path))

        let dry = try await ComplianceReviewTask().run(.init(
            source: project.path, workingDirectory: project, outputDirectory: run.path,
            send: .init(provider: .anthropic, model: "claude-opus-5-5", endpoint: ComplianceReviewProvider.anthropic.defaultEndpoint, apiKey: nil, dryRun: true),
            toolVersion: "test"
        ))
        let requestFile = try #require(dry.requestFile)
        let request = try JSONValue.parse(Data(contentsOf: requestFile))
        #expect(request["model"]?.stringValue == "claude-opus-5-5")
        #expect(request["messages"]?.arrayValue?.first?["content"]?.stringValue?.contains("<evidence_bundle>") == true)
        #expect(!dry.answersWritten)

        await #expect(throws: CommandError.self) {
            try await ComplianceReviewTask().run(.init(source: "https://github.com/example/app.git", workingDirectory: project, toolVersion: "test"))
        }
    }

    @Test("--review-answers is read and checked before the scan")
    func reviewAnswersInput() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("compliance-answers-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        try #"{"version": 1, "answers": [{"check": "beta-language", "outcome": "pass", "summary": "ok"}]}"#.write(to: folder.appendingPathComponent("a.json"), atomically: true, encoding: .utf8)
        try "[]".write(to: folder.appendingPathComponent("bad.json"), atomically: true, encoding: .utf8)
        let review = try ComplianceCheckTask.reviewAnswers("a.json", from: folder, root: folder)
        #expect(review.count(.pass) == 1)
        #expect(throws: CommandError.self) { try ComplianceCheckTask.reviewAnswers("bad.json", from: folder, root: folder) }
        #expect(throws: CommandError.self) { try ComplianceCheckTask.reviewAnswers("missing.json", from: folder, root: folder) }

        let lines = ComplianceCheckCommand.semanticLines(review, silent: false)
        #expect(lines.last?.contains("advisory, not in the verdict") == true)
    }

    @Test("the app's identity is read from the scanned project: --source when it is a folder, else the repository")
    func identityRoot() {
        let work = URL(fileURLWithPath: "/tmp/work")
        #expect(ComplianceCheckCommand.identityRoot(source: "../rn-app", path: nil, workingDirectory: work)?.path == "/tmp/rn-app")
        #expect(ComplianceCheckCommand.identityRoot(source: "/apps/rn-app", path: "App.ipa", workingDirectory: work)?.path == "/apps/rn-app")
        #expect(ComplianceCheckCommand.identityRoot(source: "https://github.com/example/app.git", path: nil, workingDirectory: work) == nil)
        #expect(ComplianceCheckCommand.identityRoot(source: nil, path: "App.ipa", workingDirectory: work) == nil)
        #expect(ComplianceCheckCommand.identityRoot(source: nil, path: nil, workingDirectory: work) != nil)
    }

    @Test("with no --bundle-id or APPLE_BUNDLE_ID, the bundle id comes from the scanned project's ios/ Xcode project")
    func bundleIdFromSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("compliance-identity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let ios = root.appendingPathComponent("ios")
        try FileManager.default.createDirectory(at: ios, withIntermediateDirectories: true)
        _ = try XcodeFixture.writeProject(name: "Shop", in: ios, targets: [
            XcodeFixture.Target(name: "Shop", settings: ["Release": ["PRODUCT_BUNDLE_IDENTIFIER": "com.example.shop"]]),
        ])
        let fromEnv = CLIValues.trimmedNonEmpty(EnvLoader.value(for: "APPLE_BUNDLE_ID"))
        #expect(await ComplianceCheckCommand.bundleId(nil, projectRoot: root) == (fromEnv ?? "com.example.shop"))
        #expect(await ComplianceCheckCommand.bundleId("com.explicit", projectRoot: root) == "com.explicit")
        #expect(await ComplianceCheckCommand.bundleId(nil, projectRoot: nil) == fromEnv)
        let location = try await ComplianceCheckCommand.storeAssetsLocation(nil, bundleId: nil, projectRoot: root, workingDirectory: root)
        if fromEnv == nil, AppitoolPaths.customStoreAssetsRoot() == nil {
            #expect(location == StoreAssetsLocation(fallback: AppitoolPaths.assetsDirectory(project: "com.example.shop", store: "apple", customRoot: nil)))
        }
    }
}
