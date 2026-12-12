import Foundation

public enum PurchasePricingError: Error, Sendable, Equatable {
    case priceUnavailable(amount: Decimal, territory: String)
    case ambiguousPrice(amount: Decimal, territory: String)
    /// Changing the base storefront or replacing scheduled or regional overrides requires an explicit schedule.
    case complexSchedule
}

extension PurchaseProduct {
    /// Set an immediate, open-ended base price in the storefront's currency.
    /// Resolves a unique Apple price point. Existing regional overrides and scheduled changes are protected.
    public func setPrice(_ amount: Decimal, territory: String) async throws {
        guard TerritoryCode(rawValue: territory) != nil, !amount.isNaN, amount >= 0 else {
            throw AppStoreError.invalidInput
        }
        let pointID = try await pricePointID(amount: amount, territory: territory)
        if try await currentBasePricePointID(territory: territory) == pointID { return }

        let localID = "${price-1}"
        let price = InAppPurchasePriceInlineCreate(
            id: localID,
            attributes: .init(startDate: .null, endDate: .null),
            relationships: .init(
                inAppPurchaseV2: .init(data: .init(id: id)),
                inAppPurchasePricePoint: .init(data: .init(id: pointID))
            )
        )
        let request = InAppPurchasePriceScheduleCreateRequest(
            data: .init(relationships: .init(
                inAppPurchase: .init(data: .init(id: id)),
                baseTerritory: .init(data: .init(id: territory)),
                manualPrices: .init(data: [.init(id: localID)])
            )),
            included: [.inAppPurchasePriceInlineCreate(price)]
        )
        _ = try await api.inAppPurchasePriceSchedulesCreateInstance(body: request)
    }

    public func setPrice(_ amount: Decimal, territory: TerritoryCode) async throws {
        try await setPrice(amount, territory: territory.rawValue)
    }

    /// Replace the full set of storefronts. Territories omitted from this list lose availability.
    /// An empty list is rejected. Use Apple's low-level API for explicit withdrawal from every storefront.
    public func setAvailability(territories: [String], availableInNewTerritories: Bool) async throws {
        let desired = Set(territories)
        guard !desired.isEmpty, desired.allSatisfy({ TerritoryCode(rawValue: $0) != nil }) else {
            throw AppStoreError.invalidInput
        }
        if let current = try await currentAvailability(),
           current.attributes?.availableInNewTerritories == availableInNewTerritories {
            let page = try await api.inAppPurchaseAvailabilitiesAvailableTerritoriesGetToManyRelationship(
                id: current.id, limit: 200
            )
            let existing = try await api.allResources(from: page, as: TerritoryAttributes.self)
            guard existing.allSatisfy({ $0.type == "territories" }) else { throw AppStoreError.invalidResponse }
            if Set(existing.map(\.id)) == desired { return }
        }
        let request = InAppPurchaseAvailabilityCreateRequest(data: .init(
            attributes: .init(availableInNewTerritories: availableInNewTerritories),
            relationships: .init(
                inAppPurchase: .init(data: .init(id: id)),
                availableTerritories: .init(data: desired.sorted().map { .init(id: $0) })
            )
        ))
        _ = try await api.inAppPurchaseAvailabilitiesCreateInstance(body: request)
    }

    private func currentAvailability() async throws -> IAPResource<InAppPurchaseAvailabilityAttributes>? {
        let page: IAPDocument
        do {
            page = try await api.inAppPurchasesV2InAppPurchaseAvailabilityGetToOneRelated(id: id)
        } catch AppStoreError.http(status: 404, problems: _, retryAfter: _) {
            return nil
        }
        if page.raw["data"] == .null { return nil }
        let resources = try page.decoded(InAppPurchaseAvailabilityAttributes.self)
        guard resources.count == 1, let resource = resources.first,
              resource.type == "inAppPurchaseAvailabilities",
              resource.attributes?.availableInNewTerritories != nil else { throw AppStoreError.invalidResponse }
        return resource
    }

    private func pricePointID(amount: Decimal, territory: String) async throws -> String {
        let page = try await api.inAppPurchasesV2PricePointsGetToManyRelated(
            id: id, filterTerritory: [territory], limit: 8000, include: ["territory"]
        )
        let points = try await api.allResources(from: page, as: InAppPurchasePricePointAttributes.self)
        let locale = Locale(identifier: "en_US_POSIX")
        var matching = Set<String>()
        for point in points {
            // Decimal(string:) accepts partial input, so check the full price string first.
            guard point.type == "inAppPurchasePricePoints", !point.id.isEmpty,
                  let text = point.attributes?.customerPrice,
                  text.range(of: #"^[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
                  let price = Decimal(string: text, locale: locale) else { throw AppStoreError.invalidResponse }
            guard price == amount else { continue }
            guard point.relationships?["territory"]?["data"]?["id"] == .string(territory)
            else { throw AppStoreError.invalidResponse }
            matching.insert(point.id)
        }
        guard let point = matching.first else {
            throw PurchasePricingError.priceUnavailable(amount: amount, territory: territory)
        }
        guard matching.count == 1 else {
            throw PurchasePricingError.ambiguousPrice(amount: amount, territory: territory)
        }
        return point
    }

    private func currentBasePricePointID(territory: String) async throws -> String? {
        let page: IAPDocument
        do {
            page = try await api.inAppPurchasesV2IapPriceScheduleGetToOneRelated(id: id, include: ["baseTerritory"])
        } catch AppStoreError.http(status: 404, problems: _, retryAfter: _) {
            return nil
        }
        if page.raw["data"] == .null { return nil }
        guard page.resources.count == 1, let schedule = page.resources.first,
              schedule["type"] == .string("inAppPurchasePriceSchedules"),
              case .string(let scheduleID) = schedule["id"] else { throw AppStoreError.invalidResponse }
        guard schedule["relationships"]?["baseTerritory"]?["data"]?["id"] == .string(territory) else {
            throw PurchasePricingError.complexSchedule
        }
        let first = try await api.inAppPurchasePriceSchedulesManualPricesGetToManyRelated(
            id: scheduleID, limit: 200, include: ["inAppPurchasePricePoint", "territory"]
        )
        let prices = try await api.allResources(from: first, as: InAppPurchasePriceAttributes.self)
        guard prices.count == 1, let price = prices.first, price.type == "inAppPurchasePrices",
              let attributes = price.attributes, attributes.startDate == nil, attributes.endDate == nil,
              price.relationships?["territory"]?["data"]?["id"] == .string(territory),
              case .string(let pointID) = price.relationships?["inAppPurchasePricePoint"]?["data"]?["id"]
        else { throw PurchasePricingError.complexSchedule }
        return pointID
    }
}
