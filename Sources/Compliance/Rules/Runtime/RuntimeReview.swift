import CStb
import Foundation

/// Observations of the app running on an iOS Simulator: launch health, the first screen, the
/// layout in dark mode, at the largest Dynamic Type size and on an iPad, the hosts it contacted,
/// and the shipped bundle. The caller drives the simulator and passes the raw signals in; every
/// decision here is a pure function, so it runs and is tested without a device.
///
/// Each observation is a `Record` with a `dyn-*` check id. A FINDING is reported as a warning,
/// never a failure: a person decides what a runtime observation means.
public enum RuntimeReview {
    public enum Status: String, Sendable {
        case pass = "PASS"
        case finding = "FINDING"
        case skip = "SKIP"
    }

    /// One runtime observation.
    public struct Record: Sendable, Equatable {
        public let status: Status
        /// The guideline it is filed under (`2.1`, `5.1.1`), or `setup` for the install step.
        public let guideline: String
        /// `dyn-launch`, or `dyn-shipped-bundle:NSCameraUsageDescription` for a per-key observation.
        public let check: String
        public let message: String

        public init(_ status: Status, _ guideline: String, _ check: String, _ message: String) {
            self.status = status
            self.guideline = RuntimeReview.printable(guideline)
            self.check = RuntimeReview.printable(check)
            self.message = RuntimeReview.printable(message)
        }

        /// The check id without its key.
        public var base: String {
            String(check.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        }

        /// The key after `:`, nil without one, and "" when the id has more than one colon.
        public var key: String? {
            let parts = check.split(separator: ":", omittingEmptySubsequences: false)
            switch parts.count {
            case 1: return nil
            case 2: return String(parts[1])
            default: return ""
            }
        }

        /// `DYNAMIC-PASS: 2.1 [dyn-launch] — message`, the line the transcript file holds.
        public var line: String {
            "DYNAMIC-\(status.rawValue): \(guideline) [\(check)] — \(message)"
        }
    }

    /// What a runtime run produced, for `Precheck.Options.runtime`.
    public struct Input: Sendable {
        /// The simulator `.app` that was run; the shipped-bundle checks read it directly.
        public var app: URL
        /// The observations of the run, in order.
        public var records: [Record]
        /// `release`, `debug` or `unknown`, from the app's parent folder name.
        public var buildConfig: String
        /// Where the app ran.
        public var target: String

        public init(app: URL, records: [Record], buildConfig: String, target: String = "simulator") {
            self.app = app
            self.records = records
            self.buildConfig = buildConfig
            self.target = target
        }
    }

    /// Every runtime check id, the install step first.
    public static let catalogue: [String] = [
        "dyn-install", "dyn-launch", "dyn-first-screen", "dyn-paywall-visible",
        "dyn-restore-tap", "dyn-permission-prompt", "dyn-demo-login", "dyn-screenshot-parity",
        "dyn-dark-mode", "dyn-dynamic-type", "dyn-ipad-layout",
        "dyn-shipped-bundle", "dyn-shipped-sdk", "dyn-shipped-links", "dyn-hosts-contacted",
        "dyn-cpu-idle", "dyn-capture-indicator", "dyn-musickit-auth", "dyn-miniapp-index",
        "dyn-miniapp-rating-label", "dyn-location-timing",
    ]

    /// The checks the simulator run makes itself, with their guideline, for a run that could not start.
    /// The demo sign-in is left out: it only runs when asked for.
    public static let runnerChecks: [(check: String, guideline: String)] = [
        ("dyn-launch", "2.1"),
        ("dyn-first-screen", "2.1"),
        ("dyn-dark-mode", "4.0"),
        ("dyn-dynamic-type", "4.0"),
        ("dyn-ipad-layout", "2.4.1"),
        ("dyn-hosts-contacted", "5.1.2"),
    ] + extendedChecks

    /// Who acts on a check's observation.
    public static func confidence(_ base: String) -> Confidence? {
        switch base {
        case "dyn-launch", "dyn-first-screen", "dyn-paywall-visible", "dyn-restore-tap",
             "dyn-permission-prompt", "dyn-demo-login", "dyn-screenshot-parity",
             "dyn-hosts-contacted", "dyn-musickit-auth", "dyn-location-timing":
            return .reviewRisk
        case "dyn-cpu-idle", "dyn-capture-indicator", "dyn-miniapp-index", "dyn-miniapp-rating-label",
             "dyn-dark-mode", "dyn-dynamic-type", "dyn-ipad-layout", "dyn-install":
            return .judgmentCall
        case "dyn-shipped-bundle", "dyn-shipped-sdk", "dyn-shipped-links":
            return .validatorBlocking
        default:
            return nil
        }
    }

