import Foundation

/// The code checker's own checks, on every stack (React Native, Expo, Flutter, native Swift and
/// Objective-C): redeem codes outside in-app purchase, debug tools in release, remote feature switches,
/// paywall close delays, purchases without a deliberate tap, free-trial toggles, the store's
/// write-review page opened without a tap, the rating prompt in the first session, credentials in
/// analytics events, and two "needs a look" items (paywall countdowns, a closed paywall leading to
/// another). Built from the facts only: signal hits, judged by each signal's own strength, and the
/// shipped Remote Config defaults. Every verdict is a WARN; a rule's high risk holds only when a
/// shipped default or the code itself switches the problem on (`armed`).
extension CodeChecker {
    static let ownRules: [RuleID] = [
        .redeemCodeOutsideIAP, .debugMenuInProd, .remoteFeatureSwitch, .paywallCloseDelayed, .purchaseWithoutDeliberateTap,
        .paywallTrialEmphasis, .ratingPageWithoutAction, .ratingPromptFirstSession, .credentialsToThirdParties,
        .paywallPriceProminence, .purchasePromptAfterDecline,
    ]

    static let sourceLanguages: Set<CodeLanguage> = [.ts, .js, .dart, .swift, .objc]
    static let noSource = "no TypeScript, JavaScript, Dart, Swift or Objective-C source file was read"

    /// What the own checks read: hits (a hit in a dev, staging or test defaults file is left out) and
    /// the Remote Config defaults in file order.
    struct OwnFacts {
        var facts: CodeFacts
        var values: [RemoteConfigDefaults.Value]

        init(_ facts: CodeFacts) {
            self.facts = facts
            values = facts.defaults.values.sorted { ($0.path, $0.line, $0.key) < ($1.path, $1.line, $1.key) }
        }

        func hits(_ ids: String...) -> [SignalHit] { hits(ids) }
        func hits(_ ids: [String]) -> [SignalHit] {
            ids.flatMap { facts.hits[$0] ?? [] }.filter { !RemoteConfigDefaults.isNonProdDefaultsFile($0.path) }
        }

        /// Hits of the signals whose own strength is `strength`.
        func hits(_ strength: CodeRules.Strength, _ ids: [String]) -> [SignalHit] {
            hits(ids.filter { facts.rules.strength(of: $0) == strength })
        }

        func defaults(_ test: (RemoteConfigDefaults.Value) -> Bool) -> [RemoteConfigDefaults.Value] { values.filter(test) }
    }

    static func ownChecks(_ facts: CodeFacts) -> [CodeVerdict] {
        guard facts.inventory.files.contains(where: { sourceLanguages.contains($0.language) }) else {
            return ownRules.map { CodeVerdict(rule: $0, status: .notChecked, message: noSource) }
        }
        let own = OwnFacts(facts)
        return [
            redeem(own), debugTools(own), remoteSwitch(own), closeDelay(own), deliberateTap(own), trialToggle(own),
            ratingPage(own), firstSession(own), credentials(own), countdown(own), exitPaywall(own),
        ]
    }

    // MARK: - Helpers

    static func names(_ hits: [SignalHit]) -> String {
        var seen: Set<String> = []
        return hits.map(\.signal).filter { seen.insert($0).inserted }.joined(separator: ", ")
    }

    static func paths(_ hits: [SignalHit]) -> String {
        var seen: Set<String> = []
        return hits.map(\.path).filter { seen.insert($0).inserted }.prefix(3).joined(separator: ", ")
    }

    static func shipped(_ value: RemoteConfigDefaults.Value) -> Bool { !value.fromNonProd }

    static func fail(_ rule: RuleID, medium: Bool, _ proof: [CodeEvidence], _ message: String, armed: Bool = false) -> CodeVerdict {
        CodeVerdict(rule: rule, status: .fail, message: message, evidence: cap(proof), medium: medium, armed: armed)
    }

    static func pass(_ rule: RuleID, _ message: String, _ proof: [CodeEvidence] = []) -> CodeVerdict {
        CodeVerdict(rule: rule, status: .pass, message: message, evidence: cap(proof), armed: false)
    }

