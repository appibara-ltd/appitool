import Foundation

/// The app framework, from file presence only.
public enum AppFramework: String, Sendable, CaseIterable {
    case reactNative = "rn"
    case flutter
    case kotlinMultiplatform = "kmp"
    case native
}

public struct FrameworkDetection: Sendable, Equatable {
    public let framework: AppFramework
    /// The deciding paths, empty for native.
    public let signals: [String]

    /// Rules (deliberately narrow, so a native app is never misread):
    /// - `rn` (React Native or Expo): `package.json` at the root, or of one of its npm workspaces, lists
    ///   `react-native` or `expo` in dependencies or devDependencies.
    /// - `flutter`: `pubspec.yaml` at the root or in `app/`, with an `ios/Runner.xcodeproj` beside it or
    ///   a `sdk: flutter` dependency.
    /// - `kmp`: an `iosApp/` directory and a Gradle build file or a `.kt` source (depth ≤ 6, outside build/ and node_modules/).
    public static func detect(files: FileIndex) -> FrameworkDetection {
        if let signal = reactNativeSignal(files: files) {
            return FrameworkDetection(framework: .reactNative, signals: [signal])
        }
        for dir in ["", "app/"] where files.isFile(dir + "pubspec.yaml") {
            if files.isDirectory(dir + "ios/Runner.xcodeproj") {
                return FrameworkDetection(framework: .flutter, signals: [dir + "pubspec.yaml", dir + "ios/Runner.xcodeproj"])
            }
            if let text = files.text(dir + "pubspec.yaml"), text.range(of: #"(?m)^\s+sdk:\s*flutter\s*$"#, options: .regularExpression) != nil {
                return FrameworkDetection(framework: .flutter, signals: [dir + "pubspec.yaml (flutter sdk)"])
            }
        }
        if files.isDirectory("iosApp"), hasKotlin(files: files) {
            let second: String
            if files.isFile("build.gradle.kts") {
                second = "build.gradle.kts"
            } else if files.isFile("build.gradle") {
                second = "build.gradle"
            } else {
                second = "*.kt sources"
            }
            return FrameworkDetection(framework: .kotlinMultiplatform, signals: ["iosApp/", second])
        }
        return FrameworkDetection(framework: .native, signals: [])
    }

    static func hasReactNativeDependency(files: FileIndex) -> Bool {
        reactNativeSignal(files: files) != nil
    }

    /// `package.json (react-native dependency)`, `apps/mobile/package.json (expo dependency)`, or nil.
    static func reactNativeSignal(files: FileIndex) -> String? {
        guard let root = packageJSON(files: files, "package.json") else { return nil }
        if let dependency = reactNativeDependency(root) { return "package.json (\(dependency) dependency)" }
        for dir in workspaceDirectories(files: files, root) {
            let path = dir + "/package.json"
            if let json = packageJSON(files: files, path), let dependency = reactNativeDependency(json) {
                return "\(path) (\(dependency) dependency)"
            }
        }
        return nil
    }

    static func packageJSON(files: FileIndex, _ path: String) -> JSONValue? {
        guard files.isFile(path), let text = files.text(path) else { return nil }
        return try? JSONValue.parse(Data(text.utf8))
    }

    static func reactNativeDependency(_ json: JSONValue) -> String? {
        for name in ["react-native", "expo"] {
            for section in ["dependencies", "devDependencies"] {
                if case .object(let members)? = json[section], members.contains(where: { $0.key == name }) { return name }
            }
        }
        return nil
    }

    /// The folders an npm `workspaces` list names (`packages/*` or a plain folder), inside the project.
    static func workspaceDirectories(files: FileIndex, _ json: JSONValue) -> [String] {
        var patterns: [JSONValue] = []
        if case .array(let list)? = json["workspaces"] { patterns = list }
        if case .array(let list)? = json["workspaces"]?["packages"] { patterns = list }
        var out: [String] = []
        for case .string(let raw) in patterns {
            var pattern = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            while pattern.hasSuffix("/") { pattern.removeLast() }
            if pattern.isEmpty || pattern.hasPrefix("!") || pattern.contains("..") || pattern.hasPrefix("/") { continue }
            if pattern.hasSuffix("/*") {
                let base = String(pattern.dropLast(2))
                guard !base.contains("*"), files.isDirectory(base),
                      let names = try? FileManager.default.contentsOfDirectory(atPath: files.url(for: base).path)
                else { continue }
                out += names.filter { !$0.hasPrefix(".") }.sorted().map { base + "/" + $0 }.filter { files.isDirectory($0) }
            } else if !pattern.contains("*") {
                out.append(pattern)
            }
        }
        return out
    }

    static func hasKotlin(files: FileIndex) -> Bool {
        for name in ["build.gradle.kts", "build.gradle", "settings.gradle.kts", "settings.gradle"] where files.isFile(name) {
            return true
        }
        return files.walk(from: ".").contains { item in
            item.depth <= 6
                && globMatch("*.kt", String(item.entry.name))
                && !globMatch("*/build/*", item.printed)
                && !globMatch("*/node_modules/*", item.printed)
        }
    }
}
