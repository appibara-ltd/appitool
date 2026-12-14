import Foundation
import Testing
@testable import Compliance

/// The runtime checks' decision rules, on recorded signals: no simulator is needed.
@Suite struct RuntimeTests {
    static let healthy = RuntimeReview.LaunchSignals(process: .alive, screenshot: .varied, log: .clean, tree: 24)

    // MARK: Launch health

    @Test("one launch: a gone process or a crash fails, a flat screen or no positive signal is inconclusive")
    func launchVerdict() {
        #expect(RuntimeReview.launchVerdict(Self.healthy).0 == .pass)
        let dead = RuntimeReview.launchVerdict(.init(process: .dead, screenshot: .varied, log: .clean, tree: 24))
        #expect(dead.0 == .finding)
        #expect(dead.1.hasPrefix("process gone"))
        #expect(RuntimeReview.launchVerdict(.init(process: .alive, screenshot: .varied, log: .crash, tree: 24)).0 == .finding)
        let flat = RuntimeReview.launchVerdict(.init(process: .alive, screenshot: .uniform, log: .clean, tree: 24))
        #expect(flat.0 == .skip)
        #expect(flat.1.contains("flat screenshot"))
        #expect(RuntimeReview.launchVerdict(.init(process: .unread, screenshot: .unread, log: .clean, tree: nil)).0 == .skip)
        let flutter = RuntimeReview.launchVerdict(.init(process: .alive, screenshot: .varied, log: .clean, tree: 2))
        #expect(flutter.0 == .pass)
        #expect(flutter.1.contains("degenerate"))
    }

    @Test("a verdict needs at least three unanimous launches")
    func quorum() {
        #expect(RuntimeReview.quorum(pass: 3, finding: 0, skip: 0).0 == .pass)
        #expect(RuntimeReview.quorum(pass: 0, finding: 3, skip: 0).0 == .finding)
        #expect(RuntimeReview.quorum(pass: 2, finding: 1, skip: 0).0 == .skip)
        #expect(RuntimeReview.quorum(pass: 2, finding: 0, skip: 0).0 == .skip)
        #expect(RuntimeReview.quorum(pass: 0, finding: 2, skip: 1).1 == "quorum 2/3 failures, 0 passed, 1 skipped; at least three unanimous observations required")
    }

    @Test("launch and first-screen records from three launches")
    func launchRecords() {
        let good = RuntimeReview.launchRecords(launches: [Self.healthy, Self.healthy, Self.healthy], windowSeconds: 10, freshErases: 3, screenshots: "/tmp/launch-*.png")
        #expect(good.map(\.check) == ["dyn-launch", "dyn-first-screen"])
        #expect(good.map(\.status) == [.pass, .pass])
        #expect(good[0].message.hasSuffix("fresh erase verified"))

        let crashing = RuntimeReview.LaunchSignals(process: .dead, screenshot: .uniform, log: .crash, tree: nil)
        let bad = RuntimeReview.launchRecords(launches: [crashing, crashing, crashing], windowSeconds: 10, freshErases: 3, screenshots: "x")
        #expect(bad[0].status == .finding)
        #expect(bad[1].status == .skip)
        #expect(bad[1].message.hasPrefix("not reached"))

        let unset = RuntimeReview.launchRecords(launches: [nil, Self.healthy, Self.healthy], windowSeconds: 10, freshErases: 2, screenshots: "x")
        #expect(unset[0].status == .skip)
        #expect(unset[0].message.hasSuffix("fresh erase not established"))
    }

    @Test("the log is a crash on a crash line or a new crash report")
    func logSignal() {
        #expect(RuntimeReview.logSignal(log: nil, newCrashReport: false) == .unread)
        #expect(RuntimeReview.logSignal(log: "App: launched\n", newCrashReport: false) == .clean)
        #expect(RuntimeReview.logSignal(log: "*** Terminating app due to uncaught exception", newCrashReport: false) == .crash)
        #expect(RuntimeReview.logSignal(log: "", newCrashReport: true) == .crash)
    }

