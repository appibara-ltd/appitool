import AppStoreConnectAPI
import Foundation

/// An App Store version with its build and its state in App Review.
package struct StoreVersion: Sendable, Equatable {
    package let id: String
    package let version: String
    /// Apple's `AppVersionState`, e.g. `METADATA_REJECTED`.
    package let state: String
    package let createdDate: Date?
    package let buildNumber: String?

    package init(id: String, version: String, state: String, createdDate: Date? = nil, buildNumber: String? = nil) {
        self.id = id
        self.version = version
        self.state = state
        self.createdDate = createdDate
        self.buildNumber = buildNumber
    }
}

/// Something sent to App Review: a version, product pages, or both.
package struct StoreReviewSubmission: Sendable, Equatable {
    package let id: String
    /// `nil` when it has no App Store version.
    package let versionId: String?
    /// Apple's state, e.g. `UNRESOLVED_ISSUES`.
    package let state: String
    /// `nil` until it is sent.
    package let submittedDate: Date?
    /// Apple's states of its items, e.g. `REJECTED`.
    package let items: [String]

    package init(id: String, versionId: String?, state: String, submittedDate: Date? = nil, items: [String] = []) {
        self.id = id
        self.versionId = versionId
        self.state = state
        self.submittedDate = submittedDate
        self.items = items
    }
}

extension AppStoreService {
    // MARK: - Versions and App Review

    /// Versions of an app, newest first.
    package func fetchStoreVersions(
        appId: String, platform: Components.Schemas.Platform = .IOS, version: String? = nil
    ) async throws -> [StoreVersion] {
        let response = try await execute {
            try await client.apps_appStoreVersions_getToManyRelated(.init(path: .init(id: appId), query: .init(
                filter_lbrack_platform_rbrack_: [.init(rawValue: platform.rawValue)].compactMap { $0 },
                filter_lbrack_versionString_rbrack_: version.map { [$0] },
                limit: 200,
                include: [.build]
            )))
        }
        guard case .ok(let ok) = response, case .json(let payload) = ok.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when listing App Store versions.")
        }
        var builds: [String: String] = [:]
        for item in payload.included ?? [] {
            if case .builds(let build) = item { builds[build.id] = build.attributes?.version }
        }
        return payload.data.compactMap { item in
            guard let attributes = item.attributes, let version = attributes.versionString else { return nil }
            return StoreVersion(
                id: item.id, version: version, state: attributes.appVersionState?.rawValue ?? "UNKNOWN", createdDate: attributes.createdDate,
                buildNumber: item.relationships?.build?.data.flatMap { builds[$0.id] }
            )
        }.sorted { ($0.createdDate ?? .distantPast) > ($1.createdDate ?? .distantPast) }
    }

    /// What was sent to App Review, latest first. One that isn't sent yet comes before the others.
    package func fetchReviewSubmissions(
        appId: String, platform: Components.Schemas.Platform = .IOS
    ) async throws -> [StoreReviewSubmission] {
        let response = try await execute {
            try await client.reviewSubmissions_getCollection(query: .init(
                filter_lbrack_platform_rbrack_: [.init(rawValue: platform.rawValue)].compactMap { $0 },
                filter_lbrack_app_rbrack_: [appId],
                limit: 200,
                include: [.items, .appStoreVersionForReview],
                limit_lbrack_items_rbrack_: 50
            ))
        }
        guard case .ok(let ok) = response, case .json(let payload) = ok.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when listing review submissions.")
        }
        var items: [String: String] = [:]
        for item in payload.included ?? [] {
            if case .reviewSubmissionItems(let item) = item { items[item.id] = item.attributes?.state?.rawValue }
        }
        return payload.data.map { submission in
            StoreReviewSubmission(
                id: submission.id, versionId: submission.relationships?.appStoreVersionForReview?.data?.id,
                state: submission.attributes?.state?.rawValue ?? "UNKNOWN", submittedDate: submission.attributes?.submittedDate,
                items: (submission.relationships?.items?.data ?? []).compactMap { items[$0.id] }
            )
        }.sorted { ($0.submittedDate ?? .distantFuture) > ($1.submittedDate ?? .distantFuture) }
    }
}
