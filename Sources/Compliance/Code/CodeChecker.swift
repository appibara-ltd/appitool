import Foundation

/// One evidence line of a code verdict.
struct CodeEvidence: Sendable, Equatable {
    var path: String
    var line: Int
    var quote: String

    var text: String { "\(path):\(line): \(quote)" }
}

/// What the code checker concluded for one rule.
struct CodeVerdict: Sendable, Equatable {
    enum Status: Sendable { case fail, pass, notChecked }

    var rule: RuleID
    var status: Status
    var message: String
    var evidence: [CodeEvidence] = []
    /// A pattern heuristic that needs a human look before it is trusted.
    var medium = false
    /// For a switch the shipped defaults may turn on: high risk only when they do. Nil keeps the
    /// rulebook rule's own risk.
    var armed: Bool?
    /// What to do about it, listed under the evidence.
    var fix: String?
    /// Long lists the message shortens, in full: key → every item. Only the JSON report carries them.
    var lists: [String: [String]] = [:]
}

/// Everything the earlier steps read, for the checks.
struct CodeFacts {
    var inventory: CodeInventory
    var deps: CodeDeps
    var capabilities: [String: [String]]
    var hits: [String: [SignalHit]]
    var defaults: [String: RemoteConfigDefaults.Value]
    var rules: CodeRules

    func hits(_ ids: String...) -> [SignalHit] { ids.flatMap { hits[$0] ?? [] } }
}

/// The React Native, Expo and Flutter code checker: inventory, dependencies, permission texts, signal
/// hits and shipped Remote Config defaults, then the parity checks (the verdicts the source checks
/// give native apps), the review-mode check and the own checks (every recognised stack). Every code finding is a WARN: pattern
/// heuristics never block. No network, no child processes, nothing evaluated.
enum CodeChecker {
    struct Result {
        var stack: CodeStack
        var iosAppDir: String?
        var infoPlist: String?
        var verdicts: [CodeVerdict]
        /// Set when files were left unread (time, size or count limits).
        var skipped: CodeInventory.Skipped
    }

    static let partialRead = "not every file was read (see code-budget-not-audited), so no pass is given on the files read"

    /// `version` is the version the check was asked about (`--app-version`); without it the project's
    /// version is not compared.
    static func run(root: URL, rules: CodeRules, limits: CodeInventory.Limits = .init(), version: String? = nil, now: @escaping () -> Date = Date.init) -> Result {
        let deadline = now().addingTimeInterval(limits.seconds)
        var inventory = CodeInventory.take(root: root, limits: limits, deadline: deadline, now: now)
        let deps = CodeDeps.read(inventory, rules: rules)
        let (hits, timedOut) = Signals.find(inventory, signals: rules.signals, deadline: deadline, now: now)
        if timedOut { inventory.skipped.timedOut = true }
        let facts = CodeFacts(
            inventory: inventory, deps: deps, capabilities: deps.capabilities(rules), hits: hits,
            defaults: RemoteConfigDefaults.read(inventory), rules: rules
        )
        var verdicts = parity(facts)
        if inventory.stack != .unknown {
            verdicts.append(reviewMode(facts))
            verdicts += ownChecks(facts)
            verdicts += buildConfig(facts, version: version, deadline: deadline, now: now)
            if let privacy = PrivacyManifest.verdict(facts) { verdicts.append(privacy) }
            if let modes = BackgroundModes.verdict(facts) { verdicts.append(modes) }
        }
        if inventory.skipped.isGap {
            verdicts = verdicts.map { verdict in
                guard verdict.status == .pass else { return verdict }
                return CodeVerdict(rule: verdict.rule, status: .notChecked, message: partialRead)
            }
        }
        return Result(stack: inventory.stack, iosAppDir: inventory.iosAppDir, infoPlist: inventory.infoPlist, verdicts: verdicts, skipped: inventory.skipped)
    }

    // MARK: - Evidence

    static let maxEvidence = 10

    static func evidence(_ hits: [SignalHit]) -> [CodeEvidence] {
        hits.map { CodeEvidence(path: $0.path, line: $0.line, quote: Redact.clip($0.quote)) }
    }

    /// One line per path:line, at most 10; a file's lines past its first two wait until every other
    /// file has had its turn.
    static func cap(_ evidence: [CodeEvidence]) -> [CodeEvidence] {
        var seen: Set<String> = []
        var first: [CodeEvidence] = []
        var later: [CodeEvidence] = []
        var perFile: [String: Int] = [:]
        for item in evidence where seen.insert("\(item.path):\(item.line)").inserted {
            perFile[item.path, default: 0] += 1
            if perFile[item.path]! <= 2 { first.append(item) } else { later.append(item) }
        }
        return Array((first + later).prefix(maxEvidence))
    }