    @Test("records print as transcript lines on one line each")
    func recordLine() {
        let record = RuntimeReview.Record(.finding, "5.1.1", "dyn-shipped-bundle:NSCameraUsageDescription", "empty\nvalue")
        #expect(record.line == "DYNAMIC-FINDING: 5.1.1 [dyn-shipped-bundle:NSCameraUsageDescription] — empty value")
        #expect(record.base == "dyn-shipped-bundle")
        #expect(record.key == "NSCameraUsageDescription")
        #expect(RuntimeReview.Record(.pass, "2.1", "dyn-launch", "ok").key == nil)
        #expect(RuntimeReview.Record(.pass, "2.1", "a:b:c", "ok").key == "")
    }

    // MARK: Screenshots

    @Test("a flat screenshot is uniform, one with content is varied, anything else unread")
    func screenshots() {
        let flat = Self.png(width: 32, height: 32) { _, _ in (255, 255, 255) }
        let split = Self.png(width: 32, height: 32) { x, _ in x < 16 ? (0, 0, 0) : (255, 255, 255) }
        #expect(RuntimeReview.screenshotSignal(png: flat) == .uniform)
        #expect(RuntimeReview.screenshotSignal(png: split) == .varied)
        #expect(RuntimeReview.screenshotSignal(png: Data("not a png".utf8)) == .unread)
        #expect(RuntimeReview.screenshotSignal(png: Data()) == .unread)
    }

    /// An 8-bit RGB PNG with uncompressed (stored) deflate blocks.
    static func png(width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) -> Data {
        var raw = Data()
        for y in 0..<height {
            raw.append(0)
            for x in 0..<width {
                let (r, g, b) = pixel(x, y)
                raw.append(contentsOf: [r, g, b])
            }
        }
        var zlib = Data([0x78, 0x01])
        var offset = 0
        repeat {
            let count = min(65_535, raw.count - offset)
            let final: UInt8 = offset + count == raw.count ? 1 : 0
            zlib.append(final)
            zlib.append(contentsOf: [UInt8(count & 0xFF), UInt8(count >> 8), UInt8(~count & 0xFF), UInt8((~count >> 8) & 0xFF)])
            zlib.append(raw.subdata(in: offset..<(offset + count)))
            offset += count
        } while offset < raw.count
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in raw {
            a = (a + UInt32(byte)) % 65_521
            b = (b + a) % 65_521
        }
        zlib.append(bigEndian((b << 16) | a))

        func chunk(_ type: String, _ body: Data) -> Data {
            var out = bigEndian(UInt32(body.count))
            let typed = Data(type.utf8) + body
            out.append(typed)
            out.append(bigEndian(CRC32.checksum(typed)))
            return out
        }
        var header = bigEndian(UInt32(width)) + bigEndian(UInt32(height))
        header.append(contentsOf: [8, 2, 0, 0, 0])
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        png.append(chunk("IHDR", header))
        png.append(chunk("IDAT", zlib))
        png.append(chunk("IEND", Data()))
        return png
    }

