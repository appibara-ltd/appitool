import AppleServices
import AppStoreConnectAPI
import Compliance
import Foundation

/// Reads the store listing from App Store Connect for `compliance check --app-store-connect`.
///
/// Only GET requests are sent. The version is picked as `apple metadata` picks it (`--app-version`,
/// else the editable version, else the newest one) and so is the app info (editable first). When
/// `--app-version` is not in App Store Connect, the version it would pick without one is read
/// instead, and the listing says so. A request that fails marks only its own part of the listing
/// unreadable; the demo account password is reduced to whether one is set.
struct ComplianceStoreConnect {
    let service: AppStoreService
    let appId: String
    let platform: Components.Schemas.Platform
    let versionString: String?

    func read() async -> StoreConnectListing {
        let version: Components.Schemas.AppStoreVersion
        var fallback: StoreConnectListing.VersionFallback?
        do {
            version = try await service.resolveAppStoreVersion(
                appId: appId,
                platform: platform,
                versionString: versionString,
                requireEditable: false
            )
        } catch AppStoreServiceError.notFound(let message) where versionString != nil {
            // Built before the version was created, or renumbered after a rejection: read the
            // version being prepared, else the newest one.
            do {
                version = try await service.resolveAppStoreVersion(appId: appId, platform: platform, versionString: nil, requireEditable: false)
            } catch {
                return .unreadable(message)
            }
            let state = version.attributes?.appVersionState?.rawValue ?? version.attributes?.appStoreState?.rawValue ?? ""
            fallback = .init(requested: versionString ?? "", live: Self.liveStates.contains(state))
        } catch {
            return .unreadable(Self.reason(error))
        }
        let versionLabel = version.attributes?.versionString ?? version.id

        let appInfo = await Self.attempt { try await service.resolveAppInfo(appId: appId) }
        let versionLocalizations = await Self.attempt { try await service.fetchAppStoreVersionLocalizations(versionId: version.id) }

        let ageRating = await appInfo.flatMapAsync { info in
            await Self.attempt { try await service.fetchAgeRatingAnswered(appId: appId, appInfoId: info.id) }
        }
        let infoLocalizations = await appInfo.flatMapAsync { info in
            await Self.attempt { try await service.fetchAppInfoLocalizations(appInfoId: info.id) }
        }
        let privacyURLs = infoLocalizations.map { localizations in
            localizations
                .map { StoreConnectListing.LocalizedURL(locale: $0.locale, url: $0.privacyPolicyUrl) }
                .sorted { $0.locale < $1.locale }
        }
        let texts = Self.texts(info: infoLocalizations, version: versionLocalizations)
        let category = await appInfo.flatMapAsync { info in
            await Self.attempt { try await service.fetchAppInfoCategories(appInfoId: info.id)[.primaryCategory] }
        }
        let supportURLs = versionLocalizations.map { localizations in
            localizations
                .map { StoreConnectListing.LocalizedURL(locale: $0.attributes?.locale ?? $0.id, url: $0.attributes?.supportUrl) }
                .sorted { $0.locale < $1.locale }
        }
        let screenshots = await versionLocalizations.flatMapAsync { localizations in
            await Self.attempt { () async throws -> [StoreConnectListing.LocaleScreenshots] in
                var counts: [StoreConnectListing.LocaleScreenshots] = []
                for localization in localizations {
                    let placements = try await service.fetchPlacements(parent: .versionLocalization(localization.id), placementTypes: [.APP_SCREENSHOT])
                    counts.append(.init(locale: localization.attributes?.locale ?? localization.id, count: placements.count))
                }
                return counts.sorted { $0.locale < $1.locale }
            }
        }
        let review = await Self.attempt { () async throws -> StoreConnectListing.ReviewDetails? in
            guard let detail = try await service.fetchReviewDetail(versionId: version.id) else { return nil }
            return StoreConnectListing.ReviewDetails(
                notes: detail.values.notes,
                demoAccountRequired: detail.values.demoAccountRequired == true,
                demoAccountName: detail.values.demoAccountName,
                demoAccountPasswordSet: AppStoreService.isSet(detail.values.demoAccountPassword)
            )
        }
        let products = await Self.attempt {
            try await service.fetchReviewProductStatuses(appId: appId).map {
                StoreConnectListing.Product(productId: $0.productId, reviewNoteSet: $0.reviewNoteSet, reviewScreenshotSet: $0.reviewScreenshotSet)
            }
        }
        let price = await Self.attempt { try await service.fetchPriceConfigured(appId: appId) }
        let territories = await Self.attempt { try await service.fetchAvailableTerritoryCount(appId: appId) }
        let customEULA = await Self.attempt { try await service.fetchHasCustomEULA(appId: appId) }
        let subscriptions = await Self.attempt { try await service.fetchHasSubscriptionGroups(appId: appId) }
        let unresolved = await Self.attempt {
            try await service.fetchUnresolvedReviewSubmissions(appId: appId).map {
                StoreConnectListing.Submission(id: $0.id, submittedDate: $0.submittedDate.map(Self.day))
            }
        }

        return StoreConnectListing(
            version: versionLabel,
            ageRatingAnswered: ageRating,
            reviewDetails: review,
            privacyPolicyURLs: privacyURLs,
            supportURLs: supportURLs,
            primaryCategory: category,
            products: products,
            priceConfigured: price,
            availableTerritories: territories,
            screenshots: screenshots,
            texts: texts,
            customEULA: customEULA,
            hasSubscriptions: subscriptions,
            unresolvedSubmissions: unresolved,
            fallback: fallback
        )
    }

