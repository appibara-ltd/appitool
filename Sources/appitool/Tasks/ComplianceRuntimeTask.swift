import Compliance
import Foundation
import Rainbow

/// Runs a simulator `.app` on iOS Simulators this run creates and observes it, for the runtime
/// checks of `compliance check --simulator-app`.
///
/// It creates an iPhone simulator, installs the app and launches it several times, each time on a
/// freshly erased device with the same status bar and every privacy permission reset. After each
/// launch it reads four signals: whether the process is alive, whether a screenshot has content,
/// whether the log shows a crash, and the size of the accessibility tree (`maestro hierarchy`).
/// It then judges the layout in dark mode and at the largest Dynamic Type size (and on an iPad
/// with `iPad`), and lists the hosts the app contacted from the CFNetwork diagnostics in the log.
///
/// After each passing launch it also samples the app's idle CPU use and, when the app has the
/// feature, taps one fixed button label to watch for a recording indicator, an Apple Music or
/// location permission alert, or a mini-app directory. With `demoLogin` it signs in with the demo
/// account on separate fresh launches, last of all; the password is only handed to Maestro in its
/// environment and is never written to disk.
///
/// It never builds anything and only erases or deletes the simulators it created, which are
/// deleted when it ends. Screenshots, logs and accessibility trees (with email addresses
/// redacted) are written to `outputDirectory`.
struct ComplianceRuntimeTask: Task {
    struct Input: Sendable {
        /// The simulator `.app` to install.
        var app: URL
        /// React Native apps need Metro or an embedded bundle; Flutter and KMP expose no accessibility tree.
        var framework: AppFramework
        /// Launches on a freshly erased device; three or more are needed for a verdict.
        var repeats: Int = 3
        /// Seconds to wait after each launch before reading the signals.
        var windowSeconds: Int = 10
        /// Also judge the layout on an iPad simulator.
        var iPad: Bool = false
        /// The project source hosts web mini apps (see `RuntimeReview.miniAppSourceSignal`).
        var miniAppSource: Bool = false
        /// Sign in with this demo account; nil skips the sign-in.
        var demoLogin: RuntimeReview.DemoLogin? = nil
        /// Screenshots, logs, accessibility trees and `transcript.txt`.
        var outputDirectory: URL
        /// Print progress to stderr, so a report printed to stdout stays parseable.
        var progressToStandardError: Bool = false
    }

    struct Output: Sendable {
        let runtime: RuntimeReview.Input
        /// Problems worth telling the user about (Maestro missing, a simulator left behind).
        let notices: [String]
        /// The run's observations, one `DYNAMIC-*` line each.
        let transcript: URL
    }

    func run(_ input: Input) async throws -> Output {
        try FileManager.default.createDirectory(at: input.outputDirectory, withIntermediateDirectories: true)
        let session = Session(input: input)
        let records = await session.observe()
        await session.tearDown()
        let transcript = input.outputDirectory.appendingPathComponent("transcript.txt")
        try (records.map(\.line).joined(separator: "\n") + "\n").write(to: transcript, atomically: true, encoding: .utf8)
        return Output(
            runtime: RuntimeReview.Input(app: input.app, records: records, buildConfig: RuntimeReview.buildConfig(app: input.app)),
            notices: session.notices,
            transcript: transcript
        )
    }

    /// One run: the devices it created and what it noticed on the way.
    final class Session: @unchecked Sendable {
        let input: Input
        var created: [String] = []
        var notices: [String] = []
        var maestroAvailable = false

        init(input: Input) {
            self.input = input
        }

        var out: URL { input.outputDirectory }

        func progress(_ message: String) {
            if input.progressToStandardError {
                FileHandle.standardError.write(Data("📱 \(message)\n".utf8))
            } else {
                Log("📱 ".bold + message.dim)
            }
        }

        // MARK: Run

