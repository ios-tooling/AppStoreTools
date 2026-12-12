import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import AppStoreTools

private let app = #"{"id":"1","attributes":{"name":"Example","bundleId":"com.example"}}"#
private let apps = #"{"data":[\#(app)]}"#
private let version = #"{"id":"2","attributes":{"versionString":"1.0","platform":"MAC_OS","appVersionState":"NEW_STATE"},"relationships":{"build":{"data":null}}}"#

private actor Server {
    var replies: [String]
    var requests = [URLRequest]()
    init(_ replies: [String]) { self.replies = replies }

    nonisolated func client(status: Int = 200) -> AppStoreClient {
        AppStoreClient(tokenProvider: { "example" }, retryPolicy: .disabled) { request in
            try await self.respond(request, status: status)
        }
    }

    func respond(_ request: URLRequest, status: Int) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        #expect(request.httpMethod == "GET")
        #expect(url.host == "api.appstoreconnect.apple.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer example")
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                   headerFields: ["Retry-After": "10"]))
        guard !replies.isEmpty else { throw AppStoreError.invalidResponse }
        return (Data(replies.removeFirst().utf8), response)
    }
}

@Test func releaseWithBuildAndNotes() async throws {
    let linked = version.replacingOccurrences(of: "null", with: #"{"type":"builds","id":"3"}"#)
    let server = Server([
        apps,
        #"{"data":[\#(linked)],"included":[{"type":"builds","id":"3","attributes":{"version":"45","processingState":"VALID"}}]}"#,
        #"{"data":[{"id":"4","attributes":{"locale":"fr-FR"}}],"links":{"next":"https://api.appstoreconnect.apple.com/v1/appStoreVersions/2/appStoreVersionLocalizations?cursor=abc"}}"#,
        #"{"data":[{"id":"5","attributes":{"locale":"en-US","whatsNew":"Fixed"}}]}"#
    ])
    let release = try await server.client().release(bundleID: "com.example", platform: .macOS, version: "1.0")
    #expect(release.state == "NEW_STATE")
    #expect(release.build?.number == "45")
    #expect(release.localizations.map(\.locale) == ["en-US", "fr-FR"])
    #expect(release.localizations.first?.whatsNew == "Fixed")
    let urls = await server.requests.compactMap(\.url)
    #expect(urls.map(\.path) == ["/v1/apps", "/v1/apps/1/appStoreVersions",
                               "/v1/appStoreVersions/2/appStoreVersionLocalizations",
                               "/v1/appStoreVersions/2/appStoreVersionLocalizations"])
    let queries = urls.map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
    try #require(queries.count == 4)
    #expect(queries[0] == [URLQueryItem(name: "filter[bundleId]", value: "com.example")])
    #expect(queries[1].contains(URLQueryItem(name: "filter[platform]", value: "MAC_OS")))
    #expect(queries[1].contains(URLQueryItem(name: "filter[versionString]", value: "1.0")))
    #expect(queries[1].contains(URLQueryItem(name: "include", value: "build")))
    #expect(urls.last?.query == "cursor=abc")
}

@Test func unattachedBuild() async throws {
    let server = Server([apps, #"{"data":[\#(version)]}"#, #"{"data":[]}"#])
    let release = try await server.client().release(bundleID: "com.example", platform: .macOS, version: "1.0")
    #expect(release.build == nil)
    #expect(release.localizations.isEmpty)
}

@Test func exactSelection() async {
    let cases: [([String], AppStoreError)] = [
        ([#"{"data":[]}"#], .appNotFound),
        ([#"{"data":[\#(app),\#(app)]}"#], .ambiguousApp),
        ([apps, #"{"data":[]}"#], .versionNotFound),
        ([apps, #"{"data":[\#(version),\#(version)]}"#], .ambiguousVersion)
    ]
    for (responses, expected) in cases {
        await #expect(throws: expected) {
            try await Server(responses).client().release(bundleID: "com.example", platform: .macOS, version: "1.0")
        }
    }
}

@Test(arguments: ["https://example.org/v1/apps", "http://api.appstoreconnect.apple.com/v1/apps",
                  "https://api.appstoreconnect.apple.com/v1/users", "https://api.appstoreconnect.apple.com/v1/apps"])
func rejectsUnsafeOrRepeatedLinks(_ next: String) async {
    let server = Server([#"{"data":[],"links":{"next":"\#(next)"}}"#])
    await #expect(throws: AppStoreError.invalidPagination) { try await server.client().apps() }
    #expect(await server.requests.count == 1)
}

@Test func rateLimit() async {
    let server = Server([#"{"errors":[{"code":"RATE_LIMIT_EXCEEDED","detail":"Wait"}]}"#])
    let problem = APIProblem(id: nil, code: "RATE_LIMIT_EXCEEDED", title: nil, detail: "Wait")
    await #expect(throws: AppStoreError.http(status: 429, problems: [problem], retryAfter: "10")) {
        try await server.client(status: 429).apps()
    }
}

@Test func invalidToken() async {
    let client = AppStoreClient(tokenProvider: { "token\r\n" }) { _ in
        Issue.record("Unexpected network request")
        throw AppStoreError.invalidResponse
    }
    await #expect(throws: AppStoreError.invalidToken) { try await client.apps() }
}
