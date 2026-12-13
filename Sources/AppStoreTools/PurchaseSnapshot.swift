import Foundation

// Snapshot the full storefront set before offering any replacement.
public struct PurchaseStorefronts: Equatable, Sendable {
    public init() {}
    public var codes = Set<String>()
    public var includeFuture = false

    public static func load(_ api: InAppPurchases.Typed, id: String) async throws -> Self {
        let resource: PurchaseModels.InAppPurchaseAvailability?
        do {
            resource = try await api.inAppPurchasesV2InAppPurchaseAvailabilityGetToOneRelated(id: id).data
        } catch AppStoreError.http(status: 404, problems: _, retryAfter: _) {
            return Self()
        }
        guard let resource else { return Self() }
        guard let future = resource.attributes?.availableInNewTerritories else { throw AppStoreError.invalidResponse }
        var result = Self()
        result.includeFuture = future
        var page: PurchaseModels.InAppPurchaseAvailabilityAvailableTerritoriesLinkagesResponse? =
            try await api.inAppPurchaseAvailabilitiesAvailableTerritoriesGetToManyRelationship(id: resource.id, limit: 200)
        while let current = page {
            for link in current.data {
                guard link.type == "territories", TerritoryCode(rawValue: link.id) != nil else {
                    throw AppStoreError.invalidResponse
                }
                result.codes.insert(link.id)
            }
            page = try await api.nextPage(after: current)
        }
        return result
    }
}

public struct PurchaseBasePrice: Equatable, Sendable {
    public var territory = ""
    public var amount = ""
    public var complex = false

    public static func load(_ api: InAppPurchases.Typed, id: String) async throws -> Self {
        let schedule: PurchaseModels.InAppPurchasePriceSchedule?
        do {
            schedule = try await api.inAppPurchasesV2IapPriceScheduleGetToOneRelated(id: id, include: ["baseTerritory"]).data
        } catch AppStoreError.http(status: 404, problems: _, retryAfter: _) {
            return Self()
        }
        guard let schedule else { return Self() }
        let prices = try await api.inAppPurchasePriceSchedulesManualPricesGetToManyRelated(
            id: schedule.id, limit: 2, include: ["inAppPurchasePricePoint", "territory"]
        )
        guard let territory = schedule.relationships?.baseTerritory?.data?.id,
              prices.data.count == 1, prices.links?.next == nil, let current = prices.data.first,
              current.attributes?.startDate == nil, current.attributes?.endDate == nil,
              current.relationships?.territory?.data?.id == territory,
              let pointID = current.relationships?.inAppPurchasePricePoint?.data?.id else {
            return Self(complex: true)
        }
        for related in prices.included {
            if case .inAppPurchasePricePoint(let point) = related, point.id == pointID,
               let price = point.attributes?.customerPrice {
                return Self(territory: territory, amount: price)
            }
        }
        throw AppStoreError.invalidResponse
    }
}
