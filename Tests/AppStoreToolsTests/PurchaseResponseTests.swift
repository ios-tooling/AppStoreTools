import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AppStoreTools

@Suite("Typed purchase responses")
struct PurchaseResponseTests {
    private func api(_ fixture: String) -> InAppPurchases.Typed {
        AppStoreClient(tokenProvider: { "token" }) { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            let text = url.query == "cursor=second" ? #"{"data":[]}"# : fixture
            return (Data(text.utf8), response)
        }.inAppPurchases.typed
    }

    @Test func collectionWithIncludedResourcesAndCursor() async throws {
        let api = api("""
            {
              "data": [{
                "id": "7", "type": "inAppPurchases",
                "attributes": {"productId":"gold", "state":"NEW_STATE", "future":true},
                "relationships": {
                  "inAppPurchaseLocalizations": {
                    "data": [{"id":"9", "type":"inAppPurchaseLocalizations"}],
                    "meta": {"paging":{"total":1, "limit":50}}
                  }
                }
              }],
              "included":[
                {"id":"9","type":"inAppPurchaseLocalizations","attributes":{"locale":"en-US"}},
                {"id":"10","type":"futurePurchaseResource"}
              ],
              "links":{"self":"https://api.appstoreconnect.apple.com/v1/apps/1/inAppPurchasesV2",
                       "next":"https://api.appstoreconnect.apple.com/v1/apps/1/inAppPurchasesV2?cursor=second"},
              "meta":{"paging":{"total":2,"limit":1,"nextCursor":"second"}}
            }
            """)
        let page = try await api.appsInAppPurchasesV2GetToManyRelated(id: "1", include: ["inAppPurchaseLocalizations"])
        let product = try #require(page.data.first)
        #expect(product.attributes?.productId == "gold")
        #expect(product.attributes?.state == "NEW_STATE")
        #expect(page.document.resources.first?["attributes"]?["future"] == .bool(true))
        #expect(page.links?.current?.hasSuffix("/inAppPurchasesV2") == true)
        #expect(page.meta?.paging?.nextCursor == "second")
        let locales = try #require(product.relationships?.inAppPurchaseLocalizations)
        #expect(locales.meta?.paging?.total == 1)
        guard case .inAppPurchaseLocalization(let locale) = page.included.first else {
            Issue.record("A side-loaded localization should decode by resource type")
            return
        }
        #expect(locales.data?.first?.id == locale.id)
        #expect(locale.attributes?.locale == "en-US")
        guard case .unknown(let future) = page.included.last else {
            Issue.record("Unexpected resource types should be preserved")
            return
        }
        #expect(future["id"] == .string("10"))
        let next = try await api.nextPage(after: page)
        #expect(next?.data.isEmpty == true)
        if let next { #expect(try await api.nextPage(after: next) == nil) }
    }

    @Test func subscriptionAndGroup() async throws {
        let api = api("""
            {"data":{"id":"1","type":"subscriptions","attributes":{"groupLevel":2},
              "relationships":{"group":{"data":{"id":"2","type":"subscriptionGroups"}},
                               "pricePoints":{"links":{"related":"https://example.org/points"}}}},
             "included":[{"id":"2","type":"subscriptionGroups","attributes":{"referenceName":"Pro"}}]}
            """)
        let response = try await api.subscriptionsGetInstance(id: "1", include: ["group"])
        #expect(response.data.attributes?.groupLevel == 2)
        #expect(response.data.relationships?.pricePoints?.links?.related == "https://example.org/points")
        guard case .subscriptionGroup(let group) = response.included.first else {
            Issue.record("Missing subscription group")
            return
        }
        #expect(response.data.relationships?.group?.data?.id == group.id)
        #expect(group.attributes?.referenceName == "Pro")
    }

    @Test func emptyToOneRelationships() async throws {
        let api = api(#"{"data":null}"#)
        let relationship = try await api.inAppPurchasesV2PromotedPurchaseGetToOneRelationship(id: "7")
        let related = try await api.inAppPurchasesV2PromotedPurchaseGetToOneRelated(id: "7")
        #expect(relationship.data == nil)
        #expect(related.data == nil)
    }

    @Test func nestedAssetVariants() async throws {
        let api = api("""
            {"data":{"id":"6","type":"appAssetLibraryImages",
              "attributes":{"state":"AWAITING_UPLOAD","fileName":"img.png","uploadOperations":[
                {"method":"PUT","offset":0,"length":100,"requestHeaders":[{"name":"X-Part","value":"first"}]}
              ]}}}
            """)
        let response = try await api.appAssetLibraryImagesGetInstance(id: "6")
        #expect(response.data.attributes?.fileName == "img.png")
        let part = try #require(response.data.attributes?.uploadOperations?.first)
        #expect(part.length == 100)
        #expect(part.requestHeaders?.first?.value == "first")
    }

    @Test func wrongResourceKind() async {
        let api = api(#"{"data":{"id":"7","type":"subscriptions"}}"#)
        await #expect(throws: DecodingError.self) {
            try await api.inAppPurchasesV2GetInstance(id: "7")
        }
    }
}