    /// A SKIP for every check the runner makes, with one reason (the run could not start).
    public static func skipAll(_ reason: String) -> [Record] {
        runnerChecks.map { Record(.skip, $0.guideline, $0.check, reason) }
    }

    // MARK: Launch health

    public enum ProcessSignal: String, Sendable { case alive, dead, unread }
    public enum ScreenshotSignal: String, Sendable { case varied, uniform, unread }
    public enum LogSignal: String, Sendable { case clean, crash, unread }

    /// The four signals read after one launch.
    public struct LaunchSignals: Sendable, Equatable {
        public var process: ProcessSignal
        public var screenshot: ScreenshotSignal
        public var log: LogSignal
        /// Accessibility tree node count; nil when it could not be read.
        public var tree: Int?

        public init(process: ProcessSignal, screenshot: ScreenshotSignal, log: LogSignal, tree: Int?) {
            self.process = process
            self.screenshot = screenshot
            self.log = log
            self.tree = tree
        }
    }

    /// One launch's verdict. A gone process or a crash in the log is a FINDING; a launch with no
    /// positive signal, or a flat screenshot, is inconclusive. A tiny accessibility tree (Flutter,
    /// Compose) is never a failure on its own.
    public static func launchVerdict(_ signals: LaunchSignals) -> (Status, String) {
        var unread: [String] = []
        var failed: [String] = []
        var healthy: [String] = []
        var degenerate: String?
        var positive = false
        switch signals.process {
        case .alive: healthy.append("process alive"); positive = true
        case .dead: failed.append("process gone")
        case .unread: unread.append("process state")
        }
        switch signals.log {
        case .crash: failed.append("crash in log stream")
        case .clean: healthy.append("no crash in log")
        case .unread: unread.append("log stream")
        }
        switch signals.screenshot {
        case .varied: healthy.append("screenshot not uniform"); positive = true
        case .uniform: unread.append("flat screenshot (first-screen review required)")
        case .unread: unread.append("screenshot")
        }
        if let tree = signals.tree {
            if tree <= 3 {
                degenerate = "accessibility tree has \(tree) node(s) (degenerate: Flutter/Compose expose no semantics; not a failure on its own)"
            } else {
                healthy.append("accessibility tree \(tree) nodes")
                positive = true
            }
        } else {
            unread.append("accessibility tree")
        }
        func finish(_ detail: String) -> String {
            var out = detail
            if let degenerate { out += "; \(degenerate)" }
            if !unread.isEmpty { out += " (\(unread.joined(separator: ", ")) could not be read)" }
            return out
        }
        if !failed.isEmpty {
            return (.finding, finish(failed.joined(separator: ", ")))
        }
        if !positive || signals.screenshot == .uniform {
            let ok = healthy.isEmpty ? "" : "; " + healthy.joined(separator: ", ")
            return (.skip, finish("launch health inconclusive" + ok))
        }
        return (.pass, finish(healthy.joined(separator: ", ")))
    }

    /// N repeated verdicts into one: a FINDING needs every one of at least three observations to
    /// fail, a PASS every one to pass; anything mixed or incomplete stays a SKIP with its counts.
    public static func quorum(pass: Int, finding: Int, skip: Int) -> (Status, String) {
        let total = pass + finding + skip
        if total >= 3 && finding == total {
            return (.finding, "quorum \(finding)/\(total): failed on every launch")
        }
        if total >= 3 && pass == total {
            return (.pass, "quorum \(pass)/\(total) passed")
        }
        return (.skip, "quorum \(finding)/\(total) failures, \(pass) passed, \(skip) skipped; at least three unanimous observations required")
    }

    /// The first screen of one launch: a varied screenshot with the process alive is a real screen;
    /// a flat screenshot or a gone process is not.
    public static func firstScreen(_ signals: LaunchSignals) -> Status {
        if signals.screenshot == .varied && signals.process == .alive { return .pass }
        if signals.screenshot == .uniform || signals.process == .dead { return .finding }
        return .skip
    }

