import Foundation

// Crypto, web wrappers, extensions, accounts, kids, gambling, device management, paywall and
// permission copy, AI providers, ratings, login, push, Xcode version, saturated categories and IPv4.

extension SubscriptionChecks {
    /// An IAP API in the app sources, or a detected subscription view.
    static func iapDetected(_ context: ScanContext) -> Bool {
        context.appSourcesContain(iapSignals) || !context.layout.subscriptionView.isEmpty
    }
}

/// Shared helpers for checks that read user-facing copy in String Catalogs and string literals.
enum CopyScan {
    /// A `file:line:` hit whose text starts a comment.
    static var commentHit: some SearchPattern { #/:\d+:\s*(//|/?\*)/# }

    /// Every `*.xcstrings` file in the project, skipping excluded paths.
    static func catalogs(_ context: ScanContext) -> [String] {
        context.files.find(from: ".", type: .file, name: "*.xcstrings")
    }

    /// One catalog's entries in its source language (`sourceLanguage`, else `en`): the key and
    /// its source value, with tabs and line breaks escaped. An entry without a source value uses
    /// its key as the value.
    static func sourceEntries(_ path: String, files: FileIndex) -> [(key: String, value: String)] {
        guard let catalog = StringCatalog.load(path, files: files),
              case .object(let members)? = catalog.json["strings"] else { return [] }
        let source: String
        switch catalog.json["sourceLanguage"] {
        case .string(let value)?: source = value
        default: source = "en"
        }
        var entries: [(key: String, value: String)] = []
        for member in members {
            guard case .object = member.value else { break } // a malformed entry ends the read
            var key = tsvEscape(member.key)
            var value = tsvEscape(member.value["localizations"]?[source]?["stringUnit"]?["value"]?.stringValue ?? "")
            // An empty key is reported with the value in the key's place, so the row keeps one non-empty field.
            if key.isEmpty {
                key = value
                value = ""
            }
            if value.isEmpty { value = key }
            entries.append((key, value))
        }
        return entries
    }

    /// Escapes `\`, tabs and line breaks, so each entry prints on one line.
    static func tsvEscape(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "\\": out += "\\\\"
            case "\t": out += "\\t"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\r\n": out += "\\r\\n"
            default: out.append(character)
            }
        }
        return out
    }

    /// A catalog hit line: `file: "key" = "value"`.
    static func catalogLine(_ file: String, _ entry: (key: String, value: String)) -> String {
        "\(file): \"\(entry.key)\" = \"\(entry.value)\""
    }

    /// The non-empty lines, duplicates dropped, at most `limit` of them.
    static func unique(_ lines: [String], limit: Int) -> [String] {
        var seen: Set<String> = []
        return Array(lines.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(limit))
    }

    /// The file part of a `file:line:text` hit.
    static func fileOf(_ line: String) -> String {
        String(line.prefix { $0 != ":" })
    }

    /// Up to `limit` `file:line:text` hits in the app sources, skipping excluded and comment lines.
    static func literalHits(_ context: ScanContext, _ pattern: any SearchPattern, ignoreCase: Bool = true, excluding: [(any SearchPattern, Bool)] = [], limit: Int = 10) -> [String] {
        var lines: [String] = []
        let exclusions = excluding.map { $0.0.compiled(ignoreCase: $0.1) }
        let comment = commentHit.compiled(ignoreCase: false)
        for hit in SourceSearch.hits(pattern, in: context.appSources(), files: context.files, ignoreCase: ignoreCase, codeOnly: true) {
            let line = hit.formatted
            if exclusions.contains(where: { SourceSearch.matches($0, in: line, ignoreCase: $0.ignoreCase) }) { continue }
            if SourceSearch.matches(comment, in: line) { continue }
            lines.append(line)
            if lines.count == limit { break }
        }
        return lines
    }
}

/// 3.1.5 cryptocurrency wallet / exchange / mining.
struct CryptoWalletMining: PrecheckRule {
    static let id = RuleID.cryptoWalletMining
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory,
              let sdk = context.firstAppSource(matching: #/import Web3|web3swift|Web3Swift|WalletConnect|TrustWalletCore|CoinbaseWalletSDK|SolanaSwift|CryptoMining|coinhive|MoneroMiner/#)
        else { return [] }
        out.warn("3.1.5 Cryptocurrency — a crypto wallet/exchange/mining signal was detected (e.g. \(ScanContext.basename(sdk))); wallets & exchanges have entity and licensing requirements, and on-device mining is not permitted (3.1.5). Verify eligibility.")
        return out.findings
    }
}

/// 4.2 thin WKWebView wrapper.
struct WebviewWrapper: PrecheckRule {
    static let id = RuleID.webviewWrapper
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory, context.appSourcesContain(#/WKWebView/#) else { return [] }
        let swiftCount = context.files.find(from: context.iosDirectory, name: "*.swift").count
        guard swiftCount > 0, swiftCount <= 4 else { return [] }
        out.warn("4.2 Minimum functionality — the app appears to be a WKWebView wrapper with only \(swiftCount) Swift file(s); a thin wrapper around a website is reviewed under 4.2. Add native value, or verify this is a real app rather than a repackaged site.")
        return out.findings
    }
}

