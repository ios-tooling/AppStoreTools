#if os(iOS) || os(macOS)
import Foundation
import Testing
@testable import AppStoreTools

/// Intercept after Convey has built the session, without making an external request.
private final class StoreProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let client, let url = request.url else { return }
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let status: Int
        let data: Data
        switch (request.httpMethod, url.path) {
        case ("GET", "/v1/apps") where auth == "Bearer redirect":
            status = 307
            data = Data()
        case ("GET", "/v1/apps") where auth == "Bearer fixture":
            status = 429
            data = Data(#"{"errors":[{"code":"RATE_LIMIT_EXCEEDED"}]}"#.utf8)
        case ("PUT", "/part") where auth == nil && url.query == "sig=a%2Bb"
            && request.value(forHTTPHeaderField: "X-Part") == "1":
            status = 204
            data = Data()
        default:
            client.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: status == 307 ? ["Location": "https://target.example/"] : ["Retry-After": "15"])!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: data)
        client.urlProtocolDidFinishLoading(self)
    }
}

@Test func conveyPreservesAppleErrorAndHeaders() async {
    let client = AppStoreClient(tokenProvider: { "fixture" }, retryPolicy: .disabled) { request in
        try await ConveyTransport.send(request, protocols: [StoreProtocol.self])
    }
    let problem = APIProblem(id: nil, code: "RATE_LIMIT_EXCEEDED", title: nil, detail: nil)
    await #expect(throws: AppStoreError.http(status: 429, problems: [problem], retryAfter: "15")) {
        try await client.apps()
    }
}

@Test func conveyPreservesSignedUpload() async throws {
    let data = Data(#"{"data":{"attributes":{"uploadOperations":[{"url":"https://upload.example/part?sig=a%2Bb","method":"PUT","offset":0,"length":2,"requestHeaders":[{"name":"X-Part","value":"1"}]}]}}}"#.utf8)
    let url = try #require(URL(string: "https://api.appstoreconnect.apple.com/v2/inAppPurchaseImages"))
    let document = try IAPDocument(data: data, url: url, paginate: false)
    try await document.upload(Data([1, 2])) { request in
        let (_, response) = try await ConveyTransport.send(request, protocols: [StoreProtocol.self])
        return response.statusCode
    }
}

@Test func conveySurfacesOriginalRedirectStatus() async {
    let client = AppStoreClient(tokenProvider: { "redirect" }) { request in
        try await ConveyTransport.send(request, protocols: [StoreProtocol.self])
    }
    await #expect(throws: AppStoreError.http(status: 307, problems: [], retryAfter: nil)) {
        try await client.apps()
    }
}
#endif
