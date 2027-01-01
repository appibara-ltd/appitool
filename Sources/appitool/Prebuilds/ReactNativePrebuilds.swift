import Foundation
import PathKit
import XcodeProj

/// Compiler versions. A library is only reused with the ones that compiled it.
struct PrebuildToolchain: Sendable {
    var inputs: [FingerprintInput]

    /// `xcrun swiftc`, not `swift`: a separately installed Swift isn't the one Xcode compiles with.
    static func ios() async throws -> PrebuildToolchain {
        let settings = try await settings()
        return PrebuildToolchain(inputs: [
            try await version("Xcode", "xcodebuild", ["-version"]),
            try await version("Swift", "xcrun", ["swiftc", "--version"]),
        ] + (settings.map { [$0] } ?? []))
    }

    /// Xcode applies this file to everything it compiles, also to packages.
    private static func settings() async throws -> FingerprintInput? {
        let output = try await ProcessRunner.run("/bin/sh", arguments: ["-c", #"printf %s "$XCODE_XCCONFIG_FILE""#])
        return output.stdout.isEmpty ? nil : settings(URL(fileURLWithPath: output.stdout))
    }

    static func settings(_ file: URL) -> FingerprintInput {
        var open = [file], seen: Set<String> = [], texts: [String] = []
        while let next = open.popLast()?.standardizedFileURL {
            guard seen.insert(next.path).inserted, let text = try? String(contentsOf: next, encoding: .utf8) else { continue }
            texts.append(text)
            for match in text.matches(of: #/(?m)^\s*#include\??\s*"([^"\n]+)"/#) {
                open.append(URL(fileURLWithPath: String(match.1), relativeTo: next.deletingLastPathComponent()))
            }
        }
        return FingerprintInput(label: "XCODE_XCCONFIG_FILE", digest: DigestBuilder.digest(texts.joined(separator: "\n")))
    }

    /// The Java that `gradlew` picks.
    static func android() async throws -> PrebuildToolchain {
        PrebuildToolchain(inputs: [
            try await version("Java", "/bin/sh", ["-c", #""${JAVA_HOME:+$JAVA_HOME/bin/}java" -version"#]),
        ])
    }

    private static func version(_ label: String, _ tool: String, _ arguments: [String]) async throws -> FingerprintInput {
        let output = try? await ProcessRunner.run(tool, arguments: arguments, combineOutput: true)
        guard let output, output.isSuccess else {
            throw CommandError("Could not read the \(label) version (\(tool) failed).", hint: "Check that \(label) is installed.")
        }
        return FingerprintInput(
            label: label, digest: DigestBuilder.digest(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        )
    }
}

/// Finds the native libraries of a React Native project and what each one is compiled from. Changes nothing.
struct ReactNativePrebuilds {
    /// A library as React Native's autolinking finds it.
    struct Library: Equatable, Sendable {
        let name: String
        let folder: URL
        var pod: String?
        var isAndroid: Bool
    }

    /// Raise it when appitool compiles libraries in another way.
    static let recipeVersion = 1

    let root: URL
    let packages: NodePackages
    let reactNative: NodePackage
    var userHome = FileManager.default.homeDirectoryForCurrentUser

    /// `nil` when the project has no installed React Native.
    init?(root: URL) {
        packages = NodePackages(root: root)
        self.root = packages.root
        guard let found = packages.find("react-native") else { return nil }
        reactNative = found
    }

    // MARK: - Libraries

    func libraries() async throws -> [Library] {
        let cli = reactNative.folder.appendingPathComponent("cli.js").path
        let output = try await ProcessRunner.run(
            "node", arguments: [cli, "config"], workingDirectory: root.path, outputLimit: 100 * 1024 * 1024
        )
        guard output.isSuccess else {
            throw CommandError(
                "React Native couldn't list the libraries of the project: \(output.stderr.suffix(500))",
                hint: "Run 'npx react-native config' in the project to see the problem."
            )
        }
        return try Self.parseConfig(output.stdout)
    }

    static func parseConfig(_ text: String) throws -> [Library] {
        struct Config: Decodable {
            struct Dependency: Decodable {
                struct Platforms: Decodable {
                    struct IOS: Decodable { let podspecPath: String }
                    struct Android: Decodable {}
                    let ios: IOS?
                    let android: Android?
                }
                let root: String
                let platforms: Platforms
            }
            let dependencies: [String: Dependency]
        }
        // Tools may print lines before the JSON.
        guard let start = text.firstIndex(of: "{"),
              let config = try? JSONDecoder().decode(Config.self, from: Data(text[start...].utf8))
        else { throw CommandError("React Native's list of libraries can't be read.") }
        return config.dependencies.map { name, dependency in
            Library(
                name: name,
                folder: URL(fileURLWithPath: dependency.root),
                pod: dependency.platforms.ios.map {
                    URL(fileURLWithPath: $0.podspecPath).deletingPathExtension().lastPathComponent
                },
                isAndroid: dependency.platforms.android != nil
            )
        }.sorted { $0.name < $1.name }
    }

    // MARK: - Units

    func units(
        _ platform: PrebuildPlatform, libraries: [Library], toolchain: PrebuildToolchain, variant: PrebuildVariant,
        exclude: Set<String> = []
    ) async throws -> [PrebuildUnit] {
        let native = libraries.filter { platform == .ios ? $0.pod != nil : $0.isAndroid }
        let names = Set(native.map(\.name))
        if let unknown = exclude.subtracting(libraries.map(\.name)).sorted().first {
            throw CommandError("--exclude names '\(unknown)', which isn't a native library of this project.")
        }
        let podfileLock = platform == .ios ? try readPodfileLock() : nil
        let shared = try shared(platform, toolchain: toolchain, variant: variant)
        let androidFlavors = platform == .android ? try flavors(variant) : nil
        let denied = try deniedByProject(platform, native: native.map(\.name))

        // By every name a build file can use.
        var byName: [String: Library] = [:]
        for library in native {
            for name in [library.name, PrebuildFingerprint.id(ofPackage: library.name), library.pod].compactMap({ $0 }) {
                byName[name] = library
            }
        }

        var resolved: [String: NodePackage] = [:]
        var skipReasons: [String: String] = [:]
        var withFlavors: Set<String> = []
        for library in native {
            guard let package = packages.package(at: library.folder) else {
                throw CommandError("\(library.name) has no readable package.json in \(library.folder.path).", hint: "Install the packages again.")
            }
            resolved[library.name] = package
            if exclude.contains(library.name) {
                skipReasons[library.name] = "excluded with --exclude"
            } else if let reason = PrebuildRules.skipReason(package: library.name, platform: platform, variant: variant) {
                skipReasons[library.name] = reason
            } else if let reason = denied[library.name] {
                skipReasons[library.name] = reason
            } else if let file = configurationReader(package, platform: platform) {
                skipReasons[library.name] = "\(file) reads the app's app.json"
            } else if platform == .ios, !packages.files(of: package).contains(where: PackageFiles.isAppleSource) {
                skipReasons[library.name] = "it has nothing to compile on iOS"
            } else if let pods = podfileLock?.pods(in: library.folder, ios: root.appendingPathComponent("ios")), pods.count > 1 {
                // rnrepo would put the one file in place of each of them.
                skipReasons[library.name] = "the app uses several pods of it: \(pods.joined(separator: ", "))"
            }
            if let androidFlavors, androidFlavors.areInAllLibraries || hasFlavors(package) {
                withFlavors.insert(library.name)
                if variant.flavor == nil, skipReasons[library.name] == nil {
                    skipReasons[library.name] = "it has flavors, so it needs --flavor"
                }
            }
        }

        // Which packages and pods each library is compiled with, also indirectly.
        var needsByFolder: [String: Set<String>] = [:]
        func needs(_ package: NodePackage) -> Set<String> {
            if let known = needsByFolder[package.folder.path] { return known }
            var result = Set(package.dependencies)
            for path in packages.files(of: package) where PackageFiles.isBuildFile(path) {
                let code = PackageFiles.code(package.folder.appendingPathComponent(path))
                result.formUnion(code.matches(of: /(?:@[\w.\-]+\/)?\w[\w.\-]*/).map { String($0.output) })
            }
            needsByFolder[package.folder.path] = result
            return result
        }

        struct FolderFiles: Hashable { let folder: URL; let files: [String] }
        struct Closure { var packages: [String: (label: String, package: NodePackage)] = [:]; var pods: Set<String> = [] }
        func closure(of library: Library) -> Closure {
            var result = Closure()
            func addPod(_ name: String) {
                guard let podfileLock, podfileLock.external.contains(name), result.pods.insert(name).inserted else { return }
                podfileLock.pods[name]?.needs.forEach(addPod)
            }
            func add(_ package: NodePackage, label: String, pod: String?) {
                guard result.packages[package.folder.path] == nil else { return }
                result.packages[package.folder.path] = (label, package)
                for name in needs(package).union(pod.flatMap { podfileLock?.pods[$0]?.needs } ?? []) where !Self.isReactNative(name) {
                    if let other = byName[name], let found = resolved[other.name] {
                        add(found, label: other.name, pod: other.pod)
                    } else if let found = packages.find(name, from: package.folder), packages.isNative(found) {
                        add(found, label: found.name, pod: nil)
                    }
                    addPod(name)
                }
            }
            if let package = resolved[library.name] { add(package, label: library.name, pod: library.pod) }
            return result
        }
        let closures = Dictionary(uniqueKeysWithValues: native.map { ($0.name, closure(of: $0)) })

        // Only files of libraries that can be prebuilt are read.
        let folders = Set(closures.filter { skipReasons[$0.key] == nil }.values.flatMap { $0.packages.values.map(\.package) }
            .map { FolderFiles(folder: $0.folder, files: packages.files(of: $0)) })
        let digests = try await withThrowingTaskGroup(of: (String, String).self) { group in
            for item in folders { group.addTask { (item.folder.path, try PackageFiles.digest(item.folder, files: item.files)) } }
            return try await group.reduce(into: [String: String]()) { $0[$1.0] = $1.1 }
        }

        return native.map { library in
            let closure = closures[library.name] ?? Closure()
            var inputs = shared
            for (path, entry) in closure.packages {
                // A library compiled with the app is linked in another way by those that need it.
                let isWithApp = names.contains(entry.label) && skipReasons[entry.label] != nil
                inputs.append(FingerprintInput(
                    label: entry.label,
                    digest: DigestBuilder.digest(entry.package.version, digests[path] ?? "", isWithApp ? "app" : ""),
                    version: entry.package.version
                ))
            }
            if let androidFlavors, closure.packages.values.contains(where: { withFlavors.contains($0.label) }) {
                inputs.append(FingerprintInput(label: FingerprintInput.flavor, digest: androidFlavors.digest))
            }
            for name in closure.pods {
                let version = podfileLock?.pods[name]?.version ?? ""
                inputs.append(FingerprintInput(
                    label: "pod \(name)", digest: DigestBuilder.digest(version, podfileLock?.checksums[name] ?? ""), version: version
                ))
            }
            return PrebuildUnit(
                name: library.name,
                version: resolved[library.name]?.version ?? "0.0.0",
                inputs: inputs.sorted { ($0.label, $0.digest) < ($1.label, $1.digest) },
                skipReason: skipReasons[library.name]
            )
        }
    }

    /// React Native's own packages have its version, so its version and their patches stand for all of them.
    private static func isReactNative(_ name: String) -> Bool {
        name == "react-native" || name.hasPrefix("@react-native/")
    }

    private func configurationReader(_ package: NodePackage, platform: PrebuildPlatform) -> String? {
        packages.files(of: package).first { path in
            let belongs = platform == .ios
                ? path.hasSuffix(".podspec") || path.hasSuffix(".rb")
                : path.hasSuffix(".gradle") || path.hasSuffix(".gradle.kts")
            return belongs && PrebuildRules.readsAppConfiguration(PackageFiles.code(package.folder.appendingPathComponent(path)))
        }
    }

    private func readPodfileLock() throws -> PodfileLock {
        let file = root.appendingPathComponent("ios/Podfile.lock")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw CommandError("ios/Podfile.lock not found.", hint: "Run 'pod install' first: it lists the pods each library is compiled with.")
        }
        return PodfileLock(text)
    }

    /// Libraries the project itself compiles with the app: on its denyList, or not on its allowList.
    private func deniedByProject(_ platform: PrebuildPlatform, native: [String]) throws -> [String: String] {
        let config = try RnrepoConfig(root: root)
        if let allowed = config.list(.allow, platform) {
            return Dictionary(uniqueKeysWithValues: native.filter { !allowed.contains($0) }
                .map { ($0, "not on the allowList of \(RnrepoConfig.fileName)") })
        }
        return Dictionary(uniqueKeysWithValues: Set(config.list(.deny, platform) ?? [])
            .map { ($0, "on the denyList of \(RnrepoConfig.fileName)") })
    }

    // MARK: - Shared inputs

    /// What all libraries of a platform are compiled with.
    private func shared(_ platform: PrebuildPlatform, toolchain: PrebuildToolchain, variant: PrebuildVariant) throws -> [FingerprintInput] {
        var inputs = toolchain.inputs
        inputs.append(FingerprintInput(label: "way of compiling", digest: "\(platform.rawValue) \(Self.recipeVersion)"))
        // Its name, too: the Podfile and Gradle files can treat each one differently.
        inputs.append(FingerprintInput(label: FingerprintInput.configuration, digest: variant.configuration))
        inputs.append(FingerprintInput(
            label: "react-native", digest: DigestBuilder.digest(reactNative.version), version: reactNative.version
        ))
        inputs += try reactNativePatches()
        inputs.append(try packageSettings())
        switch platform {
        case .ios:
            let podfile = try Data(contentsOf: root.appendingPathComponent("ios/Podfile"))
            inputs.append(FingerprintInput(label: "ios/Podfile", digest: Self.digest(podfile)))
            inputs.append(FingerprintInput(label: "Xcode project settings", digest: try xcodeSettings(variant.configuration)))
        case .android:
            inputs += try androidFiles()
            if variant.hasOwnBuildType {
                inputs.append(FingerprintInput(label: "variants of the app", digest: DigestBuilder.digest(try variantRules())))
            }
        }
        return inputs
    }

    private static func digest(_ data: Data) -> String {
        var builder = DigestBuilder()
        builder.add(data)
        return builder.finish()
    }

    /// Patches of React Native's own packages: those of patch-package, Yarn, pnpm and Bun.
    private func reactNativePatches() throws -> [FingerprintInput] {
        try ["patches", ".yarn/patches"].flatMap { folder -> [FingerprintInput] in
            let url = root.appendingPathComponent(folder)
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }
            return try PackageFiles.list(url).filter { path in
                let name = path.replacing(/%2F/.ignoresCase(), with: "/").replacingOccurrences(of: "__", with: "/")
                return name.contains(/^@?react-native[@+\/]/) && !name.contains(/^react-native\//)
            }.map {
                FingerprintInput(label: "\(folder)/\($0)", digest: Self.digest(try Data(contentsOf: url.appendingPathComponent($0))))
            }
        }
    }

    /// Libraries that rnrepo's server may supply. It finds them by name and version, and compiled them without patches.
    /// So those with a patch, or compiled with a patched one, come from their source.
    func serverCandidates(_ units: [PrebuildUnit]) -> Set<String> {
        let patches = patchNames()
        func isPatched(_ library: String) -> Bool { patches.contains { Self.isPatch($0, of: library) } }
        return Set(units.filter { unit in
            unit.skipReason == nil && !isPatched(unit.name) && !unit.inputs.contains { $0.version != nil && isPatched($0.label) }
        }.map(\.name))
    }

    /// Whether a patch file or an entry in the project's settings is for the library. Each package manager writes
    /// `@scope/name` in another way.
    static func isPatch(_ patch: String, of library: String) -> Bool {
        let patch = patch.replacing(/%2F/.ignoresCase(), with: "/")
        return ["/", "+", "__", "-"].contains { separator in
            let name = library.replacingOccurrences(of: "/", with: separator)
            // The third is patch-package's name for a package inside another one.
            return patch == name || ["@", "+", "-npm-"].contains { patch.hasPrefix(name + $0) } || patch.contains("++\(name)+")
        }
    }

    /// Names of the patch files, and the packages for which the project names a patch.
    private func patchNames() -> [String] {
        let packagesRoot = URL(fileURLWithPath: reactNative.folder.path.components(separatedBy: "/node_modules/")[0])
        return Set([root, packagesRoot]).flatMap { root -> [String] in
            let files = ["patches", ".yarn/patches"].flatMap { folder in
                let url = root.appendingPathComponent(folder)
                // Bun and patch-package keep the scope in the file name, others in a folder.
                return PackageFiles.list(url).flatMap { [$0, URL(fileURLWithPath: $0).lastPathComponent] }
            }
            let data = (try? Data(contentsOf: root.appendingPathComponent("package.json"))) ?? Data()
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let patched = [json, json["pnpm"] as? [String: Any] ?? [:]].flatMap { Array(($0["patchedDependencies"] as? [String: Any] ?? [:]).keys) }
            let resolved = ["resolutions", "dependencies"].flatMap { key in
                (json[key] as? [String: String] ?? [:]).filter { $0.value.hasPrefix("patch:") }.map(\.key)
            }
            // pnpm: `patchedDependencies:` with one line for each package.
            let workspace = (try? String(contentsOf: root.appendingPathComponent("pnpm-workspace.yaml"), encoding: .utf8)) ?? ""
            let lines = workspace.components(separatedBy: "\n").drop { !$0.hasPrefix("patchedDependencies:") }.dropFirst()
                .prefix { $0.isEmpty || $0.hasPrefix(" ") || $0.hasPrefix("#") }
                .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
                .map { $0.replacing(/['"]?:\s.*$/, with: "") }
            return files + patched + resolved + lines
        }
    }

    /// The fields of `package.json` a library's build can read, without those that say nothing about compiling.
    private func packageSettings() throws -> FingerprintInput {
        let ignored: Set<String> = [
            "name", "version", "private", "type", "engines", "scripts", "description", "author", "contributors", "license",
            "repository", "homepage", "bugs", "keywords", "main", "files", "packageManager", "dependencies", "devDependencies",
            "peerDependencies", "optionalDependencies", "overrides", "resolutions", "pnpm", "workspaces", "allowScripts",
            "trustedDependencies", "patchedDependencies",
        ]
        let data = try Data(contentsOf: root.appendingPathComponent("package.json"))
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CommandError("package.json isn't valid JSON.")
        }
        let settings = try JSONSerialization.data(
            withJSONObject: json.filter { !ignored.contains($0.key) }, options: [.sortedKeys, .withoutEscapingSlashes]
        )
        return FingerprintInput(label: "package.json", digest: Self.digest(settings))
    }

    /// Settings of the project and its targets. `flow` writes versions and signing into them, so those stay out.
    private func xcodeSettings(_ configurationName: String) throws -> String {
        let path = try XCodeTasks.resolveProjectPath(in: root.appendingPathComponent("ios"))
        let project = try XCodeTasks.loadXcodeProj(at: Path(path)).pbxproj
        let lists = project.projects.map { ("project", $0.buildConfigurationList) }
            + project.nativeTargets.map { ("target \($0.name)", $0.buildConfigurationList) }
        var lines: [String] = []
        for (owner, list) in lists {
            for configuration in list?.buildConfigurations ?? [] where configuration.name == configurationName {
                for (key, value) in configuration.buildSettings where !Self.isAppSetting(key) {
                    // `pod install` turns texts into lists, and adds ones that change nothing.
                    let parts = switch value {
                    case let .string(text): [text]
                    case let .array(items): items
                    }
                    let words = parts.flatMap { $0.split(whereSeparator: \.isWhitespace) }.joined(separator: " ")
                    if words != "$(inherited)" { lines.append(DigestBuilder.digest(owner, key, words)) }
                }
            }
        }
        return DigestBuilder.digest(lines.sorted().joined())
    }

    static func isAppSetting(_ key: String) -> Bool {
        let name = key.prefix { $0 != "[" }
        return [
            "MARKETING_VERSION", "CURRENT_PROJECT_VERSION", "PRODUCT_BUNDLE_IDENTIFIER", "PRODUCT_NAME", "DEVELOPMENT_TEAM",
            "INFOPLIST_KEY_CFBundleDisplayName",
        ].contains(String(name)) || name.hasPrefix("CODE_SIGN") || name.hasPrefix("PROVISIONING_PROFILE")
    }

    // MARK: - Flavors

    private struct Flavors { let digest: String; let areInAllLibraries: Bool }

    private func flavors(_ variant: PrebuildVariant) throws -> Flavors {
        let android = AndroidTasks.findAndroidRoot(in: root)?.resolvingSymlinksInPath()
        let shared = android.map { folder in
            ["build.gradle", "build.gradle.kts"].map { PackageFiles.code(folder.appendingPathComponent($0)) }.joined()
        } ?? ""
        return Flavors(
            digest: DigestBuilder.digest(variant.flavor ?? "", try variantRules()), areInAllLibraries: shared.contains("productFlavors")
        )
    }

    private func hasFlavors(_ package: NodePackage) -> Bool {
        packages.files(of: package).contains { path in
            (path.hasSuffix(".gradle") || path.hasSuffix(".gradle.kts"))
                && PackageFiles.code(package.folder.appendingPathComponent(path)).contains("productFlavors")
        }
    }

    /// What the app says about the variants it takes from libraries. Its other lines, e.g. versions, have no influence.
    private func variantRules() throws -> String {
        guard let android = AndroidTasks.findAndroidRoot(in: root) else { return "" }
        return ["app/build.gradle", "app/build.gradle.kts"].flatMap { path in
            PackageFiles.code(android.appendingPathComponent(path)).split(separator: "\n")
                .filter { $0.contains(/missingDimensionStrategy|matchingFallbacks|initWith|[dD]imension/) }
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }.joined(separator: "\n")
    }

    /// All Gradle files outside the app's own module: no library is compiled with that one.
    private func androidFiles() throws -> [FingerprintInput] {
        guard let android = AndroidTasks.findAndroidRoot(in: root)?.resolvingSymlinksInPath() else {
            throw CommandError("Android project not found in \(root.path).")
        }
        let files = PackageFiles.list(android)
        let apps = files.filter { path in
            path.contains("/") && path.contains(/build\.gradle(\.kts)?$/)
                && PackageFiles.code(android.appendingPathComponent(path)).contains(/com\.android\.application/)
        }.map { ($0 as NSString).deletingLastPathComponent + "/" }
        let types: Set<String> = ["gradle", "kts", "properties", "toml", "cmake", "groovy", "java", "kt", "lockfile"]
        return try files.filter { path in
            types.contains((path as NSString).pathExtension) && !apps.contains { path.hasPrefix($0) }
                && (path as NSString).lastPathComponent != "local.properties"
        }.map { path in
            var data = try Data(contentsOf: android.appendingPathComponent(path))
            if path.hasSuffix(".properties"), let text = String(data: data, encoding: .utf8) {
                // The app's version can be in here.
                data = Data(text.split(whereSeparator: \.isNewline)
                    .filter { !$0.contains(/^\s*[\w.]*version_?(code|name)\s*[=:]/.ignoresCase()) }
                    .joined(separator: "\n").utf8)
            }
            return FingerprintInput(label: "android/\(path)", digest: Self.digest(data))
        } + userGradleSettings()
    }

    /// `~/.gradle/gradle.properties` wins over the project's file, e.g. for the processor types to compile for.
    /// Other lines, such as passwords and memory limits, don't matter.
    private func userGradleSettings() -> [FingerprintInput] {
        let file = userHome.appendingPathComponent(".gradle/gradle.properties")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains(/^(reactNative|newArch|hermes|android\.)/) }.sorted()
        guard !lines.isEmpty else { return [] }
        return [FingerprintInput(label: "~/.gradle/gradle.properties", digest: DigestBuilder.digest(lines.joined(separator: "\n")))]
    }
}
