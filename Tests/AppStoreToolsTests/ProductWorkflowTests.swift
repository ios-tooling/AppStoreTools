import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AppStoreTools

private actor ProductServer {
    var requests: [URLRequest] = []
    var replies: [String?]

    init(_ replies: [String?]) { self.replies = replies }

    nonisolated var catalog: PurchaseCatalog {
        AppStoreClient(tokenProvider: { "test" }) { request in
            try await self.respond(request)
        }.purchases
    }

    func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        try #require(!replies.isEmpty)
        guard let text = replies.removeFirst() else { throw URLError(.timedOut) }
        let status = request.httpMethod == "POST" ? 201 : 200
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(text.utf8), response)
    }

    var writes: [String] {
        requests.filter { $0.httpMethod != "GET" }.compactMap { $0.url?.path }
    }

    func body(at index: Int) throws -> IAPValue {
        try #require(requests.indices.contains(index))
        return try JSONDecoder().decode(IAPValue.self, from: #require(requests[index].httpBody))
    }
}

@Suite struct ProductWorkflowTests {
    private let app = App(id: "10", bundleID: "com.example.app", name: "Example")
    private let row = #"{"type":"inAppPurchases","id":"21","attributes":{"name":"Gold","productId":"com.example.gold","inAppPurchaseType":"CONSUMABLE","state":"MISSING_METADATA"}}"#
    private let localized = #"{"type":"inAppPurchaseLocalizations","id":"34","attributes":{"name":"Gold","locale":"en-US","description":"A bag of gold"}}"#
    private let points = #"{"data":[{"type":"inAppPurchasePricePoints","id":"7","attributes":{"customerPrice":"9.99"},"relationships":{"territory":{"data":{"type":"territories","id":"USA"}}}}]}"#
    private let empty = #"{"data":[]}"#
    private let none = #"{"data":null}"#
    private var product: String { #"{"data":\#(row)}"# }
    private var list: String { #"{"data":[\#(row)]}"# }
    private var localizations: String { #"{"data":[\#(localized)]}"# }

    private var draft: PurchaseDraft {
        .init(name: "Gold", productID: "com.example.gold", type: .consumable,
              localizations: [.init(locale: "en-US", name: "Gold", description: "A bag of gold")],
              price: 9.99, baseTerritory: "USA", territories: ["USA", "CAN"])
    }

    @Test func resumeAfterUncertainWrite() async throws {
        let server = ProductServer([
            empty, product, empty, nil, // localization saved by Apple before the connection timed out
            list, localizations, points, none, none, none, none, product
        ])
        await #expect(throws: URLError(.timedOut)) {
            try await server.catalog.prepare(app: app, draft: draft)
        }
        let ready = try await server.catalog.prepare(app: app, draft: draft)
        #expect(ready.id == "21")
        #expect(await server.replies.isEmpty)
        #expect(await server.writes == [
            "/v2/inAppPurchases", "/v1/inAppPurchaseLocalizations",
            "/v1/inAppPurchasePriceSchedules", "/v1/inAppPurchaseAvailabilities"
        ])
        let create = try await server.body(at: 1)
        #expect(create["data"]?["relationships"]?["app"]?["data"]?["id"] == .string("10"))
        let localization = try await server.body(at: 3)
        #expect(localization["data"]?["relationships"]?["inAppPurchaseV2"]?["data"]?["id"] == .string("21"))
    }

    @Test func exactMatchAcrossPagesAndNoOpReplay() async throws {
        let first = #"{"data":[],"links":{"next":"https://api.appstoreconnect.apple.com/v1/apps/10/inAppPurchasesV2?cursor=2"}}"#
        let schedule = #"{"data":{"type":"inAppPurchasePriceSchedules","id":"s","relationships":{"baseTerritory":{"data":{"id":"USA"}}}}}"#
        let prices = #"{"data":[{"type":"inAppPurchasePrices","id":"a","attributes":{},"relationships":{"territory":{"data":{"id":"USA"}},"inAppPurchasePricePoint":{"data":{"id":"7"}}}}]}"#
        let availability = #"{"data":{"type":"inAppPurchaseAvailabilities","id":"3","attributes":{"availableInNewTerritories":false}}}"#
        let territories = #"{"data":[{"type":"territories","id":"USA"},{"type":"territories","id":"CAN"}]}"#
        let server = ProductServer([first, list, localizations, points, schedule, prices, availability, territories, product])
        _ = try await server.catalog.prepare(app: app, draft: draft)
        let initial = try #require(await server.requests.first?.url)
        let items = URLComponents(url: initial, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items == [.init(name: "filter[productId]", value: draft.productID)])
        #expect(await server.writes.isEmpty)
        #expect(await server.replies.isEmpty)
    }

