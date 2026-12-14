import Foundation
import AppStoreConnectAPI
import OpenAPIRuntime

/// A review submission App Review sent back with unresolved issues.
package struct UnresolvedReviewSubmission: Sendable, Equatable {
    package let id: String
    package let submittedDate: Date?

    package init(id: String, submittedDate: Date?) {
        self.id = id
        self.submittedDate = submittedDate
    }
}

/// Read-only lookups for the compliance listing checks: the custom EULA, subscriptions and
/// review submissions with unresolved issues.
extension AppStoreService {
    /// `true` when the app has a custom EULA (it replaces Apple's standard one).
    package func fetchHasCustomEULA(appId: String) async throws -> Bool {
        let response: Operations.apps_endUserLicenseAgreement_getToOneRelated.Output
        do {
            response = try await execute {
                try await client.apps_endUserLicenseAgreement_getToOneRelated(path: .init(id: appId))
            }
        } catch AppStoreServiceError.apiError(status: 404, _) {
            return false
        } catch let error as ClientError where Self.isNullDataResponse(error.underlyingError) {
            // An app without a custom EULA may answer with `"data": null`.
            return false
        }
        guard case .ok = response else {
            throw AppStoreServiceError.invalidResponse("Unexpected response reading the custom EULA of app '\(appId)'.")
        }
        return true
    }

    /// `true` when the app has at least one subscription group.
    package func fetchHasSubscriptionGroups(appId: String) async throws -> Bool {
        let response = try await execute {
            try await client.apps_subscriptionGroups_getToManyRelated(path: .init(id: appId), query: .init(limit: 1))
        }
        guard case .ok(let ok) = response, case .json(let body) = ok.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response reading the subscription groups of app '\(appId)'.")
        }
        return !body.data.isEmpty
    }

    /// Review submissions of the app in "unresolved issues", at most 20.
    package func fetchUnresolvedReviewSubmissions(appId: String) async throws -> [UnresolvedReviewSubmission] {
        let response = try await execute {
            try await client.reviewSubmissions_getCollection(query: .init(
                filter_lbrack_state_rbrack_: [.UNRESOLVED_ISSUES],
                filter_lbrack_app_rbrack_: [appId],
                limit: 20
            ))
        }
        guard case .ok(let ok) = response, case .json(let body) = ok.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response reading the review submissions of app '\(appId)'.")
        }
        return body.data.map { UnresolvedReviewSubmission(id: $0.id, submittedDate: $0.attributes?.submittedDate) }
    }
}
