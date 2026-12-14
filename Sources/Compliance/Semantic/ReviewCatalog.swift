import Foundation

/// The semantic review checks: questions the static scan can't judge, answered by a person or a
/// model reading the project, the store listing and screenshots. `number` is the stable order.
public enum ReviewCatalog {
    public static let version = 4

    public static let checks: [ReviewCheck] = [
        ReviewCheck(
            key: "ugc-moderation", number: 1, tier: "A", guideline: "1.2",
            title: "1.2 UGC moderation UI",
            question: "UGC present → is there a real report/block/moderation UI flow, not just keywords in copy?",
            requiresVision: false,
            procedure: "1. Establish UGC scope (posts, comments, chat, uploads, and AI content generation — image/video/text generators count as \"create, generate\" since the October 16, 2026 wording) from feature and runtime evidence. Mark not applicable only when sufficient evidence excludes UGC.\n2. Search Swift for report/block/flag/moderate flows and screens reachable from content; for generators, also look for prompt/output safety filters and a path to report a generated result.\n3. Compare to metadata promises (\"community\", \"share\", \"chat\", \"AI art\", \"generate\").\n4. Flag if UGC exists but moderation is only mentioned in text, not implemented in UI. Call out generators with no safeguard against nonconsensual intimate imagery: Apple treats missing safeguards as a Developer Code of Conduct matter."
        ),
        ReviewCheck(
            key: "health-claims", number: 2, tier: "A", guideline: "1.4.1",
            title: "1.4.1 Health / medical claims",
            question: "Health/medical/wellness claims in metadata or UI without appropriate disclaimers or HealthKit compliance?",
            requiresVision: false,
            procedure: "1. Scan metadata and onboarding for diagnose, treat, cure, clinical, FDA, blood pressure, etc.\n2. If HealthKit present, check disclaimers (\"not a medical device\") where claims exist.\n3. Flag unsubstantiated treatment claims without appropriate health disclaimers."
        ),
        ReviewCheck(
            key: "claims-code", number: 3, tier: "A", guideline: "2.1",
            title: "2.1 Claims ↔ code",
            question: "Metadata/marketing claims match implemented features (AI, offline, ad-block, sync, etc.)?",
            requiresVision: false,
            procedure: "1. Extract feature claims from name, subtitle, description, keywords (AI, ML, offline, block ads, VPN, etc.).\n2. Grep Swift / imports for matching implementation.\n3. Flag prominent metadata claims with no code evidence."
        ),
        ReviewCheck(
            key: "review-notes", number: 4, tier: "B", guideline: "2.1",
            title: "2.1 Review notes / demo account quality",
            question: "App behind a sign-in → App Review demo account / notes **actionable** (credentials, steps, not placeholder)?",
            requiresVision: false,
            procedure: "1. If the app needs a sign-in (`SecureField`, Login/SignIn views) or the `demo-account` check flagged missing demo:\n   read the store assets folder's `metadata/review_demo_account_name.txt`, `metadata/review_demo_account_required.txt`\n   and `metadata/review_notes.txt` (the password is only in `APPLE_REVIEW_DEMO_PASSWORD`; never read it), and\n   `.compliance.json` → `reviewPrepNotes` if set.\n2. Flag empty notes, placeholder credentials (`test`, `demo`, `changeme`, `TBD`), or notes that\n   do not explain how to reach core features (subscription paywall, Screen Time blocking, etc.).\n3. App Review Help (November 2026) adds three concrete expectations; the `review-notes-completeness` check flags their absence,\n   you judge the substance: one working demo account per account type (teacher and student, driver\n   and rider); when subscriptions auto-renew, a second account whose subscription has expired; and\n   every external service the app depends on, AI services included, named in the notes.\n4. If the app is not login-gated and has no account wall, mark not applicable."
        ),
        ReviewCheck(
            key: "beta-language", number: 5, tier: "B", guideline: "2.2",
            title: "2.2 Beta / test language",
            question: "Store-facing copy or UI still says beta / test / preview / work-in-progress?",
            requiresVision: false,
            procedure: "1. Grep store metadata, `release_notes.txt`, and user-visible Swift strings (not code comments) for:\n   `beta`, `testflight`, `test flight`, `preview`, `pre-release`, `work in progress`, `WIP`,\n   `under development`, `not final`, `experimental`.\n2. Exclude legitimate internal keys and developer log strings not shown to users.\n3. Flag any store-facing copy implying the App Store build is unfinished or a beta."
        ),
        ReviewCheck(
            key: "category-fit", number: 6, tier: "A", guideline: "2.3.5",
            title: "2.3.5 Category fit",
            question: "Primary category plausible for app type (game vs utility vs health, etc.)?",
            requiresVision: false,
            procedure: "1. Read primary category if present in the store assets folder (`metadata/primary_category.txt`) or `.compliance.json`.\n2. Infer app type from code (game loop, utility, reader, social).\n3. Flag obvious mismatch (arcade game filed as Productivity)."
        ),
        ReviewCheck(
            key: "preview-consistency", number: 7, tier: "B", guideline: "2.3.4",
            title: "2.3.4 App preview consistency",
            question: "App preview assets present → features shown match the shipped app and metadata?",
            requiresVision: true,
            procedure: "1. Look for app preview assets in the store assets folder (`*.mov` / `*.mp4`).\n2. If no preview assets in-repo, report `needs_review` until the ASC asset inventory establishes whether previews exist.\n3. If previews exist: compare visible features/captions to metadata and Swift UI; flag previews\n   showing features absent from the build."
        ),
        ReviewCheck(
            key: "screenshot-consistency", number: 8, tier: "A", guideline: "2.3.3 / 2.3.1(a)",
            title: "2.3.3 Screenshots vs reality",
            question: "Screenshots show features the app actually ships; no misleading device frames or competitor UI?",
            requiresVision: true,
            procedure: "1. Open ≥1 screenshot per primary locale.\n2. List visible features (tabs, paywall, login, maps, etc.).\n3. Flag screenshots showing features absent from the build or metadata.\n3b. Per device set, count the shots that show the app in use versus title / splash / marketing art:\n   App Review Help requires more than half in use (2 of 3, 3 of 4). Below that is a finding.\n4. For the full structured screenshot vision review (placeholder/empty-state, text overflow,\n   wrong device frame, misleading marketing, metadata mismatch), follow\n   `screenshot-vision-review.md` (sibling file in this same `references/` directory)."
        ),
        ReviewCheck(
            key: "pricing-consistency", number: 9, tier: "A", guideline: "2.3.2 / 3.1.2(c)",
            title: "2.3.2 / 3.1.2(c) Pricing language",
            question: "Pricing/subscription language in metadata matches paywall (free vs paid, trial terms)?",
            requiresVision: false,
            procedure: "1. Compare metadata \"free\", trial, and price claims to paywall/subscription UI strings.\n2. Flag \"completely free\" metadata when IAP/paywall exists without clear disclosure."
        ),
        ReviewCheck(
            key: "review-incentives", number: 10, tier: "B", guideline: "3.2.2(x) / 5.6.3",
            title: "3.2.2(x) / 5.6.3 Incentivized review",
            question: "Incentivized review copy (\"rate 5 stars\", \"review for reward\") in metadata or UI?",
            requiresVision: false,
            procedure: "1. Grep metadata, onboarding, and paywall strings for: `rate us`, `leave a review`, `5 star`,\n   `five star`, `review and get`, `gift card`, `reward for review`, `write a review to unlock`.\n2. Cross-check the `custom-review-prompt` check (custom review prompt) — this review adds semantic context if it passed.\n3. Flag quid-pro-quo review incentives or star-rating manipulation copy."
        ),
        ReviewCheck(
            key: "locale-parity", number: 11, tier: "A", guideline: "2.3",
            title: "2.3 Locale parity (semantic)",
            question: "Cross-locale metadata consistent (feature lists, trial terms, support/privacy URLs, pricing claims)?",
            requiresVision: false,
            procedure: "1. Beyond scan's file-presence check: compare trial terms, feature bullets, and pricing claims across locales.\n2. Flag material omissions (trial mentioned in en-US only, different feature lists)."
        ),
        ReviewCheck(
            key: "external-purchase", number: 12, tier: "A", guideline: "3.1.1",
            title: "3.1.1 External digital purchase",
            question: "Digital goods sold or unlocked via external purchase links (web checkout, Stripe in WebView)?",
            requiresVision: false,
            procedure: "1. Search for external checkout URLs, Stripe/PayPal in WebView, \"subscribe on our website\".\n2. Establish the offering, storefront, distribution and applicable 3.1.1(a)/3.1.3 exception with dated evidence. US links do not universally require entitlements. Missing context is `needs_review`; a payment SDK alone is not a violation."
        ),
        ReviewCheck(
            key: "subscription-disclosure", number: 13, tier: "A", guideline: "3.1.2",
            title: "3.1.2 Disclosure quality",
            question: "Subscription/trial/auto-renew/cancel disclosures are **legible sentences**, not keyword stubs?",
            requiresVision: false,
            procedure: "1. Read paywall disclosure strings (Swift + xcstrings).\n2. Flag if trial/auto-renew/cancel info is a single keyword, lorem, or unreadably dense.\n3. Require human-readable sentences covering trial length, renewal, and cancellation path."
        ),
        ReviewCheck(
            key: "minimum-functionality", number: 14, tier: "A", guideline: "4.2 / 4.2.2",
            title: "4.2 / 4.2.2 Minimum functionality (semantic)",
            question: "App is more than a thin shell: meaningful navigation, native affordances, not a lone WebView brochure?",
            requiresVision: false,
            procedure: "1. Map primary user journeys (launch → core action).\n2. Flag single-screen WebView brochure, template placeholder flows, or no native navigation beyond `min-functionality-nav` minimum."
        ),
        ReviewCheck(
            key: "entitlement-purpose", number: 15, tier: "B", guideline: "2.5.1 / 4.5.3 / 4.5.4",
            title: "2.5.1 / 4.5.3 / 4.5.4 Push / HomeKit abuse",
            question: "Push or HomeKit entitlement → used as intended (no spam-push promises; HomeKit without home UI)?",
            requiresVision: false,
            procedure: "1. Read entitlements and Info.plist for push notifications and HomeKit.\n2. **Push:** if push entitlement present, scan metadata/UI for spam patterns (\"notify every hour\",\n   \"unlimited reminders\") unrelated to user-initiated alerts.\n3. **Live Activities:** if the scan reports `4.5.3 Live Activities` (ActivityKit import or\n   `NSSupportsLiveActivities`), confirm each activity tracks something the user started and is\n   time-bound; flag promotional, re-engagement or push-to-start activities that are not tied to a\n   user action (4.5.3 names Live Activities alongside push and Game Center as Apple Services that\n   may not carry spam or unsolicited messages).\n4. **HomeKit:** if HomeKit framework imported, confirm home-automation UI exists; flag HomeKit\n   import with no home-related features (possible misuse).\n5. If neither push, Live Activities nor HomeKit signals, mark not applicable."
        ),
        ReviewCheck(
            key: "login-parity", number: 16, tier: "A", guideline: "4.8",
            title: "4.8 Sign in with Apple (context)",
            question: "Third-party login present → Sign in with Apple offered, or a documented exempt case (enterprise, existing account, etc.)?",
            requiresVision: false,
            procedure: "1. If Google/Facebook/etc. login exists, confirm `ASAuthorizationAppleID` / Sign in with Apple button.\n2. If absent, assess exempt patterns (enterprise-only, password-only existing users) — flag uncertain cases for human review."
        ),
        ReviewCheck(
            key: "privacy-consistency", number: 17, tier: "A", guideline: "5.1.1(i)",
            title: "5.1.1(i) Privacy policy accuracy",
            question: "Privacy policy text (fetched) matches data collection in code, PrivacyInfo, and App Privacy narrative?",
            requiresVision: false,
            procedure: "1. Fetch privacy URL from primary locale metadata.\n2. Compare policy statements to: PrivacyInfo collected types, tracking domains, location/camera/health SDK usage.\n3. Flag a contradiction only with verified location collection/sharing evidence; a CoreLocation import alone cannot establish collection."
        ),
        ReviewCheck(
            key: "purpose-strings", number: 18, tier: "A", guideline: "5.1.1(ii)",
            title: "5.1.1(ii) Purpose string quality",
            question: "Purpose strings are specific and tied to a visible feature (not empty, generic, or copy-paste)?",
            requiresVision: false,
            procedure: "1. List every `NS*UsageDescription` in Info.plist.\n2. Flag empty, placeholder, or generic strings; flag mismatch with the feature that triggers the prompt."
        ),
        ReviewCheck(
            key: "permission-proportionality", number: 19, tier: "A", guideline: "5.1.1(iii)",
            title: "5.1.1(iii) Data minimization",
            question: "Data/permission requests proportionate to stated app purpose (no obvious over-collection)?",
            requiresVision: false,
            procedure: "1. List sensitive permissions and SDKs.\n2. Compare to app category and metadata promise.\n3. Flag obvious overreach (contacts + photos + location for a calculator)."
        ),
        ReviewCheck(
            key: "permission-denial", number: 20, tier: "A", guideline: "5.1.1(iv)",
            title: "5.1.1(iv) Permission denial UX",
            question: "Permission denial handled gracefully — no infinite re-prompt loops or hard blocks without explanation?",
            requiresVision: false,
            procedure: "1. Trace location/camera/photo/notification permission flows.\n2. Flag forced loops, dead-ends, or dark patterns after denial."
        ),
        ReviewCheck(
            key: "permission-priming", number: 21, tier: "A", guideline: "5.1.1(iv)",
            title: "5.1.1(iv) Permission-priming CTA neutrality",
            question: "Custom pre-permission priming screens use neutral CTA copy (\"Continue\"/\"Next\") — no steering toward Allow/Grant/Enable?",
            requiresVision: false,
            procedure: "1. Find custom pre-permission (\"priming\") screens: views that explain an upcoming permission\n   request and whose button triggers `requestAccess` / `requestAuthorization` /\n   `requestRecordPermission`.\n2. Read the consent CTA copy on those screens (xcstrings source-language values and hardcoded\n   button titles).\n3. Flag steering wording on the gate button — \"Allow …\", \"Grant …\", \"Enable …\", \"Turn on …\" —\n   Apple requires neutral wording like \"Continue\" or \"Next\"; the grant/deny decision belongs to\n   the system alert. Body copy explaining *why* the permission helps is fine; post-denial\n   \"Enable X in Settings\" guidance is Apple's own recommended pattern and is fine.\n4. Cross-check the `permission-priming-cta` check — this review adds semantic judgement the static\n   regex cannot: is the flagged string really on a consent gate, and does the flow stay usable\n   if the user declines (ties into check 20)?"
        ),
        ReviewCheck(
            key: "tracking-consistency", number: 22, tier: "A", guideline: "5.1.2",
            title: "5.1.2 ATT consistency",
            question: "ATT prompt, `NSUserTrackingUsageDescription`, privacy policy tracking section, and ad SDK usage align?",
            requiresVision: false,
            procedure: "1. If ad/attribution SDK or IDFA access: confirm ATT API usage and description text.\n2. Cross-check privacy policy tracking section vs implementation."
        ),
        ReviewCheck(
            key: "health-data-use", number: 23, tier: "A", guideline: "5.1.3",
            title: "5.1.3 HealthKit + ads",
            question: "HealthKit data not used for advertising/marketing; sync paths respect health-data rules?",
            requiresVision: false,
            procedure: "1. If HealthKit imported: search for analytics/ad SDK sending health-derived signals.\n2. Flag health data paths combined with advertising identifiers."
        ),
        ReviewCheck(
            key: "parental-gates", number: 24, tier: "A", guideline: "1.3 / 5.1.4",
            title: "5.1.4 Parental gate",
            question: "Kids-audience signals → parental gate before external links/purchases/account areas?",
            requiresVision: false,
            procedure: "1. If kids metadata or child-audience copy: find parental gate before web/links/IAP/account.\n2. Flag child positioning without age gate UI."
        ),
        ReviewCheck(
            key: "vpn-disclosure", number: 25, tier: "A", guideline: "5.4",
            title: "5.4 VPN disclosure UI",
            question: "VPN/NetworkExtension → on-screen disclosure text visible in UI strings (not only Info.plist)?",
            requiresVision: false,
            procedure: "1. If NetworkExtension/NEVPNManager: search UI strings for data-collection disclosure required at launch/settings.\n2. Flag VPN capability with no user-visible disclosure copy."
        ),
        ReviewCheck(
            key: "brand-use", number: 26, tier: "A", guideline: "5.2.1",
            title: "5.2.1 IP / trademarks",
            question: "Obvious third-party trademark/brand misuse in metadata, assets, or UI copy?",
            requiresVision: false,
            procedure: "1. Scan metadata and visible strings for other companies' brands used as if owned.\n2. Flag likely trademark misuse (not generic descriptive use)."
        ),
        ReviewCheck(
            key: "contest-rules", number: 27, tier: "A", guideline: "5.3.1 / 5.3.2",
            title: "5.3.1 / 5.3.2 Contests",
            question: "Contest/sweepstakes/lottery copy → official rules/eligibility/disclosure present in metadata?",
            requiresVision: false,
            procedure: "1. If sweepstakes/contest/giveaway language: check for rules, eligibility, sponsor, no-purchase-necessary.\n2. Flag contest marketing without rules in metadata or in-app."
        ),
        ReviewCheck(
            key: "developer-identity", number: 28, tier: "A", guideline: "1.5 / 5.6.2",
            title: "1.5 / 5.6.2 Developer identity",
            question: "Developer identity consistent: app name, support URL content, bundle/marketing domain match?",
            requiresVision: false,
            procedure: "1. Fetch support URL; confirm it resolves and shows developer contact or support path.\n2. Compare app name, support domain, and privacy policy domain for consistency.\n3. Flag placeholder support pages or identity mismatch."
        ),
        ReviewCheck(
            key: "rating-manipulation", number: 29, tier: "B", guideline: "5.6.1 / 5.6.3",
            title: "5.6.1 / 5.6.3 Rating/review manipulation",
            question: "Rating/review manipulation dark patterns (withhold features until 5 stars, direct write-review links without `requestReview`)?",
            requiresVision: false,
            procedure: "1. Grep Swift and metadata for: `itms-apps://` write-review URLs, `apps.apple.com/.../write-review`,\n   \"rate 5 stars\", \"only enable after review\", custom star-rating UI tied to App Store review.\n2. Compare to system `requestReview` / `SKStoreReviewController` usage (the `custom-review-prompt` check).\n3. Flag dark patterns that manipulate ratings or bypass Apple's review prompt API."
        ),
        ReviewCheck(
            key: "category-differentiation", number: 30, tier: "B", guideline: "4.3",
            title: "4.3 Differentiation in a saturated category",
            question: "In a category Apple names as saturated (4.3(b)), is the app meaningfully different from the incumbents, and free of 4.3(a) per-variant bundle ids?",
            requiresVision: false,
            procedure: "the `saturated-category` check flags *exposure* — the app name/subtitle/keywords put this in a category Apple names in\n4.3(b). It cannot judge the thing that actually decides the rejection: whether this app offers, in\nApple's words, a \"meaningfully different or improved experience\". That is this check.\n\nRun it when **either** `saturated-category` fired **or** the app is a thin single-purpose utility, whatever its\ncategory. Skip it (report not applicable) for apps with a substantial, differentiated feature set.\n\n1. Read what the app actually does: entry point, main views, the feature set implied by the source —\n   not the description's claims about it.\n2. Compare against what the category's incumbents already do. Name the specific capability, data,\n   integration, or workflow that this app has and a generic member of the category does not.\n3. Check 4.3(a) too: multiple app targets or bundle identifiers that are variants of one app\n   (per-city, per-team, per-school builds) instead of one app with in-app selection. Look at\n   `project.pbxproj` targets and `PRODUCT_BUNDLE_IDENTIFIER` values.\n4. If the honest answer is \"nothing meaningful\", **say so plainly**. This is a judgment call and must\n   be labelled as one — but a vague reassurance here is worse than no check, because 4.3 rejections\n   arrive after the build has already passed everything mechanical.\n5. Recommend stating the differentiator explicitly in the App Review notes when the category is one\n   Apple names.\n\nQuote Apple's 4.3 wording from https://developer.apple.com/app-store/review/guidelines/#4.3 rather than paraphrasing the bar."
        ),
        ReviewCheck(
            key: "design-quality", number: 31, tier: "B", guideline: "4.0",
            title: "4.0 Design minimum standards",
            question: "Would the app pass Apple's minimum design bar: usable iPad / large-text layout, no clipped, overlapping or placeholder UI, no degraded or non-functional screens?",
            requiresVision: true,
            procedure: "Guideline 4.0 is the intro prose of the Design section, and it is Apple's **single most-cited\nremoval reason** (42,252 removals in the 2024 App Store Transparency Report, ahead of every\nnumbered sub-section). It rejects apps that are not \"simple, refined, innovative, and easy to use\"\nor that \"stop working or offer a degraded experience\". No grep can judge that; this check reads\nthe layout code with the reviewer's eyes. Heuristic by nature — report missing runtime or visual evidence as\n`needs_review`; a clean source read alone does not establish design compliance.\n\n1. **iPad and large-text layout.** If `UIDeviceFamily` includes iPad (or the app does not opt\n   out), look for iPad-hostile layouts: hardcoded frame widths, `UIScreen.main.bounds`\n   arithmetic, single-column phone layouts with no `NavigationSplitView` / size-class handling,\n   `.fixedSize()` on user text. Look for `Text` with `.lineLimit(1)` + `.minimumScaleFactor` on\n   copy that grows under Dynamic Type — a common source of clipped labels at accessibility sizes.\n2. **Placeholder and degraded UI.** Views that render \"Coming soon\", \"TODO\", lorem ipsum, empty\n   tabs, or buttons wired to no action (`Button {} label:`, `action: {}`); screens that only show\n   a spinner with no timeout or error state.\n3. **Consistency with screenshots.** Where check 8 found screenshots, the shipped UI should not\n   look obviously less finished than what is marketed (empty states, missing icons).\n4. Flag as `finding` only with a concrete `file:line`; otherwise\n   report `needs_review` unless sufficient\n   evidence supports PASS. Quote Apple's own wording from\n   https://developer.apple.com/app-store/review/guidelines/#4 (the page anchors it as `#4`, not `#4.0`).\n\nWhat this check cannot do: see the running app. iPad rotation, real Dynamic Type rendering and\nactual crashes belong to the simulator runtime checks (`compliance check --simulator-app`), not to a source read."
        ),
        ReviewCheck(
            key: "content-defamatory", number: 32, tier: "C", guideline: "1.1.1",
            title: "1.1.1 content-defamatory",
            question: "Does observed content attack or humiliate a named person or protected group?",
            requiresVision: true,
            evidenceInputs: ["screenshots", "metadata", "source-strings"],
            requiredContext: ["host_screenshots"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown.", "No host vision observation is supplied; text-only inference cannot judge this check."],
            procedure: "1. Read screenshots, metadata, source-strings; record concrete evidence pointers.\n2. Establish the stated applicability and source scope; if unknown or conflicting, emit `skip`.\n3. Does observed content attack or humiliate a named person or protected group?\n4. Inspect the images directly as a host; text-only inference must SKIP.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "content-graphic-violence", number: 33, tier: "C", guideline: "1.1.2",
            title: "1.1.2 content-graphic-violence",
            question: "Does realistic violent imagery conflict with the documented game context and age declaration?",
            requiresVision: true,
            evidenceInputs: ["screenshots", "metadata"],
            requiredContext: ["age_rating", "content_context", "host_screenshots"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown.", "No host vision observation is supplied; text-only inference cannot judge this check."],
            procedure: "1. Read screenshots, metadata; record concrete evidence pointers.\n2. Establish age_rating, content_context; if unknown or conflicting, emit `skip`.\n3. Does realistic violent imagery conflict with the documented game context and age declaration?\n4. Inspect the images directly as a host; text-only inference must SKIP.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "content-weapons", number: 34, tier: "C", guideline: "1.1.3",
            title: "1.1.3 content-weapons",
            question: "Does the observed offering encourage harmful use of weapons or hazardous substances?",
            requiresVision: true,
            evidenceInputs: ["screenshots", "metadata"],
            requiredContext: ["host_screenshots"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown.", "No host vision observation is supplied; text-only inference cannot judge this check."],
            procedure: "1. Read screenshots, metadata; record concrete evidence pointers.\n2. Establish the stated applicability and source scope; if unknown or conflicting, emit `skip`.\n3. Does the observed offering encourage harmful use of weapons or hazardous substances?\n4. Inspect the images directly as a host; text-only inference must SKIP.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "content-sexual", number: 35, tier: "C", guideline: "1.1.4",
            title: "1.1.4 content-sexual",
            question: "Does observed sexual content or the advertised matching purpose warrant a content-policy review?",
            requiresVision: true,
            evidenceInputs: ["screenshots", "metadata"],
            requiredContext: ["host_screenshots"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown.", "No host vision observation is supplied; text-only inference cannot judge this check."],
            procedure: "1. Read screenshots, metadata; record concrete evidence pointers.\n2. Establish the stated applicability and source scope; if unknown or conflicting, emit `skip`.\n3. Does observed sexual content or the advertised matching purpose warrant a content-policy review?\n4. Inspect the images directly as a host; text-only inference must SKIP.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "content-religious", number: 36, tier: "B", guideline: "1.1.5",
            title: "1.1.5 content-religious",
            question: "Does the supplied text contain inflammatory religious targeting or a quotation contradicted by its supplied source?",
            requiresVision: false,
            evidenceInputs: ["metadata", "source-strings"],
            requiredContext: ["quotation_context"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read metadata, source-strings; record concrete evidence pointers.\n2. Establish quotation_context; if unknown or conflicting, emit `skip`.\n3. Does the supplied text contain inflammatory religious targeting or a quotation contradicted by its supplied source?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "content-false-features", number: 37, tier: "B", guideline: "1.1.6",
            title: "1.1.6 content-false-features",
            question: "Does a concrete implementation mismatch support a deceptive capability claim such as fabricated scanning or sensor data?",
            requiresVision: false,
            evidenceInputs: ["metadata", "source-strings", "source"],
            requiredContext: [],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read metadata, source-strings, source; record concrete evidence pointers.\n2. Establish the stated applicability and source scope; if unknown or conflicting, emit `skip`.\n3. Does a concrete implementation mismatch support a deceptive capability claim such as fabricated scanning or sensor data?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "creator-content-boundary", number: 38, tier: "B", guideline: "1.2.1",
            title: "1.2.1 creator-content-boundary",
            question: "Does a creator-content offering mislabel its content or move it outside the described in-app experience?",
            requiresVision: false,
            evidenceInputs: ["metadata", "source"],
            requiredContext: [],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read metadata, source; record concrete evidence pointers.\n2. Establish the stated applicability and source scope; if unknown or conflicting, emit `skip`.\n3. Does a creator-content offering mislabel its content or move it outside the described in-app experience?\n4. Do not infer observed behavior or external facts from source symbols alone. AI-generated creator content is still creator content under the October 16, 2026 wording of 1.2; moderation of it belongs to check 1, not here.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "drug-dosage-source", number: 39, tier: "B", guideline: "1.4.2",
            title: "1.4.2 drug-dosage-source",
            question: "Does a dosage-calculation offering lack the documented institutional source appropriate to its claims?",
            requiresVision: false,
            evidenceInputs: ["metadata", "source-strings"],
            requiredContext: ["publisher_source"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read metadata, source-strings; record concrete evidence pointers.\n2. Establish publisher_source; if unknown or conflicting, emit `skip`.\n3. Does a dosage-calculation offering lack the documented institutional source appropriate to its claims?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "tobacco-vape-drugs", number: 40, tier: "B", guideline: "1.4.3",
            title: "1.4.3 tobacco-vape-drugs",
            question: "Does the supplied offering promote or sell tobacco, vaping goods, or illegal drugs within its documented context?",
            requiresVision: false,
            evidenceInputs: ["metadata", "source-strings", "SDK"],
            requiredContext: ["sales_context"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read metadata, source-strings, SDK; record concrete evidence pointers.\n2. Establish sales_context; if unknown or conflicting, emit `skip`.\n3. Does the supplied offering promote or sell tobacco, vaping goods, or illegal drugs within its documented context?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "dui-checkpoints", number: 41, tier: "B", guideline: "1.4.4",
            title: "1.4.4 dui-checkpoints",
            question: "Does a checkpoint-location feature use a source other than the documented law-enforcement source?",
            requiresVision: false,
            evidenceInputs: ["metadata", "source-strings"],
            requiredContext: ["checkpoint_source"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read metadata, source-strings; record concrete evidence pointers.\n2. Establish checkpoint_source; if unknown or conflicting, emit `skip`.\n3. Does a checkpoint-location feature use a source other than the documented law-enforcement source?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "physical-risk-bets", number: 42, tier: "B", guideline: "1.4.5",
            title: "1.4.5 physical-risk-bets",
            question: "Does the observed challenge or wagering copy encourage actions likely to physically harm participants?",
            requiresVision: false,
            evidenceInputs: ["metadata", "source-strings"],
            requiredContext: [],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read metadata, source-strings; record concrete evidence pointers.\n2. Establish the stated applicability and source scope; if unknown or conflicting, emit `skip`.\n3. Does the observed challenge or wagering copy encourage actions likely to physically harm participants?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "age-rating-consistency", number: 43, tier: "C", guideline: "2.3.6",
            title: "2.3.6 age-rating-consistency",
            question: "Does visible content materially contradict the supplied current age-rating declaration?",
            requiresVision: true,
            evidenceInputs: ["screenshots", "metadata"],
            requiredContext: ["age_rating", "host_screenshots"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown.", "No host vision observation is supplied; text-only inference cannot judge this check."],
            procedure: "1. Read screenshots, metadata; record concrete evidence pointers.\n2. Establish age_rating; if unknown or conflicting, emit `skip`.\n3. Does visible content materially contradict the supplied current age-rating declaration?\n4. Inspect the images directly as a host; text-only inference must SKIP.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "alternate-home-screen", number: 44, tier: "B", guideline: "2.5.8",
            title: "2.5.8 alternate-home-screen",
            question: "Does the product promise to replace the device home screen beyond a clearly described in-app simulation?",
            requiresVision: false,
            evidenceInputs: ["metadata", "source-strings", "source"],
            requiredContext: [],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read metadata, source-strings, source; record concrete evidence pointers.\n2. Establish the stated applicability and source scope; if unknown or conflicting, emit `skip`.\n3. Does the product promise to replace the device home screen beyond a clearly described in-app simulation?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "system-switch-override", number: 45, tier: "B", guideline: "2.5.9",
            title: "2.5.9 system-switch-override",
            question: "Does implemented behavior or user-facing copy override system controls outside the documented app-local context?",
            requiresVision: false,
            evidenceInputs: ["source", "source-strings"],
            requiredContext: [],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read source, source-strings; record concrete evidence pointers.\n2. Establish the stated applicability and source scope; if unknown or conflicting, emit `skip`.\n3. Does implemented behavior or user-facing copy override system controls outside the documented app-local context?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "other-purchase-eligibility", number: 46, tier: "B", guideline: "3.1.3",
            title: "3.1.3 other-purchase-eligibility",
            question: "Does the supplied external-purchase flow contradict the documented offering, storefront, and claimed exception?",
            requiresVision: false,
            evidenceInputs: ["source", "metadata"],
            requiredContext: ["storefront", "purchase_exception", "offering"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read source, metadata; record concrete evidence pointers.\n2. Establish storefront, purchase_exception, offering; if unknown or conflicting, emit `skip`.\n3. Does the supplied external-purchase flow contradict the documented offering, storefront, and claimed exception?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "hardware-specific-content", number: 47, tier: "B", guideline: "3.1.4",
            title: "3.1.4 hardware-specific-content",
            question: "Does a content unlock tied to hardware exceed the documented relationship between the hardware and its function?",
            requiresVision: false,
            evidenceInputs: ["source", "metadata"],
            requiredContext: ["hardware_relationship"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read source, metadata; record concrete evidence pointers.\n2. Establish hardware_relationship; if unknown or conflicting, emit `skip`.\n3. Does a content unlock tied to hardware exceed the documented relationship between the hardware and its function?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "business-model-acceptable", number: 48, tier: "B", guideline: "3.2.1",
            title: "3.2.1 business-model-acceptable",
            question: "Does the documented promotion, gift-card, or wallet model contradict the bounded permitted purpose claimed by the developer?",
            requiresVision: false,
            evidenceInputs: ["metadata", "source"],
            requiredContext: ["business_model"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read metadata, source; record concrete evidence pointers.\n2. Establish business_model; if unknown or conflicting, emit `skip`.\n3. Does the documented promotion, gift-card, or wallet model contradict the bounded permitted purpose claimed by the developer?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "template-app", number: 49, tier: "C", guideline: "4.2.6",
            title: "4.2.6 template-app",
            question: "Do observed template reuse and the supplied ownership relationship support concern about a generic third-party app submission?",
            requiresVision: true,
            evidenceInputs: ["screenshots", "metadata", "source"],
            requiredContext: ["content_owner", "publisher_relationship", "host_screenshots"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown.", "No host vision observation is supplied; text-only inference cannot judge this check."],
            procedure: "1. Read screenshots, metadata, source; record concrete evidence pointers.\n2. Establish content_owner, publisher_relationship; if unknown or conflicting, emit `skip`.\n3. Do observed template reuse and the supplied ownership relationship support concern about a generic third-party app submission?\n4. Inspect the images directly as a host; text-only inference must SKIP.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "apple-rss-usage", number: 50, tier: "B", guideline: "4.5.1",
            title: "4.5.1 apple-rss-usage",
            question: "Does the implementation use an Apple store feed beyond its documented display purpose?",
            requiresVision: false,
            evidenceInputs: ["source", "source-strings"],
            requiredContext: ["feed_purpose"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read source, source-strings; record concrete evidence pointers.\n2. Establish feed_purpose; if unknown or conflicting, emit `skip`.\n3. Does the implementation use an Apple store feed beyond its documented display purpose?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "miniapp-privacy-parity", number: 51, tier: "B", guideline: "4.7.1",
            title: "4.7.1 miniapp-privacy-parity",
            question: "Do documented mini-app data practices contradict the containing app privacy declaration?",
            requiresVision: false,
            evidenceInputs: ["source", "privacy-manifest"],
            requiredContext: ["miniapp_present", "miniapp_data_practices"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read source, privacy-manifest; record concrete evidence pointers.\n2. Establish miniapp_present, miniapp_data_practices; if unknown or conflicting, emit `skip`.\n3. Do documented mini-app data practices contradict the containing app privacy declaration?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "miniapp-data-sharing", number: 52, tier: "B", guideline: "4.7.3",
            title: "4.7.3 miniapp-data-sharing",
            question: "Does a mini-app bridge transfer host permissions or personal data beyond the supplied consent boundary?",
            requiresVision: false,
            evidenceInputs: ["source"],
            requiredContext: ["miniapp_present", "sharing_consent"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read source; record concrete evidence pointers.\n2. Establish miniapp_present, sharing_consent; if unknown or conflicting, emit `skip`.\n3. Does a mini-app bridge transfer host permissions or personal data beyond the supplied consent boundary?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "monetize-builtin-capability", number: 53, tier: "B", guideline: "4.10",
            title: "4.10 monetize-builtin-capability",
            question: "Does the paywall charge solely for access to a built-in device capability rather than a documented added service?",
            requiresVision: false,
            evidenceInputs: ["source-strings", "source"],
            requiredContext: ["paid_feature"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read source-strings, source; record concrete evidence pointers.\n2. Establish paid_feature; if unknown or conflicting, emit `skip`.\n3. Does the paywall charge solely for access to a built-in device capability rather than a documented added service?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "media-download-facilitation", number: 54, tier: "B", guideline: "5.2.3",
            title: "5.2.3 media-download-facilitation",
            question: "Does the offered media-downloading or sharing flow conflict with the documented authorization for third-party content?",
            requiresVision: false,
            evidenceInputs: ["source", "metadata"],
            requiredContext: ["media_authorization"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read source, metadata; record concrete evidence pointers.\n2. Establish media_authorization; if unknown or conflicting, emit `skip`.\n3. Does the offered media-downloading or sharing flow conflict with the documented authorization for third-party content?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "apple-product-confusion", number: 55, tier: "C", guideline: "5.2.5",
            title: "5.2.5 apple-product-confusion",
            question: "Do the observed icon, name, and interface create a concrete misleading resemblance to an Apple product?",
            requiresVision: true,
            evidenceInputs: ["icon", "name", "screenshots"],
            requiredContext: ["host_icon", "host_screenshots"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown.", "No host vision observation is supplied; text-only inference cannot judge this check."],
            procedure: "1. Read icon, name, screenshots; record concrete evidence pointers.\n2. Establish the stated applicability and source scope; if unknown or conflicting, emit `skip`.\n3. Do the observed icon, name, and interface create a concrete misleading resemblance to an Apple product?\n4. Inspect the images directly as a host; text-only inference must SKIP.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS."
        ),
        ReviewCheck(
            key: "iap-for-gambling-credit", number: 56, tier: "B", guideline: "5.3.3",
            title: "5.3.3 iap-for-gambling-credit",
            question: "Does the supplied StoreKit flow sell credits used for documented real-money gambling or lottery participation?",
            requiresVision: false,
            evidenceInputs: ["source", "metadata"],
            requiredContext: ["gambling_context"],
            abstainWhen: ["A required evidence input is missing, truncated, stale, or contradictory.", "Applicability or any required external context is unknown."],
            procedure: "1. Read source, metadata; record concrete evidence pointers.\n2. Establish gambling_context; if unknown or conflicting, emit `skip`.\n3. Does the supplied StoreKit flow sell credits used for documented real-money gambling or lottery participation?\n4. Do not infer observed behavior or external facts from source symbols alone.\n5. Emit a cited advisory FINDING, bounded NO-SIGNAL, or SKIP; never PASS.\n\n---"
        ),
    ]
}