    // MARK: - Redeem codes (3.1.1)

    static func redeem(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.redeemCodeOutsideIAP
        let apple = own.hits("hc-presentcode-redemption")
        let appleAt = Set(apple.map(\.location))
        // With Apple's sheet in the app, a redeem row or module may just open it; a promo call or a random stub is still the app's own.
        let soft = own.hits("hc-redeem-rc-key", "hc-redeem-module").filter { !appleAt.contains($0.location) }
        let hard = own.hits("hc-redeem-promo", "hc-redeem-random-stub")
        let mine = apple.isEmpty ? hard + soft : hard
        let appleNote = " Apple's own offer-code redemption is also used; codes redeemed there are fine."
        if !mine.isEmpty {
            let values = own.defaults { leaf($0.key) == "isRedeemCodeActive" && shipped($0) }
            let state = values.isEmpty ? "" : " The shipped default is \(defaultsText(values)); the live console can switch it."
            return fail(rule, medium: false, evidence(mine) + defaultsEvidence(values),
                        "The app redeems codes through its own path (\(names(mine)) in \(paths(mine))), which unlocks paid features outside in-app purchase.\(state)\(apple.isEmpty ? "" : appleNote)")
        }
        if !apple.isEmpty {
            return pass(rule, "Codes are redeemed through Apple's own offer-code redemption (its sheet or apps.apple.com/redeem), the in-app purchase path.", evidence(apple))
        }
        return pass(rule, "No redeem or promo code path of the app's own found.")
    }

    // MARK: - Debug tools (2.3.1)

