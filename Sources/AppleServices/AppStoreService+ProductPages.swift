import AppStoreConnectAPI
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What can be done with a custom product page, from the state of its newest version.
package enum ProductPageStatus: String, CaseIterable, Sendable {
    /// There is no page with that name.
    case missing
    /// The newest version is a draft or was rejected: it can be edited.
    case editable
    /// The newest version is approved, or the page has no version: the next version can be created.
    case approved
    /// The newest version is in a review submission.
    case locked
}

/// One version of a custom product page. Versions hold the deep link and, per localization, the texts and screenshots.
package struct ProductPageVersionInfo: Sendable, Equatable {
    package let id: String
    /// Number assigned by Apple, as text.
    package let number: String?
    /// App Store Connect state, e.g. `PREPARE_FOR_SUBMISSION`.
    package let state: String?
    package let deepLink: String?

    package init(id: String, number: String?, state: String?, deepLink: String? = nil) {
        self.id = id
        self.number = number
        self.state = state
        self.deepLink = deepLink
    }

    /// The API can't sort versions and gives them no date, so their numbers are compared part by part (`10` is newer
    /// than `9`, `1.10` than `1.9`). A number that can't be read is an error, never a guess.
    package static func newestFirst(_ versions: [ProductPageVersionInfo]) throws -> [ProductPageVersionInfo] {
        guard versions.count > 1 else { return versions }
        let numbered = try versions.map { version -> (parts: [Int], version: ProductPageVersionInfo) in
            let fields = (version.number ?? "").split(separator: ".", omittingEmptySubsequences: false)
            let parts = fields.compactMap { field in field.allSatisfy(\.isASCII) && field.allSatisfy(\.isNumber) ? Int(field) : nil }
            guard !fields.isEmpty, parts.count == fields.count else {
                throw AppStoreServiceError.invalidResponse(
                    "Can't tell which product page version is the newest: version ID '\(version.id)' has the number '\(version.number ?? "none")'."
                )
            }
            return (parts, version)
        }
        return numbered.sorted { lhs, rhs in
            for index in 0..<max(lhs.parts.count, rhs.parts.count) {
                let left = index < lhs.parts.count ? lhs.parts[index] : 0
                let right = index < rhs.parts.count ? rhs.parts[index] : 0
                if left != right { return left > right }
            }
            return false
        }.map(\.version)
    }
}

/// A custom product page with its versions, newest first.
package struct ProductPageInfo: Sendable, Equatable {
    package let id: String
    package let name: String?
    package let url: String?
    package let visible: Bool?
    package let versions: [ProductPageVersionInfo]

    package init(id: String, name: String?, url: String? = nil, visible: Bool? = nil, versions: [ProductPageVersionInfo]) {
        self.id = id
        self.name = name
        self.url = url
        self.visible = visible
        self.versions = versions
    }

    package var newestVersion: ProductPageVersionInfo? { versions.first }

    package var status: ProductPageStatus {
        switch newestVersion?.state {
        case "PREPARE_FOR_SUBMISSION", "REJECTED": return .editable
        case nil where newestVersion == nil: return .approved
        case "APPROVED", "REPLACED_WITH_NEW_VERSION": return .approved
        default: return .locked
        }
    }
}

/// Texts of one localization of a product page version.
package struct ProductPageLocalizationInfo: Sendable, Equatable {
    package let id: String
    package let locale: String
    package let promotionalText: String?
}

extension AppStoreService {
    // MARK: - Custom Product Pages

