import Foundation
import Testing
@testable import Compliance

/// The extended runtime observations and the demo sign-in, on recorded hierarchies: no simulator is needed.
@Suite struct RuntimeExtendedTests {
    static func node(_ attributes: [String: String], children: [JSONValue] = []) -> JSONValue {
        .object([
            JSONMember("attributes", .object(attributes.sorted { $0.key < $1.key }.map { JSONMember($0.key, .string($0.value)) })),
            JSONMember("children", .array(children)),
        ])
    }

    static let app = "com.example.app"

    /// An app screen with a few labelled views, owned by the app.
    static func appScreen(_ labels: [String], extra: [JSONValue] = []) -> JSONValue {
        node(["bundleId": app, "bounds": "[0,0][390,844]"], children: labels.enumerated().map { index, label in
            node(["text": label, "bounds": "[0,\(100 + index * 50)][390,\(140 + index * 50)]"])
        } + extra)
    }

    static func repeats(_ observation: RuntimeReview.Observation, check: String, count: Int = 3) -> [RuntimeReview.ExtendedRepeat] {
        (1...count).map { RuntimeReview.ExtendedRepeat(number: $0, fresh: true, observations: [check: observation]) }
    }

    // MARK: Verdicts

    @Test("idle CPU: a verified process with three samples; the median above 40% is a finding")
    func cpuIdle() {
        var busy = RuntimeReview.Observation(applicable: true, usable: true)
        busy.pidVerified = true
        busy.idleSeconds = 20
        busy.samples = [55, 61, 12]
        #expect(RuntimeReview.evaluate("dyn-cpu-idle", busy).0 == .finding)
        #expect(RuntimeReview.evaluate("dyn-cpu-idle", busy).1.contains("55.0%"))
        var calm = busy
        calm.samples = [1, 2, 0.5]
        #expect(RuntimeReview.evaluate("dyn-cpu-idle", calm).0 == .pass)
        var short = busy
        short.samples = [1, 2]
        #expect(RuntimeReview.evaluate("dyn-cpu-idle", short).0 == .skip)
        #expect(RuntimeReview.evaluate("dyn-cpu-idle", RuntimeReview.Observation()).0 == .skip)
        #expect(RuntimeReview.evaluate("dyn-cpu-idle", RuntimeReview.Observation(applicable: true, reason: "no pid")).1 == "no pid")
    }

    @Test("music and capture only ever pass on positive evidence")
    func observeOnly() {
        var music = RuntimeReview.Observation(applicable: true, usable: true)
        #expect(RuntimeReview.evaluate("dyn-musickit-auth", music).0 == .skip)
        music.flowTriggered = true
        music.osPrompt = .music
        #expect(RuntimeReview.evaluate("dyn-musickit-auth", music).0 == .pass)

        var capture = RuntimeReview.Observation(applicable: true, usable: true)
        capture.flowTriggered = true
        capture.newIndicatorFrame = true
        capture.statusIndicator = true
        #expect(RuntimeReview.evaluate("dyn-capture-indicator", capture).0 == .skip)
        capture.screenshotsVerified = true
        #expect(RuntimeReview.evaluate("dyn-capture-indicator", capture).0 == .pass)
    }

    @Test("location: an alert at launch over app content is a finding, after a location action a pass")
    func locationTiming() {
        var atLaunch = RuntimeReview.Observation(applicable: true, usable: true)
        atLaunch.osPrompt = .location
        atLaunch.promptPhase = .launch
        atLaunch.appContextObserved = true
        #expect(RuntimeReview.evaluate("dyn-location-timing", atLaunch).0 == .finding)
        var afterAction = atLaunch
        afterAction.promptPhase = .action
        afterAction.locationContext = true
        #expect(RuntimeReview.evaluate("dyn-location-timing", afterAction).0 == .pass)
        afterAction.osPrompt = nil
        #expect(RuntimeReview.evaluate("dyn-location-timing", afterAction).0 == .skip)
    }

    @Test("three unanimous fresh launches report; mixed, stale or too few stay a skip")
    func aggregate() {
        var calm = RuntimeReview.Observation(applicable: true, usable: true)
        calm.pidVerified = true
        calm.idleSeconds = 20
        calm.samples = [1, 1, 1]
        let pass = RuntimeReview.aggregate(Self.repeats(calm, check: "dyn-cpu-idle"), check: "dyn-cpu-idle")
        #expect(pass.0 == .pass)
        #expect(pass.1.hasPrefix("quorum 3/3; fresh erase verified;"))
        #expect(RuntimeReview.aggregate(Self.repeats(calm, check: "dyn-cpu-idle", count: 2), check: "dyn-cpu-idle").0 == .skip)

        var stale = Self.repeats(calm, check: "dyn-cpu-idle")
        stale[1].fresh = false
        #expect(RuntimeReview.aggregate(stale, check: "dyn-cpu-idle").0 == .skip)

        var mixed = Self.repeats(calm, check: "dyn-cpu-idle")
        mixed[2].observations = [:]
        let skip = RuntimeReview.aggregate(mixed, check: "dyn-cpu-idle")
        #expect(skip.0 == .skip)
        #expect(skip.1.hasPrefix("No unanimous complete observations (PASS=2 FINDING=0 SKIP=1)"))

        let records = RuntimeReview.extendedRecords(Self.repeats(calm, check: "dyn-cpu-idle"))
        #expect(records.map(\.check) == RuntimeReview.extendedChecks.map(\.check))
        #expect(records.map(\.status) == [.pass, .skip, .skip, .skip, .skip, .skip])
    }