    static func bigEndian(_ value: UInt32) -> Data {
        Data([UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    // MARK: Accessibility tree and layout

    static func node(_ label: String?, _ bounds: String, _ children: [JSONValue] = []) -> JSONValue {
        var attributes: [JSONMember] = [JSONMember("bounds", .string(bounds))]
        if let label { attributes.append(JSONMember("accessibilityText", .string(label))) }
        return .object([JSONMember("attributes", .object(attributes)), JSONMember("children", .array(children))])
    }

    @Test("the layout report finds clipped, empty and overlapping labelled views")
    func layout() throws {
        let tree = Self.node(nil, "[0,0][100,200]", [
            Self.node("Title", "[10,10][90,30]"),
            Self.node("Price", "[80,40][160,60]"),
            Self.node("Hidden", "[10,70][10,90]"),
            Self.node("Buy", "[10,100][60,130]"),
            Self.node("Restore", "[12,102][58,128]"),
        ])
        let report = RuntimeReview.layout(tree)
        #expect(report.nodes == 6)
        #expect(!report.degenerate)
        #expect(report.clipped == ["Price"])
        #expect(report.zeroSize == ["Hidden"])
        #expect(report.overlap == [["Buy", "Restore"]])
        let record = RuntimeReview.layoutRecord(report, guideline: "4.0", check: "dyn-dark-mode", context: "dark appearance", screenshot: "/tmp/dark.png")
        #expect(record.status == .finding)
        #expect(record.message.hasPrefix("dark appearance: 1 clipped, 1 zero-size, 1 overlapping labelled frame(s) in a 6-node tree"))

        let clean = Self.node(nil, "[0,0][100,200]", [Self.node("A", "[0,0][50,20]"), Self.node("B", "[0,30][50,50]"), Self.node("C", "[0,60][50,80]")])
        #expect(RuntimeReview.layoutRecord(RuntimeReview.layout(clean), guideline: "4.0", check: "dyn-dark-mode", context: "dark", screenshot: nil).status == .pass)

        let flutter = Self.node(nil, "[0,0][100,200]", [Self.node(nil, "[0,0][100,200]")])
        let skipped = RuntimeReview.layoutRecord(RuntimeReview.layout(flutter), guideline: "4.0", check: "dyn-dynamic-type", context: "Dynamic Type", screenshot: "/tmp/x.png")
        #expect(skipped.status == .skip)
        #expect(skipped.message.contains("judge the screenshot by eye: /tmp/x.png"))
    }

    @Test("trees are counted and email addresses redacted before they are written")
    func scrub() {
        let tree = JSONValue.array([Self.node("Signed in as jane@example.com", "[0,0][1,1]", [Self.node("x", "[0,0][1,1]")])])
        #expect(RuntimeReview.nodeCount(tree) == 2)
        let scrubbed = RuntimeReview.scrub(tree).serialized(pretty: false)
        #expect(!scrubbed.contains("jane@example.com"))
        #expect(scrubbed.contains("Signed in as [redacted email]"))
    }

    // MARK: Hosts

    @Test("hosts come from request URLs and connections; undeclared tracking hosts are a finding")
    func hosts() {
        let log = """
        CFNetwork: Task <1> request https://API.example.com/v1/items
        CFNetwork: connected to t.appsflyer.com:443
        localhost http://localhost:8081/status
        """
        let hosts = RuntimeReview.hosts(fromLog: log)
        #expect(hosts == ["api.example.com", "t.appsflyer.com"])
        let undeclared = RuntimeReview.hostsRecord(RuntimeReview.hostsParity(contacted: hosts, declared: []), note: nil)
        #expect(undeclared.status == .finding)
        #expect(undeclared.message.contains("t.appsflyer.com (AppsFlyer)"))
        let declared = RuntimeReview.declaredTrackingDomains(["NSPrivacyTrackingDomains": ["AppsFlyer.com"]])
        #expect(RuntimeReview.hostsRecord(RuntimeReview.hostsParity(contacted: hosts, declared: declared), note: nil).status == .pass)
        #expect(RuntimeReview.hostsRecord(RuntimeReview.hostsParity(contacted: [], declared: []), note: "quiet").message == "no host observed in the capture window (quiet)")
    }

    // MARK: Shipped bundle

    @Test("purpose strings in the app, ones it dropped, and the key drift")
    func plistRecords() {
        let installed: [String: Any] = [
            "CFBundleIdentifier": "com.example.app",
            "DTPlatformName": "iphonesimulator",
            "NSCameraUsageDescription": "Scan receipts",
            "NSMicrophoneUsageDescription": "",
            "UIBackgroundModes": ["audio"],
        ]
        let project: [String: Any] = [
            "CFBundleIdentifier": "com.example.app",
            "NSCameraUsageDescription": "Scan receipts",
            "NSMicrophoneUsageDescription": "",
            "NSPhotoLibraryUsageDescription": "Pick photos",
        ]
        let records = RuntimeReview.plistRecords(installed: installed, project: project)
        #expect(records.map(\.check) == [
            "dyn-shipped-bundle:NSCameraUsageDescription",
            "dyn-shipped-bundle:NSMicrophoneUsageDescription",
            "dyn-shipped-bundle:NSPhotoLibraryUsageDescription",
            "dyn-shipped-bundle",
        ])
        #expect(records.map(\.status) == [.pass, .finding, .finding, .pass])
        #expect(records[3].message == "the app's Info.plist has 5 keys; 2 key(s) differ from the project's Info.plist (only in the project: NSPhotoLibraryUsageDescription) (only in the app: UIBackgroundModes)")
        #expect(RuntimeReview.plistRecords(installed: installed, project: nil).last?.message.contains("no project Info.plist") == true)
    }

    @Test("the simulator app's SDK is judged against the SDK schedule on the run's date")
    func sdkRecord() {
        let december = SDKRequirementsTests.date("2026-12-12")
        let sdk26 = RuntimeReview.sdkRecord(["DTXcode": "2610", "DTSDKName": "iphonesimulator26.1"], now: december)
        #expect(sdk26.status == .finding)
        #expect(sdk26.message.contains("built with the iOS 26.1 SDK; starting April 2027, uploads must be built with the iOS 27 SDK (Xcode 27) or later"))
        #expect(RuntimeReview.sdkRecord(["DTXcode": "2700", "DTSDKName": "iphonesimulator27.0"], now: december).status == .pass)
        #expect(RuntimeReview.sdkRecord(["DTXcode": "2610"], now: december).message.contains("built with the Xcode 26 toolchain"))
        let old = RuntimeReview.sdkRecord(["DTXcode": "1640"], now: december)
        #expect(old.status == .finding)
        #expect(old.message.contains("refused uploads below the iOS 26 SDK (Xcode 26) since April 2026"))
        #expect(RuntimeReview.sdkRecord([:]).status == .skip)
        #expect(RuntimeReview.sdkRecord(["DTXcode": "26a"]).status == .skip)
    }

    @Test("the build configuration comes from the app's folder, iPad support from UIDeviceFamily")
    func buildConfigAndIPad() {
        #expect(RuntimeReview.buildConfig(app: URL(fileURLWithPath: "/x/Release-iphonesimulator/A.app")) == "release")
        #expect(RuntimeReview.buildConfig(app: URL(fileURLWithPath: "/x/Debug-iphonesimulator/A.app")) == "debug")
        #expect(RuntimeReview.buildConfig(app: URL(fileURLWithPath: "/x/build/A.app")) == "unknown")
        #expect(RuntimeReview.supportsIPad(["UIDeviceFamily": [1, 2]]))
        #expect(!RuntimeReview.supportsIPad(["UIDeviceFamily": [1]]))
        #expect(RuntimeReview.linkedPath("/System/Library/PrivateFrameworks/X.framework/X (compatibility version 1.0.0, current version 1.0.0)")
            == "/System/Library/PrivateFrameworks/X.framework/X")
    }

