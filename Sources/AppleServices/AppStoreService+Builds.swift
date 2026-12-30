import AppStoreConnectAPI
import Foundation

/// A build in App Store Connect, also one that is still processing or was rejected.
package struct StoreBuild: Sendable, Equatable {
    package enum State: String, Sendable {
        case processing, ready, failed
    }

    /// `nil` until App Store Connect has processed the upload.
    package let id: String?
    package let version: String
    package let buildNumber: String
    package let state: State
    package let uploadedDate: Date?
    package let expired: Bool
    /// Why App Store Connect rejected the build. Can be empty then too.
    package var errors: [String]
    /// Apple's own state of a rejected build is `INVALID` instead of `FAILED`.
    package let isInvalid: Bool

    package init(
        id: String?, version: String, buildNumber: String, state: State, uploadedDate: Date? = nil, expired: Bool = false, errors: [String] = [],
        isInvalid: Bool = false
    ) {
        self.id = id
        self.version = version
        self.buildNumber = buildNumber
        self.state = state
        self.uploadedDate = uploadedDate
        self.expired = expired
        self.errors = errors
        self.isInvalid = isInvalid
    }

    /// `1.2.0 (42)`
    package var name: String { "\(version) (\(buildNumber))" }
}

extension AppStoreService {
    // MARK: - Builds

    /// Builds of an app, latest upload first. `builds` only has processed ones, so the others come from `buildUploads`.
    package func fetchStoreBuilds(
        appId: String, platform: Components.Schemas.Platform = .IOS, version: String? = nil, buildNumber: String? = nil, limit: Int = 10
    ) async throws -> [StoreBuild] {
        async let processed = processedBuilds(appId: appId, platform: platform, version: version, buildNumber: buildNumber, limit: limit)
        async let uploads = buildUploads(appId: appId, platform: platform, version: version, buildNumber: buildNumber, limit: limit)
        var (builds, uploaded) = try await (processed, uploads)

        // Only the upload has the reasons.
        for index in builds.indices where builds[index].state == .failed {
            let build = builds[index]
            builds[index].errors = uploaded.first { $0.id == nil ? $0.name == build.name : $0.id == build.id }?.errors ?? []
        }

        // A rejected number can be uploaded again, so only the latest upload of each counts.
        var names = Set(builds.map(\.name))
        let others = uploaded.filter { names.insert($0.name).inserted }
        return Array((builds + others).sorted { ($0.uploadedDate ?? .distantPast) > ($1.uploadedDate ?? .distantPast) }.prefix(limit))
    }

    private func processedBuilds(
        appId: String, platform: Components.Schemas.Platform, version: String?, buildNumber: String?, limit: Int
    ) async throws -> [StoreBuild] {
        let response = try await execute {
            try await client.builds_getCollection(.init(query: .init(
                filter_lbrack_version_rbrack_: buildNumber.map { [$0] },
                filter_lbrack_preReleaseVersion_period_version_rbrack_: version.map { [$0] },
                filter_lbrack_preReleaseVersion_period_platform_rbrack_: [.init(rawValue: platform.rawValue)].compactMap { $0 },
                filter_lbrack_app_rbrack_: [appId],
                sort: [._hyphen_uploadedDate],
                limit: limit,
                include: [.preReleaseVersion]
            )))
        }
        guard case .ok(let ok) = response, case .json(let payload) = ok.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when listing builds.")
        }
        var versions: [String: String] = [:]
        for item in payload.included ?? [] {
            if case .preReleaseVersions(let version) = item { versions[version.id] = version.attributes?.version }
        }
        return payload.data.compactMap { build in
            guard let number = build.attributes?.version,
                  let version = build.relationships?.preReleaseVersion?.data.flatMap({ versions[$0.id] }) else { return nil }
            let state: StoreBuild.State = switch build.attributes?.processingState {
            case .VALID: .ready
            case .FAILED, .INVALID: .failed
            case .PROCESSING, nil: .processing
            }
            return StoreBuild(
                id: build.id, version: version, buildNumber: number, state: state,
                uploadedDate: build.attributes?.uploadedDate, expired: build.attributes?.expired ?? false,
                isInvalid: build.attributes?.processingState == .INVALID
            )
        }
    }

    private func buildUploads(
        appId: String, platform: Components.Schemas.Platform, version: String?, buildNumber: String?, limit: Int
    ) async throws -> [StoreBuild] {
        let response = try await execute {
            try await client.apps_buildUploads_getToManyRelated(.init(path: .init(id: appId), query: .init(
                filter_lbrack_cfBundleShortVersionString_rbrack_: version.map { [$0] },
                filter_lbrack_cfBundleVersion_rbrack_: buildNumber.map { [$0] },
                filter_lbrack_platform_rbrack_: [.init(rawValue: platform.rawValue)].compactMap { $0 },
                // Uploads that were never finished have no date, and would come first.
                filter_lbrack_state_rbrack_: ["PROCESSING", "FAILED", "COMPLETE"],
                sort: [._hyphen_uploadedDate],
                limit: limit,
                include: [.build]
            )))
        }
        guard case .ok(let ok) = response, case .json(let payload) = ok.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when listing build uploads.")
        }
        return payload.data.compactMap { upload in
            guard let attributes = upload.attributes, let version = attributes.cfBundleShortVersionString,
                  let number = attributes.cfBundleVersion else { return nil }
            let id = upload.relationships?.build?.data?.id
            let state: StoreBuild.State = switch attributes.state?.state {
            case .FAILED: .failed
            case .COMPLETE where id != nil: .ready
            default: .processing
            }
            return StoreBuild(
                id: id, version: version, buildNumber: number, state: state, uploadedDate: attributes.uploadedDate,
                errors: (attributes.state?.errors ?? []).map { [$0.code, $0.description].compactMap { $0 }.joined(separator: ": ") }
            )
        }
    }
}