        func observe() async -> [RuntimeReview.Record] {
            let app = input.app
            guard ProcessRunner.hasExecutable("xcrun") else {
                return setupFailed("the simulator checks need macOS with Xcode (xcrun was not found)")
            }
            guard let info = ArtifactBundle.info(app),
                  let bundleID = CLIValues.trimmedNonEmpty(info["CFBundleIdentifier"] as? String)
            else {
                return setupFailed("\(app.lastPathComponent) has no CFBundleIdentifier in its Info.plist, so it can't be installed")
            }
            let executable = CLIValues.trimmedNonEmpty(info["CFBundleExecutable"] as? String)
                ?? String(bundleID.split(separator: ".").last ?? Substring(bundleID))
            let label = app.deletingLastPathComponent().lastPathComponent + "/" + app.lastPathComponent

            // A React Native Debug build without an embedded bundle loads its JavaScript from Metro;
            // without Metro every launch fails for a reason that isn't the app's.
            var metroMissing = false
            if input.framework == .reactNative,
               !FileManager.default.fileExists(atPath: app.appendingPathComponent("main.jsbundle").path) {
                metroMissing = !(await Self.command(["nc", "-z", "-G", "1", "127.0.0.1", "8081"], timeout: 5).succeeded)
            }

            guard let runtime = await pickRuntime(), let deviceType = await pickDeviceType(iPad: false) else {
                return setupFailed("no available iOS runtime or iPhone device type to create a simulator from")
            }
            let name = "appitool-compliance-\(Date().appitoolTimestamp)-\(ProcessInfo.processInfo.processIdentifier)"
            progress("Running \(label) on a new iOS Simulator (\(input.repeats) launches of \(input.windowSeconds)s each)...")
            guard let udid = await createDevice(name: name, type: deviceType, runtime: runtime) else {
                return setupFailed("simctl create failed for \(deviceType) on \(runtime)")
            }
            await boot(udid)
            await prepare(udid)
            let install = await self.install(udid)
            guard install.succeeded else {
                let reason = CLIValues.trimmedNonEmpty(install.stderr) ?? "non-zero exit"
                return setupFailed("simctl install failed for \(label): \(reason) (wrong architecture, a device build, or a corrupt bundle)")
            }
            var records = [RuntimeReview.Record(.pass, "setup", "dyn-install",
                "installed \(bundleID) from \(label) on \(name) (\(udid), created by this run; erased before each launch, deleted after; build config \(RuntimeReview.buildConfig(app: app)) from the folder name)")]
            maestroAvailable = await Self.command(["maestro", "--version"], timeout: 60).succeeded
            if !maestroAvailable {
                notices.append("Maestro was not found, so the accessibility tree and the layout checks could not be read. Install it from https://maestro.dev to run them.")
            }

            // Launches, each on a freshly erased device, with the extended observations after each passing one.
            var launches: [RuntimeReview.LaunchSignals?] = []
            if metroMissing {
                records.append(.init(.skip, "2.1", "dyn-launch", "Metro is not running on 127.0.0.1:8081 and \(label) embeds no main.jsbundle; a React Native Debug build can't load its JavaScript, so a launch would fail for a reason that isn't the app's. Start Metro or use a Release build"))
                records.append(.init(.skip, "2.1", "dyn-first-screen", "launch skipped (Metro not running)"))
                records += RuntimeReview.extendedChecks.map { RuntimeReview.Record(.skip, $0.guideline, $0.check, "launch skipped (Metro not running)") }
            } else {
                let applicability = RuntimeReview.applicability(app: app, miniAppSource: input.miniAppSource)
                var extended: [RuntimeReview.ExtendedRepeat] = []
                var freshErases = 0
                for number in 1...max(1, input.repeats) {
                    guard await erase(udid), await boot(udid), await self.install(udid).succeeded else {
                        launches.append(nil)
                        extended.append(.init(number: number, fresh: false, observations: [:]))
                        continue
                    }
                    await prepare(udid)
                    await warmUp(udid)
                    freshErases += 1
                    let launched = await launch(udid: udid, bundleID: bundleID, executable: executable, tag: "\(number)")
                    launches.append(launched.signals)
                    let verdict = RuntimeReview.launchVerdict(launched.signals).0
                    progress("Launch \(number) of \(input.repeats): \(verdict.rawValue)")
                    if verdict == .pass {
                        let observations = await extendedObservations(udid: udid, bundleID: bundleID, executable: executable,
                                                                      launched: launched, applicability: applicability, tag: "\(number)")
                        extended.append(.init(number: number, fresh: true, observations: observations))
                    } else {
                        extended.append(.init(number: number, fresh: false, observations: [:]))
                    }
                }
                records += RuntimeReview.launchRecords(
                    launches: launches,
                    windowSeconds: input.windowSeconds,
                    freshErases: freshErases,
                    screenshots: out.appendingPathComponent("launch-*.png").path
                )
                records += RuntimeReview.extendedRecords(extended)
            }
            let stayedUp = launches.contains { $0.map { RuntimeReview.launchVerdict($0).0 == .pass } ?? false }

            // Dark mode and Dynamic Type, on the app still on screen after the last launch.
            if metroMissing || !stayedUp {
                records.append(.init(.skip, "4.0", "dyn-dark-mode", "app did not stay up on any launch; layout not judged"))
                records.append(.init(.skip, "4.0", "dyn-dynamic-type", "app did not stay up on any launch; layout not judged"))
            } else {
                await ui(udid, ["appearance", "dark"])
                records.append(await layoutPass(udid: udid, check: "dyn-dark-mode", guideline: "4.0", label: "dark appearance", tag: "dark"))
                await ui(udid, ["appearance", "light"])
                await ui(udid, ["content_size", "accessibility-extra-extra-extra-large"])
                records.append(await layoutPass(udid: udid, check: "dyn-dynamic-type", guideline: "4.0", label: "Dynamic Type accessibility-extra-extra-extra-large", tag: "dynamic-type"))
                await ui(udid, ["content_size", "large"])
            }

            if input.iPad {
                records.append(await iPadPass(info: info, bundleID: bundleID, executable: executable, runtime: runtime, name: name, metroMissing: metroMissing))
            }

            // Flutter and KMP have no controls to find; their SKIP is recorded below.
            let driveable = input.framework != .flutter && input.framework != .kotlinMultiplatform
            if let demo = input.demoLogin, driveable {
                if metroMissing || !stayedUp {
                    records.append(.init(.skip, "2.1", "dyn-demo-login", "app did not stay up on any launch; sign-in not attempted"))
                } else {
                    records.append(await demoPhase(demo, udid: udid, bundleID: bundleID, executable: executable))
                }
            }

            records.append(hostsRecord(app: app, metroMissing: metroMissing))

            // Flutter and KMP expose no accessibility semantics, so selector-driven checks can't find controls.
            if input.framework == .flutter || input.framework == .kotlinMultiplatform {
                let why = "not driveable on \(input.framework.rawValue): the accessibility tree exposes no semantics to Maestro, so selector-based steps can't find controls; judge by screenshot"
                records.append(.init(.skip, "3.1.2", "dyn-restore-tap", why))
                records.append(.init(.skip, "2.1", "dyn-demo-login", why))
                records.append(.init(.skip, "5.1.1(ii)", "dyn-permission-prompt", "\(why) (trigger half); the OS prompt itself is native and visible in a screenshot"))
            }
            return records
        }