    // MARK: Reconciliation

    static func staticFinding(_ rule: RuleID, _ message: String) -> Finding {
        Finding(ruleID: rule.rawValue, severity: .fail, message: message, file: "Info.plist", evidence: .source, confidence: .validatorBlocking)
    }

    static func runtimeFinding(_ check: String, _ severity: Severity, _ message: String) -> Finding {
        Finding(ruleID: check, severity: severity, message: message, evidence: .runtime, confidence: RuntimeReview.confidence(String(check.split(separator: ":")[0])), buildConfig: "release", runtimeTarget: "simulator")
    }

    @Test("a complete passing check resolves on a Release build and only downgrades on Debug")
    func reconcileComplete() throws {
        let missing = Self.staticFinding(.usageDescriptionCrosscheck, "5.1.1 AVCaptureDevice used without NSCameraUsageDescription")
        let observed = Self.runtimeFinding("dyn-shipped-bundle:NSCameraUsageDescription", .pass, "5.1.1 the app's Info.plist declares NSCameraUsageDescription (\"Scan\")")
        let summary = Self.runtimeFinding("dyn-shipped-bundle", .pass, "5.1.1 the app's Info.plist has 30 keys")

        let release = RuntimeReview.reconcile(static: [missing], runtime: [observed, summary], buildConfig: "release", target: "simulator")
        #expect(release.count == 2)
        #expect(release[0].severity == .resolved)
        #expect(release[0].resolvedBy == "runtime")
        #expect(release[0].message.hasSuffix(" · runtime: the app's Info.plist declares NSCameraUsageDescription (\"Scan\")"))
        #expect(release[1].ruleID == "dyn-shipped-bundle")

        let debug = RuntimeReview.reconcile(static: [missing], runtime: [observed], buildConfig: "debug", target: "simulator")
        #expect(debug.count == 1)
        #expect(debug[0].severity == .warn)
        #expect(debug[0].message.hasSuffix("(observed on a debug build; does not establish the shipping archive, so not resolved)"))
        #expect(debug[0].buildConfig == "debug")
    }

