import Foundation
import AppStoreConnectAPI
import OpenAPIRuntime

/// An in-app purchase or subscription, with the fields App Review needs from it.
package struct ReviewProductStatus: Sendable, Equatable {
    package let productId: String
    package let reviewNoteSet: Bool
    package let reviewScreenshotSet: Bool

    package init(productId: String, reviewNoteSet: Bool, reviewScreenshotSet: Bool) {
        self.productId = productId
        self.reviewNoteSet = reviewNoteSet
        self.reviewScreenshotSet = reviewScreenshotSet
    }
}

/// Read-only lookups that tell whether the parts App Review checks before opening an app are
/// filled in: age rating, in-app purchase review details, price and availability.
extension AppStoreService {
    // MARK: - Age Rating

    /// `true` when the app info's age rating declaration answers at least one question.
    package func fetchAgeRatingAnswered(appId: String, appInfoId: String) async throws -> Bool {
        let response = try await execute {
            try await client.apps_appInfos_getToManyRelated(
                path: .init(id: appId),
                query: .init(limit: 200, include: [.ageRatingDeclaration])
            )
        }
        guard case .ok(let ok) = response, case .json(let body) = ok.body else { return false }
        guard let declarationId = body.data.first(where: { $0.id == appInfoId })?.relationships?.ageRatingDeclaration?.data?.id else {
            return false
        }
        for item in body.included ?? [] {
            if case .ageRatingDeclarations(let declaration) = item, declaration.id == declarationId {
                guard let attributes = declaration.attributes else { return false }
                return attributes != Components.Schemas.AgeRatingDeclaration.attributesPayload()
            }
        }
        return false
    }

    // MARK: - In-App Purchases and Subscriptions

    /// Every in-app purchase and subscription of the app, with whether its review note and
    /// review screenshot are set.
    package func fetchReviewProductStatuses(appId: String) async throws -> [ReviewProductStatus] {
        let purchasesResponse = try await execute {
            try await client.apps_inAppPurchasesV2_getToManyRelated(
                path: .init(id: appId),
                query: .init(limit: 200, include: [.appStoreReviewScreenshot])
            )
        }
        var purchases: [Components.Schemas.InAppPurchaseV2] = []
        if case .ok(let ok) = purchasesResponse, case .json(let body) = ok.body {
            purchases = try await paginate(
                initialItems: body.data,
                initialNext: body.links.next,
                limit: nil
            ) { (page: Components.Schemas.InAppPurchasesV2Response) in
                (page.data, page.links.next)
            }
        }
        var statuses = purchases.map { purchase in
            ReviewProductStatus(
                productId: purchase.attributes?.productId ?? purchase.id,
                reviewNoteSet: Self.isSet(purchase.attributes?.reviewNote),
                reviewScreenshotSet: purchase.relationships?.appStoreReviewScreenshot?.data != nil
            )
        }

        let groupsResponse = try await execute {
            try await client.apps_subscriptionGroups_getToManyRelated(path: .init(id: appId), query: .init(limit: 200))
        }
        var groups: [Components.Schemas.SubscriptionGroup] = []
        if case .ok(let ok) = groupsResponse, case .json(let body) = ok.body {
            groups = try await paginate(
                initialItems: body.data,
                initialNext: body.links.next,
                limit: nil
            ) { (page: Components.Schemas.SubscriptionGroupsResponse) in
                (page.data, page.links.next)
            }
        }
        for group in groups {
            let response = try await execute {
                try await client.subscriptionGroups_subscriptions_getToManyRelated(
                    path: .init(id: group.id),
                    query: .init(limit: 200, include: [.appStoreReviewScreenshot])
                )
            }
            guard case .ok(let ok) = response, case .json(let body) = ok.body else { continue }
            let subscriptions = try await paginate(
                initialItems: body.data,
                initialNext: body.links.next,
                limit: nil
            ) { (page: Components.Schemas.SubscriptionsResponse) in
                (page.data, page.links.next)
            }
            statuses += subscriptions.map { subscription in
                ReviewProductStatus(
                    productId: subscription.attributes?.productId ?? subscription.id,
                    reviewNoteSet: Self.isSet(subscription.attributes?.reviewNote),
                    reviewScreenshotSet: subscription.relationships?.appStoreReviewScreenshot?.data != nil
                )
            }
        }
        return statuses
    }

    // MARK: - Price and Availability

    /// `true` when the app has a price schedule with a base territory and at least one manual price.
    package func fetchPriceConfigured(appId: String) async throws -> Bool {
        let response: Operations.apps_appPriceSchedule_getToOneRelated.Output
        do {
            response = try await execute {
                try await client.apps_appPriceSchedule_getToOneRelated(
                    path: .init(id: appId),
                    query: .init(include: [.baseTerritory, .manualPrices], limit_lbrack_manualPrices_rbrack_: 1)
                )
            }
        } catch AppStoreServiceError.apiError(status: 404, _) {
            return false
        } catch let error as ClientError where Self.isNullDataResponse(error.underlyingError) {
            return false
        }
        guard case .ok(let ok) = response, case .json(let body) = ok.body else { return false }
        let relationships = body.data.relationships
        return relationships?.baseTerritory?.data != nil && !(relationships?.manualPrices?.data ?? []).isEmpty
    }

    /// Number of territories where the app is marked available (0 when availability was never set).
    package func fetchAvailableTerritoryCount(appId: String) async throws -> Int {
        let availabilityResponse: Operations.apps_appAvailabilityV2_getToOneRelated.Output
        do {
            availabilityResponse = try await execute {
                try await client.apps_appAvailabilityV2_getToOneRelated(path: .init(id: appId))
            }
        } catch AppStoreServiceError.apiError(status: 404, _) {
            return 0
        } catch let error as ClientError where Self.isNullDataResponse(error.underlyingError) {
            return 0
        }
        guard case .ok(let ok) = availabilityResponse, case .json(let availability) = ok.body else { return 0 }

        let response = try await execute {
            try await client.appAvailabilitiesV2_territoryAvailabilities_getToManyRelated(
                path: .init(id: availability.data.id),
                query: .init(limit: 200)
            )
        }
        guard case .ok(let territoriesOk) = response, case .json(let body) = territoriesOk.body else { return 0 }
        let territories = try await paginate(
            initialItems: body.data,
            initialNext: body.links.next,
            limit: nil
        ) { (page: Components.Schemas.TerritoryAvailabilitiesResponse) in
            (page.data, page.links.next)
        }
        return territories.filter { $0.attributes?.available == true }.count
    }

    /// A non-blank string.
    package static func isSet(_ value: String?) -> Bool {
        !(value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}
