import ArgumentParser
import Foundation
import Rainbow

struct PrebuildsCheckCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "check",
        abstract: "Lists the libraries and Swift packages that are prebuilt, missing, or compiled with the app, with reasons. Changes nothing."
    )

    @Option(name: .shortAndLong, help: "Platform to check: ios or android (defaults to both; ios needs macOS).")
    var platform: PrebuildPlatform?

    @OptionGroup var projectOptions: PrebuildsProjectOptions

    @Flag(name: .long, help: "Exit with code 1 when a library is missing.")
    var failOnMissing: Bool = false

    @Flag(name: .long, help: "Output raw JSON.")
    var json: Bool = false

    var logsToStandardError: Bool { json }

    struct Report: Encodable, Equatable {
        enum Status: String, Encodable { case reused, missing, app }
        struct Library: Encodable, Equatable {
            let name: String
            let version: String
            let status: Status
            /// Name of the prebuilt file without extension.
            let file: String?
            let reason: String?
        }
        let platform: String
        let configuration: String
        let flavor: String?
        let libraries: [Library]
    }

    func execute() async throws {
        let project = try await projectOptions.project(platform)
        let builds = try projectOptions.variants(Self.platforms(requested: platform, project: project), root: project.root)

        var reports: [Report] = []
        for (platform, variant) in builds {
            let toolchain = try await platform == .ios ? PrebuildToolchain.ios() : .android()
            var units = try await project.reactNative?.units(
                platform, libraries: project.libraries, toolchain: toolchain, variant: variant, exclude: project.excludedLibraries
            ) ?? []
            if platform == .ios, let packages = project.swiftPackages {
                units += SwiftPackagePrebuilds(project: packages, configuration: variant.configuration, toolchain: toolchain)
                    .plan(exclude: project.excludedPackages).units
            }
            reports.append(Self.report(
                platform, variant: variant, units: units,
                folder: PrebuildFolder(url: AppitoolPaths.prebuildsDirectory(platform: platform.rawValue))
            ))
        }

        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(reports), as: UTF8.self))
        } else {
            reports.forEach { Self.log($0) }
        }
        if failOnMissing, reports.contains(where: { $0.libraries.contains { $0.status == .missing } }) {
            throw ExitCode.failure
        }
    }

    static func platforms(requested: PrebuildPlatform?, project: PrebuildsProjectOptions.Project) throws -> [PrebuildPlatform] {
        #if os(macOS)
        let canCheckIOS = true
        #else
        let canCheckIOS = false
        #endif
        let root = project.root
        if let requested {
            guard requested == .ios || project.reactNative != nil else {
                throw CommandError("On Android, only the libraries of React Native projects can be prebuilt.")
            }
            guard requested != .ios || canCheckIOS else { throw CommandError("Checking iOS libraries needs macOS with Xcode.") }
            return [requested]
        }
        guard project.reactNative != nil else { return [.ios] }
        let hasIOS = FileManager.default.fileExists(atPath: root.appendingPathComponent("ios/Podfile").path)
        if hasIOS && !canCheckIOS { Log("🟡 iOS is skipped: it needs macOS with Xcode.".yellow) }
        let found: [PrebuildPlatform] = (hasIOS && canCheckIOS ? [.ios] : [])
            + (AndroidTasks.hasAndroidProject(in: root) ? [.android] : [])
        guard !found.isEmpty else { throw CommandError("No iOS or Android project to check in \(root.path).") }
        return found
    }

    static func report(_ platform: PrebuildPlatform, variant: PrebuildVariant, units: [PrebuildUnit], folder: PrebuildFolder) -> Report {
        let records = folder.records()
        return Report(platform: platform.rawValue, configuration: variant.configuration, flavor: variant.flavor, libraries: units.map { unit in
            if let reason = unit.skipReason {
                return .init(name: unit.name, version: unit.version, status: .app, file: nil, reason: reason)
            }
            switch folder.status(of: unit, records: records) {
            case .reused:
                return .init(name: unit.name, version: unit.version, status: .reused, file: unit.fileName, reason: nil)
            case let .missing(reason):
                return .init(name: unit.name, version: unit.version, status: .missing, file: unit.fileName, reason: reason)
            }
        })
    }

    static func log(_ report: Report, subject: String? = nil) {
        func with(_ status: Report.Status) -> [Report.Library] { report.libraries.filter { $0.status == status } }
        let missing = with(.missing)
        Log("\(missing.isEmpty ? "🟢" : "🟡") \(report.platform) \(PrebuildVariant(configuration: report.configuration, flavor: report.flavor).gradleName)\(subject.map { ", \($0)" } ?? ""): \(with(.reused).count) reused, \(missing.count) to compile, \(with(.app).count) with the app".bold)
        let width = (missing + with(.app)).map { $0.name.count + $0.version.count + 1 }.max() ?? 0
        for (title, libraries) in [("To compile", missing), ("With the app", with(.app))] where !libraries.isEmpty {
            Log("   \(title):".cyan)
            for library in libraries {
                let label = "\(library.name) \(library.version)"
                Log("     " + label.padding(toLength: width, withPad: " ", startingAt: 0) + "  " + (library.reason ?? "").dim)
            }
        }
    }
}

extension PrebuildPlatform: ExpressibleByArgument {}