    static let debugSignals = ["hc-debug-bugbubble", "hc-debug-logger", "hc-debug-gesture", "hc-debug-tap-count"]
    /// A flag declared with the value true: `export const isSecretMenuOn = true`, `static let debugEnabled = true`.
    static let hardOn = SourceText.regex(#"\b(?:const|let|final|val)\s+[\w$]+\s*(?::\s*[\w<>?]+\s*)?=\s*true\b"#)
    static let emptyList = SourceText.regex(#"^(?:\[\]|null|)$"#)

    static func debugTools(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.debugMenuInProd
        let guards = own.hits("hc-debug-guard")
        // A guard opens its block: on the tool's line or up to 5 lines above it, never below.
        func guarded(_ hit: SignalHit) -> Bool {
            guards.contains { $0.path == hit.path && $0.line <= hit.line && hit.line - $0.line <= 5 }
        }
        let strong = own.hits(.strong, debugSignals)
        let medium = own.hits(.medium, debugSignals)
        let unguarded = strong.filter { !guarded($0) }
        // A key in the defaults file with no code reading it is a look, not a tool found.
        let open = unguarded.filter { !RemoteConfigDefaults.isDefaultsFile($0.path) }
        let keysOnly = unguarded.filter { RemoteConfigDefaults.isDefaultsFile($0.path) }
        let behindGuard = strong.filter(guarded)
        let ids = own.defaults { value in
            ["allowedDebugUserIds", "activeUserIds"].contains(leaf(value.key)) && shipped(value)
                && !SourceText.matches(emptyList, value.value.trimmingCharacters(in: .whitespaces))
        }
        // A debug flag set to true in the code itself: no console decides.
        let switchedOn = open.filter { SourceText.matches(hardOn, $0.quote) }
        if !open.isEmpty {
            let armed = !ids.isEmpty || !switchedOn.isEmpty
            let state = !ids.isEmpty
                ? " The shipped defaults list user ids (\(defaultsText(ids))): it is on for those users."
                : switchedOn.first.map { " It is switched on in the code itself (\($0.location)), whatever any remote value says." }
                ?? " Whether it is switched on depends on the live Remote Config value."
            var verdict = fail(rule, medium: false,
                               defaultsEvidence(ids) + evidence(switchedOn) + evidence(open) + evidence(keysOnly) + evidence(behindGuard) + evidence(medium),
                               "A debug or internal tool is reachable in a release build (\(names(open)) in \(paths(open))).\(state)", armed: armed)
            verdict.lists = fullLists(ids)
            return verdict
        }
        if !keysOnly.isEmpty || !behindGuard.isEmpty || !medium.isEmpty {
            let what = [
                keysOnly.isEmpty ? "" : "as Remote Config keys only (\(paths(keysOnly))), with no code found reading them\(ids.isEmpty ? "" : "; the shipped defaults list user ids (\(defaultsText(ids)))")",
                behindGuard.isEmpty ? "" : "behind a compile-time debug guard (kDebugMode / __DEV__ / #if DEBUG)",
                medium.isEmpty ? "" : "as a tap counter (\(paths(medium)))",
            ].filter { !$0.isEmpty }.joined(separator: " and ")
            let guardLines = guards.filter { guardHit in behindGuard.contains { $0.path == guardHit.path } }
            var verdict = fail(rule, medium: true,
                               defaultsEvidence(ids) + evidence(keysOnly) + evidence(behindGuard) + evidence(medium) + evidence(guardLines),
                               "Needs a look: debug tools found \(what). Check by hand that they cannot be opened in a release build.")
            verdict.lists = fullLists(ids)
            return verdict
        }
        return pass(rule, "No debug tool found outside a debug guard.")
    }

    // MARK: - Remote feature switches (2.3.1)

    /// A feature or flow switch: an isActive (any parent), a *Enabled / *Active / *_feature flag, a hard
    /// rate wall, a consent screen, an invite-friends reward. Shipped false, the flow is dormant until
    /// the live console turns it on.
    static let switchLeaf = SourceText.regex(#"(?:Enabled|_enabled|Active|_active|Feature|_feature)$|^(?:hardRateWall|hard_rate_wall|consentScreen|consent_screen|inviteFriends|invite_friends)$"#)
    /// A user preference or an infrastructure flag shipped off is a setting, not a flow hidden from
    /// review. Checked on the whole key.
    static let notAFeature = SourceText.regex(#"dark|theme|sound|haptic|vibrat|notification|push|analytics|logging|logger|tracking|crash|debug|cache|ads_?personal"#, .caseInsensitive)

    static func remoteSwitch(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.remoteFeatureSwitch
        let hits = own.hits("hc-hidden-categories", "hc-hidden-consent-switch", "hc-hidden-paywall-switch", "hc-campaign-flow")
        let off = own.defaults {
            shipped($0) && $0.value == "false" && SourceText.matches(switchLeaf, leaf($0.key)) && !SourceText.matches(notAFeature, $0.key)
        }
        let web = own.hits("hc-web-to-app")
        let webNote = web.isEmpty ? "" : " Web-to-app sign-in was found (\(paths(web))): disclose it in the review notes (3.1.3(b))."
        if !hits.isEmpty || !off.isEmpty {
            var seen: Set<String> = []
            let which = (off.map(\.key) + hits.map(\.signal).filter { seen.insert($0).inserted }).prefix(5).joined(separator: ", ")
            return fail(rule, medium: true, defaultsEvidence(off) + evidence(hits),
                        "Needs a look: remote switches can show or hide content, paywalls or flows after review (\(which)). Check by hand what each one turns on and that the reviewer can see it.\(webNote)")
        }
        return pass(rule, "No remote switch that hides content or flows found.\(webNote)", evidence(web))
    }

    // MARK: - Paywall close delay (3.1.2 / 5.6)

    static let closeSecsKey = SourceText.regex(#"^close_?[Ss]ecs$"#)
    static let closeSecsText = SourceText.regex(#"close_?[Ss]ec"#)

    static func closeDelay(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.paywallCloseDelayed
        let timer = own.hits("pw-close-delay-timer")
        let unbounded = own.hits("pw-close-unbounded")
        let seconds = own.defaults { SourceText.matches(closeSecsKey, leaf($0.key)) && shipped($0) && (Double($0.value) ?? 0) > 0 }
        let closeMedium = own.hits("pw-close-hidden-widget", "pw-close-missing", "pw-close-flag")
        let intro = own.hits("pw-intro-overlay")
        let medium = closeMedium + intro
        let files = Set((timer + unbounded + medium).map(\.path))
        // Weak hints (back gesture locked, a tiny X) only join a finding, from a file that already has a close signal.
        let weak = own.hits(.weak, ["pw-back-lock", "pw-tiny-close"]).filter { files.contains($0.path) }
        // With a timer or a closeSecs default found, the deciding lines lead, and an intro-overlay line joins
        // only when it names closeSecs itself.
        let closeAt = intro.filter { SourceText.matches(closeSecsText, $0.quote) }
        let decided = !timer.isEmpty || !unbounded.isEmpty || !seconds.isEmpty
        let proof = decided
            ? defaultsEvidence(seconds) + evidence(timer) + evidence(unbounded) + evidence(closeAt) + evidence(closeMedium) + evidence(weak)
            : evidence(medium) + evidence(weak)
        let readsX = "check that the rendered close (X) reads it: some apps wire the delay and never read the flag"
        if !timer.isEmpty {
            // Armed only when the timer and a shipped delay are both there.
            let armed = !seconds.isEmpty
            let parts = [
                "The paywall waits closeSecs before it sets its close flag (\(paths(timer))); \(readsX).",
                unbounded.isEmpty ? "" : "The schema sets no upper bound.",
                armed ? "The shipped default \(defaultsText(seconds)) delays the X out of the box." : "The live Remote Config value decides how long it waits.",
            ]
            return fail(rule, medium: false, proof, parts.filter { !$0.isEmpty }.joined(separator: " "), armed: armed)
        }
        if !unbounded.isEmpty || !seconds.isEmpty {
            let what = [
                unbounded.isEmpty ? "" : "a closeSecs schema with no upper bound",
                seconds.isEmpty ? "" : "a shipped closeSecs above 0 (\(defaultsText(seconds)))",
            ].filter { !$0.isEmpty }.joined(separator: " and ")
            return fail(rule, medium: true, proof, "Needs a look: check that a rendered close (X) reads closeSecs. The app has \(what), but no timer waiting on it was found.")
        }
        if !medium.isEmpty {
            return fail(rule, medium: true, proof,
                        "Needs a look: the paywall's close button may be hidden, untappable, missing or covered (\(names(medium)) in \(paths(medium))). Check by hand that the X shows and works at once.")
        }
        return pass(rule, "No delayed or hidden paywall close button found.")
    }

    // MARK: - Purchase without a deliberate tap (3.1.2)

    static let touchKey = SourceText.regex(#"^(?:touchAction|smoothOnboardingPress)$"#)

    static func deliberateTap(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.purchaseWithoutDeliberateTap
        // Touch-down: the purchase starts before the finger lifts (onPressIn, onPointerDown, a first-touch
        // button style, or onPressIn={handler} whose handler buys).
        let strong = own.hits("pw-touchdown-purchase", "pw-touchdown-style")
        // Purchase on selection: tapping a product row buys it when packagePaymentTrigger is on.
        let selection = own.hits("pw-selection-purchase")
        // Whether the code acts on the key or only logs it needs reading.
        let medium = own.hits("pw-package-payment-trigger", "pw-touchdown-key")
        // A shipped packagePaymentTrigger of true switches it on; a shipped touchAction or
        // smoothOnboardingPress only joins a code hit.
        let trigger = own.defaults { leaf($0.key) == "packagePaymentTrigger" && shipped($0) && $0.value == "true" }
        let touch = own.defaults { SourceText.matches(touchKey, leaf($0.key)) && shipped($0) && $0.value == "true" }
        if !strong.isEmpty {
            return fail(rule, medium: false, evidence(strong) + defaultsEvidence(trigger + touch) + evidence(selection) + evidence(medium),
                        "A purchase starts on touch-down, before the finger lifts (\(names(strong)) in \(paths(strong))).")
        }
        if !selection.isEmpty {
            // Armed only when a shipped default turns the row purchase on.
            let armed = !trigger.isEmpty
            let state = armed
                ? " The shipped default \(defaultsText(trigger)) turns it on."
                : " No shipped default turns it on: check by hand what the live Remote Config value is."
            return fail(rule, medium: !armed, defaultsEvidence(trigger) + evidence(selection) + evidence(medium),
                        "\(armed ? "P" : "Needs a look: p")urchase on selection: tapping a product row starts the purchase when packagePaymentTrigger is on (\(paths(selection))), with no separate buy button tap.\(state)",
                        armed: armed)
        }
        if !medium.isEmpty || !trigger.isEmpty {
            let values = medium.isEmpty ? trigger : trigger + touch
            var seen: Set<String> = []
            let which = (values.map(\.key) + medium.map(\.signal)).filter { seen.insert($0).inserted }.prefix(4).joined(separator: ", ")
            return fail(rule, medium: true, defaultsEvidence(values) + evidence(medium),
                        "Needs a look: a remote switch can start the purchase on a product-row tap (purchase on selection) or on touch-down (\(which)). Check by hand whether the code acts on it or only logs it.")
        }
        return pass(rule, "No purchase started without a deliberate tap found.")
    }

    // MARK: - Free-trial toggle (3.1.2(c))

    static func trialToggle(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.paywallTrialEmphasis
        let hits = own.hits("pw-trial-toggle", "pw-trial-toggle-state")
        if !hits.isEmpty {
            return fail(rule, medium: false, evidence(hits),
                        "A free-trial toggle or a pre-selected trial is on a purchase screen (\(paths(hits))); Apple rejects this under 3.1.2(c).")
        }
        return pass(rule, "No free-trial toggle found.")
    }

    // MARK: - Store review page without a tap (5.6.1)

    /// A settings or "Rate us" handler: a path segment named so. A `review` segment is not one, and a
    /// `hacky` path never is, nor an app-initiated prompt or popup.
    static let rateWord = SourceText.regex(#"(?:^|[_.-])(?:settings?|preferences?|rate|rating|ratings|feedback|about|help|support)(?:[_.-]|$)"#, .caseInsensitive)
    static let rateCamel = SourceText.regex(#"(?:Settings?|Preferences?|Rate|Rating|Ratings|Feedback|About|Help|Support)(?=[A-Z_.-]|$)"#)
    static let notRateHandler = SourceText.regex(#"hacky|prompt|popup"#, .caseInsensitive)
    static let writeReview = SourceText.regex(#"write-review|viewContentsUserReviews"#)

    static func isRateHandler(_ path: String) -> Bool {
        !SourceText.matches(notRateHandler, path)
            && path.split(separator: "/").contains { SourceText.matches(rateWord, String($0)) || SourceText.matches(rateCamel, String($0)) }
    }

    static func ratingPage(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.ratingPageWithoutAction
        let hacky = own.hits("hc-hacky-review")
        let outside = own.hits("call-store-review-page").filter { !isRateHandler($0.path) }
        let page = outside.filter { SourceText.matches(writeReview, $0.quote) }
        // openStoreListing and the like open the listing, not the form.
        let listing = outside.filter { !page.contains($0) }
        let stars = own.hits("hc-star-gate")
        if !hacky.isEmpty || !page.isEmpty {
            return fail(rule, medium: false, evidence(hacky) + evidence(page) + evidence(stars),
                        "The store's write-review page is opened outside a settings \"Rate us\" handler (\(paths(hacky + page)))\(hacky.isEmpty ? "" : ", behind a remote switch"): people land on it without asking to rate.")
        }
        if !stars.isEmpty || !listing.isEmpty {
            let what = [
                listing.isEmpty ? "" : "the store listing is opened outside a settings or rate handler (\(paths(listing))); check by hand that a person asked for it",
                stars.isEmpty ? "" : "a star-rating screen (\(paths(stars))) may send only 4-5 star ratings to the store; check by hand that every rating gets the same path",
            ].filter { !$0.isEmpty }.joined(separator: "; and ")
            return fail(rule, medium: true, evidence(listing) + evidence(stars), "Needs a look: \(what).")
        }
        return pass(rule, "The store's write-review page is opened only from a settings or rate handler, if at all.")
    }

    // MARK: - Rating prompt in the first session (5.6.3)

    static let onboarding = SourceText.regex(#"onboarding|on[-_]boarding"#, .caseInsensitive)
    static let firstSessionPath = SourceText.regex(#"onboarding|on[-_]boarding|splash|welcome|intro|first[-_]?(?:session|launch|run)|get[-_]?started"#, .caseInsensitive)
    static let stepFile = SourceText.regex(#"step|page|screen|slide"#, .caseInsensitive)
    /// A "help us grow" step: an onboarding step that asks for a rating, wherever its folder is.
    static let helpUs = SourceText.regex(#"help[-_ ]?us[-_ ]?grow"#, .caseInsensitive)

    static func firstSession(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.ratingPromptFirstSession
        let requests = own.hits("call-store-review-request").filter { !isDefinitionLine($0.quote) }
        let sessionChecks = own.hits("rm-session-gate")
        let step = requests.filter { hit in
            let lastTwo = hit.path.split(separator: "/").suffix(2).joined(separator: "/")
            return (SourceText.matches(onboarding, hit.path) && SourceText.matches(stepFile, lastTwo)) || SourceText.matches(helpUs, hit.path)
        }
        let early = requests.filter { hit in
            !step.contains(hit) && (SourceText.matches(firstSessionPath, hit.path) || sessionChecks.contains { $0.path == hit.path })
        }
        let sessionLines = sessionChecks.filter { check in early.contains { $0.path == check.path } }
        if !step.isEmpty {
            return fail(rule, medium: false, evidence(step) + evidence(early) + evidence(sessionLines),
                        "The rating prompt is requested from an onboarding or \"help us grow\" step (\(paths(step))), during the first session.")
        }
        if !early.isEmpty {
            return fail(rule, medium: true, evidence(early) + evidence(sessionLines),
                        "Needs a look: the rating prompt is requested from a first-session path or behind a session-count check (\(paths(early))). Check by hand that it never shows in the first session.")
        }
        return pass(rule, requests.isEmpty ? "No rating prompt request found." : "The rating prompt is not requested from onboarding or behind a first-session check.")
    }

    // MARK: - Credentials in analytics (5.1.2)

    static let credentialWord = SourceText.regex(#"passw|\bpwd\b|secret|api[_-]?key"#, .caseInsensitive)
    static let pushToken = SourceText.regex(#"push|fcm|apns|device[_-]?token|notification"#, .caseInsensitive)

    static func credentials(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.credentialsToThirdParties
        // A push or device token sent with an event is not a sign-in credential.
        let hits = own.hits("hc-credential-event").filter { SourceText.matches(credentialWord, $0.quote) || !SourceText.matches(pushToken, $0.quote) }
        if !hits.isEmpty {
            return fail(rule, medium: false, evidence(hits), "An analytics event's parameters name a password, token or other credential (\(paths(hits))).")
        }
        return pass(rule, "No analytics event carrying a credential found.")
    }

    // MARK: - Needs a look: countdowns, close leading to another paywall

    static let paywallPath = SourceText.regex(#"paywall|premium|subscription|offer|discount|purchase"#, .caseInsensitive)

    static func countdown(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.paywallPriceProminence
        let hits = own.hits("pw-countdown").filter { SourceText.matches(paywallPath, $0.path) }
        if !hits.isEmpty {
            return fail(rule, medium: true, evidence(hits),
                        "Needs a look: a countdown or a fixed discount on a paywall (\(paths(hits))). Check by hand that the offer really ends when the timer says and that the discount is real.")
        }
        return pass(rule, "No countdown or fixed discount found in paywall code; the screen itself is judged elsewhere.")
    }

    static func exitPaywall(_ own: OwnFacts) -> CodeVerdict {
        let rule = RuleID.purchasePromptAfterDecline
        let hits = own.hits("pw-exit-paywall")
        if !hits.isEmpty {
            return fail(rule, medium: true, evidence(hits),
                        "Needs a look: closing a paywall may lead to another paywall or an exit sheet (\(paths(hits))). Check by hand that a closed paywall stays closed.")
        }
        return pass(rule, "No close -> paywall chain found in the code.")
    }
}
