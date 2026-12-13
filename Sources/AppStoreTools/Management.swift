import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension AppStoreClient {
    public var management: StoreManagement { StoreManagement(client: self) }

    // Analytics segments use Apple's pre-signed URL, without the API bearer token.
    func downloadSegment(_ url: URL) async throws -> Data {
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              url.fragment == nil, url.port == nil || url.port == 443 else { throw AppStoreError.invalidInput }
        let (data, response) = try await transport(URLRequest(url: url))
        guard response.url == url, response.statusCode == 200 else { throw AppStoreError.invalidResponse }
        return data
    }
}

public struct StoreManagement: Sendable {
    let client: AppStoreClient
    public var typed: Typed { Typed(api: self) }
    public struct Typed: Sendable {
        let api: StoreManagement
        public func nextPage<P, I>(after page: PurchaseModels.Response<P, I>) async throws -> PurchaseModels.Response<P, I>? {
            guard let next = try await api.nextPage(after: page.document) else { return nil }
            return try .init(document: next)
        }
    }
    func endpoint(_ path: String, id: String?, query: [String:String?]) throws -> URL {
        try client.inAppPurchases.endpoint(path, id: id, query: query)
    }
    public func nextPage(after page: IAPDocument) async throws -> IAPDocument? {
        try await client.inAppPurchases.nextPage(after: page)
    }
    public func downloadAnalyticsSegment(id: String) async throws -> Data {
        let segment = try await typed.analyticsReportSegmentsGetInstance(id: id).data
        guard segment.id == id, let address = segment.attributes?.url, let url = URL(string: address) else {
            throw AppStoreError.invalidResponse
        }
        let data = try await client.downloadSegment(url)
        if let size = segment.attributes?.sizeInBytes, data.count != size { throw AppStoreError.invalidResponse }
        return data
    }
}
