import Foundation

extension AppStoreClient {
    /// High-level operations for consumables, non-consumables and non-renewing subscriptions.
    public var purchases: PurchaseCatalog { PurchaseCatalog(api: inAppPurchases) }
}

public enum PurchaseWorkflowError: Error, Sendable, Equatable {
    case ambiguousProduct(String)
    case conflictingProduct(String)
    case ambiguousLocalization(String)
    case cannotPrepare(state: String?)
    case cannotSubmit(state: String?)
    case conflictingReviewScreenshot(String)
}

extension InAppPurchases {
    func allResources<T: Decodable & Sendable>(
        from firstPage: IAPDocument, as type: T.Type
    ) async throws -> [IAPResource<T>] {
        var page: IAPDocument? = firstPage
        var items = [IAPResource<T>]()
        while let current = page {
            guard case .array = current.raw["data"] else { throw AppStoreError.invalidResponse }
            items += try current.decoded(type)
            page = try await nextPage(after: current)
        }
        return items
    }
}

public struct PurchaseCatalog: Sendable {
    let api: InAppPurchases

    /// Returns all pages of products for the app. The optional filter is the StoreKit product ID.
    public func list(for app: App, productID: String? = nil) async throws -> [PurchaseProduct] {
        if let productID {
            guard productID.isValidProductIdentifier else { throw AppStoreError.invalidInput }
        }
        let page = try await api.appsInAppPurchasesV2GetToManyRelated(
            id: app.id, filterProductId: productID.map { [$0] }
        )
        let items = try await api.allResources(from: page, as: InAppPurchaseV2Attributes.self)
        return try items.compactMap { item in
            let product = try PurchaseProduct(api: api, resource: item)
            if let productID {
                guard let returnedID = product.attributes.productId else { throw AppStoreError.invalidResponse }
                guard returnedID == productID else { return nil }
            }
            return product
        }
    }

    /// Fetch by Apple's resource ID, distinct from the StoreKit product identifier.
    public func get(id: String) async throws -> PurchaseProduct {
        let product = try await singleProduct(api.inAppPurchasesV2GetInstance(id: id))
        guard product.id == id else { throw AppStoreError.invalidResponse }
        return product
    }

    /// Always attempts one creation. Use prepare(app:draft:) for resumable setup.
    public func create(
        app: App, name: String, productID: String, type: InAppPurchaseType
    ) async throws -> PurchaseProduct {
        guard !app.id.isEmpty, name.hasText, productID.isValidProductIdentifier
        else { throw AppStoreError.invalidInput }
        let request = InAppPurchaseV2CreateRequest(data: .init(
            attributes: .init(name: name, productId: productID, inAppPurchaseType: type),
            relationships: .init(app: .init(data: .init(id: app.id)))
        ))
        let result = try await singleProduct(api.inAppPurchasesV2CreateInstance(body: request))
        guard result.attributes.productId == productID, result.attributes.inAppPurchaseType == type.rawValue
        else { throw AppStoreError.invalidResponse }
        return result
    }

    private func singleProduct(_ response: IAPDocument) throws -> PurchaseProduct {
        let products = try response.decoded(InAppPurchaseV2Attributes.self)
        guard products.count == 1, let item = products.first else { throw AppStoreError.invalidResponse }
        return try PurchaseProduct(api: api, resource: item)
    }
}

/// A snapshot bound to its original client. Refresh after mutations to read the latest status.
public struct PurchaseProduct: Identifiable, Sendable {
    let api: InAppPurchases
    public let id: String
    public let attributes: InAppPurchaseV2Attributes

    init(api: InAppPurchases, resource: IAPResource<InAppPurchaseV2Attributes>) throws {
        guard resource.type == "inAppPurchases", !resource.id.isEmpty, let attributes = resource.attributes
        else { throw AppStoreError.invalidResponse }
        self.api = api
        id = resource.id
        self.attributes = attributes
    }

    public func refresh() async throws -> PurchaseProduct {
        try await PurchaseCatalog(api: api).get(id: id)
    }

    public func localizations() async throws -> [IAPResource<InAppPurchaseLocalizationAttributes>] {
        let page = try await api.inAppPurchasesV2InAppPurchaseLocalizationsGetToManyRelated(id: id)
        let rows = try await api.allResources(from: page, as: InAppPurchaseLocalizationAttributes.self)
        guard rows.allSatisfy({ $0.type == "inAppPurchaseLocalizations" && !$0.id.isEmpty && $0.attributes?.locale != nil })
        else { throw AppStoreError.invalidResponse }
        return rows
    }

    /// Creates or updates one locale. An omitted description preserves the existing description.
    public func localize(_ locale: PurchaseLocale, name: String, description: String? = nil) async throws {
        try await localize(locale.rawValue, name: name, description: description)
    }

    public func localize(_ locale: String, name: String, description: String? = nil) async throws {
        try await applyLocalizations([.init(locale: locale, name: name, description: description)])
    }

