import Foundation

extension AppStoreClient {
    /// Manage auto-renewable subscriptions without changing the account's other products.
    public var subscriptions: SubscriptionCatalog { SubscriptionCatalog(api: inAppPurchases) }
}

public enum SubscriptionCatalogError: Error, Equatable, Sendable {
    case ambiguousLocalization(String)
    case ambiguousPlan(SubscriptionPlanType)
    case noMatchingPrice
    case ambiguousPrice
}

private extension InAppPurchases {
    func collect<T>(_ first: IAPDocument, type: String, as: T.Type) async throws -> [IAPResource<T>]
        where T: Decodable & Sendable {
        let records = try await allResources(from: first, as: T.self)
        guard records.allSatisfy({ $0.type == type && !$0.id.isEmpty }) else {
            throw AppStoreError.invalidResponse
        }
        return records
    }
}

private extension IAPDocument {
    func single<T>(_ type: String, as: T.Type) throws -> IAPResource<T> where T: Decodable & Sendable {
        guard case .object = raw["data"], let item = try decoded(T.self).first, item.type == type, !item.id.isEmpty
        else { throw AppStoreError.invalidResponse }
        return item
    }
}

private func requireText(_ strings: String...) throws {
    guard strings.allSatisfy(\.hasText) else {
        throw AppStoreError.invalidInput
    }
}

private func isTerritory(_ code: String) -> Bool {
    TerritoryCode(rawValue: code) != nil
}

public struct SubscriptionCatalog: Sendable {
    fileprivate let api: InAppPurchases

    public func groups(for app: App) async throws -> [SubscriptionGroupHandle] {
        let first = try await api.appsSubscriptionGroupsGetToManyRelated(id: app.id)
        return try await api.collect(first, type: "subscriptionGroups", as: SubscriptionGroupAttributes.self)
            .map { SubscriptionGroupHandle(api: api, resource: $0) }
    }

    public func createGroup(for app: App, referenceName: String) async throws -> SubscriptionGroupHandle {
        try requireText(app.id, referenceName)
        let response = try await api.subscriptionGroupsCreateInstance(body: .init(data: .init(
            attributes: .init(referenceName: referenceName),
            relationships: .init(app: .init(data: .init(id: app.id)))
        )))
        return SubscriptionGroupHandle(api: api, resource: try response.single("subscriptionGroups", as: SubscriptionGroupAttributes.self))
    }
}

/// A snapshot of a group with operations scoped to its App Store Connect ID.
public struct SubscriptionGroupHandle: Identifiable, Sendable {
    fileprivate let api: InAppPurchases
    public let resource: IAPResource<SubscriptionGroupAttributes>
    public var id: String { resource.id }
    public var referenceName: String? { resource.attributes?.referenceName }

    public func products() async throws -> [SubscriptionProduct] {
        let first = try await api.subscriptionGroupsSubscriptionsGetToManyRelated(id: id)
        return try await api.collect(first, type: "subscriptions", as: SubscriptionAttributes.self)
            .map { SubscriptionProduct(api: api, resource: $0) }
    }

    public func create(name: String, productID: String, period: SubscriptionCreateRequest.Data.Attributes.SubscriptionPeriod,
                       groupLevel: Int? = nil) async throws -> SubscriptionProduct {
        guard name.hasText, productID.isValidProductIdentifier else { throw AppStoreError.invalidInput }
        if let groupLevel, groupLevel < 1 { throw AppStoreError.invalidInput }
        let response = try await api.subscriptionsCreateInstance(body: .init(data: .init(
            attributes: .init(name: name, productId: productID, subscriptionPeriod: .value(period),
                              groupLevel: groupLevel.map { .value($0) }),
            relationships: .init(group: .init(data: .init(id: id)))
        )))
        let resource = try response.single("subscriptions", as: SubscriptionAttributes.self)
        guard resource.attributes?.productId == productID else { throw AppStoreError.invalidResponse }
        return SubscriptionProduct(api: api, resource: resource)
    }

