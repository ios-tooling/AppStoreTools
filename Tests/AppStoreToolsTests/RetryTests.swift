import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Testing
@testable import AppStoreTools

private actor ScriptedAPI {
    enum Reply: Sendable {
        case status(Int, [String: String] = [:])
        case failure(URLError.Code)
    }

    private var replies: [Reply]
    var calls = [URLRequest]()
    var delays = [TimeInterval]()

    init(_ replies: Reply...) { self.replies = replies }

    func wait(_ delay: TimeInterval) { delays.append(delay) }

    func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        calls.append(request)
        guard !replies.isEmpty else {
            Issue.record("Unexpected retry")
            throw AppStoreError.invalidResponse
        }
        switch replies.removeFirst() {
        case let .failure(code):
            throw URLError(code)
        case let .status(status, headers):
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: status,
                                                       httpVersion: nil, headerFields: headers))
            return (Data(#"{"data":[]}"#.utf8), response)
        }
    }

    nonisolated func client(policy: AppStoreRetryPolicy = .standard) -> AppStoreClient {
        AppStoreClient(tokenProvider: { "fixture" }, retryPolicy: policy, sleep: { await self.wait($0) }) {
            try await self.respond($0)
        }
    }
}

@Suite("Retry and rate limits")
struct RetryTests {
    @Test func rateLimitAndServerDelay() async throws {
        let server = ScriptedAPI(.status(429, ["Retry-After": "2", "X-Rate-Limit": "user-hour-lim:3500;user-hour-rem:0;"]),
                                 .status(200, ["X-Rate-Limit": "user-hour-lim:3500; user-hour-rem:12;"]))
        let client = server.client()
        _ = try await client.apps()
        #expect(await server.delays == [2])
        #expect(await server.calls.count == 2)
        let quota = await client.latestRateLimit
        #expect(quota?.hourlyLimit == 3500)
        #expect(quota?.remaining == 12)
    }

    @Test func cooldownSharedAcrossCopies() async {
        let server = ScriptedAPI(.status(429, ["Retry-After": "3600"]))
        let client = server.client()
        let another = client
        await #expect(throws: AppStoreError.http(status: 429, problems: [], retryAfter: "3600")) {
            try await client.apps()
        }
        await #expect(throws: AppStoreError.self) { try await another.apps() }
        await #expect(throws: AppStoreError.self) {
            try await another.inAppPurchases.inAppPurchasesV2DeleteInstance(id: "123")
        }
        #expect(await server.calls.count == 1)
        #expect(await server.delays.isEmpty)
    }

    @Test func datesAndBadValues() {
        #expect(AppStoreRetryPolicy.retryAfter("Thu, 01 Jan 1970 00:00:10 GMT", now: Date(timeIntervalSince1970: 2)) == 8)
        #expect(AppStoreRetryPolicy.retryAfter("-2") == nil)
        #expect(AppStoreRetryPolicy.retryAfter("invalid") == nil)
        #expect(AppStoreRateLimit("user-hour-rem:0") == nil)
    }

    @Test func transientRecoveryAndBound() async throws {
        let server = ScriptedAPI(.failure(.networkConnectionLost), .status(503), .status(200))
        _ = try await server.client().apps()
        let waits = await server.delays
        try #require(waits.count == 2)
        #expect((0.25...0.5).contains(waits[0]))
        #expect((0.5...1.0).contains(waits[1]))
        let exhausted = ScriptedAPI(.failure(.timedOut), .status(502), .status(504))
        await #expect(throws: AppStoreError.http(status: 504, problems: [], retryAfter: nil)) {
            try await exhausted.client().apps()
        }
        #expect(await exhausted.calls.count == 3)
    }

    @Test func cancellationDuringWait() async {
        let server = ScriptedAPI(.status(503))
        let client = AppStoreClient(tokenProvider: { "fixture" }, sleep: { _ in throw CancellationError() }) {
            try await server.respond($0)
        }
        await #expect(throws: CancellationError.self) { try await client.apps() }
        #expect(await server.calls.count == 1)
    }

    @Test(arguments: ["POST", "PATCH", "DELETE", "PUT"])
    func noMutationRetries(_ method: String) async throws {
        let url = try #require(URL(string: "https://api.appstoreconnect.apple.com/v2/inAppPurchases"))
        for failure in [ScriptedAPI.Reply.status(429), .status(503), .failure(.timedOut)] {
            let server = ScriptedAPI(failure)
            do {
                _ = try await server.client().send(url: url, method: method)
                Issue.record("Expected failure")
            } catch {}
            #expect(await server.calls.count == 1)
        }
    }

    @Test func refreshOneRejectedJWT() async throws {
        let signer = try AppStoreTokenProvider(keyID: "test", kind: .individual,
                                               privateKeyPEM: P256.Signing.PrivateKey().pemRepresentation)
        let server = ScriptedAPI(.status(401), .status(200))
        let client = AppStoreClient(tokenProvider: signer) { try await server.respond($0) }
        _ = try await client.apps()
        let sent = await server.calls.compactMap { $0.value(forHTTPHeaderField: "Authorization") }
        #expect(Set(sent).count == 2)
        let repeated = ScriptedAPI(.status(401), .status(401))
        let unauthorized = AppStoreClient(tokenProvider: signer) { try await repeated.respond($0) }
        await #expect(throws: AppStoreError.http(status: 401, problems: [], retryAfter: nil)) {
            try await unauthorized.apps()
        }
        #expect(await repeated.calls.count == 2)
        let write = ScriptedAPI(.status(401))
        let mutation = AppStoreClient(tokenProvider: signer) { try await write.respond($0) }
        await #expect(throws: AppStoreError.self) {
            try await mutation.inAppPurchases.inAppPurchasesV2DeleteInstance(id: "123")
        }
        #expect(await write.calls.count == 1)
    }
}
