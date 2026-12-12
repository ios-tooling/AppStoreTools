import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AppStoreTools

private let app = App(id: "42", bundleID: "com.example.store", name: "Store")
private let groupJSON = #"{"type":"subscriptionGroups","id":"g1","attributes":{"referenceName":"Pro"}}"#
private let productJSON = #"{"type":"subscriptions","id":"s1","attributes":{"name":"Monthly","productId":"pro.monthly","subscriptionPeriod":"ONE_MONTH","state":"MISSING_METADATA"}}"#
private let point = #"{"type":"subscriptionPricePoints","id":"p1","attributes":{"customerPrice":"9.99"},"relationships":{"territory":{"data":{"type":"territories","id":"USA"}}}}"#

private actor SubscriptionServer {
    private var responses: [(String, String)]
    private(set) var requests = [URLRequest]()

    init(_ responses: [(String, String)]) { self.responses = responses }

    nonisolated var catalog: SubscriptionCatalog {
        AppStoreClient(tokenProvider: { "test" }) { request in
            try await self.respond(request)
        }.subscriptions
    }

    private func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        let method = try #require(request.httpMethod)
        let route = "\(method) \(url.path)"
        guard !responses.isEmpty else {
            Issue.record("Unexpected request \(route)")
            throw AppStoreError.invalidResponse
        }
        let (expected, body) = responses.removeFirst()
        #expect(route == expected)
        let response = try #require(HTTPURLResponse(url: url, statusCode: method == "POST" ? 201 : 200,
                                                   httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }

    func writes() throws -> [IAPValue] {
        #expect(responses.isEmpty)
        return try requests.compactMap(\.httpBody).map { bytes in
            let body = try JSONDecoder().decode(IAPValue.self, from: bytes)
            return try #require(body["data"])
        }
    }
}

