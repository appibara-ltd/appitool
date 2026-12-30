import AppleServices
import AppStoreConnectAPI
import ArgumentParser
import Foundation
import Rainbow

/// Which app the `apple builds` commands work on.
struct AppleBuildAppOptions: ParsableArguments, Sendable {
    @OptionGroup
    var appleCredentials: AppleCredentialsOptions

    @Option(name: .shortAndLong, help: "Target bundle identifier (defaults to APPLE_BUNDLE_ID in .env or local Xcode project).")
    var bundleId: String?

    @Option(name: .long, help: "App Store Connect App ID (numeric; takes precedence over --bundle-id).")
    var appId: String?

    @Option(name: .shortAndLong, help: "Target platform (ios, macos, tvos, visionos). Defaults to ios.")
    var platform: String = "ios"

    func resolve() async throws -> (service: AppStoreService, appId: String, platform: Components.Schemas.Platform) {
        let platform = try AppleTypeMapper.parsePlatform(platform)
        let service = try appleCredentials.requireService()
        let candidate = await AppleAssetAppOptions.appCandidate(appId: appId, bundleId: bundleId)
        return (service, try await AppleAssetAppOptions.resolveAppId(candidate, service: service), platform)
    }
}

/// What `apple builds list` shows for a build.
enum BuildStatus: String, CaseIterable, ExpressibleByArgument {
    case ready, processing, rejected, expired

    init(_ build: StoreBuild) {
        self = switch build.state {
        case .ready: build.expired ? .expired : .ready
        case .processing: .processing
        case .failed: .rejected
        }
    }

    var label: String {
        switch self {
        case .ready: rawValue.green
        case .processing: rawValue.yellow
        case .rejected: rawValue.red
        case .expired: rawValue.dim
        }
    }
}

struct AppleListBuildsCommand: BaseCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Lists uploaded builds with their state, also those that App Store Connect is still processing."
    )

    @OptionGroup
    var app: AppleBuildAppOptions

    @Option(name: .customLong("app-version"), help: "Only builds of this version (e.g. 1.2.0).")
    var appVersion: String?

    @Option(name: .long, help: "Only builds with this build number (e.g. 42).")
    var buildNumber: String?

    @Option(name: .long, help: "Only builds with this status, among the latest 200.")
    var status: BuildStatus?

    @Option(name: .shortAndLong, help: "Maximum number of builds to return (1-200).")
    var limit: Int = 10

    func validate() throws {
        guard (1...200).contains(limit) else { throw ValidationError("--limit must be between 1 and 200.") }
    }

    /// The status is only known after both lists of App Store Connect are combined, so it is filtered here.
    func matching(_ builds: [StoreBuild]) -> [StoreBuild] {
        Array(builds.filter { status == nil || BuildStatus($0) == status }.prefix(limit))
    }

    /// Apple's own state of a rejected build.
    static func detail(_ build: StoreBuild) -> String {
        build.state == .failed ? (build.isInvalid ? " (invalid)" : " (failed)") : ""
    }

    func execute() async throws {
        let (service, appId, platform) = try await app.resolve()
        Log("🔍 Fetching builds from App Store Connect...".dim)
        let builds = matching(try await service.fetchStoreBuilds(
            appId: appId, platform: platform, version: CLIValues.trimmedNonEmpty(appVersion),
            buildNumber: CLIValues.trimmedNonEmpty(buildNumber), limit: status == nil ? limit : 200
        ))
        guard !builds.isEmpty else {
            Log("🟡 No builds found.".yellow)
            return
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let width = builds.map(\.name.count).max() ?? 0
        Log("\nFound \(builds.count) build(s):".bold)
        for build in builds {
            let name = build.name.padding(toLength: width, withPad: " ", startingAt: 0)
            Log("  • ".cyan + name.bold + "  \(build.uploadedDate.map(formatter.string) ?? "-")  ".dim + BuildStatus(build).label + Self.detail(build).dim)
            guard build.state == .failed else { continue }
            for error in build.errors { Log("      \(error)".red) }
            if build.errors.isEmpty {
                Log("      Apple's API gives no reason. See its email, or App Store Connect → TestFlight → Build Uploads.".dim)
            }
        }
        Log("")
    }
}
