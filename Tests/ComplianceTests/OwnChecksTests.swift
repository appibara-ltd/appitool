import Foundation
import Testing
@testable import Compliance

/// The code checker's own checks (every stack): one fixture with a hit per rule (`own-hits`) and one
/// with a near miss per rule (`own-clean`), and the signal patterns ICU cannot run whole.
@Suite("Code checker own checks")
struct OwnChecksTests {
    static func verdicts(_ name: String) throws -> [RuleID: CodeVerdict] {
        let verdicts = try CodeParityTests.verdicts(name).filter { CodeChecker.ownRules.contains($0.rule) }
        return Dictionary(verdicts.map { ($0.rule, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @Test("every own rule flags its hit, with the shipped defaults deciding what is armed")
    func hits() throws {
        let verdicts = try Self.verdicts("own-hits")
        #expect(Set(verdicts.keys) == Set(CodeChecker.ownRules))
        #expect(verdicts.values.allSatisfy { $0.status == .fail })

        let redeem = try #require(verdicts[.redeemCodeOutsideIAP])
        #expect(!redeem.medium)
        #expect(redeem.message.contains("hc-redeem-promo in src/redeem/RedeemScreen.tsx"))
        #expect(redeem.message.contains("The shipped default is isRedeemCodeActive = true"))

        let debug = try #require(verdicts[.debugMenuInProd])
        #expect(debug.armed == true)
        #expect(debug.message.contains("The shipped defaults list user ids (allowedDebugUserIds = "))
        #expect(debug.evidence.contains { $0.text == "src/debug/secretMenu.ts:1: export const isSecretMenuOn = true;" })

        let remote = try #require(verdicts[.remoteFeatureSwitch])
        #expect(remote.medium)
        #expect(remote.message.contains("(giftOfferEnabled)"))
        #expect(!remote.message.contains("darkModeEnabled"))

        let close = try #require(verdicts[.paywallCloseDelayed])
        #expect(close.armed == true)
        #expect(close.message.contains("The shipped default paywall.closeSecs = 5 delays the X out of the box."))

        let tap = try #require(verdicts[.purchaseWithoutDeliberateTap])
        #expect(!tap.medium)
        #expect(tap.message == "A purchase starts on touch-down, before the finger lifts (pw-touchdown-purchase in src/paywall/PaywallFooter.tsx).")

        #expect(try #require(verdicts[.paywallTrialEmphasis]).message.contains("src/paywall/PaywallScreen.tsx"))
        #expect(try #require(verdicts[.ratingPageWithoutAction]).evidence.map(\.path) == ["src/home/HomeScreen.tsx"])
        let first = try #require(verdicts[.ratingPromptFirstSession])
        #expect(!first.medium)
        #expect(first.message.contains("src/onboarding/RatingStep.tsx"))
        let credentials = try #require(verdicts[.credentialsToThirdParties])
        #expect(credentials.evidence.map(\.path) == ["src/auth/login.ts"])
        #expect(try #require(verdicts[.paywallPriceProminence]).medium)
        #expect(try #require(verdicts[.purchasePromptAfterDecline]).message.hasPrefix("Needs a look: closing a paywall"))
    }

    @Test("near misses pass: Apple's offer-code sheet, a settings rate row, a push token, a timer off the paywall")
    func nearMisses() throws {
        let verdicts = try Self.verdicts("own-clean")
        #expect(Set(verdicts.keys) == Set(CodeChecker.ownRules))
        let failed = verdicts.values.filter { $0.status == .fail }.map(\.rule)
        // A debug panel behind __DEV__ is a look, never a confident finding.
        #expect(failed == [.debugMenuInProd])
        let debug = try #require(verdicts[.debugMenuInProd])
        #expect(debug.medium)
        #expect(debug.armed == false)
        #expect(debug.message.contains("behind a compile-time debug guard"))
        #expect(try #require(verdicts[.redeemCodeOutsideIAP]).message.hasPrefix("Codes are redeemed through Apple's own offer-code redemption"))
        #expect(try #require(verdicts[.ratingPromptFirstSession]).message == "The rating prompt is not requested from onboarding or behind a first-session check.")
        #expect(try #require(verdicts[.purchaseWithoutDeliberateTap]).message == "No purchase started without a deliberate tap found.")
    }

    @Test("onPressIn={handler} whose handler, defined earlier in the file, buys is a touch-down purchase")
    func handlerDefinedElsewhere() throws {
        let rules = try CodeInventoryTests.rules()
        #expect(rules.leftOut.isEmpty)
        #expect(rules.partial.isEmpty)
        let signal = try #require(rules.signals.first { $0.id == "pw-touchdown-purchase" })
        // ICU rejects the whole pattern (a backreference inside a lookbehind): it runs in two parts,
        // the second checking its lookbehind by hand.
        #expect(signal.regex.parts.count == 2)
        #expect(signal.regex.parts[1].lookbehind?.names == ["fn"])

        let tap = try #require(try Self.verdicts("own-hits")[.purchaseWithoutDeliberateTap])
        #expect(tap.evidence.map(\.text) == ["src/paywall/PaywallFooter.tsx:14: <Pressable onPressIn={onBuy} disabled={loading}>"])

        // The same handler shape whose handler does not buy is no hit.
        let clean = try #require(try Self.verdicts("own-clean")[.purchaseWithoutDeliberateTap])
        #expect(clean.status == .pass)
    }

    @Test("the scan reports own findings as WARN under the rule's title")
    func report() throws {
        let result = CodeParityTests.scan("own-hits")
        let tap = try #require(CodeParityTests.code(result, .purchaseWithoutDeliberateTap).first)
        #expect(tap.severity == .warn)
        #expect(tap.message.hasPrefix("3.1.2 Deliberate tap — code: A purchase starts on touch-down"))
        #expect(tap.armed == false)
        let exit = try #require(CodeParityTests.code(result, .purchasePromptAfterDecline).first)
        #expect(exit.message.hasPrefix("5.6 Paywall after close — code: Needs a look: closing a paywall"))
        #expect(!exit.message.hasSuffix("(needs a look)"))
        #expect(result.report.findings.filter { $0.checker == .code }.allSatisfy { $0.severity != .fail })
    }

    // MARK: - Patterns ICU cannot run whole

    static func pattern(_ javascript: String, flags: String = "") throws -> SignalPattern {
        try #require(SignalPattern.compile(javascript, flags: flags))
    }

    static func found(_ pattern: SignalPattern, _ text: String) -> [String] {
        let ns = text as NSString
        return pattern.matches(in: text).map { ns.substring(with: $0) }
    }

    @Test("a pattern is split at its top-level alternatives only")
    func alternatives() {
        #expect(SignalPattern.alternatives(#"a(b|c)|[|x]|d\|e"#) == ["a(b|c)", "[|x]", #"d\|e"#])
        #expect(SignalPattern.alternatives("abc") == ["abc"])
    }

    @Test("a trailing lookbehind with a backreference is checked against the text before the match")
    func lookbehind() throws {
        let pattern = try Self.pattern(#"\buse\((?<n>\w+)\)(?<=\blet\s+\k<n>\b[\s\S]*\buse\(\k<n>\))"#)
        #expect(pattern.parts.count == 1)
        #expect(pattern.parts[0].lookbehind != nil)
        #expect(Self.found(pattern, "let a = 1\nuse(a)\nuse(b)\nlet b = 2") == ["use(a)"])

        let negative = try Self.pattern(#"\buse\((?<n>\w+)\)(?<!\blet\s+\k<n>\b[\s\S]*\buse\(\k<n>\))"#)
        #expect(Self.found(negative, "let a = 1\nuse(a)\nuse(b)") == ["use(b)"])
        // The captured name must stand whole after `let`.
        #expect(Self.found(pattern, "let ab = 1\nuse(a)") == [])
    }

    @Test("alternatives match left to right, the earlier one first at the same place, never overlapping")
    func order() throws {
        let pattern = try Self.pattern(#"ab|a(?<x>b)(?<=\k<x>)|b"#)
        #expect(pattern.parts.count == 3)
        #expect(Self.found(pattern, "ab b") == ["ab", "b"])
        #expect(pattern.firstMatch(in: "xb ab").map(\.location) == 1)
    }

    @Test("an alternative nothing can run is skipped and reported; with no part left the signal is left out")
    func skipped() throws {
        let pattern = try Self.pattern(#"ok|(?<=\k<y>)z(?<y>q)"#)
        #expect(pattern.parts.count == 1)
        #expect(pattern.skipped == 1)
        #expect(SignalPattern.compile(#"(?<=\k<y>)z(?<y>q)"#, flags: "") == nil)
    }
}
