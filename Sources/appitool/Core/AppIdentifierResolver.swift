import Foundation

/// Resolves app identifiers with one consistent precedence for every command:
/// explicit CLI option → `.env` variable → local project detection (when enabled).
///
/// Flow commands pass `detectFromProject: false` because their presets detect identifiers from the
/// project themselves (scheme- and flavor-aware) and must know whether the value was supplied explicitly.
enum AppIdentifierResolver {
    /// Target platform for Firebase App ID resolution.
    typealias FirebasePlatform = FirebaseCredentialsOptions.Platform

    /// Android package name: `--package-name` → `GOOGLE_PACKAGE_NAME` → `applicationId`/`namespace` from the Android project.
    static func androidPackageName(
        explicit: String?,
        projectRoot: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        detectFromProject: Bool = true
    ) -> String? {
        if let value = CLIValues.trimmedNonEmpty(explicit) { return value }
        if let value = CLIValues.trimmedNonEmpty(EnvLoader.value(for: "GOOGLE_PACKAGE_NAME")) { return value }
        guard detectFromProject else { return nil }
        return CLIValues.trimmedNonEmpty(AndroidTasks.resolvePackageName(in: projectRoot))
    }

    /// iOS bundle identifier: `-b, --bundle-id` → `APPLE_BUNDLE_ID` → main target bundle ID from the Xcode
    /// project in `projectRoot` or its `ios/` folder (the working directory unless a command scans another)
    /// → with no Xcode project, `ios.bundleIdentifier` from the Expo config (`app.config.*`, then `app.json`).
    static func iosBundleId(
        explicit: String?,
        projectRoot: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        detectFromProject: Bool = true
    ) async -> String? {
        if let value = CLIValues.trimmedNonEmpty(explicit) { return value }
        if let value = CLIValues.trimmedNonEmpty(EnvLoader.value(for: "APPLE_BUNDLE_ID")) { return value }
        guard detectFromProject else { return nil }
        if XCodeTasks.hasIosProject(in: projectRoot) {
            return CLIValues.trimmedNonEmpty(try? await XCodeTasks.getIosIdentifiers(workspaceRoot: projectRoot).bundleId)
        }
        switch expoBundleId(in: projectRoot) {
        case .found(let value, _):
            return value
        case .notLiteral(let file, let candidates):
            let found = candidates.isEmpty ? "" : " (found \(candidates.map { "'\($0)'" }.joined(separator: ", ")))"
            Log("🟡 \(file) sets ios.bundleIdentifier by an expression\(found), so the bundle ID was not read from it. Pass one with -b/--bundle-id or set APPLE_BUNDLE_ID.".yellow)
            return nil
        case .none:
            return nil
        }
    }

    /// What an Expo project's config says about `ios.bundleIdentifier`.
    enum ExpoBundleId: Equatable {
        /// A plain string, and the file it came from.
        case found(String, file: String)
        /// The file sets it, but not as one plain string (an environment switch, a variable, a template),
        /// with the distinct bundle-ID-like strings written in those values, for the notice. None is picked.
        case notLiteral(file: String, candidates: [String])
        /// No Expo config, or none that sets it.
        case none
    }

    /// The Expo config files, in the order Expo reads them: `app.config.*` wins over `app.json`, but a
    /// config script that sets no bundle ID leaves `app.json`'s in place.
    static let expoConfigScripts = ["app.config.ts", "app.config.js", "app.config.mjs", "app.config.cjs"]

