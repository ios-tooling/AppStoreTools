import Foundation
import Testing
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import AppStoreTools

@Suite("App Store Connect signing")
struct AuthenticationTests {
    private let signingKey = P256.Signing.PrivateKey()

    private func provider(kind: AppStoreTokenProvider.Kind = .individual,
                          lifetime: Int = 600, scope: [String]? = nil) throws -> AppStoreTokenProvider {
        try AppStoreTokenProvider(keyID: "A1B2C3D4E5", kind: kind, privateKeyPEM: signingKey.pemRepresentation,
                                  lifetime: lifetime, scope: scope)
    }

    private func verifiedClaims(_ token: String) throws -> [String: Any] {
        let segments = token.components(separatedBy: ".")
        try #require(segments.count == 3)
        let bytes = try segments.map { string -> Data in
            #expect(!string.contains(where: { "=+/".contains($0) }))
            let normalized = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            let padded = normalized + String(repeating: "=", count: (4 - normalized.count % 4) % 4)
            return try #require(Data(base64Encoded: padded))
        }
        let header = try JSONDecoder().decode([String: String].self, from: bytes[0])
        #expect(header == ["kid": "A1B2C3D4E5", "typ": "JWT", "alg": "ES256"])
        #expect(bytes[2].count == 64)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: bytes[2])
        let input = Data(segments.prefix(2).joined(separator: ".").utf8)
        #expect(signingKey.publicKey.isValidSignature(signature, for: input))
        return try #require(JSONSerialization.jsonObject(with: bytes[1]) as? [String: Any])
    }

    @Test func teamJWT() async throws {
        let scope = ["GET /v1/apps?filter[bundleId]=com.example", "GET /v2/inAppPurchases/3"]
        let provider = try provider(kind: .team(issuerID: "team-issuer"), lifetime: 1_200, scope: scope)
        let claims = try await verifiedClaims(provider.token(at: 1_700_000_000))
        #expect(claims["iat"] as? Int == 1_700_000_000)
        #expect(claims["exp"] as? Int == 1_700_001_200)
        #expect(claims["iss"] as? String == "team-issuer")
        #expect(claims["aud"] as? String == "appstoreconnect-v1")
        #expect(claims["sub"] == nil)
        #expect(claims["scope"] as? [String] == scope)
    }

    @Test func individualJWT() async throws {
        let claims = try await verifiedClaims(provider().token(at: 300))
        #expect(claims["sub"] as? String == "user")
        #expect(claims["iss"] == nil)
        #expect(claims["scope"] == nil)
        #expect(claims["exp"] as? Int == 900)
        #expect(claims["aud"] as? String == "appstoreconnect-v1")
    }

    @Test func concurrentCacheMisses() async throws {
        let provider = try provider()
        let set = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<40 { group.addTask { try await provider.token() } }
            var unique = Set<String>()
            for try await token in group { unique.insert(token) }
            return unique
        }
        #expect(set.count == 1)
    }

    @Test func earlyRefreshAndClockChanges() async throws {
        let provider = try provider()
        let initial = try await provider.token(at: 100)
        #expect(try await provider.token(at: 669) == initial)
        let refreshed = try await provider.token(at: 670)
        #expect(refreshed != initial)
        let claims = try await verifiedClaims(provider.token(at: 600))
        #expect(claims["iat"] as? Int == 600)
    }

    @Test func invalidateOnlyRejectedToken() async throws {
        let provider = try provider()
        let first = try await provider.token(at: 100)
        await provider.invalidate(first)
        let second = try await provider.token(at: 101)
        #expect(first != second)
        await provider.invalidate(first)
        #expect(try await provider.token(at: 102) == second)
    }

    @Test func invalidCredentials() {
        typealias Failure = AppStoreTokenProvider.ConfigurationError
        #expect(throws: Failure.invalidKeyID) {
            try AppStoreTokenProvider(keyID: " ", kind: .individual, privateKeyPEM: signingKey.pemRepresentation)
        }
        #expect(throws: Failure.invalidIssuerID) { try provider(kind: .team(issuerID: "")) }
        #expect(throws: Failure.invalidPrivateKey) {
            try AppStoreTokenProvider(keyID: "example", kind: .individual, privateKeyPEM: "bad key")
        }
        for duration in [0, -1, 1_201] {
            #expect(throws: Failure.invalidLifetime) { try provider(lifetime: duration) }
        }
        for invalid in [[], [""], ["POST /v1/apps"], ["GET //host/path"], ["GET /v1/apps\n"]] {
            #expect(throws: Failure.invalidScope) { try provider(scope: invalid) }
        }
    }
}