private func fixture(_ steps: [(String, String)]) async throws -> (SubscriptionServer, SubscriptionProduct) {
    let server = SubscriptionServer([
        ("GET /v1/apps/42/subscriptionGroups", #"{"data":[\#(groupJSON)]}"#),
        ("GET /v1/subscriptionGroups/g1/subscriptions", #"{"data":[\#(productJSON)]}"#)
    ] + steps)
    let groups = try await server.catalog.groups(for: app)
    let group = try #require(groups.first)
    let products = try await group.products()
    return (server, try #require(products.first))
}

@Test func subscriptionSetupAndExplicitSubmissions() async throws {
    let server = SubscriptionServer([
        ("POST /v1/subscriptionGroups", #"{"data":\#(groupJSON)}"#),
        ("GET /v1/subscriptionGroups/g1/subscriptionGroupLocalizations", #"{"data":[]}"#),
        ("POST /v1/subscriptionGroupLocalizations", #"{"data":{"type":"subscriptionGroupLocalizations","id":"gl1"}}"#),
        ("POST /v1/subscriptions", #"{"data":\#(productJSON)}"#),
        ("GET /v1/subscriptions/s1/subscriptionLocalizations", #"{"data":[]}"#),
        ("POST /v1/subscriptionLocalizations", #"{"data":{"type":"subscriptionLocalizations","id":"l1"}}"#),
        ("GET /v1/subscriptions/s1/planAvailabilities", #"{"data":[]}"#),
        ("POST /v1/subscriptionPlanAvailabilities", #"{"data":{"type":"subscriptionPlanAvailabilities","id":"a1"}}"#),
        ("POST /v1/subscriptionGroupSubmissions", #"{"data":{"type":"subscriptionGroupSubmissions","id":"gs1"}}"#),
        ("POST /v1/subscriptionSubmissions", #"{"data":{"type":"subscriptionSubmissions","id":"ss1"}}"#)
    ])
    let group = try await server.catalog.createGroup(for: app, referenceName: "Pro")
    try await group.localize("en-US", name: "Pro")
    let product = try await group.create(name: "Monthly", productID: "pro.monthly", period: .oneMonth)
    #expect(product.productID == "pro.monthly")
    try await product.localize("en-US", name: "Monthly", description: "Monthly access")
    try await product.setAvailability(territories: ["USA"], availableInNewTerritories: false, plan: .upfront)
    #expect(await server.requests.count == 8)
    let groupSubmissionID = try await group.submitForReview()
    let submissionID = try await product.submitForReview()
    #expect(groupSubmissionID == "gs1")
    #expect(submissionID == "ss1")
    let writes = try await server.writes()
    try #require(writes.count == 7)
    #expect(writes[0]["relationships"]?["app"]?["data"]?["id"] == .string("42"))
    #expect(writes[1]["relationships"]?["subscriptionGroup"]?["data"]?["id"] == .string("g1"))
    #expect(writes[2]["relationships"]?["group"]?["data"]?["id"] == .string("g1"))
    #expect(writes[2]["attributes"]?["subscriptionPeriod"] == .string("ONE_MONTH"))
    #expect(writes[3]["attributes"]?["description"] == .string("Monthly access"))
    #expect(writes[4]["attributes"]?["planType"] == .string("UPFRONT"))
    #expect(writes[5]["relationships"]?["subscriptionGroup"]?["data"]?["id"] == .string("g1"))
    #expect(writes[6]["relationships"]?["subscription"]?["data"]?["id"] == .string("s1"))
}

@Test func subscriptionUpdatesFollowPaginationAndPreserveUntouchedValues() async throws {
    let (server, product) = try await fixture([
        ("GET /v1/subscriptions/s1/subscriptionLocalizations", #"{"data":[],"links":{"next":"https://api.appstoreconnect.apple.com/v1/subscriptions/s1/subscriptionLocalizations?cursor=2"}}"#),
        ("GET /v1/subscriptions/s1/subscriptionLocalizations", #"{"data":[{"type":"subscriptionLocalizations","id":"l1","attributes":{"name":"Old","locale":"fr-FR","description":"Keep"}}]}"#),
        ("PATCH /v1/subscriptionLocalizations/l1", #"{"data":{"type":"subscriptionLocalizations","id":"l1"}}"#),
        ("GET /v1/subscriptions/s1/planAvailabilities", #"{"data":[{"type":"subscriptionPlanAvailabilities","id":"a1","attributes":{"planType":"UPFRONT","availableInNewTerritories":true}},{"type":"subscriptionPlanAvailabilities","id":"a2","attributes":{"planType":"MONTHLY"}}]}"#),
        ("PATCH /v1/subscriptionPlanAvailabilities/a1", #"{"data":{"type":"subscriptionPlanAvailabilities","id":"a1"}}"#)
    ])
    try await product.localize("fr-FR", name: "Nouveau")
    try await product.setAvailability(territories: ["FRA"], availableInNewTerritories: false, plan: .upfront)
    let writes = try await server.writes()
    try #require(writes.count == 2)
    #expect(writes[0]["attributes"] == .object(["name": .string("Nouveau")]))
    #expect(writes[1]["id"] == .string("a1"))
    #expect(writes[1]["relationships"]?["availableTerritories"]?["data"] == .array([.object([
        "type": .string("territories"), "id": .string("FRA")
    ])]))
}

@Test func subscriptionPriceUsesExactPlanAndTerritory() async throws {
    let (server, product) = try await fixture([
        ("GET /v1/subscriptions/s1/pricePoints", #"{"data":[\#(point)]}"#),
        ("POST /v1/subscriptionPrices", #"{"data":{"type":"subscriptionPrices","id":"price1"}}"#)
    ])
    let id = try await product.setPrice(9.99, territory: "USA", plan: .upfront, preserveCurrentPrice: true)
    #expect(id == "price1")
    let requests = await server.requests
    let url = try #require(requests.first { $0.url?.path.hasSuffix("/pricePoints") == true }?.url)
    let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(items.contains(URLQueryItem(name: "filter[territory]", value: "USA")))
    #expect(items.contains(URLQueryItem(name: "filter[planType]", value: "UPFRONT")))
    let writes = try await server.writes()
    let write = try #require(writes.first)
    #expect(write["attributes"]?["preserveCurrentPrice"] == .bool(true))
    #expect(write["relationships"]?["subscriptionPricePoint"]?["data"]?["id"] == .string("p1"))
}

@Test func subscriptionPriceRejectsAmbiguityAndMissingMatches() async throws {
    let (server, product) = try await fixture([
        ("GET /v1/subscriptions/s1/pricePoints", #"{"data":[\#(point),\#(point)]}"#),
        ("GET /v1/subscriptions/s1/pricePoints", #"{"data":[\#(point)]}"#)
    ])
    await #expect(throws: SubscriptionCatalogError.ambiguousPrice) {
        try await product.setPrice(9.99, territory: "USA", plan: .upfront, preserveCurrentPrice: true)
    }
    await #expect(throws: SubscriptionCatalogError.noMatchingPrice) {
        try await product.setPrice(10, territory: "USA", plan: .upfront, preserveCurrentPrice: true)
    }
    #expect(try await server.writes().isEmpty)
}

@Test func unchangedSubscriptionMetadataProducesNoWrites() async throws {
    let (server, product) = try await fixture([
        ("GET /v1/subscriptions/s1/subscriptionLocalizations", #"{"data":[{"type":"subscriptionLocalizations","id":"l1","attributes":{"name":"Monthly","locale":"en-US","description":"Existing"}}]}"#),
        ("GET /v1/subscriptions/s1/planAvailabilities", #"{"data":[{"type":"subscriptionPlanAvailabilities","id":"a1","attributes":{"planType":"UPFRONT","availableInNewTerritories":false}}]}"#),
        ("GET /v1/subscriptionPlanAvailabilities/a1/relationships/availableTerritories", #"{"data":[{"type":"territories","id":"USA"}]}"#)
    ])
    try await product.localize("en-US", name: "Monthly")
    try await product.setAvailability(territories: ["USA"], availableInNewTerritories: false, plan: .upfront)
    #expect(try await server.writes().isEmpty)
}