    /// `ios.bundleIdentifier` from an Expo project with no Xcode project: the config script's when it
    /// sets one, else `app.json`'s (`expo.ios.bundleIdentifier`, or top-level `ios.bundleIdentifier`).
    /// A script is read as text, not run: only a single string literal counts.
    static func expoBundleId(in projectRoot: URL) -> ExpoBundleId {
        for name in expoConfigScripts {
            guard let text = try? String(contentsOf: projectRoot.appendingPathComponent(name), encoding: .utf8) else { continue }
            let values = bundleIdentifierValues(in: stripComments(text))
            guard !values.isEmpty else { break }
            let literals = Set(values.compactMap { $0 })
            if values.allSatisfy({ $0 != nil }), literals.count == 1, let value = literals.first {
                return .found(value, file: name)
            }
            var seen: Set<String> = []
            let candidates = bundleIdentifierCandidates(in: stripComments(text)).filter { seen.insert($0).inserted }
            return .notLiteral(file: name, candidates: candidates)
        }
        let json = projectRoot.appendingPathComponent("app.json")
        if let data = try? Data(contentsOf: json),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let ios = ((object["expo"] as? [String: Any])?["ios"] ?? object["ios"]) as? [String: Any]
            if let value = (ios?["bundleIdentifier"] as? String).flatMap(CLIValues.trimmedNonEmpty) {
                return .found(value, file: "app.json")
            }
        }
        return .none
    }

    /// The quoted strings that look like a bundle ID (letters, digits, dots and hyphens, with a dot)
    /// on the line of each `bundleIdentifier:` value, in order.
    static func bundleIdentifierCandidates(in text: String) -> [String] {
        let key = #/\bbundleIdentifier["']?\s*:/#
        let quoted = #/['"`]([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)['"`]/#
        var out: [String] = []
        for match in text.matches(of: key) {
            let rest = text[match.range.upperBound...]
            let line = rest.prefix { $0 != "\n" }
            out += line.matches(of: quoted).map { String($0.output.1) }
        }
        return out
    }

    /// Each `bundleIdentifier:` value in a config script: the string when it is one plain literal
    /// (`'com.app'`, `"com.app"`, or a backtick string with no `${…}`), else nil.
    static func bundleIdentifierValues(in text: String) -> [String?] {
        let key = #/\bbundleIdentifier["']?\s*:\s*/#
        let literal = #/^(?:'([^'\\\n]*)'|"([^"\\\n]*)"|`([^`$\\]*)`)\s*(?:[,}\n]|$)/#
        var out: [String?] = []
        for match in text.matches(of: key) {
            let rest = text[match.range.upperBound...]
            if let value = rest.firstMatch(of: literal) {
                let string = value.output.1 ?? value.output.2 ?? value.output.3
                out.append(string.map(String.init).flatMap(CLIValues.trimmedNonEmpty))
            } else {
                out.append(nil)
            }
        }
        return out
    }

    /// The script with `//` line comments and `/* */` block comments removed (a `//` inside a string
    /// such as a URL is kept).
    static func stripComments(_ text: String) -> String {
        var out = ""
        var index = text.startIndex
        var quote: Character?
        while index < text.endIndex {
            let char = text[index]
            let next = text.index(after: index)
            if let open = quote {
                out.append(char)
                if char == "\\", next < text.endIndex {
                    out.append(text[next])
                    index = text.index(after: next)
                    continue
                }
                if char == open { quote = nil }
                index = next
                continue
            }
            if char == "'" || char == "\"" || char == "`" {
                quote = char
            } else if char == "/", next < text.endIndex, text[next] == "/" {
                index = text[index...].firstIndex(of: "\n") ?? text.endIndex
                continue
            } else if char == "/", next < text.endIndex, text[next] == "*" {
                let body = text.index(after: next)
                index = text[body...].range(of: "*/")?.upperBound ?? text.endIndex
                continue
            }
            out.append(char)
            index = next
        }
        return out
    }

    /// Firebase App ID: `--firebase-app-id` → `FIREBASE_IOS_APP_ID` / `FIREBASE_ANDROID_APP_ID`
    /// (both, iOS first, when `platform` is `nil`).
    static func firebaseAppId(explicit: String?, platform: FirebasePlatform?) -> String? {
        if let value = CLIValues.trimmedNonEmpty(explicit) { return value }
        let iosAppId = { CLIValues.trimmedNonEmpty(EnvLoader.value(for: "FIREBASE_IOS_APP_ID")) }
        let androidAppId = { CLIValues.trimmedNonEmpty(EnvLoader.value(for: "FIREBASE_ANDROID_APP_ID")) }
        switch platform {
        case .ios: return iosAppId()
        case .android: return androidAppId()
        case nil: return iosAppId() ?? androidAppId()
        }
    }
}
