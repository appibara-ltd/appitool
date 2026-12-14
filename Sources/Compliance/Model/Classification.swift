import Foundation

/// Outcome of one check.
///
/// `resolved` is set when a built-app or runtime observation withdraws a static finding. It is counted
/// by nothing: the verdict, the summary and SARIF select on the other four values.
public enum Severity: String, Sendable, CaseIterable {
    case fail = "FAIL"
    case warn = "WARN"
    case pass = "PASS"
    case skip = "SKIP"
    case resolved = "RESOLVED"
}

/// The weakest input a rule's conclusion depends on.
public enum EvidenceClass: String, Sendable, CaseIterable {
    /// An observation of the running app.
    case runtime
    /// A built `.app` / `.ipa` / `.xcarchive`, read without executing it.
    case artifact
    /// Store listing text, uploaded to App Store Connect verbatim.
    case metadata
    /// Info.plist, entitlements and PrivacyInfo.xcprivacy, shipped as authored.
    case manifest
    /// String Catalogs and screenshot assets.
    case resource
    /// `project.pbxproj` values, a proxy for what the archive was built with.
    case buildSetting = "build-setting"
    /// Swift and Objective-C greps, the weakest class.
    case source
}

/// Who acts on a finding, and how deterministically.
public enum Confidence: String, Sendable, CaseIterable {
    /// Apple's automated validation blocks this.
    case validatorBlocking = "validator-blocking"
    /// A human reviewer rejects this pattern often.
    case reviewRisk = "review-risk"
    /// A heuristic signal; false positives are expected.
    case judgmentCall = "judgment-call"
}

/// Run verdict: RED with a live failure, YELLOW with five or more live warnings, GREEN otherwise.
public enum Verdict: String, Sendable {
    case green = "GREEN"
    case yellow = "YELLOW"
    case red = "RED"

    /// RED at this many live FAILs or more.
    public static let redFailMinimum = 1
    /// YELLOW at this many live WARNs or more (and no FAIL).
    public static let yellowWarnMinimum = 5

    public init(liveFailures: Int, liveWarnings: Int) {
        if liveFailures >= Self.redFailMinimum {
            self = .red
        } else if liveWarnings >= Self.yellowWarnMinimum {
            self = .yellow
        } else {
            self = .green
        }
    }
}

public enum Classification {
    /// True when a validator-blocking claim concluded from a
    /// pre-build read (source, build setting, or a non-release runtime observation) still
    /// needs the built product to confirm it.
    public static func needsBuildVerification(
        evidence: EvidenceClass?,
        confidence: Confidence?,
        buildConfig: String? = nil
    ) -> Bool {
        guard confidence == .validatorBlocking else { return false }
        switch evidence {
        case .source, .buildSetting:
            return true
        case .runtime:
            return (buildConfig ?? "unknown") != "release"
        default:
            return false
        }
    }

    /// The one-line tag shown under a finding, or nil when unclassified.
    public static func label(evidence: EvidenceClass?, confidence: Confidence?, buildConfig: String? = nil) -> String? {
        guard let evidence, let confidence else { return nil }
        var out = "evidence: \(evidence.rawValue) · \(confidence.rawValue)"
        if needsBuildVerification(evidence: evidence, confidence: confidence, buildConfig: buildConfig) {
            out += " · needs build verification"
        }
        return out
    }
}
