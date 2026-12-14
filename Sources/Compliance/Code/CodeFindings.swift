import Foundation

/// Turns the code checker's verdicts into findings and folds them into the source findings, one rule
/// at a time: a code failure is added as a WARN and takes the place of that rule's PASS and SKIP; a
/// code pass leaves a WARN or FAIL of another check standing (except for the rules the code checker
/// decides on these stacks, whose source warnings it resolves) and takes the place of a PASS or SKIP;
/// a rule the code checker could not judge keeps what the other checks said.
enum CodeFindings {
    static let resolvedBy = "code-checker"

    /// Titles in the message of a code finding, after the guideline number.
    static let titles: [RuleID: (guideline: String, title: String)] = [
        .usageDescriptionCrosscheck: ("5.1.1", "Purpose strings"),
        .trackingSDKNoATT: ("5.1.2", "Tracking SDK"),
        .attUsage: ("5.1.2", "Tracking text"),
        .subscriptionLinksRestore: ("3.1.2", "Paywall links"),
        .customReviewPrompt: ("5.6.1", "Rating prompt"),
        .aiProviderConsent: ("5.1.2", "AI provider consent"),
        .executableCodeDownload: ("2.5.2", "Executable code"),
        .otaUpdatesEnabled: ("2.5.2", "Over-the-air updates"),
        .accountNoDelete: ("5.1.1(v)", "Account deletion"),
        .siwaParity: ("4.8", "Sign in with Apple"),
        .thirdpartyPaymentSDK: ("3.1.1", "Third-party payments"),
        .webviewWrapper: ("4.2", "WebView wrapper"),
        .minFunctionalityNav: ("4.2", "Minimum functionality"),
        .reviewMode: ("2.5.19", "Review mode"),
        .redeemCodeOutsideIAP: ("3.1.1", "Redeem codes"),
        .debugMenuInProd: ("2.3.1", "Debug tools"),
        .remoteFeatureSwitch: ("2.3.1", "Remote switches"),
        .paywallCloseDelayed: ("3.1.2", "Paywall close button"),
        .purchaseWithoutDeliberateTap: ("3.1.2", "Deliberate tap"),
        .paywallTrialEmphasis: ("3.1.2(c)", "Free-trial toggle"),
        .ratingPageWithoutAction: ("5.6.1", "Store review page"),
        .ratingPromptFirstSession: ("5.6.3", "Rating prompt timing"),
        .credentialsToThirdParties: ("5.1.2", "Credentials in analytics"),
        .paywallPriceProminence: ("3.1.2(c)", "Paywall countdown"),
        .purchasePromptAfterDecline: ("5.6", "Paywall after close"),
        .configPushDevelopment: ("2.1", "Push environment"),
        .configVersionMismatch: ("2.1", "Project version"),
        .configExpoDefaultPermissionText: ("5.1.1", "Expo default purpose text"),
        .configATSUnusedException: ("2.1", "Unused ATS exception"),
        .genericPurposeString: ("5.1.1", "Generic purpose text"),
        .configRemoteKeysUnread: ("2.3.1", "Unread Remote Config keys"),
        .configAdAttribution: ("5.1.2", "Ad attribution"),
        .configIPadNative: ("2.4.1", "iPad"),
        .permissionPrimingCTA: ("5.1.1", "Permission priming"),
        .configAppleBrandingPurchase: ("5.2.5", "Apple branding"),
        .configBackgroundAudioUnused: ("2.5.4", "Background audio"),
        .privacyManifestParity: ("5.1.1", "Privacy manifest"),
        .backgroundModesUnused: ("2.5.4", "Background modes"),
    ]

    /// Rules whose source checks under- or over-detect on React Native, Expo and Flutter: the code
    /// checker's pass resolves their source warnings.
    static let codeDecides: Set<RuleID> = [.siwaParity, .minFunctionalityNav]

    static func message(_ verdict: CodeVerdict) -> String {
        let (guideline, title) = titles[verdict.rule] ?? ("", verdict.rule.rawValue)
        var text = verdict.message
        if let first = text.first { text = first.uppercased() + text.dropFirst() }
        if verdict.status == .notChecked { return "\(guideline) \(title) — code: not checked, \(verdict.message)" }
        let look = verdict.medium && !text.hasPrefix("Needs a look") ? " (needs a look)" : ""
        return "\(guideline) \(title) — code: \(text)\(look)"
    }