    /// Lists the custom product pages of an app with all their versions (newest first).
    package func fetchProductPages(appId: String) async throws -> [ProductPageInfo] {
        let response = try await execute {
            try await client.apps_appCustomProductPages_getToManyRelated(
                path: .init(id: appId),
                query: .init(
                    limit: 200,
                    include: [.appCustomProductPageVersions],
                    limit_lbrack_appCustomProductPageVersions_rbrack_: 50
                )
            )
        }
        guard case .ok(let ok) = response, case .json(let collection) = ok.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when listing the product pages of app '\(appId)'.")
        }
        typealias Item = (page: Components.Schemas.AppCustomProductPage, included: Components.Schemas.AppCustomProductPagesResponse.includedPayload?)
        let items: [Item] = try await paginate(
            initialItems: collection.data.map { ($0, collection.included) },
            initialNext: collection.links.next,
            limit: nil
        ) { (next: Components.Schemas.AppCustomProductPagesResponse) in
            (next.data.map { ($0, next.included) }, next.links.next)
        }

        var pages: [ProductPageInfo] = []
        for item in items {
            var included: [String: ProductPageVersionInfo] = [:]
            for resource in item.included ?? [] {
                if case .appCustomProductPageVersions(let version) = resource { included[version.id] = Self.versionInfo(version) }
            }
            // Use the included versions only when they are all there; otherwise read them on their own.
            let relationship = item.page.relationships?.appCustomProductPageVersions
            let ids = relationship?.data?.map(\.id)
            let versions: [ProductPageVersionInfo]
            if let ids, ids.allSatisfy({ included[$0] != nil }), ids.count >= (relationship?.meta?.paging.total ?? (ids.count < 50 ? 0 : Int.max)) {
                versions = ids.compactMap { included[$0] }
            } else {
                versions = try await fetchProductPageVersions(pageId: item.page.id)
            }
            pages.append(try Self.pageInfo(item.page, versions: versions))
        }
        return pages
    }

    /// Reads one page with all its versions. An unknown ID is a `notFound` error.
    package func fetchProductPage(id: String) async throws -> ProductPageInfo {
        do {
            let response = try await execute {
                try await client.appCustomProductPages_getInstance(path: .init(id: id))
            }
            guard case .ok(let ok) = response, case .json(let body) = ok.body else {
                throw AppStoreServiceError.invalidResponse("Unexpected response when reading product page '\(id)'.")
            }
            return try Self.pageInfo(body.data, versions: try await fetchProductPageVersions(pageId: id))
        } catch AppStoreServiceError.apiError(status: 404, message: _) {
            throw AppStoreServiceError.notFound("No product page with ID '\(id)'.")
        }
    }

    /// All versions of a page, in the order App Store Connect returns them.
    package func fetchProductPageVersions(pageId: String) async throws -> [ProductPageVersionInfo] {
        let response = try await execute {
            try await client.appCustomProductPages_appCustomProductPageVersions_getToManyRelated(
                path: .init(id: pageId), query: .init(limit: 200)
            )
        }
        guard case .ok(let ok) = response, case .json(let collection) = ok.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when listing the versions of product page '\(pageId)'.")
        }
        return try await paginate(
            initialItems: collection.data,
            initialNext: collection.links.next,
            limit: nil
        ) { (next: Components.Schemas.AppCustomProductPageVersionsResponse) in
            (next.data, next.links.next)
        }.map(Self.versionInfo)
    }

    /// Localizations of a page version.
    package func fetchProductPageLocalizations(versionId: String) async throws -> [ProductPageLocalizationInfo] {
        let response = try await execute {
            try await client.appCustomProductPageVersions_appCustomProductPageLocalizations_getToManyRelated(
                path: .init(id: versionId), query: .init(limit: 200)
            )
        }
        guard case .ok(let ok) = response, case .json(let collection) = ok.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when listing the languages of product page version '\(versionId)'.")
        }
        return try await paginate(
            initialItems: collection.data,
            initialNext: collection.links.next,
            limit: nil
        ) { (next: Components.Schemas.AppCustomProductPageLocalizationsResponse) in
            (next.data, next.links.next)
        }.map { ProductPageLocalizationInfo(id: $0.id, locale: $0.attributes?.locale ?? $0.id, promotionalText: $0.attributes?.promotionalText) }
    }

    /// Adds a language to an editable page version.
    package func createProductPageLocalization(versionId: String, locale: String, promotionalText: String? = nil) async throws -> ProductPageLocalizationInfo {
        let payload = Components.Schemas.AppCustomProductPageLocalizationCreateRequest(
            data: .init(
                _type: .appCustomProductPageLocalizations,
                attributes: .init(locale: locale, promotionalText: promotionalText),
                relationships: .init(appCustomProductPageVersion: .init(data: .init(_type: .appCustomProductPageVersions, id: versionId)))
            )
        )
        let response = try await execute {
            try await client.appCustomProductPageLocalizations_createInstance(body: .json(payload))
        }
        guard case .created(let created) = response, case .json(let body) = created.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when adding language '\(locale)' to product page version '\(versionId)'.")
        }
        return ProductPageLocalizationInfo(
            id: body.data.id, locale: body.data.attributes?.locale ?? locale, promotionalText: body.data.attributes?.promotionalText
        )
    }

    /// Sets the promotional text of one language of an editable page version.
    package func updateProductPageLocalization(id: String, promotionalText: String) async throws {
        let payload = Components.Schemas.AppCustomProductPageLocalizationUpdateRequest(
            data: .init(_type: .appCustomProductPageLocalizations, id: id, attributes: .init(promotionalText: promotionalText))
        )
        let response = try await execute {
            try await client.appCustomProductPageLocalizations_updateInstance(path: .init(id: id), body: .json(payload))
        }
        guard case .ok = response else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when updating product page language '\(id)'.")
        }
    }

    /// Creates a page with its first version and one language, and returns the page's ID. App Store Connect refuses a
    /// page that comes without both.
    package func createProductPage(appId: String, name: String, locale: String, deepLink: String?) async throws -> String {
        // Placeholder IDs that link the new resources to each other within this request.
        let versionId = "${new-version}"
        let localizationId = "${new-localization}"
        let payload = Components.Schemas.AppCustomProductPageCreateRequest(
            data: .init(
                _type: .appCustomProductPages,
                attributes: .init(name: name),
                relationships: .init(
                    app: .init(data: .init(_type: .apps, id: appId)),
                    appCustomProductPageVersions: .init(data: [.init(_type: .appCustomProductPageVersions, id: versionId)])
                )
            ),
            included: [
                .AppCustomProductPageVersionInlineCreate(.init(
                    _type: .appCustomProductPageVersions,
                    id: versionId,
                    attributes: deepLink.map { .init(deepLink: $0) },
                    relationships: .init(
                        appCustomProductPageLocalizations: .init(data: [.init(_type: .appCustomProductPageLocalizations, id: localizationId)])
                    )
                )),
                .AppCustomProductPageLocalizationInlineCreate(.init(
                    _type: .appCustomProductPageLocalizations,
                    id: localizationId,
                    attributes: .init(locale: locale)
                )),
            ]
        )
        let response = try await execute {
            try await client.appCustomProductPages_createInstance(body: .json(payload))
        }
        guard case .created(let created) = response, case .json(let body) = created.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when creating product page '\(name)'.")
        }
        return body.data.id
    }

    /// Primary language of an app (e.g. `en-US`).
    package func fetchPrimaryLocale(appId: String) async throws -> String {
        let response = try await execute { try await client.apps_getInstance(path: .init(id: appId)) }
        guard case .ok(let ok) = response, case .json(let body) = ok.body, let locale = body.data.attributes?.primaryLocale else {
            throw AppStoreServiceError.invalidResponse("App Store Connect returned no primary language for app '\(appId)'.")
        }
        return locale
    }

    /// Creates the next version of a page. App Store Connect assigns its number.
    package func createProductPageVersion(pageId: String, deepLink: String?) async throws -> ProductPageVersionInfo {
        let payload = Components.Schemas.AppCustomProductPageVersionCreateRequest(
            data: .init(
                _type: .appCustomProductPageVersions,
                attributes: deepLink.map { .init(deepLink: $0) },
                relationships: .init(appCustomProductPage: .init(data: .init(_type: .appCustomProductPages, id: pageId)))
            )
        )
        let response = try await execute {
            try await client.appCustomProductPageVersions_createInstance(body: .json(payload))
        }
        guard case .created(let created) = response, case .json(let body) = created.body else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when creating a version of product page '\(pageId)'.")
        }
        return Self.versionInfo(body.data)
    }

    /// Changes a page's name and visibility; `nil` leaves a value as it is.
    package func updateProductPage(id: String, name: String?, visible: Bool?) async throws {
        let payload = Components.Schemas.AppCustomProductPageUpdateRequest(
            data: .init(_type: .appCustomProductPages, id: id, attributes: .init(name: name, visible: visible))
        )
        let response = try await execute {
            try await client.appCustomProductPages_updateInstance(path: .init(id: id), body: .json(payload))
        }
        guard case .ok = response else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when updating product page '\(id)'.")
        }
    }

    /// Sets the deep link of an editable version; `nil` removes it.
    package func updateProductPageDeepLink(versionId: String, deepLink: String?) async throws {
        guard let deepLink else {
            try await removeProductPageDeepLink(versionId: versionId)
            return
        }
        let payload = Components.Schemas.AppCustomProductPageVersionUpdateRequest(
            data: .init(_type: .appCustomProductPageVersions, id: versionId, attributes: .init(deepLink: deepLink))
        )
        let response = try await execute {
            try await client.appCustomProductPageVersions_updateInstance(path: .init(id: versionId), body: .json(payload))
        }
        guard case .ok = response else {
            throw AppStoreServiceError.invalidResponse("Unexpected response when updating product page version '\(versionId)'.")
        }
    }

    /// The generated types leave `nil` out of the JSON, which App Store Connect reads as "no change". Removing the
    /// link needs an explicit `null`, so this request is written by hand.
    private func removeProductPageDeepLink(versionId: String) async throws {
        let url = try Servers.Server1.url().appendingPathComponent("v1/appCustomProductPageVersions").appendingPathComponent(versionId)
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(try authMiddleware.validToken())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let attributes: [String: Any] = ["deepLink": NSNull()]
        let body = try JSONSerialization.data(withJSONObject: [
            "data": ["type": "appCustomProductPageVersions", "id": versionId, "attributes": attributes] as [String: Any],
        ])
        let (data, response) = try await urlSession.upload(for: request, from: body)
        guard let http = response as? HTTPURLResponse else {
            throw AppStoreServiceError.invalidResponse("Invalid HTTP response from \(url.absoluteString)")
        }
        guard (200...299).contains(http.statusCode) else {
            let errors = try? JSONDecoder().decode(Components.Schemas.ErrorResponse.self, from: data)
            throw AppStoreServiceError.apiError(status: http.statusCode, message: Self.formatAppleErrors(errors?.errors))
        }
    }

    /// Deletes a page with all its versions. Returns `false` when it no longer exists.
    package func deleteProductPage(id: String) async throws -> Bool {
        let response = try await execute {
            try await client.appCustomProductPages_deleteInstance(path: .init(id: id))
        }
        switch response {
        case .noContent: return true
        case .notFound: return false
        default: throw AppStoreServiceError.invalidResponse("Unexpected response when deleting product page '\(id)'.")
        }
    }

    // MARK: - Helpers

    private static func pageInfo(_ page: Components.Schemas.AppCustomProductPage, versions: [ProductPageVersionInfo]) throws -> ProductPageInfo {
        ProductPageInfo(
            id: page.id,
            name: page.attributes?.name,
            url: page.attributes?.url,
            visible: page.attributes?.visible,
            versions: try ProductPageVersionInfo.newestFirst(versions)
        )
    }

    private static func versionInfo(_ version: Components.Schemas.AppCustomProductPageVersion) -> ProductPageVersionInfo {
        ProductPageVersionInfo(
            id: version.id,
            number: version.attributes?.version,
            state: version.attributes?.state?.rawValue,
            deepLink: version.attributes?.deepLink
        )
    }
}
