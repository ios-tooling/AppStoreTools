/// Evidence from a single read. API keys don't expose an authoritative role or write-access list.
public enum StoreRead: String, CaseIterable, Sendable {
    case metadata = "App information", versions = "Versions", beta = "TestFlight groups"
    case reviews = "Customer reviews", analytics = "Analytics requests"
    case purchases = "In-app purchases", subscriptions = "Subscription groups"
}

public enum ReadAccess: String, Sendable {
    case allowed = "Allowed", denied = "Denied", unauthorized = "Authentication failed", unknown = "Unknown"
}

extension AppStoreClient {
    /// Requests a single page with a one-item limit. Never probes a write.
    public func checkReadAccess(_ resource: StoreRead, appID: String) async throws -> ReadAccess {
        do {
            switch resource {
            case .metadata: _ = try await management.appsAppInfosGetToManyRelated(id: appID, limit: 1)
            case .versions: _ = try await management.appsAppStoreVersionsGetToManyRelated(id: appID, limit: 1)
            case .beta: _ = try await management.appsBetaGroupsGetToManyRelated(id: appID, limit: 1)
            case .reviews: _ = try await management.appsCustomerReviewsGetToManyRelated(id: appID, limit: 1)
            case .analytics: _ = try await management.appsAnalyticsReportRequestsGetToManyRelated(id: appID, limit: 1)
            case .purchases: _ = try await inAppPurchases.appsInAppPurchasesV2GetToManyRelated(id: appID, limit: 1)
            case .subscriptions: _ = try await inAppPurchases.appsSubscriptionGroupsGetToManyRelated(id: appID, limit: 1)
            }
            return .allowed
        } catch AppStoreError.http(403, _, _) { return .denied }
          catch AppStoreError.http(401, _, _) { return .unauthorized }
          catch AppStoreError.http(404, _, _) { return .unknown }
    }
}