    func applyLocalizations(_ requested: [PurchaseLocalization]) async throws {
        guard requested.allSatisfy(\.isValid) else { throw AppStoreError.invalidInput }
        let current = try await localizations()
        var byLocale: [String: IAPResource<InAppPurchaseLocalizationAttributes>] = [:]
        for row in current {
            guard let locale = row.attributes?.locale else { throw AppStoreError.invalidResponse }
            guard byLocale.updateValue(row, forKey: locale) == nil
            else { throw PurchaseWorkflowError.ambiguousLocalization(locale) }
        }
        for item in requested {
            if let row = byLocale[item.locale], let attributes = row.attributes {
                let name = attributes.name == item.name ? nil : IAPNullable.value(item.name)
                let text = attributes.description == item.description ? nil : item.description.map(IAPNullable.value)
                guard name != nil || text != nil else { continue }
                let update = InAppPurchaseLocalizationUpdateRequest(data: .init(
                    id: row.id, attributes: .init(name: name, description: text)
                ))
                _ = try await api.inAppPurchaseLocalizationsUpdateInstance(id: row.id, body: update)
            } else {
                let create = InAppPurchaseLocalizationCreateRequest(data: .init(
                    attributes: .init(name: item.name, locale: item.locale, description: item.description.map(IAPNullable.value)),
                    relationships: .init(inAppPurchaseV2: .init(data: .init(id: id)))
                ))
                _ = try await api.inAppPurchaseLocalizationsCreateInstance(body: create)
            }
        }
    }

    /// Recheck Apple's state before submitting. The first purchase may require an app version submission.
    @discardableResult
    public func submitForReview() async throws -> IAPDocument {
        let state = try await refresh().attributes.state
        guard state == "READY_TO_SUBMIT" else { throw PurchaseWorkflowError.cannotSubmit(state: state) }
        let body = InAppPurchaseSubmissionCreateRequest(data: .init(
            relationships: .init(inAppPurchaseV2: .init(data: .init(id: id)))
        ))
        return try await api.inAppPurchaseSubmissionsCreateInstance(body: body)
    }
}

public struct PurchaseLocale: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let english = Self(rawValue: "en-US")
}

public struct PurchaseLocalization: Codable, Equatable, Sendable {
    public let locale: String
    public let name: String
    public let description: String?

    public init(locale: String, name: String, description: String? = nil) {
        self.locale = locale
        self.name = name
        self.description = description
    }

    var isValid: Bool { locale.hasText && name.hasText }
}

extension String {
    var hasText: Bool { !trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var isValidProductIdentifier: Bool {
        !isEmpty && utf8.count <= 100 && allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0))
        }
    }
}

/// Desired configuration for one draft purchase. Preparing a draft never submits it for review.
public struct PurchaseDraft: Sendable {
    public let name: String
    public let productID: String
    public let type: InAppPurchaseType
    public let localizations: [PurchaseLocalization]
    public let price: Decimal
    public let baseTerritory: String
    public let territories: [String]
    public let availableInNewTerritories: Bool
    public let reviewScreenshot: PurchaseReviewScreenshot?

    public init(
        name: String, productID: String, type: InAppPurchaseType, localizations: [PurchaseLocalization],
        price: Decimal, baseTerritory: String, territories: [String], availableInNewTerritories: Bool = false,
        reviewScreenshot: PurchaseReviewScreenshot? = nil
    ) {
        self.name = name
        self.productID = productID
        self.type = type
        self.localizations = localizations
        self.price = price
        self.baseTerritory = baseTerritory
        self.territories = territories
        self.availableInNewTerritories = availableInNewTerritories
        self.reviewScreenshot = reviewScreenshot
    }

    fileprivate func validate() throws {
        guard name.hasText, productID.isValidProductIdentifier, !localizations.isEmpty,
              localizations.allSatisfy(\.isValid), Set(localizations.map(\.locale)).count == localizations.count,
              !price.isNaN, price >= 0, !territories.isEmpty, Set(territories).count == territories.count,
              (territories + [baseTerritory]).allSatisfy({ TerritoryCode(rawValue: $0) != nil }),
              reviewScreenshot?.isValid != false
        else { throw AppStoreError.invalidInput }
    }
}

extension PurchaseCatalog {
    /// Reconcile an unsubmitted product by app and product ID. Run serially per product.
    /// If any step fails, read the error and rerun with the same draft to reconcile prior writes.
    public func prepare(app: App, draft: PurchaseDraft) async throws -> PurchaseProduct {
        try draft.validate()
        let matches = try await list(for: app, productID: draft.productID)
        let product: PurchaseProduct
        if let existing = matches.first {
            guard matches.count == 1 else { throw PurchaseWorkflowError.ambiguousProduct(draft.productID) }
            guard existing.attributes.name == draft.name,
                  existing.attributes.inAppPurchaseType == draft.type.rawValue
            else { throw PurchaseWorkflowError.conflictingProduct(draft.productID) }
            guard existing.attributes.state == "MISSING_METADATA" || existing.attributes.state == "READY_TO_SUBMIT"
            else { throw PurchaseWorkflowError.cannotPrepare(state: existing.attributes.state) }
            product = existing
        } else {
            product = try await create(app: app, name: draft.name, productID: draft.productID, type: draft.type)
        }
        try await product.applyLocalizations(draft.localizations)
        try await product.setPrice(draft.price, territory: draft.baseTerritory)
        try await product.setAvailability(
            territories: draft.territories, availableInNewTerritories: draft.availableInNewTerritories
        )
        if let image = draft.reviewScreenshot {
            try await product.uploadReviewScreenshot(image.data, fileName: image.fileName)
        }
        return try await product.refresh()
    }
}