    /// Create a localization or change its display name, retaining any custom app name.
    public func localize(_ locale: String, name: String) async throws {
        try requireText(locale, name)
        let first = try await api.subscriptionGroupsSubscriptionGroupLocalizationsGetToManyRelated(id: id)
        let all = try await api.collect(first, type: "subscriptionGroupLocalizations", as: SubscriptionGroupLocalizationAttributes.self)
        guard all.allSatisfy({ $0.attributes?.locale != nil }) else { throw AppStoreError.invalidResponse }
        let matches = all.filter { $0.attributes?.locale == locale }
        guard matches.count <= 1 else { throw SubscriptionCatalogError.ambiguousLocalization(locale) }
        if let match = matches.first {
            guard match.attributes?.name != name else { return }
            _ = try await api.subscriptionGroupLocalizationsUpdateInstance(id: match.id, body: .init(
                data: .init(id: match.id, attributes: .init(name: .value(name)))
            ))
        } else {
            _ = try await api.subscriptionGroupLocalizationsCreateInstance(body: .init(data: .init(
                attributes: .init(name: name, locale: locale),
                relationships: .init(subscriptionGroup: .init(data: .init(id: id)))
            )))
        }
    }

    /// Submit this group's metadata separately from product submissions.
    @discardableResult
    public func submitForReview() async throws -> String {
        let response = try await api.subscriptionGroupSubmissionsCreateInstance(body: .init(data: .init(
            relationships: .init(subscriptionGroup: .init(data: .init(id: id)))
        )))
        return try response.single("subscriptionGroupSubmissions", as: IAPValue.self).id
    }
}

/// A snapshot of an auto-renewable subscription. Fetch the group again for updated state.
public struct SubscriptionProduct: Identifiable, Sendable {
    fileprivate let api: InAppPurchases
    public let resource: IAPResource<SubscriptionAttributes>
    public var id: String { resource.id }
    public var productID: String? { resource.attributes?.productId }
    public var name: String? { resource.attributes?.name }
    public var state: String? { resource.attributes?.state }

    /// Create or update the specified locale. Passing nil preserves the existing description.
    public func localize(_ locale: String, name: String, description: String? = nil) async throws {
        try requireText(locale, name)
        if let description { try requireText(description) }
        let first = try await api.subscriptionsSubscriptionLocalizationsGetToManyRelated(id: id)
        let all = try await api.collect(first, type: "subscriptionLocalizations", as: SubscriptionLocalizationAttributes.self)
        guard all.allSatisfy({ $0.attributes?.locale != nil }) else { throw AppStoreError.invalidResponse }
        let matches = all.filter { $0.attributes?.locale == locale }
        guard matches.count <= 1 else { throw SubscriptionCatalogError.ambiguousLocalization(locale) }
        if let match = matches.first {
            let newName: IAPNullable<String>? = match.attributes?.name == name ? nil : .value(name)
            let newText: IAPNullable<String>? = match.attributes?.description == description ? nil : description.map { .value($0) }
            guard newName != nil || newText != nil else { return }
            _ = try await api.subscriptionLocalizationsUpdateInstance(id: match.id, body: .init(
                data: .init(id: match.id, attributes: .init(name: newName, description: newText))
            ))
        } else {
            _ = try await api.subscriptionLocalizationsCreateInstance(body: .init(data: .init(
                attributes: .init(name: name, locale: locale, description: description.map { .value($0) }),
                relationships: .init(subscription: .init(data: .init(id: id)))
            )))
        }
    }

    public func pricePoints(territory: String, plan: SubscriptionPlanType) async throws -> [IAPResource<SubscriptionPricePointAttributes>] {
        guard isTerritory(territory) else { throw AppStoreError.invalidInput }
        let first = try await api.subscriptionsPricePointsGetToManyRelated(
            id: id, filterTerritory: [territory], filterPlanType: [plan.rawValue], include: ["territory"]
        )
        let points = try await api.collect(first, type: "subscriptionPricePoints", as: SubscriptionPricePointAttributes.self)
        guard points.allSatisfy({ $0.relationships?["territory"]?["data"]?["id"] == .string(territory) })
        else { throw AppStoreError.invalidResponse }
        return points
    }

