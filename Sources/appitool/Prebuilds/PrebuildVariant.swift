import Foundation
import PathKit
import XcodeProj

/// Which build of the app the libraries are for: its configuration (build type on Android) and its flavor.
struct PrebuildVariant: Equatable, Sendable {
    /// As the project spells it.
    var configuration: String
    /// Android only. Several dimensions are one name, as in Gradle's tasks: `stagingPlay`.
    var flavor: String?

    /// The options that choose it, for messages. Empty for the default.
    var options: String {
        (configuration.lowercased() == "release" ? "" : " -c \(configuration)") + (flavor.map { " --flavor \($0)" } ?? "")
    }

    /// Name of the app's variant in Gradle, e.g. `stagingRelease`.
    var gradleName: String { flavor.map { $0 + Self.capitalized(configuration) } ?? configuration }

    /// Libraries may not have a build type the project made up. Gradle then takes another one, as the app says.
    var hasOwnBuildType: Bool { !["debug", "release"].contains(configuration) }

    static func capitalized(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }

    /// Finds what was asked for in the project, so that a mistake is noticed before anything is compiled.
    static func resolve(
        _ platform: PrebuildPlatform, configuration: String, flavor: String?, root: URL
    ) throws -> PrebuildVariant {
        switch platform {
        case .ios:
            let names = try xcodeConfigurations(root: root)
            guard let name = find(configuration, in: names) else {
                throw CommandError("The Xcode project has no configuration '\(configuration)'. Available: \(names.joined(separator: ", ")).")
            }
            return PrebuildVariant(configuration: name, flavor: nil)
        case .android:
            let app = AndroidTasks.findAndroidRoot(in: root).map { android in
                ["app/build.gradle", "app/build.gradle.kts"].map { PackageFiles.code(android.appendingPathComponent($0)) }.joined()
            } ?? ""
            let own = AndroidTasks.extractBracedBlock(named: "buildTypes", in: app)
                .map { AndroidTasks.topLevelNamedBlocks(in: $0).map(\.name) } ?? []
            let types = ["debug", "release"] + own.filter { !["debug", "release"].contains($0) }
            guard let type = find(configuration, in: types) else {
                throw CommandError(
                    "Android has no build type '\(configuration)'. Available: \(types.joined(separator: ", ")).",
                    hint: "For a configuration that only Xcode has, add '-p ios'."
                )
            }
            return PrebuildVariant(configuration: type, flavor: try flavor.flatMap { $0.isEmpty ? nil : try find(flavor: $0, app: app, types: types) })
        }
    }

    private static func xcodeConfigurations(root: URL) throws -> [String] {
        let ios = root.appendingPathComponent("ios")
        let path = try XCodeTasks.resolveProjectPath(in: XCodeTasks.hasIosProject(in: ios) ? ios : root)
        let project = try XCodeTasks.loadXcodeProj(at: Path(path)).pbxproj
        return project.projects.flatMap { $0.buildConfigurationList?.buildConfigurations.map(\.name) ?? [] }
    }

    private static func find(_ name: String, in names: [String]) -> String? {
        names.first { $0 == name } ?? names.first { $0.lowercased() == name.lowercased() }
    }

    private static func find(flavor: String, app: String, types: [String]) throws -> String {
        let names = AndroidTasks.parseAppBuildGradle(content: app).flavors.map(\.name)
        // Without readable names, Gradle finds out.
        if names.isEmpty, app.isEmpty || app.contains("productFlavors") { return flavor }
        if let found = split(flavor.lowercased()[...], into: names) {
            return found.dropFirst().reduce(found[0]) { $0 + capitalized($1) }
        }
        throw CommandError(
            "Flavor '\(flavor)' doesn't exist. " + (names.isEmpty ? "The app has none." : "Available: \(names.joined(separator: ", "))."),
            hint: find(flavor, in: types).map { "'\($0)' is a build type: use '-c \(capitalized($0))'." }
        )
    }

    /// The flavors a name consists of, one for each dimension.
    private static func split(_ text: Substring, into names: [String]) -> [String]? {
        for name in names where text.hasPrefix(name.lowercased()) {
            let rest = text.dropFirst(name.count)
            if rest.isEmpty { return [name] }
            if let others = split(rest, into: names.filter { $0 != name }) { return [name] + others }
        }
        return nil
    }
}