    @Test func rejectAmbiguityAndConflicts() async {
        let duplicate = #"{"data":[\#(row),\#(row)]}"#
        let cases: [(String, PurchaseWorkflowError)] = [
            (duplicate, .ambiguousProduct(draft.productID)),
            (list.replacingOccurrences(of: "Gold", with: "Silver"), .conflictingProduct(draft.productID)),
            (list.replacingOccurrences(of: "MISSING_METADATA", with: "APPROVED"), .cannotPrepare(state: "APPROVED"))
        ]
        for (response, error) in cases {
            let server = ProductServer([response])
            await #expect(throws: error) { try await server.catalog.prepare(app: app, draft: draft) }
            #expect(await server.writes.isEmpty)
        }
    }

    @Test func localizeOnlyChangedFields() async throws {
        let server = ProductServer([product, localizations, none])
        let item = try await server.catalog.get(id: "21")
        try await item.localize(.english, name: "Gold coins")
        #expect(await server.writes == ["/v1/inAppPurchaseLocalizations/34"])
        let body = try await server.body(at: 2)
        #expect(body["data"]?["attributes"] == .object(["name": .string("Gold coins")]))
    }

    @Test func submissionRequiresCurrentReadiness() async throws {
        let ready = product.replacingOccurrences(of: "MISSING_METADATA", with: "READY_TO_SUBMIT")
        let submitted = product.replacingOccurrences(of: "MISSING_METADATA", with: "WAITING_FOR_REVIEW")
        let server = ProductServer([product, ready, none, submitted])
        let item = try await server.catalog.get(id: "21")
        try await item.submitForReview()
        await #expect(throws: PurchaseWorkflowError.cannotSubmit(state: "WAITING_FOR_REVIEW")) {
            try await item.submitForReview()
        }
        #expect(await server.writes == ["/v1/inAppPurchaseSubmissions"])
        let body = try await server.body(at: 2)
        #expect(body["data"]?["relationships"]?["inAppPurchaseV2"]?["data"]?["id"] == .string("21"))
    }

    @Test func screenshotResumesAndVerifiesChecksum() async throws {
        let reservation = #"{"data":{"id":"9","type":"inAppPurchaseAppStoreReviewScreenshots","attributes":{"fileName":"review.png","fileSize":3,"assetDeliveryState":{"state":"AWAITING_UPLOAD"}}}}"#
        let done = #"{"data":{"id":"9","type":"inAppPurchaseAppStoreReviewScreenshots","attributes":{"sourceFileChecksum":"900150983cd24fb0d6963f7d28e17f72","assetDeliveryState":{"state":"COMPLETE"}}}}"#
        let server = ProductServer([product, none, reservation, reservation, done, done, done])
        let item = try await server.catalog.get(id: "21")
        let image = PurchaseReviewScreenshot(data: Data("abc".utf8), fileName: "review.png")
        await #expect(throws: URLError(.timedOut)) {
            try await item.uploadScreenshot(image) { _, _ in throw URLError(.timedOut) }
        }
        try await item.uploadScreenshot(image) { upload, bytes in
            #expect(upload.resources.first?["id"] == .string("9"))
            #expect(bytes == image.data)
        }
        try await item.uploadReviewScreenshot(image.data, fileName: image.fileName)
        await #expect(throws: PurchaseWorkflowError.conflictingReviewScreenshot("9")) {
            try await item.uploadReviewScreenshot(Data("xyz".utf8), fileName: image.fileName)
        }
        #expect(await server.writes == [
            "/v1/inAppPurchaseAppStoreReviewScreenshots", "/v1/inAppPurchaseAppStoreReviewScreenshots/9"
        ])
        let commit = try await server.body(at: 4)
        #expect(commit["data"]?["attributes"]?["sourceFileChecksum"] == .string("900150983cd24fb0d6963f7d28e17f72"))
        #expect(commit["data"]?["attributes"]?["uploaded"] == .bool(true))
    }
}

