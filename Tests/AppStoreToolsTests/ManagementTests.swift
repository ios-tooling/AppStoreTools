import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AppStoreTools

@Test func analyticsUsesSignedURLWithoutBearer() async throws {
    let client = AppStoreClient(tokenProvider: { "fixture" }) { request in
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        if url.host == "api.appstoreconnect.apple.com" {
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            #expect(url.path == "/v1/analyticsReportSegments/a")
            return (Data(#"{"data":{"type":"analyticsReportSegments","id":"a","attributes":{"url":"https://cdn.example/report?sig=a%2Bb","sizeInBytes":2}}}"#.utf8), response)
        }
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(url.absoluteString == "https://cdn.example/report?sig=a%2Bb")
        return (Data([1, 2]), response)
    }
    let result = try await client.management.downloadAnalyticsSegment(id: "a")
    #expect(result == Data([1, 2]))
}

@Test func salesReportPreservesBytes() async throws {
    let client = AppStoreClient(tokenProvider: { "fixture" }) { request in
        let url = try #require(request.url)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/a-gzip")
        return (Data([31,139,8]), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
    let bytes = try await client.management.salesReportsGetCollection(filterVendorNumber: ["123"],
        filterReportType: ["SALES"], filterReportSubType: ["SUMMARY"], filterFrequency: ["DAILY"])
    #expect(bytes == Data([31,139,8]))
}

@Test func permissionChecksOnlyUseGET() async throws {
    for (status, expected) in [(200, ReadAccess.allowed), (403, .denied), (401, .unauthorized), (404, .unknown)] {
        let client = AppStoreClient(tokenProvider: { "fixture" }, retryPolicy: .disabled) { request in
            let url = try #require(request.url)
            #expect(request.httpMethod == "GET")
            #expect(url.path.hasPrefix("/v1/apps/42/"))
            #expect(url.query == "limit=1")
            return (Data(#"{"data":[]}"#.utf8), try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
        }
        for resource in StoreRead.allCases {
            let actual = try await client.checkReadAccess(resource, appID: "42")
            #expect(actual == expected)
        }
    }
}
