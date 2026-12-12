import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AppStoreTools

private actor PricingServer {
    private var responses: [String]
    private(set) var requests = [URLRequest]()
    init(_ responses: [String]) {
        self.responses = [#"{"data":{"type":"inAppPurchases","id":"42","attributes":{}}}"#] + responses
    }

    nonisolated func product() async throws -> PurchaseProduct {
        let client = AppStoreClient(tokenProvider: { "token" }) { request in try await self.respond(request) }
        return try await client.purchases.get(id: "42")
    }

    private func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        let body = try #require(responses.first)
        responses.removeFirst()
        let status = body == "404" ? 404 : request.httpMethod == "POST" ? 201 : 200
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
}

private let pricePoint = #"{"id":"p","type":"inAppPurchasePricePoints","attributes":{"customerPrice":"9.990"},"relationships":{"territory":{"data":{"type":"territories","id":"USA"}}}}"#
private let points = #"{"data":[\#(pricePoint)]}"#
private let schedule = #"{"data":{"type":"inAppPurchasePriceSchedules","id":"s","relationships":{"baseTerritory":{"data":{"type":"territories","id":"USA"}}}}}"#
private let prices = #"{"data":[{"id":"existing","type":"inAppPurchasePrices","attributes":{"manual":true,"startDate":null,"endDate":null},"relationships":{"territory":{"data":{"id":"USA"}},"inAppPurchasePricePoint":{"data":{"id":"p"}}}}]}"#
private let availability = #"{"data":{"type":"inAppPurchaseAvailabilities","id":"a","attributes":{"availableInNewTerritories":false}}}"#

struct ProductPricingTests {
    @Test func createsExactPriceScheduleAndSkipsReplay() async throws {
        let first = #"{"data":[],"links":{"next":"https://api.appstoreconnect.apple.com/v2/inAppPurchases/42/pricePoints?cursor=2"}}"#
        let server = PricingServer([first, points, "404", schedule, points, schedule, prices])
        let product = try await server.product()
        try await product.setPrice(9.99, territory: .usa)
        try await product.setPrice(9.99, territory: "USA")
        let requests = await server.requests
        let writes = requests.filter { $0.httpMethod == "POST" }
        #expect(writes.count == 1)
        #expect(writes.first?.url?.path == "/v1/inAppPurchasePriceSchedules")
        let body = try #require(writes.first?.httpBody)
        let json = try JSONDecoder().decode(IAPValue.self, from: body)
        let links = json["data"]?["relationships"]
        #expect(links?["inAppPurchase"]?["data"]?["id"] == .string("42"))
        #expect(links?["baseTerritory"]?["data"]?["id"] == .string("USA"))
        let items = try #require(json["included"]).decode([IAPValue].self)
        let price = try #require(items.first)
        let manual = try #require(links?["manualPrices"]?["data"]).decode([IAPValue].self)
        #expect(manual.first?["id"] == price["id"])
        #expect(price["relationships"]?["inAppPurchasePricePoint"]?["data"]?["id"] == .string("p"))
        #expect(requests.last?.url?.path == "/v1/inAppPurchasePriceSchedules/s/manualPrices")
    }

    @Test func rejectsUnavailableAmbiguousAndComplexPricesWithoutWriting() async throws {
        let duplicate = pricePoint.replacingOccurrences(of: #""p""#, with: #""other""#)
        let dated = prices.replacingOccurrences(of: #""startDate":null"#, with: #""startDate":"2030-01-01""#)
        let server = PricingServer([points, #"{"data":[\#(pricePoint),\#(duplicate)]}"#, points, schedule, dated])
        let product = try await server.product()
        await #expect(throws: PurchasePricingError.priceUnavailable(amount: 10, territory: "USA")) {
            try await product.setPrice(10, territory: .usa)
        }
        await #expect(throws: PurchasePricingError.ambiguousPrice(amount: 9.99, territory: "USA")) {
            try await product.setPrice(9.99, territory: .usa)
        }
        await #expect(throws: PurchasePricingError.complexSchedule) {
            try await product.setPrice(9.99, territory: .usa)
        }
        #expect(await server.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func availabilityComparesEveryPageAndCanonicalizesTheSet() async throws {
        let page1 = #"{"data":[{"id":"USA","type":"territories"}],"links":{"next":"https://api.appstoreconnect.apple.com/v1/inAppPurchaseAvailabilities/a/relationships/availableTerritories?cursor=2"}}"#
        let page2 = #"{"data":[{"id":"CAN","type":"territories"}]}"#
        let server = PricingServer([#"{"data":null}"#, availability, availability, page1, page2])
        let product = try await server.product()
        try await product.setAvailability(territories: ["USA", "CAN", "USA"], availableInNewTerritories: false)
        try await product.setAvailability(territories: ["USA", "CAN"], availableInNewTerritories: false)
        let writes = await server.requests.filter { $0.httpMethod == "POST" }
        #expect(writes.count == 1)
        #expect(writes.first?.url?.path == "/v1/inAppPurchaseAvailabilities")
        let body = try #require(writes.first?.httpBody)
        let json = try JSONDecoder().decode(IAPValue.self, from: body)
        let links = json["data"]?["relationships"]
        let ids = try #require(links?["availableTerritories"]?["data"]).decode([IAPValue].self)
        #expect(ids.compactMap { $0["id"] } == [.string("CAN"), .string("USA")])
        #expect(json["data"]?["attributes"]?["availableInNewTerritories"] == .bool(false))
        #expect(await server.requests.last?.url?.query == "cursor=2")
    }
}