/// 4.2.7 remote desktop / host mirroring.
struct RemoteDesktop: PrecheckRule {
    static let id = RuleID.remoteDesktop
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory,
              let signal = context.firstAppSource(matching: #/import libvncclient|LibVNC|VNCClient|RDPSession|RDPKit|RemoteDesktopClient|import FreeRDP|JumpDesktop/#)
        else { return [] }
        out.warn("4.2.7 Remote desktop — a remote-desktop/mirroring signal was detected (e.g. \(ScanContext.basename(signal))); host-mirroring apps must only show/control the owner's host, display host content (not App Store content), and be free or use IAP (4.2.7). Verify.")
        return out.findings
    }
}

/// 4.4.2 Safari extension / content blocker.
struct SafariExtension: PrecheckRule {
    static let id = RuleID.safariExtension
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let candidates = SourceSearch.filesMatching(#/com\.apple\.Safari\.(content-blocker|web-extension|extension)/#, in: context.repoSources(includes: ["Info.plist"]), files: context.files)
        let plist = Layout.pickShallowest(candidates)
        guard !plist.isEmpty else { return [] }
        out.warn("4.4.2 Safari extension — a Safari content-blocker / web extension was detected (\(ScanContext.basename(plist))); it must use the extension APIs as intended, do only what it declares, and not include hidden analytics/ads or track without consent (4.4.2). Verify.")
        return out.findings
    }
}

/// 5.1.1(v) account creation without in-app deletion.
struct AccountNoDelete: PrecheckRule {
    static let id = RuleID.accountNoDelete
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory,
              let signup = context.firstAppSource(matching: #/createUser|signUp|signup|createAccount|registerUser|registerNewUser|Auth\.auth\(\)\.createUser/#)
        else { return [] }
        if context.appSourcesContain(#/delete.?account|account.?deletion|closeAccount|deleteUser|removeAccount|deleteMyAccount/#, ignoreCase: true) {
            out.pass("5.1.1(v) Account deletion — account creation present and an in-app account-deletion path was found")
        } else {
            out.warn("5.1.1(v) Account deletion — account creation was detected (e.g. \(ScanContext.basename(signup))) but no in-app account-deletion path found; apps that support account creation must let users delete their account from within the app (5.1.1(v))")
        }
        return out.findings
    }
}

/// 5.1.4 child audience with third-party ads or analytics.
struct KidsAdsAnalytics: PrecheckRule {
    static let id = RuleID.kidsAdsAnalytics
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasStoreAssets, context.hasIOSDirectory else { return [] }
        let pattern = #/for kids|for children|kids\s?app|für kinder|para niños|pour enfants/#
        let metadata = context.allMetadataFiles().filter { !SourceSearch.isBinary(context.files, $0) }
        guard metadata.contains(where: { SourceSearch.fileContains(pattern, file: $0, files: context.files, ignoreCase: true) }) else { return [] }
        guard let sdk = context.firstAppSource(matching: TrackingSignals.trackingSDK)
            ?? context.firstAppSource(matching: AnalyticsPrivacyInfoMismatch.analyticsSDK)
        else { return [] }
        out.warn("5.1.4 Kids — the metadata targets a child audience and a third-party ads/analytics SDK is linked (e.g. \(ScanContext.basename(sdk))); Kids Category apps may not include third-party advertising or analytics and must offer a parental gate (5.1.4)")
        return out.findings
    }
}

/// 5.3.4 real-money gambling.
struct RealmoneyGambling: PrecheckRule {
    static let id = RuleID.realmoneyGambling
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasStoreAssets else { return [] }
        let pattern = #/real[ -]?money|gambling|casino|sportsbook|sports[ -]?betting|place[ -].*bets|wager(ing)?|roulette.*real/#
        let hits = Array(MetadataHits.sorted(SourceSearch.hits(pattern, in: context.allMetadataFiles(), files: context.files, ignoreCase: true, skipBinary: true)).prefix(10))
        guard let first = hits.first else { return [] }
        out.warn("5.3.4 Gambling — real-money gaming language in metadata; real-money gambling/lotteries need the proper licenses, must be geo-restricted to permitted regions, and must be free on the App Store (5.3.4):", file: first.file, line: first.line)
        out.detail(hits.map(\.formatted).joined(separator: "\n"))
        return out.findings
    }
}

/// 5.5 Mobile Device Management.
struct MDM: PrecheckRule {
    static let id = RuleID.mdm
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory else { return [] }
        var signal = context.firstAppSource(matching: #/import DeviceManagement|MDMConfiguration|ManagedAppConfiguration|com\.apple\.mdm/#) ?? ""
        if signal.isEmpty {
            let plists = SourceSearch.filesMatching(#/com\.apple\.configuration\.managed/#, in: context.repoSources(includes: ["*.plist"]), files: context.files)
            signal = Layout.pickShallowest(plists)
        }
        guard !signal.isEmpty else { return [] }
        out.warn("5.5 MDM — a Mobile Device Management signal was detected (e.g. \(ScanContext.basename(signal))); MDM apps require a commercial enterprise/education entity, may request the MDM capability only for that purpose, and must not sell or use the data for other ends (5.5). Verify eligibility.")
        return out.findings
    }
}

/// 5.1.1(iv) permission-priming CTA copy that steers toward granting.
struct PermissionPrimingCTA: PrecheckRule {
    static let id = RuleID.permissionPrimingCTA
    static let scope = RuleScope.source