    /// Create a price for one plan in one territory. The amount is in the territory's currency.
    /// Only an exact, unique match is sent. Check current prices before repeating an uncertain write.
    @discardableResult
    public func setPrice(_ amount: Decimal, territory: String, plan: SubscriptionPlanType,
                         preserveCurrentPrice: Bool) async throws -> String {
        guard !amount.isNaN, amount > 0 else { throw AppStoreError.invalidInput }
        let points = try await pricePoints(territory: territory, plan: plan)
        let matches = try points.filter { point in
            guard let raw = point.attributes?.customerPrice,
                  raw.range(of: #"^[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
                  let price = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
            else { throw AppStoreError.invalidResponse }
            return price == amount
        }
        guard let match = matches.first else { throw SubscriptionCatalogError.noMatchingPrice }
        guard matches.count == 1 else { throw SubscriptionCatalogError.ambiguousPrice }
        let response = try await api.subscriptionPricesCreateInstance(body: .init(data: .init(
            attributes: .init(preserveCurrentPrice: .value(preserveCurrentPrice), planType: .value(plan)),
            relationships: .init(subscription: .init(data: .init(id: id)), territory: .init(data: .init(id: territory)),
                                 subscriptionPricePoint: .init(data: .init(id: match.id)))
        )))
        return try response.single("subscriptionPrices", as: SubscriptionPriceAttributes.self).id
    }

    /// Replace the plan's entire territory set. Omitted territories lose access to new sales.
    public func setAvailability(territories: [String], availableInNewTerritories: Bool, plan: SubscriptionPlanType) async throws {
        guard !territories.isEmpty, territories.allSatisfy(isTerritory), Set(territories).count == territories.count
        else { throw AppStoreError.invalidInput }
        let first = try await api.subscriptionsPlanAvailabilitiesGetToManyRelated(id: id)
        let all = try await api.collect(first, type: "subscriptionPlanAvailabilities", as: SubscriptionPlanAvailabilityAttributes.self)
        guard all.allSatisfy({ $0.attributes?.planType != nil }) else { throw AppStoreError.invalidResponse }
        let matches = all.filter { $0.attributes?.planType == plan.rawValue }
        guard matches.count <= 1 else { throw SubscriptionCatalogError.ambiguousPlan(plan) }
        if let match = matches.first {
            if match.attributes?.availableInNewTerritories == availableInNewTerritories {
                let page = try await api.subscriptionPlanAvailabilitiesAvailableTerritoriesGetToManyRelationship(id: match.id)
                let existing = try await api.collect(page, type: "territories", as: TerritoryAttributes.self)
                if Set(existing.map(\.id)) == Set(territories) { return }
            }
            _ = try await api.subscriptionPlanAvailabilitiesUpdateInstance(id: match.id, body: .init(data: .init(
                id: match.id, attributes: .init(availableInNewTerritories: .value(availableInNewTerritories)),
                relationships: .init(availableTerritories: .init(data: territories.map { .init(id: $0) }))
            )))
        } else {
            _ = try await api.subscriptionPlanAvailabilitiesCreateInstance(body: .init(data: .init(
                attributes: .init(availableInNewTerritories: .value(availableInNewTerritories), planType: plan),
                relationships: .init(availableTerritories: .init(data: territories.map { .init(id: $0) }),
                                     subscription: .init(data: .init(id: id)))
            )))
        }
    }

    /// Explicitly submit this product for review and return the submission ID.
    @discardableResult
    public func submitForReview() async throws -> String {
        let response = try await api.subscriptionSubmissionsCreateInstance(body: .init(data: .init(
            relationships: .init(subscription: .init(data: .init(id: id)))
        )))
        return try response.single("subscriptionSubmissions", as: IAPValue.self).id
    }
}