    /// The `dyn-launch` and `dyn-first-screen` records for a run's launches.
    /// - Parameters:
    ///   - launches: each launch's signals, or nil for a launch that could not be set up.
    ///   - freshErases: how many launches started on a device this run had just erased.
    public static func launchRecords(
        launches: [LaunchSignals?],
        windowSeconds: Int,
        freshErases: Int,
        screenshots: String
    ) -> [Record] {
        var launch = (pass: 0, finding: 0, skip: 0)
        var screen = (pass: 0, finding: 0, skip: 0)
        var lastDetail = "no launch observed"
        for signals in launches {
            guard let signals else {
                launch.skip += 1
                screen.skip += 1
                continue
            }
            let (status, detail) = launchVerdict(signals)
            lastDetail = detail
            switch status {
            case .pass: launch.pass += 1
            case .finding: launch.finding += 1
            case .skip: launch.skip += 1
            }
            switch firstScreen(signals) {
            case .pass: screen.pass += 1
            case .finding: screen.finding += 1
            case .skip: screen.skip += 1
            }
        }
        let fresh = freshErases == launches.count && launches.count >= 3
            ? "fresh erase verified" : "fresh erase not established"
        let (launchStatus, launchSummary) = quorum(pass: launch.pass, finding: launch.finding, skip: launch.skip)
        var records = [Record(launchStatus, "2.1", "dyn-launch",
                              "\(launchSummary); last launch: \(lastDetail); window \(windowSeconds)s; screenshots \(screenshots); \(fresh)")]
        var (screenStatus, screenSummary) = quorum(pass: screen.pass, finding: screen.finding, skip: screen.skip)
        if launch.pass == 0 {
            screenStatus = .skip
            screenSummary = "not reached: app did not stay up on any launch"
        }
        records.append(Record(screenStatus, "2.1", "dyn-first-screen",
                              "\(screenSummary) (a non-blank screenshot with the process alive after \(windowSeconds)s; a splash stuck as a flat frame counts as failed)"))
        return records
    }

    /// The log stream of one launch: a crash, abort or fatal error line, or a new crash report for
    /// the app, is a crash. No log at all is unread.
    public static func logSignal(log: String?, newCrashReport: Bool) -> LogSignal {
        guard let log else { return .unread }
        if log.contains(#/SIGABRT|SIGSEGV|SIGBUS|SIGILL|SIGTRAP|EXC_BAD_ACCESS|EXC_CRASH|EXC_BREAKPOINT|Terminating app due to|Fatal error:|fatalError|crashed/#) {
            return .crash
        }
        return newCrashReport ? .crash : .clean
    }

    // MARK: Screenshots

    /// Sample every 8th pixel of every 8th row.
    static let screenshotStride = 8
    /// A screenshot is flat when one colour covers this share of the samples (a status bar is tolerated).
    static let dominantShare = 0.99

    /// Whether a screenshot is one flat colour (a hung splash or a dead process) or has content.
    public static func screenshotSignal(png: Data) -> ScreenshotSignal {
        guard !png.isEmpty, let length = Int32(exactly: png.count) else { return .unread }
        var width: Int32 = 0
        var height: Int32 = 0
        var channels: Int32 = 0
        let decoded: UnsafeMutablePointer<UInt8>? = png.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            return stbi_load_from_memory(base, length, &width, &height, &channels, 4)
        }
        guard let pixels = decoded else { return .unread }
        defer { stbi_image_free(pixels) }
        guard width > 0, height > 0 else { return .unread }
        var counts: [UInt32: Int] = [:]
        var total = 0
        let rowBytes = Int(width) * 4
        for y in stride(from: 0, to: Int(height), by: screenshotStride) {
            for x in stride(from: 0, to: Int(width), by: screenshotStride) {
                let offset = y * rowBytes + x * 4
                let colour = UInt32(pixels[offset]) << 16 | UInt32(pixels[offset + 1]) << 8 | UInt32(pixels[offset + 2])
                counts[colour, default: 0] += 1
                total += 1
            }
        }
        guard total > 0, let top = counts.values.max() else { return .unread }
        return Double(top) / Double(total) >= dominantShare ? .uniform : .varied
    }

    // MARK: Accessibility tree

    /// The number of view nodes (objects with `attributes`) in a `maestro hierarchy` tree.
    public static func nodeCount(_ tree: JSONValue) -> Int {
        switch tree {
        case .array(let items):
            return items.reduce(0) { $0 + nodeCount($1) }
        case .object:
            let own = tree["attributes"] == nil ? 0 : 1
            let children = tree["children"]?.arrayValue ?? []
            return own + children.reduce(0) { $0 + nodeCount($1) }
        default:
            return 0
        }
    }

    /// The tree with every email address in its keys and text replaced, before it is written to disk.
    public static func scrub(_ tree: JSONValue) -> JSONValue {
        switch tree {
        case .string(let text):
            return .string(scrubText(text))
        case .array(let items):
            return .array(items.map(scrub))
        case .object(let members):
            return .object(members.map { JSONMember(scrubText($0.key), scrub($0.value)) })
        default:
            return tree
        }
    }

    static func scrubText(_ text: String) -> String {
        text.replacing(emailPattern, with: "[redacted email]")
    }

    static var emailPattern: Regex<AnyRegexOutput> { try! Regex(#"[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+"#) }

    /// Control characters become spaces, so a bundle name or log text stays on one line.
    static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map {
            $0.value < 0x20 || $0.value == 0x7F ? " " : $0
        }))
    }
}