    static let steer = #"(please )?(allow|grant|enable|authorize|activate|permit|turn on|give access|(İ|i)zin ver|erişime? izin|etkinleştir|erlauben|zulassen|aktivieren|autoriser|activer|permitir|activar)"#
    static let tail = #"(continue|proceed|next|start|begin|get started|devam( et)?|başla|ileri|fortfahren|weiter|starten|continuer|commencer|continuar|empezar|siguiente)"#
    static let bare = #"^\#(steer) ((access|permissions?|the |your )?(microphone|camera|notifications?|location|photos?|contacts|reminders|calendar|bluetooth|tracking|access)[ ]?)+[[:punct:]]?$"#

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory,
              context.appSourcesContain(#/requestRecordPermission|requestAccess[\s(]|requestAuthorization|requestWhenInUseAuthorization|requestAlwaysAuthorization|AVCaptureDevice\.requestAccess|PHPhotoLibrary\.requestAuthorization/#)
        else { return [] }
        var hits: [String] = []
        let settings = #/settings/#.compiled(ignoreCase: true)
        let steering = SourceSearch.pattern(#"\#(Self.steer)\b[^.!?]{0,24}\b\#(Self.tail)\b"#).compiled(ignoreCase: true)
        let bare = SourceSearch.pattern(Self.bare).compiled(ignoreCase: true)
        for catalog in CopyScan.catalogs(context) {
            for entry in CopyScan.sourceEntries(catalog, files: context.files) {
                if entry.value.unicodeScalars.count > 48 { continue }
                if SourceSearch.matches(settings, in: entry.value, ignoreCase: true) { continue }
                if SourceSearch.matches(steering, in: entry.value, ignoreCase: true)
                    || SourceSearch.matches(bare, in: entry.value, ignoreCase: true) {
                    hits.append(CopyScan.catalogLine(catalog, entry))
                }
            }
        }
        hits += CopyScan.literalHits(context, SourceSearch.pattern(#""\#(Self.steer)[^"]{0,24}\b\#(Self.tail)\b[^"]{0,10}""#), excluding: [(#/settings/#, true)])
        hits = Array(hits.filter { !$0.isEmpty }.prefix(10))
        if let first = hits.first {
            out.warn("5.1.1(iv) Permission priming — CTA copy steers users toward granting a permission (e.g. \"Allow and continue\"); Apple requires neutral wording like \"Continue\" or \"Next\" on custom pre-permission screens (5.1.1(iv)):", file: CopyScan.fileOf(first))
            out.detail(hits.joined(separator: "\n"))
        } else {
            out.pass("5.1.1(iv) Permission priming — permission requests present, no steering CTA copy detected (heuristic; source-language strings only)")
        }
        return out.findings
    }
}

/// 3.1.2 trial-first paywall CTA and free-trial toggle.
struct PaywallTrialEmphasis: PrecheckRule {
    static let id = RuleID.paywallTrialEmphasis
    static let scope = RuleScope.source

    static var trialCTA: some SearchPattern { #/\b(start|begin|continue|claim|activate|redeem|unlock|try|başlat|dene|devam|starten|testen?|essayer|essai|probar|prueba)\b[^.!?"]{0,28}\b(free|(Ü|ü)cretsiz|kostenlos|gratuit(e)?|gratis)\b|\b(free|(Ü|ü)cretsiz|kostenlos|gratuit(e)?|gratis)\b[^.!?"]{0,28}\b(trial|başlat|dene(me)?(yi)?|devam|starten|testen|weiter|essai|continuer|prueba|continuar)\b/# }
    static var priceInCTA: some SearchPattern { #/[$€£¥₺]|[0-9]+[.,][0-9]{2}|/ ?(year|month|week|yr|mo)\b/# }
    static var literal: some SearchPattern { #/"(start|begin|continue|claim|activate|redeem|unlock|try|başlat|dene|devam|starten|testen?|essayer|probar)[^"]{0,28}(free|(Ü|ü)cretsiz|kostenlos|gratuit|gratis)[^"]{0,14}"|"[^"]{0,10}(free|(Ü|ü)cretsiz|kostenlos|gratuit|gratis)[^"]{0,28}(trial|başlat|dene(me)?(yi)?|devam|starten|testen|essai|prueba)[^"]{0,14}"/# }
    static var paywallTrial: some SearchPattern { #/free\s?trial|trial\s?period|ücretsiz\s?dene|essai\s?gratuit/# }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard SubscriptionChecks.iapDetected(context) else { return [] }
        var ctaHits: [String] = []
        let price = Self.priceInCTA.compiled(ignoreCase: true)
        let trial = Self.trialCTA.compiled(ignoreCase: true)
        for catalog in CopyScan.catalogs(context) {
            for entry in CopyScan.sourceEntries(catalog, files: context.files) {
                if entry.value.unicodeScalars.count > 48 { continue }
                if SourceSearch.matches(price, in: entry.value, ignoreCase: true) { continue }
                if SourceSearch.matches(trial, in: entry.value, ignoreCase: true) {
                    ctaHits.append(CopyScan.catalogLine(catalog, entry))
                }
            }
        }
        ctaHits += CopyScan.literalHits(context, Self.literal, excluding: [(Self.priceInCTA, true)])
        ctaHits = Array(ctaHits.filter { !$0.isEmpty }.prefix(10))
        if let first = ctaHits.first {
            out.warn("3.1.2 Paywall trial CTA — purchase button copy emphasizes the free trial over the price (e.g. \"Continue with free trial\"); App Review rejects trial-first CTAs under 3.1.2 — use a neutral CTA (\"Continue\"/\"Subscribe\") with the billed price and renewal term legible next to it:", file: CopyScan.fileOf(first))
            out.detail(ctaHits.joined(separator: "\n"))
        }
        let toggles = CopyScan.unique(context.layout.paywallFiles.filter { file in
            SourceSearch.fileContains(#/Toggle\(|UISwitch/#, file: file, files: context.files, codeOnly: true)
                && SourceSearch.fileContains(Self.paywallTrial, file: file, files: context.files, ignoreCase: true, codeOnly: true)
        }, limit: 5)
        if let first = toggles.first {
            out.warn("3.1.2 Free-trial toggle — a paywall view combines a Toggle with free-trial wording; App Review has been rejecting \"free trial toggle\" paywalls as confusing/misleading (3.1.2). Show one clear price + renewal term instead of a trial switch:", file: first)
            out.detail(toggles.joined(separator: "\n"))
        }
        if ctaHits.isEmpty, toggles.isEmpty {
            out.pass("3.1.2 Paywall trial CTA — IAP present, no trial-emphasized CTA or free-trial-toggle pattern detected (heuristic; source-language strings only)")
        }
        return out.findings
    }
}

/// 2.3.7 pricing or promo language in the app name or subtitle.
struct MetadataPricingLanguage: PrecheckRule {
    static let id = RuleID.metadataPricingLanguage
    static let scope = RuleScope.source

    static var pattern: some SearchPattern { #/\bfree\b|\bgratis\b|\bsale\b|[0-9]+\s?%\s?off|\bdiscount\b|[$€£¥₺]\s?[0-9]|[0-9]+[.,][0-9]{2}\s?(usd|eur|gbp|try|tl)\b/# }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasStoreAssets else { return [] }
        var hits: [String] = []
        for file in context.metadataFiles(["name.txt", "subtitle.txt"]) where context.files.isFile(file) {
            let lines = SourceSearch.hits(Self.pattern, file: file, files: context.files, ignoreCase: true)
                .map(\.formatted)
                .filter { !$0.lowercased().contains("-free") }
            hits += lines.prefix(3)
        }
        hits = Array(hits.prefix(10))
        if let first = hits.first {
            out.warn("2.3.7 Pricing language in app name/subtitle — price or promo wording (\"Free\", \"% off\", a currency amount) in the name or subtitle is a common metadata rejection (2.3.7); prices belong in the price field, not the title:", file: CopyScan.fileOf(first))
            out.detail(hits.joined(separator: "\n"))
        } else {
            out.pass("2.3.7 App name/subtitle — no pricing/promo language detected")
        }
        return out.findings
    }
}

/// 5.1.1(ii) generic or boilerplate purpose strings.
struct GenericPurposeString: PrecheckRule {
    static let id = RuleID.genericPurposeString
    static let scope = RuleScope.source

    static var generic: some SearchPattern { #/^(this |our )?(app|application)?\s*(needs?|requires?|uses?|would like|wants?|is requesting)(\s+to)?(\s+(access|use))?(\s+to)?(\s+(the|your))?\s*(camera|microphone|mic|location|photos?|photo library|gallery|contacts|calendar|reminders|bluetooth|motion|speech recognition|health data|tracking|notifications?)(\s+(access|data|permission|usage))?[.! ]*$/# }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let plist = context.infoPlist
        let info = context.effectiveInfoPlist
        guard info.isAvailable else { return [] }
        var total = 0
        var flagged = 0
        for (key, raw) in info.purposeStrings {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty { continue }
            total += 1
            if value.unicodeScalars.count < 20 {
                out.warn("5.1.1(ii) Purpose string '\(key)' is very short (\"\(value)\") — App Review expects the user-facing reason, e.g. \"…to record voice notes for your entries\"", file: plist)
                flagged += 1
            } else if SourceSearch.matches(Self.generic, in: value, ignoreCase: true) {
                out.warn("5.1.1(ii) Purpose string '\(key)' is boilerplate (\"\(value)\") — it restates the permission without the feature; explain what the user gets (5.1.1(ii))", file: plist)
                flagged += 1
            }
        }
        if total > 0, flagged == 0 {
            out.pass("5.1.1(ii) Purpose strings — \(total) present, none look generic (heuristic)")
        }
        return out.findings
    }
}

/// 5.1.1 third-party AI provider without a consent screen naming it.
struct AIProviderConsent: PrecheckRule {
    static let id = RuleID.aiProviderConsent
    static let scope = RuleScope.source

    static var providers: [(pattern: any SearchPattern, name: String)] {
        [
            (#/api\.openai\.com|import OpenAI|OpenAIKit/#, "OpenAI"),
            (#/api\.anthropic\.com|import Anthropic|AnthropicSwift/#, "Anthropic"),
            (#/generativelanguage\.googleapis\.com|GoogleGenerativeAI|FirebaseVertexAI/#, "Gemini"),
            (#/api\.mistral\.ai/#, "Mistral"),
            (#/openrouter\.ai/#, "OpenRouter"),
            (#/api\.groq\.com/#, "Groq"),
            (#/api\.perplexity\.ai/#, "Perplexity"),
            (#/api\.together\.xyz/#, "Together"),
        ]
    }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory else { return [] }
        var found: (signal: String, name: String)?
        for provider in Self.providers {
            if let hit = context.firstAppSource(matching: provider.pattern) {
                found = (hit, provider.name)
                break
            }
        }
        guard let found else { return [] }
        let (signal, name) = (found.signal, found.name)
        var named = SourceSearch.hits(SourceSearch.pattern(#""[^"]*\#(name)[^"]*""#), in: context.appSources(), files: context.files, ignoreCase: true, codeOnly: true)
            .contains { !$0.formatted.contains("://") }
        if !named {
            named = context.repoSources(includes: ["*.xcstrings"]).contains {
                SourceSearch.fileContains(SourceSearch.pattern(name), file: $0, files: context.files, ignoreCase: true)
            }
        }
        if named {
            out.pass("5.1.1 Third-party AI — \(name) endpoint/SDK present and the provider is named in user-facing strings; verify the consent screen appears before the first data send")
        } else {
            out.warn("5.1.1 Third-party AI — user data appears to be sent to \(name) (\(ScanContext.basename(signal))) but no user-facing string names the provider; since 2026 App Review expects a consent screen naming the AI provider and what data is shared before the first send (5.1.1 / 5.1.2(i))", file: signal)
        }
        return out.findings
    }
}

/// 3.1.2 urgency and scarcity copy on the paywall.
struct PaywallUrgency: PrecheckRule {
    static let id = RuleID.paywallUrgency
    static let scope = RuleScope.source

    /// The copy pattern as source text, so it can also be embedded in the string-literal search.
    static let urgencySource = #"limited[- ]time|only today|today only|last chance|offer ends|expires (in|today|soon)|act now|hurry|final hours|don.?t miss|(S|s)ınırlı süre|(S|s)on şans|bugüne özel|nur heute|letzte chance|dernière chance|offre limitée|última oportunidad|oferta limitada"#
    static var urgency: DynamicPattern { SourceSearch.pattern(urgencySource) }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard SubscriptionChecks.iapDetected(context) else { return [] }
        var hits: [String] = []
        let urgency = Self.urgency.compiled(ignoreCase: true)
        for catalog in CopyScan.catalogs(context) {
            for entry in CopyScan.sourceEntries(catalog, files: context.files)
            where SourceSearch.matches(urgency, in: entry.value, ignoreCase: true) {
                hits.append(CopyScan.catalogLine(catalog, entry))
            }
        }
        hits += CopyScan.literalHits(context, SourceSearch.pattern(#""[^"]*(\#(Self.urgencySource))[^"]*""#))
        hits = CopyScan.unique(hits, limit: 10)
        if let first = hits.first {
            out.warn("3.1.2 Paywall urgency — scarcity/urgency copy near the purchase flow (\"limited time\", \"only today\", a countdown); App Review treats fake purchase pressure as misleading (3.1.2 / 2.3.1). If the offer is real and time-boxed in App Store Connect, keep the copy factual:", file: CopyScan.fileOf(first))
            out.detail(hits.joined(separator: "\n"))
        }
        let timers = CopyScan.unique(context.layout.paywallFiles.filter { file in
            SourceSearch.fileContains(#/Timer\.publish|timeRemaining|countdown|CADisplayLink/#, file: file, files: context.files, codeOnly: true)
                && SourceSearch.fileContains(#/% ?off|discount|sale|indirim|rabatt|réduction|descuento/#, file: file, files: context.files, ignoreCase: true, codeOnly: true)
        }, limit: 5)
        if let first = timers.first {
            out.warn("3.1.2 Paywall countdown — a paywall view combines a countdown timer with discount wording; a timer that resets or pressures the purchase is a rejection risk (3.1.2 / 2.3.1). Verify the deadline is real:", file: first)
            out.detail(timers.joined(separator: "\n"))
        }
        if hits.isEmpty, timers.isEmpty {
            out.pass("3.1.2 Paywall urgency — IAP present, no urgency/scarcity pattern detected (heuristic)")
        }
        return out.findings
    }
}

/// 5.6.1 a rating prompt shown only to people who said they like the app.
struct RatingSentimentFilter: PrecheckRule {
    static let id = RuleID.ratingSentimentFilter
    static let scope = RuleScope.source

    /// The copy pattern as source text, so it can also be embedded in the string-literal search.
    static let sentimentSource = #"(are you |you )?enjoying (the |this )?app|loving (the |this )?app|having a good (time|experience)|uygulamam?ızı beğen|uygulamayı beğen|gefällt (dir|ihnen) die app|vous aimez l.application|te gusta la (app|aplicación)"#
    static var sentimentQuestion: DynamicPattern { SourceSearch.pattern(sentimentSource) }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory, context.appSourcesContain(#/requestReview|SKStoreReviewController|write-review/#) else { return [] }
        var hits: [String] = []
        let question = Self.sentimentQuestion.compiled(ignoreCase: true)
        for catalog in CopyScan.catalogs(context) {
            for entry in CopyScan.sourceEntries(catalog, files: context.files)
            where SourceSearch.matches(question, in: entry.value, ignoreCase: true) {
                hits.append(CopyScan.catalogLine(catalog, entry))
            }
        }
        hits += CopyScan.literalHits(context, SourceSearch.pattern(#""[^"]*(\#(Self.sentimentSource))[^"]*""#))
        hits = CopyScan.unique(hits, limit: 10)
        if let first = hits.first {
            out.warn("5.6.1 Rating sentiment filter — \"Enjoying the app?\"-style copy next to a rating prompt; routing only happy users to the App Store review sheet is rating manipulation under 5.6.1. Show the system prompt without a sentiment pre-filter:", file: CopyScan.fileOf(first))
            out.detail(hits.joined(separator: "\n"))
        } else {
            out.pass("5.6.1 Rating prompt — no sentiment question before the rating prompt detected (heuristic)")
        }
        return out.findings
    }
}

/// 5.1.1(v) login required with no guest path.
struct ForcedLogin: PrecheckRule {
    static let id = RuleID.forcedLogin
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory,
              let login = context.firstAppSource(matching: #/SecureField|UITextContentType\.password|LoginView|SignInView/#)
        else { return [] }
        let skip = #/\"(skip|not now|maybe later|later|continue without|browse as guest|guest( mode)?|misafir|atla|şimdi değil|überspringen|ohne konto|plus tard|passer|omitir|más tarde)|signInAnonymously|continueAsGuest|guestMode|skipLogin|anonymousSession/#
        if context.appSourcesContain(skip, ignoreCase: true) {
            out.pass("5.1.1(v) Login — a skip/guest affordance exists alongside the login UI")
        } else {
            out.warn("5.1.1(v) Forced login — a credential login UI exists (\(ScanContext.basename(login))) but no skip/guest/continue-without-account path was found; requiring login for features that are not account-based is rejected under 5.1.1(v). Add a guest path, or verify every feature genuinely needs the account", file: login)
        }
        return out.findings
    }
}

/// 4.5.4 marketing push without an opt-out, and 4.5.3 Live Activities next to marketing push.
struct PushMarketingOptout: PrecheckRule {
    static let id = RuleID.pushMarketingOptout
    static let scope = RuleScope.source

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory else { return [] }
        let marketing = context.firstAppSource(matching: #/import OneSignal|OneSignal\.|import Braze|BrazeKit|CleverTapSDK|import CleverTap|IterableSDK|import Iterable|AirshipCore|import Airship|MoEngageSDK|import MoEngage/#)
        let registers = context.appSourcesContain(#/registerForRemoteNotifications|UNUserNotificationCenter/#)
        if let marketing, registers {
            if context.appSourcesContain(#/notification(s)?(Enabled|Preferences|Settings|Toggle)|pushEnabled|marketingConsent|promotional.*(opt|toggle)|bildirim ayar/#, ignoreCase: true) {
                out.pass("4.5.4 Marketing push — SDK present and a notification-preferences signal exists; verify promotional pushes are consent-gated")
            } else {
                out.warn("4.5.4 Marketing push — a marketing-push SDK (\(ScanContext.basename(marketing))) registers for notifications but no in-app notification-preferences/opt-out signal was found; promotional push requires explicit consent and a working opt-out (4.5.4)", file: marketing)
            }
        }
        var liveActivity = context.firstAppSource(matching: #/import ActivityKit|ActivityKit\.|Activity<[A-Za-z_]+Attributes>|ActivityAttributes\b/#) ?? ""
        let plist = context.infoPlist
        if liveActivity.isEmpty, PlistText.isTrue(context.effectiveInfoPlist.values["NSSupportsLiveActivities"]) {
            liveActivity = plist
        }
        guard !liveActivity.isEmpty else { return out.findings }
        if let marketing {
            out.warn("4.5.3 Live Activities — ActivityKit/NSSupportsLiveActivities (\(ScanContext.basename(liveActivity))) coexists with a marketing-push SDK (\(ScanContext.basename(marketing))); Live Activities may not be used to spam or send unsolicited promotional updates (4.5.3). Verify every Live Activity (including push-to-start) reflects a user-initiated, time-bound activity", file: liveActivity)
        } else {
            out.pass("4.5.3 Live Activities — ActivityKit/NSSupportsLiveActivities present without a marketing-push SDK; verify Live Activities stay tied to user-initiated activity and never carry promotions (4.5.3)")
        }
        return out.findings
    }
}

/// 2.1 the iOS SDK App Store Connect requires, now or from an announced date (`SDKRequirements`).
/// Which SDK an app is built with is known only from the built app (`DTSDKName`, `DTXcode`), which
/// `artifact-sdk` reads (`--path`), so from source this is not checked. Nothing in the project says
/// which Xcode builds it: `LastUpgradeCheck` changes only when someone accepts Xcode's upgrade
/// prompt, and `objectVersion` / `compatibilityVersion` only set the oldest Xcode that opens the
/// project. What the repository does say is shown as information: the Xcode the project was last
/// upgraded in, when it is already the required or announced one, and the Xcode a `.xcode-version`
/// file, an `eas.json` build image or a CI configuration selects.
struct XcodeSDKRequirement: PrecheckRule {
    static let id = RuleID.xcodeSDKRequirement
    static let scope = RuleScope.source

    /// The highest `LastUpgradeCheck` and the project file it is in.
    static func lastUpgrade(_ files: FileIndex) -> (value: Int, project: String)? {
        var best: (value: Int, project: String)?
        for project in files.find(from: ".", type: .file, name: "project.pbxproj") {
            for line in files.lines(project) ?? [] where line.contains("LastUpgradeCheck") {
                for number in SourceSearch.allMatches(#/[0-9]+/#, in: line) {
                    guard let value = Int(number), value > (best?.value ?? -1) else { continue }
                    best = (value, project.hasPrefix("./") ? String(project.dropFirst(2)) : project)
                }
            }
        }
        return best
    }

    /// "Xcode 27" for 2700, "Xcode 26.4" for 2640.
    static func xcodeName(_ value: Int) -> String {
        let minor = value % 100 / 10
        return "Xcode \(value / 100)" + (minor == 0 ? "" : ".\(minor)")
    }

    /// The Xcode the repository pins: `.xcode-version` (at the root or in ios/), the iOS image of each
    /// `eas.json` build profile, and an Xcode a CI configuration selects. One line each, as written.
    static func pins(_ files: FileIndex) -> [String] {
        var out: [String] = []
        for path in [".xcode-version", "ios/.xcode-version"] {
            if let version = files.text(path)?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty, !version.contains("\n") {
                out.append("\(path) pins Xcode \(version)")
            }
        }
        // eas.json may hold comments and trailing commas.
        if let text = files.text("eas.json").map({ SourceText.stripComments($0, language: .js).replacingOccurrences(of: #",(\s*[}\]])"#, with: "$1", options: .regularExpression) }),
           let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
           let build = json["build"] as? [String: Any] {
            for (profile, value) in build.sorted(by: { $0.key < $1.key }) {
                guard let image = ((value as? [String: Any])?["ios"] as? [String: Any])?["image"] as? String else { continue }
                out.append("eas.json build profile \(profile) uses the image \(image)")
            }
        }
        let fm = FileManager.default
        var ci = ["bitrise.yml", "codemagic.yaml", "codemagic.yml", ".circleci/config.yml", ".gitlab-ci.yml", "fastlane/Fastfile", "ios/fastlane/Fastfile", "azure-pipelines.yml"]
        for folder in [".github/workflows"] {
            let names = (try? fm.contentsOfDirectory(atPath: files.url(for: folder).path)) ?? []
            ci += names.filter { $0.hasSuffix(".yml") || $0.hasSuffix(".yaml") }.sorted().map { folder + "/" + $0 }
        }
        for path in ci {
            guard let text = files.text(path) else { continue }
            var seen: [String] = []
            for line in text.lineSlices() {
                let trimmed = line.drop { $0 == " " || $0 == "\t" }
                if trimmed.hasPrefix("#") { continue }
                let text = String(line), whole = NSRange(location: 0, length: (text as NSString).length)
                for pattern in ciPatterns {
                    guard let match = pattern.firstMatch(in: text, range: whole), match.range(at: 1).location != NSNotFound else { continue }
                    let value = (text as NSString).substring(with: match.range(at: 1))
                    if !seen.contains(value) { seen.append(value) }
                }
            }
            if !seen.isEmpty { out.append("\(path) selects Xcode \(seen.joined(separator: ", "))") }
        }
        return out
    }

    /// How CI configurations name an Xcode: setup-xcode's `xcode-version:`, an `Xcode_16.4.app`
    /// path, a Bitrise `osx-xcode-…` stack, Codemagic's or CircleCI's `xcode:`, and fastlane's
    /// `xcversion` / `xcodes` / `xcode_select`.
    static let ciPatterns: [NSRegularExpression] = [
        #"xcode-version:\s*['"]?([0-9][0-9.]*|latest[-\w]*)"#,
        #"Xcode[_-]([0-9][0-9.]*(?:[-_][A-Za-z0-9]+)?)\.app"#,
        #"stack:\s*['"]?osx-xcode-([0-9][0-9.x]*)"#,
        #"^\s*xcode:\s*['"]?([0-9][0-9.]*|latest|edge)"#,
        #"(?:xcversion|xcodes|xcode_select)\(\s*version:\s*['"]([^'"]+)"#,
    ].map { SourceText.regex($0) }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        let upgrade = Self.lastUpgrade(context.files)
        let pins = Self.pins(context.files)
        guard upgrade != nil || !pins.isEmpty else { return [] }
        let requirements = SDKRequirements.from(context.config).requirements
        var required: [String] = []
        if let current = requirements.inForce(at: context.now) { required.append("the iOS \(current.sdk) SDK (Xcode \(current.sdk)) since \(current.month)") }
        if let next = requirements.upcoming(at: context.now) { required.append("the iOS \(next.sdk) SDK (Xcode \(next.sdk)) from \(next.month)") }
        let minimum = required.isEmpty ? "" : " App Store Connect requires " + required.joined(separator: ", and ") + "."
        var info: [String] = []
        if let upgrade, case .meets = requirements.judge(sdk: upgrade.value / 100, at: context.now) {
            info.append("the project was last upgraded in \(Self.xcodeName(upgrade.value)) (LastUpgradeCheck \(upgrade.value) in \(upgrade.project))")
        }
        info += pins
        out.skip("2.1 Xcode/SDK minimum — not checked: the SDK an app is built with is known only from the built app (DTSDKName, DTXcode); pass it with --path to check it.\(minimum)")
        if !info.isEmpty { out.detail(info.joined(separator: "\n")) }
        return out.findings
    }
}

/// 4.3(b) a category Apple names as saturated.
struct SaturatedCategory: PrecheckRule {
    static let id = RuleID.saturatedCategory
    static let scope = RuleScope.source

    // The word must not touch another letter; both letter cases are spelled out because the
    // pattern is matched case-insensitively.
    static var pattern: some SearchPattern { #/(^|[^A-Za-z])(dating|flashlight|sound effects?|wallpapers?|simple timers?|fortune telling|fortune teller|drinking games?|kama sutra|fart|burp)([^A-Za-z]|$)/# }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasStoreAssets else { return [] }
        var hits: [String] = []
        for file in context.metadataFiles(["name.txt", "subtitle.txt", "keywords.txt"]) where context.files.isFile(file) {
            hits += SourceSearch.hits(Self.pattern, file: file, files: context.files, ignoreCase: true).prefix(2).map(\.formatted)
        }
        hits = Array(hits.prefix(6))
        if let first = hits.first {
            out.warn("4.3 Saturated category — the app name/subtitle/keywords place this in a category Apple names in 4.3(b) (dating, flashlight, sound effects, wallpaper, simple timers, fortune telling, drinking games, kama sutra, fart, burp). Apple will not accept new submissions in these unless they offer a \"meaningfully different or improved experience\", and may remove existing ones. Be ready to say in the review notes what this app does that the incumbents do not:", file: CopyScan.fileOf(first))
            out.detail(hits.joined(separator: "\n"))
        } else {
            out.pass("4.3 Saturated category — no 4.3(b) category term in the app name/subtitle/keywords")
        }
        return out.findings
    }
}

/// 2.5.5 IPv4-only socket APIs and hardcoded IPv4 literals.
struct IPv4Literal: PrecheckRule {
    static let id = RuleID.ipv4Literal
    static let scope = RuleScope.source

    static var api: some SearchPattern { #/(^|[^A-Za-z0-9_])(inet_addr|inet_aton|gethostbyname|sockaddr_in|AF_INET)([^A-Za-z0-9_]|$)/# }
    static var dottedQuad: some SearchPattern { #/(^|[^0-9])[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}([^0-9]|$)/# }

    /// Sorts `file:line:text` hits by file (byte order), then line number, then text.
    static func sortHits(_ lines: [String]) -> [String] {
        func fields(_ line: String) -> (String, Int, String) {
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            let number = parts.count > 1 ? Int(parts[1].prefix { $0.isASCII && $0.isNumber }) ?? 0 : 0
            return (parts[0], number, parts.count > 2 ? parts[2] : "")
        }
        return lines.sorted { lhs, rhs in
            let (lf, ln, lt) = fields(lhs)
            let (rf, rn, rt) = fields(rhs)
            if lf != rf { return lf.utf8.lexicographicallyPrecedes(rf.utf8) }
            if ln != rn { return ln < rn }
            if lt != rt { return lt.utf8.lexicographicallyPrecedes(rt.utf8) }
            return lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
        }
    }

    /// Hardcoded IPv4 addresses in one file, at most one per line and two per file, skipping
    /// comments, version strings and CIDR suffixes.
    static func literals(in path: String, files: FileIndex) -> [String] {
        guard let lines = files.codeLines(path) else { return [] }
        var result: [String] = []
        var previous = ""
        for (index, raw) in lines.enumerated() {
            let line = String(raw)
            let prev = previous
            previous = line
            if SourceSearch.matches(#/^\s*(//|\*|/\*|#)/#, in: line) { continue }
            if line.lowercased().contains("version") || prev.lowercased().contains("version") { continue }
            var rest = Substring(line)
            while let match = SourceSearch.firstMatchRange(#/[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}/#, in: rest) {
                let pre = match.lowerBound > rest.startIndex ? String(rest[rest.index(before: match.lowerBound)]) : ""
                let literal = String(rest[match])
                let post = rest[match.upperBound...]
                rest = post
                if SourceSearch.matches(#/[0-9A-Za-z._]/#, in: pre) { continue }
                if SourceSearch.matches(#/^[0-9A-Za-z._]/#, in: post) { continue }
                if SourceSearch.matches(#/^/[0-9][0-9]?([^0-9]|$)/#, in: post) { continue }
                let octets = literal.split(separator: ".").compactMap { Int($0) }
                if octets.count != 4 || octets.contains(where: { $0 > 255 }) { continue }
                if [0, 127, 255].contains(octets[0]) { continue }
                result.append("\(path):\(index + 1):\(literal)")
                break
            }
            if result.count == 2 { break }
        }
        return result
    }

    func evaluate(_ context: ScanContext) -> [Finding] {
        var out = output(context)
        guard context.hasIOSDirectory else { return [] }
        let apiHits = Self.sortHits(
            SourceSearch.hits(Self.api, in: context.appSources(), files: context.files, skipBinary: true, codeOnly: true)
                .map(\.formatted)
                .filter { !SourceSearch.matches(#/^[^:]+:[0-9]+:\s*(//|\*|/\*|#)/#, in: $0) }
        ).prefix(5)
        let candidates = SourceSearch.filesMatching(Self.dottedQuad, in: context.appSources(includes: ScanContext.sourceIncludes + ["*.plist"]), files: context.files, codeOnly: true)
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            .prefix(50)
        let literalHits = candidates.flatMap { Self.literals(in: $0, files: context.files) }.prefix(5)
        let hits = Self.sortHits(Array(apiHits) + Array(literalHits))
        guard let first = hits.first else {
            out.pass("2.5.5 IPv6-only — no IPv4-only socket API or hardcoded IPv4 literal found")
            return out.findings
        }
        let parts = first.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        let line = parts.count > 1 ? Int(parts[1]) : nil
        out.warn("2.5.5 IPv6-only — \(hits.count) IPv4-only networking signal(s): a legacy BSD socket API (inet_addr / inet_aton / gethostbyname / sockaddr_in / AF_INET) and/or a hardcoded IPv4 literal. App Review tests on an IPv6-only NAT64 network: hostnames are synthesized by DNS64, but an IPv4 literal has nothing to synthesize from and the IPv4 socket API cannot address that network, so the app fails in front of the reviewer. Use hostnames via URLSession / NWConnection (or getaddrinfo with AF_UNSPEC) and verify on a NAT64 network before submitting", file: String(parts[0]), line: line)
        out.detail(hits.joined(separator: "\n"))
        return out.findings
    }
}