extension ProductWorkflowTests {
    @Test func fileRoundTripsAndRejectsInvalidData() throws {
        let record = PurchaseRecord(productID: "com.example.gold", name: "=Coins, \"Gold\"\r\n🔑", type: .consumable,
            price: 9.99, baseTerritory: "USA", territories: ["USA","CAN"], availableInNewTerritories: false,
            localizations: [.init(locale: "fr-FR", name: "Pièces", description: "Avec, virgule\net retour")])
        for kind in PurchaseFile.allCases {
            let encoded = try kind.encode([record])
            let decoded = try kind.decode(encoded)
            #expect(decoded == [record])
            #expect(throws: PurchaseBatchError.invalidProduct(record.productID)) { try kind.encode([record, record]) }
            var invalid = record
            invalid.territories = []
            #expect(throws: PurchaseBatchError.invalidProduct(record.productID)) { try kind.encode([invalid]) }
        }
        let csv = try PurchaseFile.csv.encode([record])
        #expect(String(decoding: csv, as: UTF8.self).contains("'=Coins"))
        #expect(throws: PurchaseBatchError.invalidFile) { try PurchaseFile.csv.decode(csv + Data("\"unfinished".utf8)) }
    }

    @Test func exportCompareAndSkipUnchanged() async throws {
        let server = ProductServer([list, localizations, none, none, list, localizations, none, none])
        let exported = try await server.catalog.export(for: app)
        #expect(exported.records.first?.localizations?.first?.name == "Gold")
        let plan = try await server.catalog.preview(exported.records, for: app)
        #expect(plan.changes.isEmpty)
        try await plan.apply()
        #expect(await server.writes.isEmpty)
        #expect(await server.replies.isEmpty)
    }

    @Test func batchConflictsBlockWrites() async throws {
        let server = ProductServer([list, localizations, none, none, list, empty, none, none])
        let record = PurchaseRecord(productID: "com.example.gold", name: "New", type: .consumable)
        let plan = try await server.catalog.preview([record], for: app)
        #expect(plan.changes.first?.details == ["Rename Gold → New"])
        await #expect(throws: PurchaseBatchError.stale(record.productID)) { try await plan.apply() }
        #expect(await server.writes.isEmpty)
    }

    @Test func batchResumeAfterCreationAndInterruptedLocalization() async throws {
        let server = ProductServer([empty, empty, product, empty, nil, list, empty, none, none,
                                    list, empty, none, none, empty, #"{"data":\#(localized)}"#])
        let record = PurchaseRecord(productID: "com.example.gold", name: "Gold", type: .consumable,
                                    localizations: [.init(locale: "en-US", name: "Gold")])
        let plan = try await server.catalog.preview([record], for: app)
        #expect(await server.writes.isEmpty)
        await #expect(throws: URLError(.timedOut)) { try await plan.apply() }
        let resumed = try await server.catalog.preview([record], for: app)
        #expect(resumed.changes.count == 1)
        #expect(resumed.changes.first?.current?.name == "Gold")
        let tracker = BatchTracker()
        try await resumed.apply { await tracker.append($0.completed) }
        #expect(await tracker.counts == [0,1])
        #expect(await server.writes == ["/v2/inAppPurchases", "/v1/inAppPurchaseLocalizations", "/v1/inAppPurchaseLocalizations"])
        #expect(await server.replies.isEmpty)
    }

    @Test func batchPriceAndAvailability() async throws {
        let server = ProductServer([list, empty, none, none, list, empty, none, none,
                                    points, none, none, none, none])
        let record = PurchaseRecord(productID: "com.example.gold", name: "Gold", type: .consumable,
            price: 9.99, baseTerritory: "USA", territories: ["USA","CAN"], availableInNewTerritories: false)
        let plan = try await server.catalog.preview([record], for: app)
        #expect(plan.changes.first?.details.contains("Add CAN, USA") == true)
        #expect(await server.writes.isEmpty)
        try await plan.apply()
        #expect(await server.writes == ["/v1/inAppPurchasePriceSchedules", "/v1/inAppPurchaseAvailabilities"])
        #expect(await server.replies.isEmpty)
    }
}

private actor BatchTracker {
    var counts = [Int]()
    func append(_ count: Int) { counts.append(count) }
}
