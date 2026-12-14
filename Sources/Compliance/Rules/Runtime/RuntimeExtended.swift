import Foundation

extension RuntimeReview {
    /// The observations made after each passing launch on a freshly erased simulator, with their
    /// guideline. Each one only reports when every launch saw the same complete observation;
    /// missing evidence is never read as proof that something is absent.
    public static let extendedChecks: [(check: String, guideline: String)] = [
        ("dyn-cpu-idle", "2.4.2"),
        ("dyn-capture-indicator", "2.5.14"),
        ("dyn-musickit-auth", "4.5.2"),
        ("dyn-miniapp-index", "4.7.4"),
        ("dyn-miniapp-rating-label", "4.7.5"),
        ("dyn-location-timing", "5.1.5"),
    ]

    /// Seconds the app sits idle before its CPU use is sampled.
    public static let idleSeconds = 20
    /// Median idle CPU above this share of one core is a FINDING.
    public static let idleCPULimit = 40.0

    /// App features that make an extended check applicable.
    public enum Feature: String, CaseIterable, Sendable {
        case capture
        case music
        case location
        case miniApp

        /// The only button labels ever tapped to start the feature. Fixed, never read from a
        /// config or the app, so a run can't be steered into tapping anything else.
        public var actions: [String] {
            switch self {
            case .capture: return ["Start recording", "Record video"]
            case .music: return ["Play music", "Open Apple Music library"]
            case .location: return ["Use my location", "Find nearby"]
            case .miniApp: return ["Browse mini apps", "Open mini apps", "Mini apps"]
            }
        }

        /// The check the feature is observed for.
        public var check: String {
            switch self {
            case .capture: return "dyn-capture-indicator"
            case .music: return "dyn-musickit-auth"
            case .location: return "dyn-location-timing"
            case .miniApp: return "dyn-miniapp-index"
            }
        }
    }

    /// An OS permission alert shown by SpringBoard.
    public enum OSPrompt: String, Sendable { case location, music }
    /// Whether an OS alert was on screen right after launch or followed a tap.
    public enum PromptPhase: String, Sendable { case launch, action }

    /// What one launch showed for one extended check.
    public struct Observation: Sendable, Equatable {
        /// The app has the feature (a linked framework, a purpose string or a source pattern).
        public var applicable = false
        /// The screen or process could be read well enough to judge.
        public var usable = false
        public var reason: String?
        // Idle CPU
        public var pidVerified = false
        public var idleSeconds = 0
        public var samples: [Double] = []
        // Screen
        public var osPrompt: OSPrompt?
        public var promptPhase: PromptPhase?
        public var appContextObserved = false
        public var locationContext = false
        public var directoryHeading = false
        public var directoryUnavailable = false
        public var visibleItems = 0
        public var fullyVisibleItems = 0
        public var ratedItems = 0
        // A tapped action
        public var flowTriggered = false
        public var newIndicatorFrame = false
        public var statusIndicator = false
        public var screenshotsVerified = false

        public init(applicable: Bool = false, usable: Bool = false, reason: String? = nil) {
            self.applicable = applicable
            self.usable = usable
            self.reason = reason
        }

        /// The observation with a screen's facts copied in.
        public func with(_ facts: ScreenFacts) -> Observation {
            var copy = self
            copy.usable = facts.usable
            copy.osPrompt = facts.osPrompt
            copy.appContextObserved = facts.appContextObserved
            copy.locationContext = facts.locationContext
            copy.directoryHeading = facts.directoryHeading
            copy.directoryUnavailable = facts.directoryUnavailable
            copy.visibleItems = facts.visibleItems
            copy.fullyVisibleItems = facts.fullyVisibleItems
            copy.ratedItems = facts.ratedItems
            copy.statusIndicator = facts.statusIndicator
            return copy
        }
    }

    /// The extended observations of one launch. A launch that was not observed has `fresh` false.
    public struct ExtendedRepeat: Sendable, Equatable {
        public var number: Int
        /// The launch ran on a device this run had just erased.
        public var fresh: Bool
        /// Keyed by check id.
        public var observations: [String: Observation]

