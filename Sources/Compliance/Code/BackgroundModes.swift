import Foundation

/// 2.5.4 background modes of a React Native, Expo or Flutter app with an iOS app folder: each value of
/// the release Info.plist's `UIBackgroundModes` must have something that uses it. In these apps the
/// mode is usually used by a package (a push SDK for `remote-notification`, a player for `audio`), not
/// by the app's own Swift, so the source check's Swift-only search reports modes that are in use. A
/// mode counts as used when a package or pod `backgroundModes` in `capabilities.yaml` lists for it is
/// a dependency, when one of its signals hits, or when the app's own Swift or Objective-C calls the
/// API the source check looks for. Modes with none of these to go by are left out.
enum BackgroundModes {
    static let fix = "Declare only the background modes the app uses: remove the others from UIBackgroundModes (in an Expo app, from ios.infoPlist or from the config plugin that adds them). If a mode is used through a package this check does not know, add the package under backgroundModes in capabilities.yaml."

    static func verdict(_ facts: CodeFacts) -> CodeVerdict? {
        let inventory = facts.inventory, deps = facts.deps, rules = facts.rules.backgroundModes
        guard inventory.stack.isCrossPlatform, let app = inventory.iosAppDir, !rules.isEmpty, !deps.backgroundModes.isEmpty else { return nil }
        let plistPath = inventory.infoPlist ?? CodeDeps.join(app, "Info.plist")
        let plistText = inventory.read(plistPath) ?? ""
        let native = nativeSources(inventory)

        var used: [(mode: String, by: [String])] = []
        var unused: [String] = []
        var proof: [CodeEvidence] = []
        for mode in deps.backgroundModes.sorted() {
            let def = rules[mode]
            let pattern = BackgroundModesUnused.usage[mode]
            guard def != nil || pattern != nil else { continue }
            var by: [String] = []
            if let def {
                let packages = Set(def.npm.filter(deps.npm.contains) + def.pub.filter(deps.pub.contains) + def.pods.filter(deps.pods.contains)).sorted()
                by += packages
                proof += CodeChecker.dependencyEvidence(packages, facts)
                let hits = def.signals.flatMap { facts.hits[$0] ?? [] }
                if let first = hits.first { by.append("code in \(first.path)") }
                proof += CodeChecker.evidence(hits)
            }
            if let pattern, let file = native.first(where: { SourceSearch.matches(pattern, in: $0.text) }) {
                by.append("native code in \(file.path)")
                proof.append(CodeEvidence(path: file.path, line: 1, quote: Redact.clip("\(mode) API used in \(file.path)")))
            }
            if by.isEmpty { unused.append(mode) } else { used.append((mode, by)) }
        }
        guard !used.isEmpty || !unused.isEmpty else { return nil }

        let line = CodeDeps.lineOfKey(plistText, "UIBackgroundModes")
        if !unused.isEmpty {
            let declared = CodeEvidence(path: plistPath, line: line, quote: "UIBackgroundModes: " + unused.joined(separator: ", "))
            return CodeVerdict(
                rule: .backgroundModesUnused, status: .fail,
                message: "UIBackgroundModes declares \(unused.joined(separator: ", ")), and no package, pod or code that uses \(unused.count == 1 ? "it" : "them") was found",
                evidence: [declared], fix: fix
            )
        }
        let accounted = used.map { "\($0.mode) (\(CodeChecker.named($0.by)))" }.joined(separator: "; ")
        return CodeVerdict(rule: .backgroundModesUnused, status: .pass,
                           message: "every declared background mode has something that uses it: \(accounted)", evidence: CodeChecker.cap(proof))
    }

    /// The app's own Swift and Objective-C, comments stripped.
    static func nativeSources(_ inventory: CodeInventory) -> [(path: String, text: String)] {
        inventory.files.filter { $0.language == .swift || $0.language == .objc }.compactMap { file in
            inventory.read(file.path).map { (file.path, SourceText.stripComments($0, language: file.language)) }
        }
    }
}
