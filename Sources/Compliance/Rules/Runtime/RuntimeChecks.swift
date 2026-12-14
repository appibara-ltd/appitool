import Foundation

extension RuntimeReview {
    /// The findings for a run's records: PASS, WARN for a FINDING, and SKIP. Each carries the runtime
    /// evidence class, its check's confidence, where the app ran and its build configuration.
    public static func findings(_ records: [Record], context: ScanContext) -> [Finding] {
        var out = RuleOutput(rule: "", context: context)
        for record in records {
            out.setRule(record.check)
            out.evidenceOverride = .runtime
            out.confidenceOverride = confidence(record.base)
            let message = "\(record.guideline) \(record.message)"
            switch record.status {
            case .pass: out.pass(message)
            case .finding: out.warn(message)
            case .skip: out.skip(message)
            }
        }
        return out.findings
    }

    /// The gap record for a run without a simulator app.
    public static func gap(context: ScanContext) -> [Finding] {
        var out = RuleOutput(rule: RuleID.runtimeNotAudited.rawValue, context: context)
        let observed = catalogue.filter { $0 != "dyn-install" }.count
        out.skip("runtime — no simulator app was given, so \(observed) runtime checks did not run. Build one with `appitool build ios --simulator` and pass it with --simulator-app.")
        return out.findings
    }

    /// A runtime check that tests a static rule's claim. `complete` means it tests the whole claim,
    /// so a contradicting observation may resolve the finding; otherwise it only downgrades a FAIL
    /// to a WARN. A `keyed` check is complete only for the key it names; `requireKey` ignores the
    /// check's keyless summary record.
    struct Mapping: Sendable {
        let dyn: String
        let staticRule: String
        let complete: Bool
        let keyed: Bool
        let requireKey: Bool
    }

    static let mappings: [Mapping] = [
        Mapping(dyn: "dyn-demo-login", staticRule: RuleID.demoAccount.rawValue, complete: true, keyed: false, requireKey: false),
        Mapping(dyn: "dyn-permission-prompt", staticRule: RuleID.usageDescriptionCrosscheck.rawValue, complete: true, keyed: true, requireKey: false),
        Mapping(dyn: "dyn-restore-tap", staticRule: RuleID.subscriptionLinksRestore.rawValue, complete: false, keyed: false, requireKey: false),
        Mapping(dyn: "dyn-shipped-bundle", staticRule: RuleID.usageDescriptionCrosscheck.rawValue, complete: true, keyed: true, requireKey: true),
        Mapping(dyn: "dyn-shipped-bundle", staticRule: RuleID.attUsage.rawValue, complete: true, keyed: true, requireKey: true),
        Mapping(dyn: "dyn-shipped-sdk", staticRule: RuleID.xcodeSDKRequirement.rawValue, complete: true, keyed: false, requireKey: false),
        Mapping(dyn: "dyn-shipped-links", staticRule: RuleID.privateAPI.rawValue, complete: false, keyed: false, requireKey: false),
    ]

    /// Folds runtime observations into the live static findings they test, and returns the static
    /// findings followed by the runtime findings that tested none of them.
    ///
    /// A runtime warning confirms the static finding. A passing observation resolves it when the
    /// check is complete and the finding needs no build verification or the app is a Release build;
    /// otherwise it turns a FAIL into a WARN. Every observation used is appended to the finding's
    /// message and dropped from the standalone runtime findings.
    public static func reconcile(static staticFindings: [Finding], runtime: [Finding], buildConfig: String, target: String) -> [Finding] {
        struct Aimed {
            let finding: Finding
            let key: String?
            let mapping: Mapping
        }
        var candidates: [Aimed] = []
        for finding in runtime where finding.severity != .skip && !finding.suppressed {
            let parts = finding.ruleID.split(separator: ":", omittingEmptySubsequences: false)
            let base = String(parts.first ?? "")
            let key: String? = parts.count == 1 ? nil : (parts.count == 2 ? String(parts[1]) : "")
            guard keyIsWellFormed(key) else { continue }
            for mapping in mappings where mapping.dyn == base && (!mapping.requireKey || key != nil) {
                candidates.append(Aimed(finding: finding, key: key, mapping: mapping))
            }
        }

        let runtimeNeedsBuild = buildConfig != "release"
        var used = Set<String>()
        var result: [Finding] = []
        for var finding in staticFindings {
            let aimed = candidates.filter { candidate in
                guard candidate.mapping.staticRule == finding.ruleID else { return false }
                guard let key = candidate.key else { return true }
                return containsToken(finding.message, key)
            }
            guard !aimed.isEmpty, finding.isLiveIssue else {
                result.append(finding)
                continue
            }
            let folded = " · runtime: " + aimed.map { observation($0.finding.message) }.joined(separator: "; ")
            finding.runtimeTarget = target
            finding.buildConfig = buildConfig
            if aimed.contains(where: { $0.finding.severity == .warn }) {
                finding.evidence = .runtime
                finding.needsBuildVerification = finding.needsBuildVerification && runtimeNeedsBuild
                finding.message += folded
            } else if let passed = aimed.first(where: { $0.finding.severity == .pass }) {
                let complete = passed.mapping.complete && (!passed.mapping.keyed || passed.key != nil)
                if complete && (!finding.needsBuildVerification || buildConfig == "release") {
                    finding.severity = .resolved
                    finding.resolvedBy = "runtime"
                    finding.evidence = .runtime
                    finding.needsBuildVerification = false
                    finding.message += folded
                } else {
                    if finding.severity == .fail { finding.severity = .warn }
                    let why = complete
                        ? " (observed on a \(buildConfig) build; does not establish the shipping archive, so not resolved)"
                        : " (partial check; the static claim is wider than what was observed)"
                    finding.message += folded + why
                }
            } else {
                result.append(finding)
                continue
            }
            used.formUnion(aimed.map(\.finding.id))
            result.append(finding)
        }
        return result + runtime.filter { !used.contains($0.id) }
    }

    /// A key may aim at a static finding only when it looks like a property list key.
    static func keyIsWellFormed(_ key: String?) -> Bool {
        guard let key else { return true }
        return key.wholeMatch(of: #/[A-Za-z][A-Za-z0-9_]{4,}/#) != nil
    }

    /// Whether `token` appears in `text` as a whole word (letters, digits and `_`), not inside one.
    static func containsToken(_ text: String, _ token: String) -> Bool {
        func isWordCharacter(_ character: Character) -> Bool {
            character == "_" || (character.isASCII && (character.isLetter || character.isNumber))
        }
        var searchStart = text.startIndex
        while let range = text.range(of: token, range: searchStart..<text.endIndex) {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            if !(before.map(isWordCharacter) ?? false) && !(after.map(isWordCharacter) ?? false) {
                return true
            }
            searchStart = text.index(after: range.lowerBound)
        }
        return false
    }

    /// A runtime finding's message without its leading guideline.
    static func observation(_ message: String) -> String {
        guard let space = message.firstIndex(of: " ") else { return "" }
        return String(message[message.index(after: space)...])
    }
}

extension ScanContext {
    /// The same context, with the runtime provenance its findings carry.
    func forRuntime(target: String, buildConfig: String) -> ScanContext {
        ScanContext(
            files: files,
            config: config,
            layout: layout,
            framework: framework,
            suppressor: suppressor,
            runtimeTarget: target,
            buildConfig: buildConfig,
            coverage: coverage,
            artifact: artifact,
            now: now,
            artifactRecords: artifactRecords,
            artifactTextRecords: artifactTextRecords,
            metadataReview: metadataReview,
            metadataRecords: metadataRecords
        )
    }
}