        func setupFailed(_ reason: String) -> [RuntimeReview.Record] {
            var records = [RuntimeReview.Record(.skip, "setup", "dyn-install", reason)] + RuntimeReview.skipAll("setup failed: \(reason)")
            if input.demoLogin != nil {
                records.append(.init(.skip, "2.1", "dyn-demo-login", "setup failed: \(reason)"))
            }
            return records
        }

        func iPadPass(info: [String: Any], bundleID: String, executable: String, runtime: String, name: String, metroMissing: Bool) async -> RuntimeReview.Record {
            guard RuntimeReview.supportsIPad(info) else {
                return .init(.skip, "2.4.1", "dyn-ipad-layout", "not applicable: UIDeviceFamily has no iPad entry (an iPhone-only app runs in compatibility mode)")
            }
            guard !metroMissing else {
                return .init(.skip, "2.4.1", "dyn-ipad-layout", "launch skipped (Metro not running)")
            }
            guard let type = await pickDeviceType(iPad: true),
                  let udid = await createDevice(name: name + "-ipad", type: type, runtime: runtime)
            else {
                return .init(.skip, "2.4.1", "dyn-ipad-layout", "no iPad simulator could be created")
            }
            await boot(udid)
            await prepare(udid)
            guard await install(udid).succeeded else {
                return .init(.skip, "2.4.1", "dyn-ipad-layout", "simctl install failed on the iPad simulator")
            }
            await warmUp(udid)
            let launched = await launch(udid: udid, bundleID: bundleID, executable: executable, tag: "ipad")
            let (status, detail) = RuntimeReview.launchVerdict(launched.signals)
            guard status == .pass else {
                return .init(.skip, "2.4.1", "dyn-ipad-layout", "app did not stay up on the iPad simulator: \(detail)")
            }
            return await layoutPass(udid: udid, check: "dyn-ipad-layout", guideline: "2.4.1", label: "iPad layout (\(type))", tag: "ipad-layout")
        }