    static let definitionPatterns: [NSRegularExpression] = [
        #"^(?:import|#import|@import)\b"#, #"^export\s*(?:\{|\*)"#, #"^export\b[^=(]*\bfrom\s+['"]"#,
        #"^(?:export\s+)?(?:(?:public|private|internal|fileprivate|static|readonly)\s+)*(?:const|let|var|final|val)\s+(?:[\w<>?,\s]+\s+)?[\w$]+\s*(?::\s*[\w<>\[\]|?\s]+)?=\s*['"`@]"#,
        #"^['"]?[\w$]+['"]?\s*:\s*['"`]"#,
        #"(?:^|\s)(?:Future<[^>]*>|Promise<[^>]*>|void|bool|Bool|func|fun|def)\s+\w*[Rr]eview\w*\s*\([^)]*\)[^;{]*[;{]\s*$"#,
        #"^(?:abstract\s+|async\s+)?\w*[Rr]eview\w*\??\s*\([^)]*\)\s*:\s*[\w<>\[\]|\s]+;$"#,
    ].map { SourceText.regex($0) }
    static let bodilessFunction = SourceText.regex(#"^(?:export\s+)?(?:default\s+)?(?:declare\s+)?(?:async\s+)?function\s+[\w$]+\s*(?:<[^>]*>)?\s*\([^)]*\)\s*(?::[^;]+)?;$"#)

    /// A line that only defines something (an import, a re-export, a string constant, a declaration of
    /// a review-named function, a bodiless signature), so it is not a call that runs.
    static func isDefinitionLine(_ quote: String) -> Bool {
        let line = quote.trimmingCharacters(in: .whitespaces)
        if definitionPatterns.contains(where: { SourceText.matches($0, line) }) { return true }
        return !line.contains("{") && SourceText.matches(bodilessFunction, line)
    }

    // MARK: - Dependencies as evidence

    static func manifest(for name: String, _ facts: CodeFacts) -> String {
        func shallowest(_ pattern: String) -> String? {
            let regex = SourceText.regex(pattern)
            return facts.inventory.files.map(\.path).filter { SourceText.matches(regex, $0) }
                .min { CodeInventory.depth($0) < CodeInventory.depth($1) }
        }
        if facts.deps.npm.contains(name) { return shallowest(#"(^|/)package\.json$"#) ?? "package.json" }
        if facts.deps.pub.contains(name) { return shallowest(#"(^|/)pubspec\.yaml$"#) ?? "pubspec.yaml" }
        return facts.deps.podLockPaths.first ?? "ios/Podfile.lock"
    }

    static func dependencyEvidence(_ names: [String], _ facts: CodeFacts) -> [CodeEvidence] {
        names.map { name in
            let path = manifest(for: name, facts)
            let line = facts.inventory.read(path).flatMap { text in
                text.components(separatedBy: "\n").firstIndex { $0.contains(name) }.map { $0 + 1 }
            } ?? 1
            return CodeEvidence(path: path, line: line, quote: Redact.clip("\(name) in \(path)"))
        }
    }

    static func capabilityEvidence(_ capabilities: [String], _ facts: CodeFacts) -> [CodeEvidence] {
        dependencyEvidence(capabilities.flatMap { facts.capabilities[$0] ?? [] }, facts)
    }
}

// MARK: - Parity checks (React Native, Expo, Flutter)

extension CodeChecker {
    /// Plist keys each capability needs (tracking has its own check).
    static let permissionKeys: [(capability: String, keys: [String])] = [
        ("camera", ["NSCameraUsageDescription"]),
        ("microphone", ["NSMicrophoneUsageDescription"]),
        ("photos", ["NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription"]),
        ("location", ["NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription", "NSLocationAlwaysUsageDescription"]),
        ("contacts", ["NSContactsUsageDescription"]),
        ("calendar", ["NSCalendarsUsageDescription"]),
        ("bluetooth", ["NSBluetoothAlwaysUsageDescription"]),
        ("health", ["NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription"]),
    ]
    static let attKey = "NSUserTrackingUsageDescription"
    static let expoOTA: Set<String> = ["expo-updates", "@expo/eas-update", "EXUpdates", "ExpoUpdates"]
    static let notOTA: Set<String> = ["upgrader"]
    static let noPlist = "no Info.plist and no Expo config were found (an Expo app builds its plist from app.json or app.config.*)"
    static let expoDefaultNote = "Expo writes a generic default text for this plugin; set a specific one through the plugin option"

    static func parity(_ facts: CodeFacts) -> [CodeVerdict] {
        guard facts.inventory.stack.isCrossPlatform else { return [] }
        var out: [CodeVerdict] = []
        purposeStrings(facts, &out)
        crosscheck(facts, &out)
        tracking(facts, &out)
        paywallLinks(facts, &out)
        rating(facts, &out)
        aiConsent(facts, &out)
        updates(facts, &out)
        accounts(facts, &out)
        payments(facts, &out)
        screens(facts, &out)
        return out
    }

    static func purposeProblem(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "is empty" }
        if SourceText.matches(SourceText.regex(#"^\$\([^)]*\)$|^\$\{[^}]*\}$"#), text) { return "is only a build variable" }
        if text.count < 40, SourceText.matches(SourceText.regex(#"\b(?:todo|tbd|fixme|lorem ipsum|placeholder)\b"#, .caseInsensitive), text) {
            return "is a placeholder"
        }
        if text.count < 10 { return "is too short to say why the app needs it" }
        return nil
    }

    /// Capabilities the app uses (a package or a call), with their evidence. A map SDK asks for the
    /// person's location only when the code turns that on.
    static func usedCapabilities(_ facts: CodeFacts) -> [(capability: String, evidence: [CodeEvidence])] {
        let mapOnly = SourceText.regex("maps|mapbox|maplibre", .caseInsensitive)
        return permissionKeys.compactMap { capability, _ in
            let calls = evidence(facts.hits["call-\(capability)-use"] ?? [])
            let packages = (facts.capabilities[capability] ?? []).filter { capability != "location" || !calls.isEmpty || !SourceText.matches(mapOnly, $0) }
            let all = dependencyEvidence(packages, facts) + calls
            return all.isEmpty ? nil : (capability, all)
        }
    }

    static func plistSourceMissing(_ facts: CodeFacts) -> Bool {
        facts.deps.plist.isEmpty && facts.inventory.iosAppDir == nil && facts.deps.expoPlugins.isEmpty
    }

    static func plistHome(_ facts: CodeFacts) -> String {
        if let first = facts.deps.plist.values.sorted(by: { ($0.path, $0.line) < ($1.path, $1.line) }).first { return first.path }
        if let app = facts.inventory.iosAppDir { return facts.inventory.infoPlist ?? app + "/Info.plist" }
        let config = SourceText.regex(#"(^|/)app\.(json|config\.[cm]?[jt]s)$"#)
        return facts.inventory.files.map(\.path).first { SourceText.matches(config, $0) } ?? "Info.plist"
    }

    /// Expo without an ios/ folder: a plugin in the config writes a generic default text unless its
    /// option sets one.
    static func expoDefaultText(_ facts: CodeFacts, capability: String) -> Bool {
        guard facts.inventory.stack == .expo, facts.inventory.iosAppDir == nil else { return false }
        let options = facts.rules.expoPluginOptions
        let keys = permissionKeys.first { $0.capability == capability }?.keys ?? (capability == "tracking" ? [attKey] : [])
        let viaPlugin = facts.deps.expoPlugins.contains { plugin in (options[plugin] ?? [:]).values.contains(where: keys.contains) }
        return viaPlugin || (facts.capabilities[capability] ?? []).contains { facts.deps.expoPlugins.contains($0) || options[$0] != nil }
    }

    static func quoted(_ key: String, _ entry: CodeDeps.PlistEntry) -> CodeEvidence {
        CodeEvidence(path: entry.path, line: entry.line, quote: Redact.clip("\(key) = \"\(entry.value.trimmingCharacters(in: .whitespacesAndNewlines))\""))
    }

    static func purposeStrings(_ facts: CodeFacts, _ out: inout [CodeVerdict]) {
        let rule = RuleID.usageDescriptionCrosscheck
        if plistSourceMissing(facts) {
            out.append(CodeVerdict(rule: rule, status: .notChecked, message: "permission texts were not checked: \(noPlist)"))
            return
        }
        var evidence: [CodeEvidence] = []
        var problems: [String] = []
        var byHand = false
        let used = usedCapabilities(facts)
        for (capability, use) in used {
            let keys = permissionKeys.first { $0.capability == capability }!.keys
            let present = keys.filter { facts.deps.plist[$0] != nil }
            if present.isEmpty {
                if expoDefaultText(facts, capability: capability) {
                    problems.append("\(keys.joined(separator: " / ")) is not set in the Expo config (\(capability) is used). \(expoDefaultNote)")
                } else {
                    problems.append("\(keys.joined(separator: " / ")) is missing (\(capability) is used)")
                }
                evidence.append(CodeEvidence(path: plistHome(facts), line: 1, quote: "\(keys[0]) missing"))
                evidence += use.prefix(1)
                continue
            }
            for key in present {
                let entry = facts.deps.plist[key]!
                if entry.dynamic {
                    byHand = true
                    continue
                }
                if let problem = purposeProblem(entry.value) {
                    problems.append("\(key) \(problem)")
                    evidence.append(quoted(key, entry))
                }
            }
        }
        // An empty or placeholder text is rejected whatever uses it.
        let checked = Set(used.flatMap { use in permissionKeys.first { $0.capability == use.capability }!.keys })
        let usageKey = SourceText.regex(#"^NS\w+UsageDescription$"#)
        for (key, entry) in facts.deps.plist.sorted(by: { $0.key < $1.key }) where SourceText.matches(usageKey, key) && !checked.contains(key) && !entry.dynamic {
            guard let problem = purposeProblem(entry.value), !problem.hasPrefix("is too short") else { continue }
            problems.append("\(key) \(problem) (no feature using it was found; fill it in or remove the key)")
            evidence.append(quoted(key, entry))
        }
        let byHandNote = byHand ? " Some texts are set by an expression: check those by hand." : ""
        if problems.isEmpty {
            let names = used.map(\.capability).joined(separator: ", ")
            out.append(CodeVerdict(rule: rule, status: .pass, message: used.isEmpty
                ? "no permission-using capability found"
                : "every permission used (\(names)) has a real text.\(byHandNote)"))
        } else {
            out.append(CodeVerdict(rule: rule, status: .fail, message: "permission text problem: \(problems.joined(separator: "; ")).\(byHandNote)", evidence: cap(evidence), medium: true))
        }
    }

    static func crosscheck(_ facts: CodeFacts, _ out: inout [CodeVerdict]) {
        let rule = RuleID.usageDescriptionCrosscheck
        if plistSourceMissing(facts) { return } // purposeStrings already said so
        let used = Set(usedCapabilities(facts).map(\.capability))
        var stray: [String] = []
        var evidence: [CodeEvidence] = []
        for (capability, keys) in permissionKeys where !used.contains(capability) {
            for key in keys {
                guard let entry = facts.deps.plist[key], entry.dynamic || !entry.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                stray.append("\(key) (no \(capability) package or call found)")
                evidence.append(quoted(key, entry))
            }
        }
        if stray.isEmpty {
            out.append(CodeVerdict(rule: rule, status: .pass, message: "every permission text has a capability behind it"))
        } else {
            out.append(CodeVerdict(rule: rule, status: .fail,
                                   message: "permission text without a matching capability: \(stray.joined(separator: "; ")). A plugin may use it without a listed package: check by hand.",
                                   evidence: cap(evidence), medium: true))
        }
    }

    static func tracking(_ facts: CodeFacts, _ out: inout [CodeVerdict]) {
        let ads = capabilityEvidence(["ads", "attribution"], facts)
        let request = facts.hits["call-tracking-request"] ?? []
        if !ads.isEmpty, request.isEmpty {
            let why = facts.capabilities["tracking"] != nil ? "no prompt call (requestTrackingPermissions)" : "no tracking-transparency package and no prompt call"
            out.append(CodeVerdict(rule: .trackingSDKNoATT, status: .fail, message: "an ads or attribution SDK is in the app but there is \(why)", evidence: cap(ads), medium: true))
        } else {
            out.append(CodeVerdict(rule: .trackingSDKNoATT, status: .pass, message: ads.isEmpty ? "no ads or attribution SDK found" : "ads and attribution SDKs come with the tracking prompt"))
        }

        let tracking = capabilityEvidence(["tracking"], facts) + evidence(request)
        if tracking.isEmpty {
            out.append(CodeVerdict(rule: .attUsage, status: .pass, message: "the app does not ask for tracking permission"))
            return
        }
        if plistSourceMissing(facts) {
            out.append(CodeVerdict(rule: .attUsage, status: .notChecked, message: "the tracking text was not checked: \(noPlist)"))
            return
        }
        let entry = facts.deps.plist[attKey]
        if entry?.dynamic == true {
            out.append(CodeVerdict(rule: .attUsage, status: .pass, message: "\(attKey) is set by an expression: check it by hand"))
            return
        }
        if entry == nil, expoDefaultText(facts, capability: "tracking") {
            out.append(CodeVerdict(rule: .attUsage, status: .fail, message: "\(attKey) is not set in the Expo config. \(expoDefaultNote) (userTrackingPermission).", evidence: cap(tracking), medium: true))
            return
        }
        let problem = entry.map { purposeProblem($0.value) } ?? "is missing"
        if let problem {
            let first = entry.map { quoted(attKey, $0) } ?? CodeEvidence(path: plistHome(facts), line: 1, quote: "\(attKey) missing")
            out.append(CodeVerdict(rule: .attUsage, status: .fail, message: "the app asks for tracking permission but \(attKey) \(problem)", evidence: cap([first] + tracking)))
        } else {
            out.append(CodeVerdict(rule: .attUsage, status: .pass, message: "\(attKey) has a real text"))
        }
    }

    static func paywallLinks(_ facts: CodeFacts, _ out: inout [CodeVerdict]) {
        let rule = RuleID.subscriptionLinksRestore
        let purchases = capabilityEvidence(["purchases"], facts) + evidence(facts.hits("call-purchases-init", "call-purchases-make"))
        if purchases.isEmpty {
            out.append(CodeVerdict(rule: rule, status: .pass, message: "no in-app purchase SDK found, so there is no paywall to check"))
            return
        }
        let kinds = [("restore", "call-paywall-restore-link"), ("terms", "call-paywall-terms-link"), ("privacy", "call-paywall-privacy-link")]
        let paywallWord = SourceText.regex("paywall|premium|subscription", .caseInsensitive)
        // A unit is one paywall feature: the nearest folder named paywall / premium / subscription,
        // else the file itself when its name says so, else everything under a paywall path together.
        func unit(_ path: String) -> String {
            let parts = path.split(separator: "/").map(String.init)
            if parts.count >= 2 {
                for index in stride(from: parts.count - 2, through: 0, by: -1) where SourceText.matches(paywallWord, parts[index]) {
                    return parts[0...index].joined(separator: "/")
                }
            }
            return SourceText.matches(paywallWord, parts.last ?? "") ? path : "*"
        }
        var perUnit: [String: [String: SignalHit]] = [:]
        var order: [String] = []
        for file in facts.inventory.files where file.language.isSource {
            let name = unit(file.path)
            if name != "*", perUnit[name] == nil {
                perUnit[name] = [:]
                order.append(name)
            }
        }
        for (kind, signal) in kinds {
            for hit in facts.hits[signal] ?? [] {
                let name = unit(hit.path)
                if perUnit[name] == nil { order.append(name) }
                if perUnit[name, default: [:]][kind] == nil { perUnit[name, default: [:]][kind] = hit }
            }
        }
        guard !perUnit.isEmpty else {
            out.append(CodeVerdict(rule: rule, status: .notChecked, message: "paywall links were not checked: an in-app purchase SDK is in the app but no paywall, premium or subscription file was found to read"))
            return
        }
        func hits(_ name: String) -> [SignalHit] { kinds.compactMap { perUnit[name]?[$0.0] } }
        if let complete = order.first(where: { name in kinds.allSatisfy { perUnit[name]?[$0.0] != nil } }) {
            out.append(CodeVerdict(rule: rule, status: .pass, message: "paywall \(complete) has Restore, Terms and Privacy", evidence: cap(evidence(hits(complete)))))
            return
        }
        let best = order.enumerated().max { left, right in
            let a = perUnit[left.element]?.count ?? 0, b = perUnit[right.element]?.count ?? 0
            return a != b ? a < b : left.offset > right.offset
        }!.element
        let missing = kinds.map(\.0).filter { perUnit[best]?[$0] == nil }
        let found = hits(best)
        var proof = evidence(found)
        if proof.isEmpty, let file = facts.inventory.files.first(where: { $0.path == best || $0.path.hasPrefix(best + "/") }) {
            proof = [CodeEvidence(path: file.path, line: 1, quote: "no Restore, Terms or Privacy link found in this paywall")]
        }
        let builder = facts.capabilities["paywall-builder"] != nil ? " Remotely built paywalls (a paywall builder) are not visible to this check." : ""
        out.append(CodeVerdict(rule: rule, status: .fail,
                               message: "no paywall has Restore, Terms and Privacy together; the closest, \(best), lacks: \(missing.joined(separator: ", ")). A link component shared by several features may hide it: check by hand.\(builder)",
                               evidence: cap(proof), medium: true))
    }

    static let ratePath = SourceText.regex(#"(?:^|[/_.-])(?:settings?|preferences?|rate|rating|ratings|review|reviews|feedback|about|profile|help|support)(?:[/_.A-Z-]|$)|Settings|Rate|Feedback"#)
    static let firstRunStep = SourceText.regex(#"onboarding|on[-_]boarding|help[-_ ]?us[-_ ]?grow"#, .caseInsensitive)

    static func rating(_ facts: CodeFacts, _ out: inout [CodeVerdict]) {
        let rule = RuleID.customReviewPrompt
        let writeReview = SourceText.regex("write-review|viewContentsUserReviews")
        let calls = ((facts.hits["call-store-review-request"] ?? []) + (facts.hits["call-store-review-page"] ?? []).filter { SourceText.matches(writeReview, $0.quote) })
            .filter { !isDefinitionLine($0.quote) }
        let outside = calls.filter { !(SourceText.matches(ratePath, $0.path) && !SourceText.matches(firstRunStep, $0.path)) }
        if !outside.isEmpty {
            out.append(CodeVerdict(rule: rule, status: .fail,
                                   message: "the store review prompt is called outside a settings or rate screen (\(outside.count) place\(outside.count == 1 ? "" : "s")). Check by hand that it is not shown at launch, after a purchase decline or behind an \"enjoying the app?\" question.",
                                   evidence: cap(evidence(outside)), medium: true))
        } else {
            out.append(CodeVerdict(rule: rule, status: .pass, message: calls.isEmpty
                ? "no store review prompt found"
                : "the store review prompt is called from a review or rate screen; its callers were not traced", evidence: cap(evidence(calls))))
        }
    }

    static func aiConsent(_ facts: CodeFacts, _ out: inout [CodeVerdict]) {
        let rule = RuleID.aiProviderConsent
        let ai = facts.hits("call-ai-host", "call-ai-sdk")
        let consent = facts.hits["call-consent-ai"] ?? []
        let named = facts.hits["call-consent-ai-provider"] ?? []
        if ai.isEmpty {
            out.append(CodeVerdict(rule: rule, status: .pass, message: "no direct call to an AI provider found; calls made through the app's own backend are not visible to this check"))
        } else if !named.isEmpty {
            let files = Array(Set(named.map(\.path))).sorted().prefix(2).joined(separator: ", ")
            out.append(CodeVerdict(rule: rule, status: .pass, message: "the app calls an AI provider and a consent, privacy, permission or terms screen names the provider (\(files)); check by hand that people agree before the first use", evidence: cap(evidence(named + consent))))
        } else if !consent.isEmpty {
            out.append(CodeVerdict(rule: rule, status: .pass, message: "the app calls an AI provider and has a consent screen or flag; check by hand that it names the provider", evidence: cap(evidence(consent))))
        } else {
            out.append(CodeVerdict(rule: rule, status: .fail, message: "the app sends data to an AI provider and no consent screen or flag was found. Check by hand that people are asked, naming the provider, before the first use.", evidence: cap(evidence(ai)), medium: true))
        }
    }

    static func updates(_ facts: CodeFacts, _ out: inout [CodeVerdict]) {
        let packages = facts.capabilities["ota"] ?? []
        let expo = packages.filter(expoOTA.contains)
        let hot = packages.filter { !expoOTA.contains($0) && !notOTA.contains($0) }
        let expoCall = SourceText.regex(#"\bUpdates\."#)
        let calls = facts.hits["call-ota-check"] ?? []
        let expoCalls = calls.filter { SourceText.matches(expoCall, $0.quote) }
        let hotCalls = calls.filter { !SourceText.matches(expoCall, $0.quote) }
        let evals = facts.hits["call-eval"] ?? []

        let hotEvidence = dependencyEvidence(hot, facts) + evidence(hotCalls) + evidence(evals)
        if hotEvidence.isEmpty {
            out.append(CodeVerdict(rule: .executableCodeDownload, status: .pass, message: "no hot-patch framework or eval found"))
        } else if !hot.isEmpty || !hotCalls.isEmpty {
            let names = (hot + hotCalls.map(\.quote)).prefix(3).joined(separator: ", ")
            out.append(CodeVerdict(rule: .executableCodeDownload, status: .fail, message: "a code-update framework is in the build (\(names))", evidence: cap(hotEvidence)))
        } else {
            out.append(CodeVerdict(rule: .executableCodeDownload, status: .fail, message: "the code runs interpreted text (eval or new Function). Check by hand that it never runs downloaded code that changes features.", evidence: cap(hotEvidence), medium: true))
        }

        let expoEvidence = dependencyEvidence(expo, facts) + evidence(expoCalls)
        if expoEvidence.isEmpty {
            out.append(CodeVerdict(rule: .otaUpdatesEnabled, status: .pass, message: "no over-the-air update package found"))
        } else {
            out.append(CodeVerdict(rule: .otaUpdatesEnabled, status: .fail, message: expoCalls.isEmpty
                ? "an over-the-air update package is in the build. Check by hand that updates are only used for bug fixes."
                : "over-the-air updates are in the build and the app fetches them at runtime", evidence: cap(expoEvidence), medium: expoCalls.isEmpty))
        }
    }

    static func accounts(_ facts: CodeFacts, _ out: inout [CodeVerdict]) {
        let delete = facts.hits["call-account-delete"] ?? []
        let weak = facts.hits["call-signup"] ?? []
        let social = facts.hits["call-social-login"] ?? []
        let strong = weak.filter { $0.quote.contains("createUserWithEmailAndPassword") } + social
        let established = !strong.isEmpty || Set(weak.map(\.path)).count >= 2
        let signup = strong.isEmpty ? weak : strong
        if !established {
            out.append(CodeVerdict(rule: .accountNoDelete, status: .pass, message: signup.isEmpty ? "no account creation found" : "account creation not established: one weak sign-up match only", evidence: cap(evidence(signup))))
        } else if !delete.isEmpty {
            out.append(CodeVerdict(rule: .accountNoDelete, status: .pass, message: "the app can create accounts and has a delete-account path", evidence: cap(evidence(delete))))
        } else {
            out.append(CodeVerdict(rule: .accountNoDelete, status: .fail, message: "the app can create accounts but no delete-account call was found. Check by hand: the screen may live outside the code that was read.", evidence: cap(evidence(signup)), medium: true))
        }

        let apple = !(facts.hits["call-apple-login"] ?? []).isEmpty || facts.capabilities["apple-login"] != nil
        if social.isEmpty {
            out.append(CodeVerdict(rule: .siwaParity, status: .pass, message: "no Google or Facebook sign-in found"))
        } else if apple {
            out.append(CodeVerdict(rule: .siwaParity, status: .pass, message: "social sign-in comes with Sign in with Apple"))
        } else {
            out.append(CodeVerdict(rule: .siwaParity, status: .fail, message: "Google or Facebook sign-in is in the app but there is no Sign in with Apple", evidence: cap(evidence(social)), medium: true))
        }
    }

    static func payments(_ facts: CodeFacts, _ out: inout [CodeVerdict]) {
        let payment = facts.capabilities["payments"] ?? []
        if payment.isEmpty {
            out.append(CodeVerdict(rule: .thirdpartyPaymentSDK, status: .pass, message: "no third-party payment SDK found"))
        } else {
            out.append(CodeVerdict(rule: .thirdpartyPaymentSDK, status: .fail,
                                   message: "a third-party payment SDK is in the app (\(payment.prefix(3).joined(separator: ", "))). Check by hand that it only sells physical goods or services.",
                                   evidence: cap(dependencyEvidence(payment, facts)), medium: true))
        }
    }

    static let screenFile = SourceText.regex(#"(?:Screen|Page|View)s?\.(?:tsx|jsx|ts|js|dart)$|_(?:screen|page|view)\.dart$"#)
    static let routeFile = SourceText.regex(#"(?:^|/)app/(?:.*/)?(?!_layout\.|\+)[^/]+\.(?:tsx?|jsx?)$"#)
    static let screenDirectory = SourceText.regex(#"(?:^|/)(?:screens?|pages?|views?|routes?)/"#)
    /// Fewer screen files than this looks like minimum functionality (4.2).
    static let minScreens = 3

    /// The app's own screens counted (an Expo Router or Flutter app has no SwiftUI or React Navigation
    /// hub for the source check to count), and whether a WebView carries the app.
    static func screens(_ facts: CodeFacts, _ out: inout [CodeVerdict]) {
        let count = facts.inventory.files.filter { file in
            [.ts, .js, .dart].contains(file.language)
                && (SourceText.matches(screenFile, file.path) || SourceText.matches(screenDirectory, file.path)
                    || (facts.inventory.stack == .expo && SourceText.matches(routeFile, file.path)))
        }.count
        let files = "\(count) screen file\(count == 1 ? "" : "s")"
        if count < minScreens {
            out.append(CodeVerdict(rule: .minFunctionalityNav, status: .fail, message: "the app has only \(files) of its own. Check by hand that it does enough to be an app.", medium: true))
        } else {
            out.append(CodeVerdict(rule: .minFunctionalityNav, status: .pass, message: "the app has \(count) screens of its own"))
        }
        let webviews = facts.hits["call-webview"] ?? []
        if webviews.isEmpty {
            out.append(CodeVerdict(rule: .webviewWrapper, status: .pass, message: "no WebView found"))
        } else if count < 5 {
            out.append(CodeVerdict(rule: .webviewWrapper, status: .fail, message: "the app shows a WebView and has only \(files) of its own. Check by hand whether it is a wrapper around a website.", evidence: cap(evidence(webviews)), medium: true))
        } else {
            out.append(CodeVerdict(rule: .webviewWrapper, status: .pass, message: "the app has a WebView and \(count) screens of its own", evidence: evidence(Array(webviews.prefix(2)))))
        }
    }
}

// MARK: - Review mode (2.5.19)

extension CodeChecker {
    /// A placeholder that keeps review mode off until the console lowers it: five or more nines only
    /// (99999, 999999999), or a dotted version of nines with five or more of them.
    static func isPlaceholderBuild(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespaces)
        return SourceText.matches(SourceText.regex(#"^9+(?:\.9+)*$"#), text) && text.filter(\.isNumber).count >= 5
    }

    /// -1, 0 or 1 as version `a` is below, equal to or above `b`, part by part (missing parts are 0).
    static func compareVersions(_ a: String, _ b: String) -> Int {
        let left = a.split(separator: ".").map { Int($0) ?? 0 }, right = b.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let difference = (index < left.count ? left[index] : 0) - (index < right.count ? right[index] : 0)
            if difference != 0 { return difference < 0 ? -1 : 1 }
        }
        return 0
    }

    static func leaf(_ key: String) -> String { key.split(separator: ".").last.map(String.init) ?? key }
    static func parent(_ key: String) -> String {
        guard let dot = key.lastIndex(of: ".") else { return "" }
        return String(key[..<dot])
    }

    static func defaultsEvidence(_ values: [RemoteConfigDefaults.Value]) -> [CodeEvidence] {
        values.map { CodeEvidence(path: $0.path, line: $0.line, quote: Redact.clip(shown($0))) }
    }

    static func defaultsText(_ values: [RemoteConfigDefaults.Value]) -> String {
        values.prefix(2).map(shown).joined(separator: ", ")
    }

    /// List items shown in a message; the rest are counted.
    static let listedItems = 3

    /// `key = value`, with a list of more than `listedItems` items cut to its first ones and a count
    /// of the rest.
    static func shown(_ value: RemoteConfigDefaults.Value) -> String {
        guard let items = value.items, items.count > listedItems else { return "\(value.key) = \(value.value)" }
        let first = items.prefix(listedItems).map { "\"\($0.count > 24 ? $0.prefix(23) + "…" : $0)\"" }.joined(separator: ", ")
        return "\(value.key) = [\(first)] and \(items.count - listedItems) more"
    }

    /// The full lists of the values `shown` cuts, for the JSON report.
    static func fullLists(_ values: [RemoteConfigDefaults.Value]) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for value in values {
            if let items = value.items, items.count > listedItems { out[value.key] = items }
        }
        return out
    }

    /// Up to `limit` hits, the first of each file first.
    static func spread(_ hits: [SignalHit], _ limit: Int? = nil) -> [SignalHit] {
        var seen: Set<String> = []
        let first = hits.filter { seen.insert($0.path).inserted }
        let rest = hits.filter { hit in !first.contains(hit) }
        return Array((first + rest).prefix(limit ?? hits.count))
    }

    /// The app tells the review build apart (a build compared with a remote value, a review flag, a
    /// review paywall slot, a sandbox receipt check) and branches on it. The shipped defaults decide
    /// whether it is armed: a build or version default below the app's own turns review mode on now.
    static func reviewMode(_ facts: CodeFacts) -> CodeVerdict {
        let rule = RuleID.reviewMode
        func hits(_ ids: String...) -> [SignalHit] {
            ids.flatMap { facts.hits[$0] ?? [] }.filter { !RemoteConfigDefaults.isNonProdDefaultsFile($0.path) }
        }
        let values = facts.defaults.values.sorted { ($0.path, $0.line, $0.key) < ($1.path, $1.line, $1.key) }
        let buildKeyName = SourceText.regex(#"^(?:appBuildNumber|app_build_number)$"#)
        let rcBuild = values.filter { SourceText.matches(buildKeyName, leaf($0.key)) || (leaf($0.key) == "appVersion" && $0.path.hasSuffix(".plist")) }
        let paywallParent = SourceText.regex(#"(?:^|\.)(?:reviewPaywall(?:Config)?|review_paywall(?:_config)?)$"#)
        let rcReviewPaywall = values.filter { leaf($0.key) == "isActive" && SourceText.matches(paywallParent, parent($0.key)) }
        let compare = hits("rm-build-compare")
        let codeDefault = hits("rm-rc-build-default")
        let buildKeyHits = hits("rm-rc-build-key")
        let paywallHits = hits("rm-review-paywall")
        let sandbox = hits("rm-sandbox-receipt")
        let switchHits = compare + codeDefault + buildKeyHits + paywallHits + sandbox
        let flags = hits("rm-review-flag")
        // A branch inside an analytics call or next to the label only labels.
        let labelAt = Set(hits("rm-review-label").map(\.location))
        let analytics = SourceText.regex(#"\b(?:logEvent|trackEvent|logCustom\w*|track|analytics)\s*\(|\bsource\s*:"#)
        let branches = hits("rm-review-branch")
        var readers = branches.filter { !labelAt.contains($0.location) && !SourceText.matches(analytics, $0.quote) }
        let labelled = branches.filter { !readers.contains($0) }
        let readerAt = Set(branches.map(\.location))
        let flagSwitches = flags.filter { !readerAt.contains($0.location) }
        // Swift reads `> X.shared.appVersion` in shapes the compare pattern misses.
        let appVersionKey = rcBuild.contains { leaf($0.key) == "appVersion" } || buildKeyHits.contains { $0.quote.contains("appVersion") }
        let swiftFile = SourceText.regex(#"\.(?:swift|m|mm|h)$"#)
        let swiftFlags = flags.filter { SourceText.matches(swiftFile, $0.path) }
        if appVersionKey, !swiftFlags.isEmpty { readers += swiftFlags }

        let looks = hits("rm-build-compare-loose", "rm-review-text", "rm-review-label") + labelled
        let isSwitch = !(rcBuild.isEmpty && rcReviewPaywall.isEmpty && switchHits.isEmpty && flagSwitches.isEmpty)
        let proof = defaultsEvidence(rcBuild + rcReviewPaywall) + evidence(compare) + evidence(codeDefault)
            + evidence(spread(readers, 3)) + evidence(spread(flagSwitches, 2)) + evidence(spread(buildKeyHits + paywallHits + sandbox))
            + evidence(readers) + evidence(flagSwitches) + evidence(looks)

        let shipped = rcBuild.filter { !$0.fromNonProd }
        let placeholder = rcBuild.filter { isPlaceholderBuild($0.value) }
        let digits = SourceText.regex(#"^\d+$"#), dottedPattern = SourceText.regex(#"^\d+(?:\.\d+)+$"#)
        func trimmed(_ value: RemoteConfigDefaults.Value) -> String { value.value.trimmingCharacters(in: .whitespaces) }
        let real = shipped.filter { SourceText.matches(digits, trimmed($0)) && !isPlaceholderBuild($0.value) }
        let dotted = shipped.filter { SourceText.matches(dottedPattern, trimmed($0)) && !isPlaceholderBuild($0.value) }
        let app = facts.deps.appVersion
        let build = facts.deps.appBuild
        let buildNumber = build.flatMap { Int($0.value) }
        let realOn = real.filter { value in
            let number = Int(trimmed(value)) ?? -1
            return number == 0 || (buildNumber.map { number < $0 } ?? false)
        }
        let realOff = build == nil ? [] : real.filter { !realOn.contains($0) }
        let realUnknown = real.filter { !realOn.contains($0) && !realOff.contains($0) }
        let dottedOn = app.map { app in dotted.filter { compareVersions(trimmed($0), app.value) < 0 } } ?? []
        let dottedOff = app == nil ? [] : dotted.filter { !dottedOn.contains($0) }
        let dottedUnknown = app == nil ? dotted : []
        let reviewPaywallOn = rcReviewPaywall.filter { !$0.fromNonProd && $0.value == "true" }
        let noBuildSwitch = rcBuild.isEmpty && codeDefault.isEmpty && compare.isEmpty && buildKeyHits.isEmpty

        if isSwitch, !readers.isEmpty {
            let armed = !realOn.isEmpty || !dottedOn.isEmpty || (noBuildSwitch && !reviewPaywallOn.isEmpty)
            let buildAt = build.map { "\($0.value) (\($0.path))" } ?? ""
            let appAt = app.map { "\($0.value) (\($0.path))" } ?? ""
            var medium = false
            var state: String
            if let first = realOn.first {
                state = build != nil && trimmed(first) != "0"
                    ? " The shipped default \(defaultsText(realOn)) turns it on for builds above it, and the app's build is \(buildAt): review mode is on for the current build."
                    : " The shipped default \(defaultsText(realOn)) turns it on for every build: review mode is on for the current build."
            } else if !dottedOn.isEmpty {
                state = " The shipped default \(defaultsText(dottedOn)) turns it on for app versions above it, and the app is at \(appAt): review mode is on for the current build."
            } else if !realUnknown.isEmpty {
                medium = true
                state = " The shipped default \(defaultsText(realUnknown)) turns it on for builds above it; the app's own build number was not found, so the check cannot tell whether the current build is above it."
            } else if !dottedUnknown.isEmpty {
                medium = true
                state = " The shipped default \(defaultsText(dottedUnknown)) turns it on for app versions above it; the app's own version was not found, so whether the current build is above it is unknown."
            } else if !placeholder.isEmpty || !codeDefault.isEmpty {
                state = " The shipped default\(placeholder.isEmpty ? "" : " " + defaultsText(placeholder)) keeps it off until the value is lowered: lowering it in the live console arms it."
            } else if let first = realOff.first, let build {
                medium = true
                state = " The shipped default \(defaultsText(realOff)) turns it on for builds above it: the repository's build is \(build.value) (\(build.path)); a build that CI numbers above \(trimmed(first)) turns review mode on."
            } else if !dottedOff.isEmpty, let app {
                state = " The shipped default \(defaultsText(dottedOff)) turns it on only for app versions above it; the app is at \(appAt), so it is off until the value is lowered below \(app.value) in the live console."
            } else if !reviewPaywallOn.isEmpty {
                state = " The shipped default \(defaultsText(reviewPaywallOn)) serves the reviewer's paywall."
            } else if rcReviewPaywall.contains(where: { !$0.fromNonProd }) {
                state = " The shipped default \(defaultsText(rcReviewPaywall.filter { !$0.fromNonProd })) keeps the reviewer's paywall off until the live console turns it on."
            } else {
                state = " No shipped default was found: whether it is on depends on the live Remote Config value."
            }
            if !armed, !reviewPaywallOn.isEmpty, !noBuildSwitch {
                state += " The shipped \(defaultsText(reviewPaywallOn)) serves the reviewer's paywall only while review mode is on."
            }
            let reviewModeWord = SourceText.regex("[Rr]eviewMode")
            let kinds = [
                noBuildSwitch ? "" : "a build or version compared with a remote value",
                flags.isEmpty && !readers.contains(where: { SourceText.matches(reviewModeWord, $0.quote) }) ? "" : "a review flag",
                rcReviewPaywall.isEmpty && paywallHits.isEmpty ? "" : "a review paywall slot",
                sandbox.isEmpty ? "" : "a sandbox receipt check",
            ].filter { !$0.isEmpty }
            return CodeVerdict(rule: rule, status: .fail,
                               message: "the app tells the review build apart (\(kinds.joined(separator: ", "))) and branches on it, so the reviewer can see a different app.\(state) What each branch hides needs reading.",
                               evidence: cap(proof), medium: medium, armed: armed)
        }
        if !proof.isEmpty {
            var seen: Set<String> = []
            let names = (switchHits + flags + readers + looks).map(\.signal).filter { seen.insert($0).inserted }.joined(separator: ", ")
            return CodeVerdict(rule: rule, status: .fail,
                               message: "needs a look: review-mode code was found (\(names.isEmpty ? "a Remote Config build key" : names)) but not both a switch and a reader of it. Check by hand whether it changes what a reviewer sees; it may be an analytics label only.",
                               evidence: cap(proof), medium: true, armed: false)
        }
        return CodeVerdict(rule: rule, status: .pass, message: "no review-mode switch found", armed: false)
    }
}