    /// The findings of one verdict, through the rule output so suppressions apply.
    static func finding(_ verdict: CodeVerdict, context: ScanContext) -> Finding {
        var out = RuleOutput(rule: verdict.rule.rawValue, context: context)
        out.evidenceOverride = .source
        let first = verdict.evidence.first
        switch verdict.status {
        case .fail: out.warn(message(verdict), file: first?.path, line: first?.line)
        case .pass: out.pass(message(verdict), file: first?.path, line: first?.line)
        case .notChecked: out.skip(message(verdict))
        }
        var lines = verdict.status == .notChecked ? [] : verdict.evidence.map { Redact.quote($0.text) }
        if let fix = verdict.fix { lines.append("Fix: \(fix)") }
        if !lines.isEmpty { out.detail(lines.joined(separator: "\n")) }
        var finding = out.findings[0]
        finding.checker = .code
        finding.armed = verdict.armed
        finding.lists = verdict.lists
        return finding
    }

    /// Folds the verdicts into `findings`, each rule's new findings after that rule's own.
    /// `supersedes`: rules whose code failure replaces the source checks' warnings too (the code
    /// checker read the same texts and more).
    static func merge(_ verdicts: [CodeVerdict], into findings: [Finding], context: ScanContext, decides: Set<RuleID>, supersedes: Set<RuleID> = []) -> [Finding] {
        var result = findings
        var rules: [RuleID] = []
        for verdict in verdicts where !rules.contains(verdict.rule) { rules.append(verdict.rule) }
        for rule in rules {
            let mine = verdicts.filter { $0.rule == rule }
            let failed = mine.filter { $0.status == .fail }
            let passed = mine.filter { $0.status == .pass }
            let id = rule.rawValue
            let insertAt = result.firstIndex { $0.ruleID == id } ?? result.count
            var added: [Finding] = []
            if !failed.isEmpty {
                result.removeAll { $0.ruleID == id && ($0.severity == .pass || $0.severity == .skip) }
                if supersedes.contains(rule) {
                    result.removeAll { $0.ruleID == id && $0.checker == nil && ($0.severity == .warn || $0.severity == .fail) }
                }
                added = failed.map { finding($0, context: context) }
            } else if !passed.isEmpty {
                if decides.contains(rule) {
                    for index in result.indices where result[index].ruleID == id && result[index].checker == nil
                        && (result[index].severity == .warn || result[index].severity == .fail) {
                        result[index].severity = .resolved
                        result[index].resolvedBy = resolvedBy
                        result[index].needsBuildVerification = false
                    }
                }
                let standing = result.contains { $0.ruleID == id && ($0.severity == .warn || $0.severity == .fail) }
                if !standing {
                    result.removeAll { $0.ruleID == id && ($0.severity == .pass || $0.severity == .skip) }
                    added = passed.map { finding($0, context: context) }
                } else if decides.contains(rule) {
                    added = passed.map { finding($0, context: context) }
                }
            } else if !result.contains(where: { $0.ruleID == id }) {
                added = mine.map { finding($0, context: context) }
            }
            let at = result.lastIndex { $0.ruleID == id }.map { $0 + 1 } ?? insertAt
            result.insert(contentsOf: added, at: min(at, result.count))
        }
        return result
    }

    // MARK: - Gaps

    static func gap(_ rule: RuleID, _ message: String, detail: String? = nil, context: ScanContext) -> Finding {
        var out = RuleOutput(rule: rule.rawValue, context: context)
        out.skip(message)
        if let detail { out.detail(detail) }
        return out.findings[0]
    }

    static func plural(_ count: Int, _ one: String) -> String { "\(count) \(one)\(count == 1 ? "" : "s")" }

    static func budgetGap(_ skipped: CodeInventory.Skipped, limits: CodeInventory.Limits, context: ScanContext) -> Finding? {
        guard skipped.isGap else { return nil }
        var parts: [String] = []
        if skipped.timedOut { parts.append("stopped at the \(Int(limits.seconds)) s time limit before every file was read") }
        if skipped.tooLarge > 0 { parts.append("skipped \(plural(skipped.tooLarge, "file")) over the \(limits.maxBytes / 1024) KB size limit") }
        if skipped.overBudget > 0 { parts.append("skipped \(plural(skipped.overBudget, "file")) past the \(limits.maxFiles)-file limit") }
        let data = skipped.dataJSON > 0 ? " \(plural(skipped.dataJSON, "data file")) (JSON) over the size limit were left out as data." : ""
        return gap(.codeBudgetNotAudited, "code — the code check did not read the whole app: it \(parts.joined(separator: "; ")). Findings cover only what was read, and no code check passes.\(data) Check the parts that were not read by hand; a committed vendor or generated folder makes the walk longer than the app.", context: context)
    }

    /// The rules the code checks judge, for the record saying they did not run.
    static var parityRules: String {
        titles.keys.map(\.rawValue).sorted().joined(separator: " ")
    }
}