        func hostsRecord(app: URL, metroMissing: Bool) -> RuntimeReview.Record {
            let logs = ((try? FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("log-") && $0.pathExtension == "txt" }
                .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
                .joined(separator: "\n")
            let hosts = RuntimeReview.hosts(fromLog: logs)
            let note: String
            if metroMissing {
                note = "launch skipped (Metro not running)"
            } else if hosts.isEmpty && input.framework == .flutter {
                note = "Flutter's Dart HttpClient bypasses CFNetwork, so the log-based capture can't see it"
            } else if hosts.isEmpty {
                note = "CFNetwork diagnostics saw no request in a \(input.windowSeconds)s window across \(input.repeats) launch(es); a networking stack that bypasses CFNetwork would also be invisible here"
            } else {
                note = "CFNetwork diagnostics only; a stack that bypasses CFNetwork is invisible here"
            }
            let privacy = ArtifactBundle.plist(app.appendingPathComponent("PrivacyInfo.xcprivacy")) as? [String: Any]
            let parity = RuntimeReview.hostsParity(contacted: hosts, declared: RuntimeReview.declaredTrackingDomains(privacy))
            return RuntimeReview.hostsRecord(parity, note: note)
        }

        // MARK: One launch

        /// One launch: its signals, the process id and the accessibility tree read after the window.
        struct Launched {
            let signals: RuntimeReview.LaunchSignals
            let pid: pid_t?
            let tree: JSONValue?
        }

        /// Starts the log stream, launches the app, waits the window, then reads the four signals.
        func launch(udid: String, bundleID: String, executable: String, tag: String) async -> Launched {
            let log = out.appendingPathComponent("log-\(tag).txt")
            let screenshot = out.appendingPathComponent("launch-\(tag).png")
            let tree = out.appendingPathComponent("hierarchy-\(tag).json")
            let started = Date()
            let predicate = "process == \"\(executable)\" OR eventMessage CONTAINS \"\(bundleID)\" OR (subsystem == \"com.apple.CFNetwork\" AND process == \"\(executable)\")"
            let stream = Self.startBackground(["xcrun", "simctl", "spawn", udid, "log", "stream", "--style", "compact", "--predicate", predicate], stdout: log)
            // CFNetwork diagnostics put every request the app makes into the log.
            let launched = await Self.command(["SIMCTL_CHILD_CFNETWORK_DIAGNOSTICS=3", "xcrun", "simctl", "launch", "--terminate-running-process", udid, bundleID], timeout: 60)
            let pid = launched.succeeded ? Self.launchedPID(launched.stdout) : nil
            try? await _Concurrency.Task.sleep(nanoseconds: UInt64(input.windowSeconds) * 1_000_000_000)

            let process: RuntimeReview.ProcessSignal
            if let pid { process = kill(pid, 0) == 0 ? .alive : .dead } else { process = .unread }
            let shot = await takeScreenshot(udid, to: screenshot)
            let screenTree = await hierarchy(udid, to: tree)
            Self.stop(stream)
            let logText = stream == nil ? nil : try? String(contentsOf: log, encoding: .utf8)
            let crashReport = Self.newCrashReport(executable: executable, since: started)
            let signals = RuntimeReview.LaunchSignals(
                process: process,
                screenshot: shot,
                log: RuntimeReview.logSignal(log: logText, newCrashReport: crashReport),
                tree: screenTree.map(RuntimeReview.nodeCount)
            )
            return Launched(signals: signals, pid: pid, tree: screenTree)
        }

        // MARK: Extended observations

        /// The extended observations after one passing launch: idle CPU first, while nothing has
        /// been touched, then each applicable feature from the screen the launch showed.
        func extendedObservations(
            udid: String,
            bundleID: String,
            executable: String,
            launched: Launched,
            applicability: RuntimeReview.Applicability,
            tag: String
        ) async -> [String: RuntimeReview.Observation] {
            var result: [String: RuntimeReview.Observation] = [:]
            result["dyn-cpu-idle"] = await cpuObservation(udid: udid, bundleID: bundleID, executable: executable, pid: launched.pid)
            let initial = launched.tree.map(RuntimeReview.screenFacts) ?? RuntimeReview.ScreenFacts()
            let features: [RuntimeReview.Feature] = [.capture, .music, .miniApp, .location]
            for feature in features {
                let observation: RuntimeReview.Observation
                if !applicability.applies(feature) {
                    observation = RuntimeReview.Observation()
                } else if !initial.usable {
                    observation = RuntimeReview.Observation(applicable: true)
                } else if feature == .location && initial.osPrompt == .location {
                    var atLaunch = RuntimeReview.Observation(applicable: true).with(initial)
                    atLaunch.promptPhase = .launch
                    observation = atLaunch
                } else if feature == .miniApp && initial.directoryHeading {
                    observation = RuntimeReview.Observation(applicable: true).with(initial)
                } else {
                    observation = await actionObservation(feature, udid: udid, bundleID: bundleID, initial: initial, tag: tag)
                }
                result[feature.check] = observation
            }
            result["dyn-miniapp-rating-label"] = result["dyn-miniapp-index"]
            return result
        }

        /// Three CPU samples, half a second apart, after the app has sat idle for 20 seconds. Only
        /// taken when the process is the app's installed executable on this simulator.
        func cpuObservation(udid: String, bundleID: String, executable: String, pid: pid_t?) async -> RuntimeReview.Observation {
            var observation = RuntimeReview.Observation(applicable: true)
            guard let pid, !executable.contains("/") else { return observation }
            let container = await Self.command(["xcrun", "simctl", "get_app_container", udid, bundleID, "app"], timeout: 30)
            let containerPath = container.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard container.succeeded, containerPath.hasPrefix("/") else {
                observation.reason = "container path unavailable; CPU was not sampled"
                return observation
            }
            let expected = URL(fileURLWithPath: containerPath).resolvingSymlinksInPath().appendingPathComponent(executable).path
            let deviceData = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(udid)/data")
                .resolvingSymlinksInPath().path
            func isApp() async -> Bool {
                let name = await Session.command(["ps", "-p", "\(pid)", "-o", "comm="], timeout: 10)
                let path = name.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                guard name.succeeded, path.hasPrefix("/") else { return false }
                let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                return resolved == expected && resolved.hasPrefix(deviceData + "/")
            }
            guard await isApp() else {
                observation.reason = "Process identity did not match the installed executable; CPU was not sampled"
                return observation
            }
            try? await _Concurrency.Task.sleep(nanoseconds: UInt64(RuntimeReview.idleSeconds) * 1_000_000_000)
            var samples: [Double] = []
            for _ in 0..<3 {
                guard await isApp() else { return observation }
                let cpu = await Session.command(["ps", "-p", "\(pid)", "-o", "%cpu="], timeout: 10)
                guard cpu.succeeded, let value = Double(cpu.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    return observation
                }
                samples.append(value)
                try? await _Concurrency.Task.sleep(nanoseconds: 500_000_000)
            }
            observation.usable = true
            observation.pidVerified = true
            observation.idleSeconds = RuntimeReview.idleSeconds
            observation.samples = samples
            return observation
        }

        /// Taps the feature's fixed button label when it is on screen, and reads the screen after.
        /// Nothing is tapped when the screen changed since launch or another app owns any of it.
        func actionObservation(_ feature: RuntimeReview.Feature, udid: String, bundleID: String,
                               initial: RuntimeReview.ScreenFacts, tag: String) async -> RuntimeReview.Observation {
            let beforeTree = await readTree(udid)
            let before = RuntimeReview.screenFacts(beforeTree ?? .object([]))
            guard before.usable, let label = RuntimeReview.action(for: feature, on: before) else {
                return RuntimeReview.Observation(applicable: true, usable: before.usable)
            }
            guard RuntimeReview.mayTap(bundleID: bundleID, initial: initial, before: before),
                  let flow = RuntimeReview.tapFlow(bundleID: bundleID, label: label)
            else {
                return RuntimeReview.Observation(applicable: true, usable: false, reason: "App context changed or ownership is unverified; action was not attempted")
            }
            let preShot = out.appendingPathComponent("\(feature.rawValue)-before-\(tag).png")
            let postShot = out.appendingPathComponent("\(feature.rawValue)-after-\(tag).png")
            var preOK = false
            if feature == .capture {
                preOK = await takeScreenshot(udid, to: preShot) != .unread
            }
            guard await runFlow(udid, flow, timeout: 60) else {
                return RuntimeReview.Observation(applicable: true, usable: false)
            }
            try? await _Concurrency.Task.sleep(nanoseconds: 1_000_000_000)
            let afterTree = await readTree(udid)
            let after = RuntimeReview.screenFacts(afterTree ?? .object([]))
            var postOK = false
            if preOK { postOK = await takeScreenshot(udid, to: postShot) != .unread }
            return RuntimeReview.actionObservation(feature: feature, bundleID: bundleID, before: before, after: after,
                                                   screenshotsVerified: preOK && postOK)
        }

        // MARK: Demo sign-in

        /// The demo sign-in on its own freshly erased launches, after every other observation.
        func demoPhase(_ demo: RuntimeReview.DemoLogin, udid: String, bundleID: String, executable: String) async -> RuntimeReview.Record {
            var attempts: [(RuntimeReview.Status, String)?] = []
            var freshErases = 0
            for number in 1...max(1, input.repeats) {
                guard await erase(udid), await boot(udid), await install(udid).succeeded else {
                    attempts.append(nil)
                    continue
                }
                await prepare(udid)
                await warmUp(udid)
                freshErases += 1
                let launched = await launch(udid: udid, bundleID: bundleID, executable: executable, tag: "demo-\(number)")
                guard RuntimeReview.launchVerdict(launched.signals).0 == .pass else {
                    attempts.append(nil)
                    continue
                }
                let attempt = await demoAttempt(demo, udid: udid, bundleID: bundleID)
                progress("Demo sign-in \(number) of \(input.repeats): \(attempt.0.rawValue)")
                attempts.append(attempt)
            }
            return RuntimeReview.demoLoginRecord(attempts, freshErases: freshErases)
        }

        func demoAttempt(_ demo: RuntimeReview.DemoLogin, udid: String, bundleID: String) async -> (RuntimeReview.Status, String) {
            guard maestroAvailable else { return (.skip, "Maestro is not available") }
            let beforeTree = await readTree(udid)
            guard let before = beforeTree.map(RuntimeReview.screenLabels), demo.readyToSignIn(before) else {
                return (.skip, "the sign-in screen with the user name field, password field and submit button was not on screen")
            }
            guard await runFlow(udid, demo.flow(bundleID: bundleID), environment: [RuntimeReview.DemoLogin.passwordVariable: demo.password], timeout: 90) else {
                return (.skip, "Maestro could not drive the sign-in; labels or driver unavailable")
            }
            try? await _Concurrency.Task.sleep(nanoseconds: 3_000_000_000)
            let afterTree = await readTree(udid)
            guard let after = afterTree.map(RuntimeReview.screenLabels) else {
                return (.skip, "the accessibility tree could not be read after the sign-in")
            }
            return demo.outcome(after: after)
        }

        // MARK: Maestro

        /// Runs one Maestro flow from a private temporary folder that is removed afterwards, along
        /// with Maestro's debug output (which can hold the values the flow typed).
        func runFlow(_ udid: String, _ flow: String, environment: [String: String] = [:], timeout: TimeInterval) async -> Bool {
            guard maestroAvailable else { return false }
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent("appitool-compliance-flow-\(UUID().uuidString)")
            guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])) != nil else {
                return false
            }
            defer { try? fm.removeItem(at: folder) }
            let file = folder.appendingPathComponent("flow.yaml")
            guard fm.createFile(atPath: file.path, contents: Data(flow.utf8), attributes: [.posixPermissions: 0o600]) else { return false }
            let result = await Self.command(
                ["maestro", "--device", udid, "test",
                 "--debug-output", folder.appendingPathComponent("debug").path,
                 "--test-output-dir", folder.appendingPathComponent("output").path,
                 file.path],
                timeout: timeout,
                environment: environment.merging(["MAESTRO_CLI_NO_ANALYTICS": "1"]) { current, _ in current }
            )
            return result.succeeded
        }

        /// `maestro hierarchy` read twice at most, email addresses redacted, not written to disk.
        func readTree(_ udid: String) async -> JSONValue? {
            guard maestroAvailable else { return nil }
            for _ in 0..<2 {
                let result = await Self.command(["maestro", "--device", udid, "hierarchy"], timeout: 45)
                if result.succeeded, let tree = try? JSONValue.parse(Data(result.stdout.utf8)) {
                    return RuntimeReview.scrub(tree)
                }
            }
            return nil
        }

        func layoutPass(udid: String, check: String, guideline: String, label: String, tag: String) async -> RuntimeReview.Record {
            try? await _Concurrency.Task.sleep(nanoseconds: 2_000_000_000)
            let screenshot = out.appendingPathComponent("\(tag).png")
            let treeFile = out.appendingPathComponent("\(tag).json")
            _ = await takeScreenshot(udid, to: screenshot)
            var tree = await hierarchy(udid, to: treeFile)
            if tree == nil { tree = await hierarchy(udid, to: treeFile) }
            guard let tree else {
                return .init(.skip, guideline, check, "\(label): accessibility tree could not be read (Maestro missing or timed out); screenshot \(screenshot.path) for a human eye")
            }
            return RuntimeReview.layoutRecord(RuntimeReview.layout(tree), guideline: guideline, check: check, context: label, screenshot: screenshot.path)
        }

        // MARK: Signals

        func takeScreenshot(_ udid: String, to file: URL) async -> RuntimeReview.ScreenshotSignal {
            guard await Self.command(["xcrun", "simctl", "io", udid, "screenshot", "--type=png", file.path], timeout: 30).succeeded,
                  let png = try? Data(contentsOf: file)
            else { return .unread }
            return RuntimeReview.screenshotSignal(png: png)
        }

        /// `maestro hierarchy`, with email addresses redacted before it is written; nil when it can't be read.
        func hierarchy(_ udid: String, to file: URL) async -> JSONValue? {
            guard maestroAvailable else { return nil }
            let result = await Self.command(["maestro", "--device", udid, "hierarchy"], timeout: 45)
            guard result.succeeded, let tree = try? JSONValue.parse(Data(result.stdout.utf8)) else { return nil }
            let scrubbed = RuntimeReview.scrub(tree)
            try? scrubbed.serialized(pretty: false).write(to: file, atomically: true, encoding: .utf8)
            return scrubbed
        }

        /// One discarded hierarchy read, so Maestro's driver is up before anything is observed.
        func warmUp(_ udid: String) async {
            guard maestroAvailable else { return }
            _ = await Self.command(["maestro", "--device", udid, "hierarchy"], timeout: 120)
        }

        // MARK: Simulators

        func pickRuntime() async -> String? {
            let result = await Self.command(["xcrun", "simctl", "list", "runtimes", "-j"], timeout: 60)
            guard result.succeeded, let json = try? JSONValue.parse(Data(result.stdout.utf8)) else { return nil }
            return Self.newestRuntime(json)
        }

        func pickDeviceType(iPad: Bool) async -> String? {
            let result = await Self.command(["xcrun", "simctl", "list", "devicetypes", "-j"], timeout: 60)
            guard result.succeeded, let json = try? JSONValue.parse(Data(result.stdout.utf8)) else { return nil }
            return Self.deviceType(json, iPad: iPad)
        }

        func createDevice(name: String, type: String, runtime: String) async -> String? {
            let result = await Self.command(["xcrun", "simctl", "create", name, type, runtime], timeout: 120)
            guard result.succeeded, let udid = CLIValues.trimmedNonEmpty(result.stdout) else { return nil }
            created.append(udid)
            return udid
        }

        @discardableResult
        func boot(_ udid: String) async -> Bool {
            // "Already booted" is fine; bootstatus waits until the device is usable.
            _ = await Self.command(["xcrun", "simctl", "boot", udid], timeout: 120)
            return await Self.command(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout: 300).succeeded
        }

        /// The same status bar on every launch, and every privacy permission reset.
        func prepare(_ udid: String) async {
            _ = await Self.command(["xcrun", "simctl", "status_bar", udid, "override", "--time", "9:41", "--batteryLevel", "100",
                                    "--batteryState", "charged", "--wifiBars", "3", "--cellularBars", "4"], timeout: 30)
            _ = await Self.command(["xcrun", "simctl", "privacy", udid, "reset", "all"], timeout: 30)
        }

        /// Shuts down and wipes a device. Only ever called with a device this run created.
        func erase(_ udid: String) async -> Bool {
            guard created.contains(udid) else { return false }
            _ = await Self.command(["xcrun", "simctl", "shutdown", udid], timeout: 60)
            return await Self.command(["xcrun", "simctl", "erase", udid], timeout: 120).succeeded
        }

        func install(_ udid: String) async -> CommandResult {
            await Self.command(["xcrun", "simctl", "install", udid, input.app.path], timeout: 300)
        }

        func ui(_ udid: String, _ arguments: [String]) async {
            _ = await Self.command(["xcrun", "simctl", "ui", udid] + arguments, timeout: 20)
        }

        /// Shuts down and deletes every device this run created.
        func tearDown() async {
            for udid in created {
                _ = await Self.command(["xcrun", "simctl", "shutdown", udid], timeout: 15)
                if !(await Self.command(["xcrun", "simctl", "delete", udid], timeout: 15).succeeded) {
                    notices.append("The simulator \(udid) created for the runtime checks could not be deleted; remove it with `xcrun simctl delete \(udid)`.")
                }
            }
            created = []
        }

        // MARK: Pure helpers

        /// The newest available iOS runtime's identifier.
        static func newestRuntime(_ json: JSONValue) -> String? {
            let runtimes = (json["runtimes"]?.arrayValue ?? []).filter {
                $0["platform"]?.stringValue == "iOS" && $0["isAvailable"]?.boolValue == true
            }
            let newest = runtimes.max { versionParts($0["version"]?.stringValue).lexicographicallyPrecedes(versionParts($1["version"]?.stringValue)) }
            return newest?["identifier"]?.stringValue
        }

        /// The newest numbered iPhone (`iPhone 17`), or the last 11-inch iPad Pro.
        static func deviceType(_ json: JSONValue, iPad: Bool) -> String? {
            let types = json["devicetypes"]?.arrayValue ?? []
            if iPad {
                return types.last {
                    $0["productFamily"]?.stringValue == "iPad" && ($0["name"]?.stringValue ?? "").hasPrefix("iPad Pro 11-inch")
                }?["identifier"]?.stringValue
            }
            let phones: [(number: Int, identifier: String)] = types.compactMap { type in
                guard type["productFamily"]?.stringValue == "iPhone",
                      let name = type["name"]?.stringValue,
                      let match = name.wholeMatch(of: #/iPhone ([0-9]+)/#),
                      let number = Int(match.1),
                      let identifier = type["identifier"]?.stringValue
                else { return nil }
                return (number, identifier)
            }
            return phones.max { $0.number < $1.number }?.identifier
        }

        static func versionParts(_ version: String?) -> [Int] {
            (version ?? "").split(separator: ".").map { Int($0) ?? 0 }
        }

        /// The process id `simctl launch` prints (`com.example.app: 41231`).
        static func launchedPID(_ output: String) -> pid_t? {
            guard let last = output.split(separator: ":").last else { return nil }
            return pid_t(last.filter(\.isNumber))
        }

        /// A crash report for the app written since the launch.
        static func newCrashReport(executable: String, since: Date) -> Bool {
            let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
            let reports = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            return reports.contains { report in
                let name = report.lastPathComponent
                guard name.hasPrefix("\(executable)-"), name.hasSuffix(".ips") else { return false }
                let modified = (try? report.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                return (modified ?? .distantPast) > since
            }
        }

        // MARK: Processes

        struct CommandResult: Sendable {
            /// nil when the command was stopped at its deadline or could not start.
            let status: Int32?
            let stdout: String
            let stderr: String
            var succeeded: Bool { status == 0 }
        }

        /// Runs a command found on `PATH`, stopping it (and failing) after `timeout` seconds.
        /// `environment` is added to this process's environment for the command alone.
        static func command(_ arguments: [String], timeout: TimeInterval, environment: [String: String] = [:]) async -> CommandResult {
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("appitool-compliance-\(UUID().uuidString)")
            let stdoutFile = scratch.appendingPathExtension("out")
            let stderrFile = scratch.appendingPathExtension("err")
            defer {
                try? FileManager.default.removeItem(at: stdoutFile)
                try? FileManager.default.removeItem(at: stderrFile)
            }
            FileManager.default.createFile(atPath: stdoutFile.path, contents: nil)
            FileManager.default.createFile(atPath: stderrFile.path, contents: nil)
            guard let stdout = try? FileHandle(forWritingTo: stdoutFile),
                  let stderr = try? FileHandle(forWritingTo: stderrFile)
            else { return CommandResult(status: nil, stdout: "", stderr: "") }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = arguments
            if !environment.isEmpty {
                process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
            }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = stderr
            do {
                try process.run()
            } catch {
                return CommandResult(status: nil, stdout: "", stderr: error.localizedDescription)
            }
            let deadline = Date().addingTimeInterval(timeout)
            var timedOut = false
            while process.isRunning {
                if Date() >= deadline {
                    timedOut = true
                    stopProcess(process)
                    break
                }
                try? await _Concurrency.Task.sleep(nanoseconds: 100_000_000)
            }
            try? stdout.close()
            try? stderr.close()
            let out = (try? String(contentsOf: stdoutFile, encoding: .utf8)) ?? ""
            let err = (try? String(contentsOf: stderrFile, encoding: .utf8)) ?? ""
            return CommandResult(status: timedOut ? nil : process.terminationStatus, stdout: out, stderr: err)
        }

        /// Starts a command that runs until `stop`, its output going to `stdout`.
        static func startBackground(_ arguments: [String], stdout file: URL) -> Process? {
            FileManager.default.createFile(atPath: file.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: file) else { return nil }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = handle
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                return process
            } catch {
                return nil
            }
        }

        static func stop(_ process: Process?) {
            guard let process, process.isRunning else { return }
            stopProcess(process)
        }

        /// SIGTERM, then SIGKILL when it is still running a second later.
        static func stopProcess(_ process: Process) {
            process.terminate()
            let deadline = Date().addingTimeInterval(1)
            while process.isRunning && Date() < deadline {
                usleep(50_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
        }
    }
}