    /// Version states whose listing is live on the App Store.
    static let liveStates: Set<String> = ["READY_FOR_SALE", "READY_FOR_DISTRIBUTION"]

    /// The listing text per locale: name and subtitle from the app info, the rest from the version.
    /// Unreadable when the version's localizations are.
    static func texts(
        info: StoreConnectListing.Part<[AppInfoLocalizationValues]>,
        version: StoreConnectListing.Part<[Components.Schemas.AppStoreVersionLocalization]>
    ) -> StoreConnectListing.Part<[StoreConnectListing.LocalizedText]> {
        version.map { localizations in
            var byLocale: [String: StoreConnectListing.LocalizedText] = [:]
            for localization in localizations {
                let locale = localization.attributes?.locale ?? localization.id
                byLocale[locale] = StoreConnectListing.LocalizedText(
                    locale: locale,
                    keywords: localization.attributes?.keywords,
                    description: localization.attributes?.description,
                    promotionalText: localization.attributes?.promotionalText,
                    whatsNew: localization.attributes?.whatsNew
                )
            }
            for localization in (try? info.get()) ?? [] {
                var text = byLocale[localization.locale] ?? StoreConnectListing.LocalizedText(locale: localization.locale)
                text.name = localization.name
                text.subtitle = localization.subtitle
                byLocale[localization.locale] = text
            }
            return byLocale.values.sorted { $0.locale < $1.locale }
        }
    }

    /// `yyyy-MM-dd` in UTC.
    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// Runs one request group, turning a thrown error into an unreadable part.
    static func attempt<Value: Sendable & Equatable>(
        _ body: () async throws -> Value
    ) async -> StoreConnectListing.Part<Value> {
        do {
            return .success(try await body())
        } catch {
            return .failure(.init(reason(error)))
        }
    }

    /// A one-line reason for the report.
    static func reason(_ error: any Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return String(text.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(300))
    }
}

extension Result where Failure == StoreConnectListing.Unreadable {
    /// `flatMap` for an async transform.
    func flatMapAsync<NewValue>(_ transform: (Success) async -> Result<NewValue, Failure>) async -> Result<NewValue, Failure> {
        switch self {
        case .success(let value): return await transform(value)
        case .failure(let error): return .failure(error)
        }
    }
}