        public init(number: Int, fresh: Bool, observations: [String: Observation]) {
            self.number = number
            self.fresh = fresh
            self.observations = observations
        }
    }

    // MARK: Verdicts

    /// One launch's verdict for one extended check.
    public static func evaluate(_ check: String, _ observation: Observation) -> (Status, String) {
        guard observation.applicable else {
            return (.skip, "No applicable shipped or source signal was established")
        }
        guard observation.usable else {
            return (.skip, observation.reason ?? "Missing, timed-out or degenerate observation")
        }
        switch check {
        case "dyn-cpu-idle":
            let samples = observation.samples
            guard observation.pidVerified, observation.idleSeconds >= idleSeconds, samples.count == 3 else {
                return (.skip, "Need a verified app process and three samples after \(idleSeconds) idle seconds")
            }
            guard samples.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 10000 }) else {
                return (.skip, "CPU samples are invalid")
            }
            let value = median(samples)
            let text = "Observed idle process CPU median \(String(format: "%.1f", value))% (advisory)"
            return (value > idleCPULimit ? .finding : .pass, text)
        case "dyn-miniapp-index":
            if observation.directoryHeading && observation.directoryUnavailable {
                return (.finding, "Observed mini-app directory explicitly reported unavailable; scope is this screen")
            }
            if observation.directoryHeading && observation.visibleItems > 0 {
                return (.pass, "Mini-app directory and entries observed on the captured screen")
            }
            return (.skip, "Partial exploration cannot establish absence of a directory")
        case "dyn-miniapp-rating-label":
            let total = observation.fullyVisibleItems
            guard observation.directoryHeading, total > 0 else {
                return (.skip, "No fully visible mini-app entries with readable geometry were captured")
            }
            let missing = total - observation.ratedItems
            return (missing > 0 ? .finding : .pass, "\(missing)/\(total) fully visible entries lacked an accessible age label; inspect screenshots")
        case "dyn-location-timing":
            guard observation.osPrompt == .location else {
                return (.skip, "No location alert with verified OS ownership and alert class was captured")
            }
            if observation.promptPhase == .launch && observation.appContextObserved {
                return (.finding, "OS location permission appeared before any user action; app purpose and request justification were not assessed (timing observation only)")
            }
            if observation.promptPhase == .action && observation.locationContext {
                return (.pass, "OS location permission followed an explicit location action")
            }
            return (.skip, "Location prompt observed, but its request context is ambiguous")
        case "dyn-musickit-auth":
            // Only a seen alert counts; no alert does not prove the library was read without one.
            if observation.flowTriggered && observation.osPrompt == .music {
                return (.pass, "OS media-library authorization alert observed after an explicit music action")
            }
            return (.skip, "Music authorization absence is inconclusive; library access was not independently established")
        case "dyn-capture-indicator":
            if observation.flowTriggered && observation.newIndicatorFrame && observation.statusIndicator && observation.screenshotsVerified {
                return (.pass, "New app recording frame and OS status indicator observed with before/after screenshots")
            }
            return (.skip, "Recording indicators require OS status-bar geometry and a new labelled app frame; missing evidence needs a look at the screenshots")
        default:
            return (.skip, "Unknown check")
        }
    }

    /// The launches' verdicts into one: at least three distinct launches on freshly erased devices,
    /// all with the same PASS or FINDING; anything else is a SKIP with its counts.
    public static func aggregate(_ repeats: [ExtendedRepeat], check: String) -> (Status, String) {
        let numbers = repeats.map(\.number)
        guard repeats.count >= 3,
              numbers.allSatisfy({ $0 > 0 }),
              Set(numbers).count == numbers.count,
              repeats.allSatisfy(\.fresh)
        else {
            return (.skip, "Need at least three distinct observations on freshly erased devices this run created")
        }
        let votes = repeats.map { evaluate(check, $0.observations[check] ?? Observation()) }
        let kinds = votes.map(\.0)
        let last = votes.last?.1 ?? ""
        if let first = kinds.first, first != .skip, kinds.allSatisfy({ $0 == first }) {
            return (first, "quorum \(votes.count)/\(votes.count); fresh erase verified; \(last)")
        }
        let count = { (status: Status) in kinds.filter { $0 == status }.count }
        return (.skip, "No unanimous complete observations (PASS=\(count(.pass)) FINDING=\(count(.finding)) SKIP=\(count(.skip))); \(last)")
    }

    /// One record per extended check.
    public static func extendedRecords(_ repeats: [ExtendedRepeat]) -> [Record] {
        extendedChecks.map { item in
            let (status, message) = aggregate(repeats, check: item.check)
            return Record(status, item.guideline, item.check, message)
        }
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    // MARK: Applicability

    /// Which features the app has. Read from the built app and the project, never by running it.
    public struct Applicability: Sendable, Equatable {
        public var capture = false
        public var music = false
        public var location = false
        public var miniApp = false

        public init(capture: Bool = false, music: Bool = false, location: Bool = false, miniApp: Bool = false) {
            self.capture = capture
            self.music = music
            self.location = location
            self.miniApp = miniApp
        }

        public func applies(_ feature: Feature) -> Bool {
            switch feature {
            case .capture: return capture
            case .music: return music
            case .location: return location
            case .miniApp: return miniApp
            }
        }
    }

    /// Capture when the app links ReplayKit or AVFoundation, music when it links MusicKit,
    /// location when it declares an `NSLocation…UsageDescription`, and mini apps when the project
    /// source has the pattern (`miniAppSource`).
    public static func applicability(app: URL, miniAppSource: Bool) -> Applicability {
        guard let info = ArtifactBundle.info(app) else { return Applicability() }
        var links: [String] = []
        if let executable = ArtifactBundle.executable(app, info: info) {
            links += MachO(url: executable)?.otoolLines ?? []
            links += MachO(url: app.appendingPathComponent(executable.lastPathComponent + ".debug.dylib"))?.otoolLines ?? []
        }
        return applicability(info: info, links: links, miniAppSource: miniAppSource)
    }

    static func applicability(info: [String: Any], links: [String], miniAppSource: Bool) -> Applicability {
        Applicability(
            capture: links.contains { $0.contains("/ReplayKit.framework/") || $0.contains("/AVFoundation.framework/") },
            music: links.contains { $0.contains("/MusicKit.framework/") },
            location: info.keys.contains { $0.hasPrefix("NSLocation") && $0.hasSuffix("UsageDescription") },
            miniApp: miniAppSource
        )
    }

    /// Source files read for the mini-app pattern before giving up.
    static let miniAppSourceFileLimit = 1000
    /// Bytes read from each source file.
    static let miniAppSourceByteLimit = 262_144

    /// Whether a Swift or Objective-C file hosts web content that talks back to native code
    /// (`WKScriptMessageHandler` with `evaluateJavaScript` and an http(s) URL), the shape of a
    /// mini-app host. A project with more than 1000 such files is not searched.
    public static func miniAppSourceSignal(files: FileIndex) -> Bool {
        let paths = files.grepFiles(includes: ["*.swift", "*.m", "*.mm"])
        guard paths.count <= miniAppSourceFileLimit else { return false }
        for path in paths {
            guard let data = files.rawData(path) else { continue }
            let text = String(decoding: data.prefix(miniAppSourceByteLimit), as: UTF8.self)
            if text.contains("WKScriptMessageHandler") && text.contains("evaluateJavaScript")
                && (text.contains("http://") || text.contains("https://")) {
                return true
            }
        }
        return false
    }

    // MARK: Screen facts

    /// What one `maestro hierarchy` tree shows, for the extended checks.
    public struct ScreenFacts: Sendable, Equatable {
        /// At least four views and three labels.
        public var usable = false
        public var osPrompt: OSPrompt?
        public var labels: [String] = []
        /// Three or more labelled views that belong to the app (not SpringBoard).
        public var appContextObserved = false
        /// An app label about the user's location (nearby, current location, map).
        public var locationContext = false
        public var directoryHeading = false
        public var directoryUnavailable = false
        public var visibleItems = 0
        public var fullyVisibleItems = 0
        public var ratedItems = 0
        /// Every app view's label, frame, type and owner, to tell whether the screen changed.
        public var contextSignature: [String] = []
        /// The bundle ids that own the app's views.
        public var appOwners: [String] = []
        /// App views labelled `Recording`, `Recording 0:05` or `Stop recording`, with their frame.
        public var recordingFrames: Set<String> = []
        /// A SpringBoard status bar with a recording, camera or microphone indicator in it.
        public var statusIndicator = false

        public init() {}
    }

    struct ScreenNode {
        let node: JSONValue
        let attributes: JSONValue
        /// The nearest `packageName` or `bundleId` at or above the node.
        let owner: String

        var label: String {
            for key in ["accessibilityText", "text", "label"] {
                if let value = attributes[key]?.stringValue,
                   !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return value
                }
            }
            return ""
        }

        var type: String {
            attributes["type"]?.stringValue ?? attributes["class"]?.stringValue ?? ""
        }

        var frame: Frame? {
            guard let bounds = attributes["bounds"]?.stringValue,
                  let match = bounds.wholeMatch(of: #/\[(-?[0-9]+),(-?[0-9]+)\]\[(-?[0-9]+),(-?[0-9]+)\]/#),
                  let x1 = Int(match.1), let y1 = Int(match.2), let x2 = Int(match.3), let y2 = Int(match.4),
                  x2 > x1, y2 > y1
            else { return nil }
            return Frame(x1: x1, y1: y1, x2: x2, y2: y2)
        }

        var isSpringBoard: Bool { RuntimeReview.isSpringBoard(owner) }
    }

    static func isSpringBoard(_ owner: String) -> Bool {
        owner == "com.apple.springboard" || owner == "com.apple.SpringBoard"
    }

    /// Every view with attributes, following `children`, each with its owning bundle id.
    static func screenNodes(_ value: JSONValue, owner: String = "") -> [ScreenNode] {
        switch value {
        case .array(let items):
            return items.flatMap { screenNodes($0, owner: owner) }
        case .object:
            let attributes = value["attributes"] ?? .object([])
            let own = attributes["packageName"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
                ?? attributes["bundleId"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
                ?? owner
            var nodes: [ScreenNode] = []
            if case .object(let members) = attributes, !members.isEmpty {
                nodes.append(ScreenNode(node: value, attributes: attributes, owner: own))
            }
            for child in value["children"]?.arrayValue ?? [] {
                nodes += screenNodes(child, owner: own)
            }
            return nodes
        default:
            return []
        }
    }

    static func isInside(_ inner: Frame?, _ outer: Frame?) -> Bool {
        guard let inner, let outer else { return false }
        return inner.x1 >= outer.x1 && inner.y1 >= outer.y1 && inner.x2 <= outer.x2 && inner.y2 <= outer.y2
    }

    /// The facts of one hierarchy.
    public static func screenFacts(_ tree: JSONValue) -> ScreenFacts {
        let nodes = screenNodes(tree)
        let labels = nodes.map(\.label).filter { !$0.isEmpty }
        let appNodes = nodes.filter { !$0.isSpringBoard }
        var facts = ScreenFacts()
        facts.labels = labels
        facts.usable = nodes.count >= 4 && labels.count >= 3
        facts.osPrompt = osPrompt(nodes)
        facts.appContextObserved = appNodes.filter { !$0.label.isEmpty }.count >= 3
        facts.locationContext = appNodes.contains {
            $0.label.contains(#/(?i)nearby|your location|current location|locate me|navigation|map/#)
        }

        // Mini-app directory: a heading, its cells, and the age labels in the fully visible ones.
        let screen = nodes.first?.frame
        facts.directoryHeading = labels.contains { $0.wholeMatch(of: #/(?i)mini[ -]?apps?|mini[ -]?games?|plugins?/#) != nil }
        facts.directoryUnavailable = labels.contains { $0.contains(#/(?i)mini[ -]?app (?:directory|index|list) (?:is )?unavailable/#) }
        let cells = nodes.filter { ["XCUIElementTypeCell", "UIATableCell"].contains($0.type) }
            .filter { cell in screenNodes(cell.node).contains { !$0.label.isEmpty } }
        let visible = cells.filter { isInside($0.frame, screen) }
        facts.visibleItems = cells.count
        facts.fullyVisibleItems = visible.count
        facts.ratedItems = visible.filter { cell in
            screenNodes(cell.node).contains {
                $0.label.wholeMatch(of: #/(?i)(?:Ages?\s*)?(?:4|9|12|13|16|17|18)\+|Rated\s+(?:E|E10\+|T|M|AO)/#) != nil
            }
        }.count

        facts.contextSignature = appNodes.map { node in
            let frame = node.frame.map { "\($0.x1),\($0.y1),\($0.x2),\($0.y2)" } ?? "-"
            return "\(node.label)|\(frame)|\(node.type)|\(node.owner)"
        }
        facts.appOwners = Array(Set(appNodes.map(\.owner).filter { !$0.isEmpty })).sorted()
        facts.recordingFrames = Set(appNodes.compactMap { node -> String? in
            guard let frame = node.frame,
                  node.label.wholeMatch(of: #/(?i)Recording(?: [0-9]{1,2}:[0-9]{2})?|Stop recording/#) != nil
            else { return nil }
            return "\(node.label)|\(frame.x1),\(frame.y1),\(frame.x2),\(frame.y2)"
        })
        facts.statusIndicator = nodes.contains { bar in
            guard bar.isSpringBoard, ["XCUIElementTypeStatusBar", "UIAStatusBar"].contains(bar.type) else { return false }
            return screenNodes(bar.node).contains {
                $0.label.contains(#/(?i)recording|camera in use|microphone in use/#) && isInside($0.frame, bar.frame)
            }
        }
        return facts
    }

    /// A SpringBoard alert asking for location or Apple Music / media library access.
    static func osPrompt(_ nodes: [ScreenNode]) -> OSPrompt? {
        for node in nodes where node.isSpringBoard && ["XCUIElementTypeAlert", "UIAAlert"].contains(node.type) {
            let text = screenNodes(node.node).map(\.label).joined(separator: " ").lowercased()
            let asks = text.contains("allow") || text.contains("access")
            if text.contains("location") && asks { return .location }
            if (text.contains("apple music") || text.contains("media library")) && asks { return .music }
        }
        return nil
    }

    // MARK: Driving

    /// The first fixed action label for the feature that is on screen.
    public static func action(for feature: Feature, on facts: ScreenFacts) -> String? {
        feature.actions.first { facts.labels.contains($0) }
    }

    /// A Maestro flow that taps one fixed action label in the app.
    public static func tapFlow(bundleID: String, label: String) -> String? {
        guard Feature.allCases.contains(where: { $0.actions.contains(label) }), !bundleID.contains("${") else { return nil }
        return "appId: \(yamlString(bundleID))\n---\n- tapOn:\n    text: \(yamlString(label))\n"
    }

    /// A JSON string, which YAML reads as a double-quoted scalar.
    static func yamlString(_ text: String) -> String {
        JSONValue.string(text).serialized(pretty: false)
    }

    /// The observation for a feature whose action was tapped.
    /// - Parameters:
    ///   - before: the screen right before the tap.
    ///   - after: the screen a second after the tap.
    ///   - screenshotsVerified: both before and after screenshots were taken (capture only).
    public static func actionObservation(
        feature: Feature,
        bundleID: String,
        before: ScreenFacts,
        after: ScreenFacts,
        screenshotsVerified: Bool
    ) -> Observation {
        if after.appOwners.contains(where: { $0 != bundleID }) || (after.appOwners.isEmpty && after.osPrompt == nil) {
            return Observation(applicable: true, usable: false, reason: "Post-action app context is unverified or belongs to another app")
        }
        var observation = Observation(applicable: true).with(after)
        observation.flowTriggered = true
        observation.promptPhase = .action
        observation.locationContext = feature == .location
        if feature == .capture {
            observation.newIndicatorFrame = !after.recordingFrames.subtracting(before.recordingFrames).isEmpty
            observation.screenshotsVerified = screenshotsVerified
        }
        return observation
    }

    /// Whether an action may be tapped: the screen is still the one read after launch, and only
    /// the app under test owns it.
    public static func mayTap(bundleID: String, initial: ScreenFacts, before: ScreenFacts) -> Bool {
        before.contextSignature == initial.contextSignature && before.appOwners == [bundleID]
    }
}