    // MARK: Applicability

    @Test("features come from linked frameworks, purpose strings and the source pattern")
    func applicability() throws {
        let links = ["/System/Library/Frameworks/AVFoundation.framework/AVFoundation (compatibility version 1.0.0)"]
        let found = RuntimeReview.applicability(info: ["NSLocationWhenInUseUsageDescription": "Find stores"], links: links, miniAppSource: false)
        #expect(found == .init(capture: true, music: false, location: true, miniApp: false))
        #expect(RuntimeReview.applicability(info: [:], links: ["/System/Library/Frameworks/MusicKit.framework/MusicKit"], miniAppSource: true)
            == .init(music: true, miniApp: true))

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("compliance-miniapp-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("App"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let host = "final class Host: NSObject, WKScriptMessageHandler { func load() { web.evaluateJavaScript(\"x\"); _ = URL(string: \"https://apps.example.com\") } }"
        try "struct A {}".write(to: root.appendingPathComponent("App/A.swift"), atomically: true, encoding: .utf8)
        #expect(!RuntimeReview.miniAppSourceSignal(files: FileIndex(root: root)))
        try host.write(to: root.appendingPathComponent("App/Host.swift"), atomically: true, encoding: .utf8)
        #expect(RuntimeReview.miniAppSourceSignal(files: FileIndex(root: root)))
    }

    // MARK: Screen facts

    @Test("screen facts: owners, a SpringBoard location alert and location wording")
    func screenFacts() {
        let alert = Self.node(["bundleId": "com.apple.springboard", "type": "XCUIElementTypeAlert"], children: [
            Self.node(["text": "Allow “Example” to use your location?"]),
            Self.node(["text": "Allow While Using App"]),
        ])
        let tree = JSONValue.array([Self.appScreen(["Stores", "Find nearby", "Settings"]), alert])
        let facts = RuntimeReview.screenFacts(tree)
        #expect(facts.usable)
        #expect(facts.osPrompt == .location)
        #expect(facts.appOwners == [Self.app])
        #expect(facts.appContextObserved)
        #expect(facts.locationContext)
        #expect(RuntimeReview.action(for: .location, on: facts) == "Find nearby")
        #expect(RuntimeReview.action(for: .capture, on: facts) == nil)
        #expect(RuntimeReview.screenFacts(Self.node(["text": "Only one"])).usable == false)
    }

    @Test("mini-app directory: heading, fully visible cells and their age labels")
    func directory() {
        let rated = Self.node(["type": "XCUIElementTypeCell", "bounds": "[0,200][390,260]"], children: [
            Self.node(["text": "Puzzle"]), Self.node(["text": "12+"]),
        ])
        let unrated = Self.node(["type": "XCUIElementTypeCell", "bounds": "[0,260][390,320]"], children: [
            Self.node(["text": "Racer"]),
        ])
        let offscreen = Self.node(["type": "XCUIElementTypeCell", "bounds": "[0,900][390,960]"], children: [
            Self.node(["text": "Hidden"]),
        ])
        let facts = RuntimeReview.screenFacts(Self.appScreen(["Mini Apps", "Featured", "Search"], extra: [rated, unrated, offscreen]))
        #expect(facts.directoryHeading)
        #expect(facts.visibleItems == 3)
        #expect(facts.fullyVisibleItems == 2)
        #expect(facts.ratedItems == 1)
        let observation = RuntimeReview.Observation(applicable: true).with(facts)
        #expect(RuntimeReview.evaluate("dyn-miniapp-index", observation).0 == .pass)
        let label = RuntimeReview.evaluate("dyn-miniapp-rating-label", observation)
        #expect(label.0 == .finding)
        #expect(label.1.hasPrefix("1/2 fully visible entries"))
    }

    @Test("a tap needs the launch screen and the app as its only owner; a new recording frame is seen")
    func tapping() throws {
        let initial = RuntimeReview.screenFacts(Self.appScreen(["Home", "Start recording", "Library"]))
        #expect(RuntimeReview.mayTap(bundleID: Self.app, initial: initial, before: initial))
        let changed = RuntimeReview.screenFacts(Self.appScreen(["Home", "Start recording", "Profile"]))
        #expect(!RuntimeReview.mayTap(bundleID: Self.app, initial: initial, before: changed))
        #expect(!RuntimeReview.mayTap(bundleID: "com.other", initial: initial, before: initial))

        let statusBar = Self.node(["bundleId": "com.apple.springboard", "type": "XCUIElementTypeStatusBar", "bounds": "[0,0][390,50]"], children: [
            Self.node(["text": "Screen recording", "bounds": "[10,10][60,40]"]),
        ])
        let after = RuntimeReview.screenFacts(.array([Self.appScreen(["Home", "Recording 0:01", "Library"]), statusBar]))
        #expect(after.statusIndicator)
        let observation = RuntimeReview.actionObservation(feature: .capture, bundleID: Self.app, before: initial, after: after, screenshotsVerified: true)
        #expect(observation.flowTriggered)
        #expect(observation.newIndicatorFrame)
        #expect(RuntimeReview.evaluate("dyn-capture-indicator", observation).0 == .pass)

        let foreign = RuntimeReview.screenFacts(Self.node(["bundleId": "com.other", "bounds": "[0,0][390,844]"], children: [
            Self.node(["text": "a"]), Self.node(["text": "b"]), Self.node(["text": "c"]),
        ]))
        #expect(!RuntimeReview.actionObservation(feature: .capture, bundleID: Self.app, before: initial, after: foreign, screenshotsVerified: true).usable)

        let flow = try #require(RuntimeReview.tapFlow(bundleID: Self.app, label: "Start recording"))
        #expect(flow == "appId: \"com.example.app\"\n---\n- tapOn:\n    text: \"Start recording\"\n")
        #expect(RuntimeReview.tapFlow(bundleID: Self.app, label: "Delete account") == nil)
    }

    // MARK: Demo sign-in

    static func config(_ json: String) throws -> PrecheckConfig {
        PrecheckConfig(raw: try JSONValue.parse(Data(json.utf8)), path: nil)
    }

    @Test("the demo sign-in needs a test or sandbox account, every value, and no Maestro expressions")
    func demoSettings() throws {
        let full = #"{"demoLogin": {"user": "review@example.com", "successText": "Welcome", "failureText": "Wrong password", "environment": "sandbox"}}"#
        let login = try RuntimeReview.DemoLogin.from(config: try Self.config(full), password: "secret")
        #expect(login.userField == "Email")
        #expect(login.submit == "Sign In")

        #expect(throws: RuntimeReview.SetupError.self) { try RuntimeReview.DemoLogin.from(config: try Self.config(full), password: nil) }
        #expect(throws: RuntimeReview.SetupError.self) { try RuntimeReview.DemoLogin.from(config: try Self.config("{}"), password: "secret") }
        let production = full.replacingOccurrences(of: "sandbox", with: "production")
        #expect(throws: RuntimeReview.SetupError.self) { try RuntimeReview.DemoLogin.from(config: try Self.config(production), password: "secret") }
        let missing = #"{"demoLogin": {"user": "review@example.com", "environment": "test"}}"#
        #expect(throws: RuntimeReview.SetupError.self) { try RuntimeReview.DemoLogin.from(config: try Self.config(missing), password: "secret") }
        #expect(throws: RuntimeReview.SetupError.self) { try RuntimeReview.DemoLogin.from(config: try Self.config(full), password: "${evil}") }
    }

    @Test("the flow types the user name but only names the password variable")
    func demoFlow() {
        let login = RuntimeReview.DemoLogin(user: "review@example.com", password: "s3cret!", submit: "Log in (beta)", successText: "Welcome", failureText: "Wrong password")
        let flow = login.flow(bundleID: Self.app)
        #expect(!flow.contains("s3cret"))
        #expect(flow.contains("- inputText: \"${MAESTRO_APPITOOL_DEMO_PASSWORD}\""))
        #expect(flow.contains("- inputText: \"review@example.com\""))
        #expect(flow.contains(#"- tapOn: "^Log in \\(beta\\)$""#))
    }

    @Test("a sign-in passes on the success text, fails on the failure text, and is otherwise inconclusive")
    func demoOutcome() {
        let login = RuntimeReview.DemoLogin(user: "u", password: "p", successText: "Welcome", failureText: "Wrong password")
        #expect(login.readyToSignIn(["Email", "Password", "Sign In", "Forgot?"]))
        #expect(!login.readyToSignIn(["Email", "Password", "Forgot?", "Help"]))
        #expect(login.outcome(after: ["Welcome", "Home", "Search", "Profile"]).0 == .pass)
        #expect(login.outcome(after: ["Wrong password", "Email", "Password", "Sign In"]).0 == .finding)
        #expect(login.outcome(after: ["Welcome", "Wrong password", "a", "b"]).0 == .skip)
        #expect(login.outcome(after: ["Loading", "a", "b", "c"]).0 == .skip)

        let labels = RuntimeReview.screenLabels(Self.appScreen(["review@example.com", "Password", "Sign In"]))
        #expect(labels.contains("[redacted email]"))
        #expect(!labels.contains("review@example.com"))

        let record = RuntimeReview.demoLoginRecord([(.finding, "rejected"), (.finding, "rejected"), (.finding, "rejected")], freshErases: 3)
        #expect(record.status == .finding)
        #expect(record.check == "dyn-demo-login")
        #expect(record.message.contains("explicit sign-in rejections 3"))
        #expect(record.message.hasSuffix("fresh erase verified"))
        #expect(RuntimeReview.demoLoginRecord([(.pass, "ok"), nil, (.pass, "ok")], freshErases: 3).status == .skip)
    }
}