    @Test("a key aims only at findings naming it as a whole word; a partial check only downgrades")
    func reconcilePartialAndKeys() {
        let other = Self.staticFinding(.usageDescriptionCrosscheck, "5.1.1 NSCameraUsageDescriptionX missing")
        let observed = Self.runtimeFinding("dyn-shipped-bundle:NSCameraUsageDescription", .pass, "5.1.1 declares it")
        let untouched = RuntimeReview.reconcile(static: [other], runtime: [observed], buildConfig: "release", target: "simulator")
        #expect(untouched[0].severity == .fail)
        #expect(untouched.count == 2)

        let privateAPI = Self.staticFinding(.privateAPI, "2.5.1 private selector _setBackgroundStyle")
        let links = Self.runtimeFinding("dyn-shipped-links", .pass, "2.5.1 App: 12 linked libraries")
        let partial = RuntimeReview.reconcile(static: [privateAPI], runtime: [links], buildConfig: "release", target: "simulator")
        #expect(partial.count == 1)
        #expect(partial[0].severity == .warn)
        #expect(partial[0].message.hasSuffix("(partial check; the static claim is wider than what was observed)"))
    }

    @Test("a runtime warning confirms the static finding")
    func reconcileConfirm() {
        let sdk = Self.staticFinding(.xcodeSDKRequirement, "2.1 LastUpgradeCheck 1640")
        let old = Self.runtimeFinding("dyn-shipped-sdk", .warn, "2.1 the app's Info.plist: DTXcode=1640")
        let result = RuntimeReview.reconcile(static: [sdk], runtime: [old], buildConfig: "release", target: "simulator")
        #expect(result.count == 1)
        #expect(result[0].severity == .fail)
        #expect(result[0].evidence == .runtime)
        #expect(result[0].needsBuildVerification == false)
        #expect(result[0].message.hasSuffix(" · runtime: the app's Info.plist: DTXcode=1640"))
    }

    // MARK: Precheck

    @Test("a run's records and the app's shipped bundle become runtime findings; without a run, a gap record")
    func precheck() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("runtime-\(UUID().uuidString)/Release-iphonesimulator")
        let app = folder.appendingPathComponent("App.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder.deletingLastPathComponent()) }
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.app", "CFBundleExecutable": "App", "DTXcode": "2610"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))

        let records = [RuntimeReview.Record(.pass, "setup", "dyn-install", "installed")] + RuntimeReview.launchRecords(
            launches: [Self.healthy, Self.healthy, Self.healthy], windowSeconds: 10, freshErases: 3, screenshots: "x")
        let result = Precheck.run(.init(
            sourceRoot: nil,
            toolVersion: "test",
            runtime: RuntimeReview.Input(app: app, records: records, buildConfig: RuntimeReview.buildConfig(app: app))
        ))
        let findings = result.report.findings
        #expect(findings.map(\.ruleID) == ["dyn-install", "dyn-shipped-bundle", "dyn-shipped-sdk", "dyn-shipped-links", "dyn-launch", "dyn-first-screen"])
        let launch = try #require(findings.first { $0.ruleID == "dyn-launch" })
        #expect(launch.severity == .pass)
        #expect(launch.evidence == .runtime)
        #expect(launch.runtimeTarget == "simulator")
        #expect(launch.buildConfig == "release")
        #expect(findings.first { $0.ruleID == "dyn-shipped-links" }?.severity == .skip)
        #expect(result.report.coverageSections?["not_run_routes"] == .array([.string("deep"), .string("vision")]))

        let gap = Precheck.run(.init(sourceRoot: nil, toolVersion: "test", reportRuntimeGap: true)).report.findings
        #expect(gap.map(\.ruleID) == [RuleID.runtimeNotAudited.rawValue])
        #expect(gap[0].severity == .skip)
    }
}
