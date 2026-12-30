import ArgumentParser
import Foundation

struct PrebuildsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prebuilds",
        abstract: "Compiles the native libraries of a React Native app once, to reuse them in later builds.",
        subcommands: [PrebuildsCheckCommand.self, PrebuildsBuildCommand.self]
    )
}

/// Which project to read, which build of the app the libraries are for, and which ones to leave out.
struct PrebuildsProjectOptions: ParsableArguments {
    @Option(name: .shortAndLong, help: "Build configuration of the app, e.g. Release or Debug (defaults to XCODE_CONFIGURATION and ANDROID_CONFIGURATION in .env, else Release).")
    var configuration: String?

    @Option(name: .long, help: "Gradle product flavor of the app, Android only (defaults to ANDROID_FLAVOR in .env).")
    var flavor: String?

    @Option(name: .long, help: "Comma-separated package names to compile with the app.")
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

    func project() throws -> ReactNativePrebuilds {
        let root = URL(fileURLWithPath: projectDir ?? FileManager.default.currentDirectoryPath)
        guard let project = ReactNativePrebuilds(root: root) else {
            throw CommandError(
                "No installed React Native found in \(root.path).",
                hint: "'prebuilds' supports React Native projects. Install the packages first, or pass --project-dir."
            )
        }
        return project
    }
}
