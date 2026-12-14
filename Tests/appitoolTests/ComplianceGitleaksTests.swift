import Compliance
import Foundation
import Testing
@testable import appitool

@Suite("Compliance check runs gitleaks when it is installed")
struct ComplianceGitleaksTests {
    /// A stand-in gitleaks: writes `report` to the --report-path it is given, or fails with `exit`.
    static func fakeGitleaks(in folder: URL, report: String = "[]", exit: Int = 0) throws {
        let script = """
        #!/bin/sh
        while [ $# -gt 0 ]; do
          if [ "$1" = "--report-path" ]; then shift; out="$1"; fi
          shift
        done
        if [ \(exit) -ne 0 ]; then echo "unknown command \\"git\\" for \\"gitleaks\\"" >&2; exit \(exit); fi
        printf '%s' '\(report)' > "$out"
        """
        let url = folder.appendingPathComponent("gitleaks")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    static func project(git: Bool) throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("compliance-gitleaks-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("App"), withIntermediateDirectories: true)
        if git { try fm.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true) }
        try "@main struct App {}".write(to: root.appendingPathComponent("App/App.swift"), atomically: true, encoding: .utf8)
        return root
    }

    static func run(_ root: URL, bin: URL, runGitleaks: Bool = true) async throws -> ComplianceCheckTask.Output {
        try await ComplianceCheckTask().run(.init(source: root.path, workingDirectory: root, runGitleaks: runGitleaks, searchPath: "/nonexistent:" + bin.path, toolVersion: "test"))
    }

    @Test("finds gitleaks on the search path, skipping folders and files that are not executable")
    func lookup() throws {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("gitleaks-bin-\(UUID().uuidString)")
        let plain = bin.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        try "".write(to: plain.appendingPathComponent("gitleaks"), atomically: true, encoding: .utf8)
        #expect(ComplianceCheckTask.executable("gitleaks", searchPath: plain.path) == nil)
        try Self.fakeGitleaks(in: bin)
        #expect(ComplianceCheckTask.executable("gitleaks", searchPath: "\(plain.path):\(bin.path)")?.lastPathComponent == "gitleaks")
        #expect(ComplianceCheckTask.executable("gitleaks", searchPath: nil) == nil)
        let args = ComplianceCheckTask.gitleaksArguments(repository: URL(fileURLWithPath: "/repo"), report: URL(fileURLWithPath: "/tmp/r.json"))
        #expect(args.first == "git")
        #expect(args.contains("--redact=100"))
        #expect(args.last == "/repo")
    }

    @Test("a git repository is searched with gitleaks and its leaks are reported")
    func runsAutomatically() async throws {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("gitleaks-bin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let root = try Self.project(git: true)
        defer {
            try? FileManager.default.removeItem(at: bin)
            try? FileManager.default.removeItem(at: root)
        }
        try Self.fakeGitleaks(in: bin, report: #"[{"RuleID": "aws-access-token", "File": "App/Keys.swift", "Commit": "abcdef1234", "Secret": "REDACTED"}]"#)
        let output = try await Self.run(root, bin: bin)
        let finding = try #require(output.result.report.findings.first { $0.ruleID == "credentials-in-history" })
        #expect(finding.severity == .warn)
        #expect(finding.detail.first == "App/Keys.swift @abcdef1 (aws-access-token)")
        #expect(output.result.report.history?.searched == true)

        let off = try await Self.run(root, bin: bin, runGitleaks: false)
        #expect(off.result.report.history == nil)
    }

    @Test("a folder that is not a git repository is not searched")
    func needsGit() async throws {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("gitleaks-bin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let root = try Self.project(git: false)
        defer {
            try? FileManager.default.removeItem(at: bin)
            try? FileManager.default.removeItem(at: root)
        }
        try Self.fakeGitleaks(in: bin)
        let output = try await Self.run(root, bin: bin)
        #expect(output.result.report.history == nil)
    }

    @Test("a gitleaks that cannot scan leaves the history out with a notice")
    func failingGitleaks() async throws {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("gitleaks-bin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let root = try Self.project(git: true)
        defer {
            try? FileManager.default.removeItem(at: bin)
            try? FileManager.default.removeItem(at: root)
        }
        try Self.fakeGitleaks(in: bin, exit: 1)
        let output = try await Self.run(root, bin: bin)
        #expect(output.result.report.history == nil)
        #expect(output.notices.contains { $0.hasPrefix("gitleaks could not scan the git history (exit 1): unknown command") })
    }
}
