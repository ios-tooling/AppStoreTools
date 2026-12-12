import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AppStoreTools

func checking(_ verb: String, _ path: String, _ status: Int, _ media: String,
              _ query: [String: String], _ body: Bool, response fixture: String = "") -> InAppPurchases {
    AppStoreClient(tokenProvider: { "token" }) { request in
        let url = try #require(request.url)
        #expect(url.scheme == "https")
        #expect(url.host == "api.appstoreconnect.apple.com")
        #expect(url.path == path)
        #expect(request.httpMethod == verb)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(request.value(forHTTPHeaderField: "Accept") == media)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.count == query.count)
        for item in items { #expect(query[item.name] == item.value) }
        #expect((request.httpBody != nil) == body)
        if let bytes = request.httpBody {
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let json = try JSONDecoder().decode(IAPValue.self, from: bytes)
            #expect(json["data"] != nil)
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        let text = status == 204 ? "" : media == "text/csv" ? "code\nabc" : fixture
        return (Data(text.utf8), response)
    }.inAppPurchases
}

@Test func createAndClearReviewNote() throws {
    let request = InAppPurchaseV2CreateRequest(data: .init(
        attributes: .init(name: "Gold", productId: "gold", inAppPurchaseType: .consumable),
        relationships: .init(app: .init(data: .init(id: "42")))
    ))
    let json = try JSONDecoder().decode(IAPValue.self, from: JSONEncoder().encode(request))
    #expect(json["data"]?["type"] == .string("inAppPurchases"))
    #expect(json["data"]?["attributes"]?["inAppPurchaseType"] == .string("CONSUMABLE"))
    #expect(json["data"]?["relationships"]?["app"]?["data"]?["id"] == .string("42"))
    let edit = InAppPurchaseV2UpdateRequest(data: .init(id: "7", attributes: .init(reviewNote: .null)))
    let changed = try JSONDecoder().decode(IAPValue.self, from: JSONEncoder().encode(edit))
    #expect(changed["data"]?["attributes"] == .object(["reviewNote": .null]))
}

@Test func purchasePagination() async throws {
    let api = AppStoreClient(tokenProvider: { "token" }) { request in
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let text = url.query == "cursor=2"
            ? #"{"data":[]}"#
            : #"{"data":[{"id":"3","type":"inAppPurchases","attributes":{"state":"FUTURE","productId":"gold"}}],"included":[{"id":"4"}],"links":{"next":"https://api.appstoreconnect.apple.com/v1/apps/1/inAppPurchasesV2?cursor=2"}}"#
        return (Data(text.utf8), response)
    }.inAppPurchases
    let first = try await api.appsInAppPurchasesV2GetToManyRelated(id: "1")
    let products = try first.decoded(InAppPurchaseV2Attributes.self)
    #expect(products.first?.attributes?.state == "FUTURE")
    #expect(first.included.first?["id"] == .string("4"))
    let second = try await api.nextPage(after: first)
    #expect(second?.resources.isEmpty == true)
    if let second { #expect(try await api.nextPage(after: second) == nil) }
}

@Test func uploadReservation() async throws {
    let data = Data(#"{"data":{"attributes":{"uploadOperations":[{"url":"https://upload.example/b","method":"PUT","offset":2,"length":1},{"url":"https://upload.example/a","method":"PUT","offset":0,"length":2,"requestHeaders":[{"name":"X-Part","value":"first"}]}]}}}"#.utf8)
    let url = try #require(URL(string: "https://api.appstoreconnect.apple.com/v2/inAppPurchaseImages"))
    let reservation = try IAPDocument(data: data, url: url, paginate: false)
    var sent = [Data]()
    try await reservation.upload(Data([1, 2, 3])) { request in
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        if sent.isEmpty { #expect(request.value(forHTTPHeaderField: "X-Part") == "first") }
        sent.append(try #require(request.httpBody))
        return 204
    }
    #expect(sent == [Data([1, 2]), Data([3])])
    await #expect(throws: AppStoreError.invalidInput) {
        try await reservation.upload(Data([1])) { _ in
            Issue.record("Sent invalid bytes")
            return 200
        }
    }
}

@Test func repeatedPurchaseCursor() async throws {
    let api = AppStoreClient(tokenProvider: { "token" }) { request in
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let body = #"{"data":[],"links":{"next":"https://api.appstoreconnect.apple.com/v1/apps/one-1/inAppPurchasesV2"}}"#
        return (Data(body.utf8), response)
    }.inAppPurchases
    await #expect(throws: AppStoreError.invalidPagination) {
        try await api.appsInAppPurchasesV2GetToManyRelated(id: "one-1")
    }
}

@Test func csvPreservesBytesAndEscapesID() async throws {
    let api = AppStoreClient(tokenProvider: { "token" }) { request in
        let url = try #require(request.url)
        #expect(url.absoluteString.contains("/one%2Ftwo%3F/"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data([0, 1, 255]), response)
    }.inAppPurchases
    let csv = try await api.inAppPurchaseOfferCodeOneTimeUseCodesValuesGetToOneRelatedCSV(id: "one/two?")
    #expect(csv == Data([0, 1, 255]))
}
