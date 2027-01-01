import ArgumentParser
import Foundation

struct PrebuildsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prebuilds",
        abstract: "Compiles the Swift packages of an iOS app and the native libraries of a React Native app once, to reuse them in later builds.",
        subcommands: [PrebuildsCheckCommand.self, PrebuildsBuildCommand.self]
    )
}

/// Which project to read, which build of the app the libraries are for, and which ones to leave out.
struct PrebuildsProjectOptions: ParsableArguments {
    @Option(name: .shortAndLong, help: "Build configuration of the app, e.g. Release or Debug (defaults to XCODE_CONFIGURATION and ANDROID_CONFIGURATION in .env, else Release).")
    var configuration: String?

    @Option(name: .long, help: "Gradle product flavor of the app, Android only (defaults to ANDROID_FLAVOR in .env).")
    var flavor: String?

    @Option(name: .long, help: "Comma-separated names of libraries and Swift packages to compile with the app.")
    var exclude: String?

    @Option(name: .long, help: "Path to project root directory (defaults to current directory).")
    var projectDir: String?

    var excluded: Set<String> {
        Set((exclude ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// The same defaults as `build ios` and `build android`. All are checked before anything is compiled.
    func variants(_ platforms: [PrebuildPlatform], root: URL) throws -> [(platform: PrebuildPlatform, variant: PrebuildVariant)] {
        if flavor != nil, !platforms.contains(.android) {
            throw CommandError("--flavor is for Android only.", hint: "On iOS, choose a configuration with -c.")
        }
        return try platforms.map { platform in
            let variable = platform == .ios ? "XCODE_CONFIGURATION" : "ANDROID_CONFIGURATION"
            return (platform, try PrebuildVariant.resolve(
                platform, configuration: configuration ?? EnvLoader.value(for: variable) ?? "Release",
                flavor: platform == .android ? flavor ?? EnvLoader.value(for: "ANDROID_FLAVOR") : nil, root: root
            ))
        }
    }

    /// What there is to prebuild in the project folder.
    struct Project {
        let root: URL
        /// `nil` in a native project.
        let reactNative: ReactNativePrebuilds?
        /// The workspace or project that `build ios` takes.
        let xcode: URL?
        let libraries: [ReactNativePrebuilds.Library]
        /// `nil` when the app has no Swift packages from elsewhere.
        let swiftPackages: SwiftPackageProject?
        let excludedLibraries: Set<String>
        let excludedPackages: Set<String>
    }

    func project(_ platform: PrebuildPlatform?) async throws -> Project {
        let root = URL(fileURLWithPath: projectDir ?? FileManager.default.currentDirectoryPath)
        let reactNative = ReactNativePrebuilds(root: root)
        var xcode: URL?, packages: SwiftPackageProject?
        #if os(macOS)
        if platform != .android {
            let own = projectDir == nil ? EnvLoader.value(for: "XCODE_WORKSPACE") ?? EnvLoader.value(for: "XCODE_PROJECT") : nil
            let detected = XCodeTasks.autoDetect(in: reactNative == nil ? root : root.appendingPathComponent("ios"))
            xcode = (own ?? detected.workspace ?? detected.project).map { URL(fileURLWithPath: $0) }
            do {
                if let xcode { packages = try await SwiftPackageProject.load(xcode) }
            } catch where reactNative != nil {
                Log("🟡 Swift packages are left out: \(error.localizedDescription).".yellow)
            }
        }
        #endif
        guard reactNative != nil || packages != nil else {
            throw CommandError(
                "Found nothing to prebuild in \(root.path).",
                hint: "It needs a React Native project with installed packages, or an Xcode project with Swift packages and its Package.resolved."
            )
        }
        let pins = Set(packages?.pins.map(\.identity) ?? [])
        let excludedPackages = Set(excluded.map { $0.lowercased() }).intersection(pins)
        let others = excluded.filter { !excludedPackages.contains($0.lowercased()) }
        if reactNative == nil, let unknown = others.sorted().first {
            throw CommandError("--exclude names '\(unknown)', which isn't a Swift package of this project.")
        }
        return Project(
            root: reactNative?.root ?? root, reactNative: reactNative, xcode: xcode, libraries: try await reactNative?.libraries() ?? [],
            swiftPackages: packages, excludedLibraries: others, excludedPackages: excludedPackages
        )
    }
}
