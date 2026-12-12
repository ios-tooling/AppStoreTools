import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Signs short-lived App Store Connect JWTs on a trusted host.
///
/// Never ship a signing key with your app. If a backend manages your credentials,
/// use the closure-based `AppStoreClient` initializer with a short-lived token.
public actor AppStoreTokenProvider {
    public enum Kind: Sendable {
        case team(issuerID: String)
        case individual
    }

    public enum ConfigurationError: Error, Equatable, Sendable {
        case invalidKeyID
        case invalidIssuerID
        case invalidPrivateKey
        case invalidLifetime
        case invalidScope
    }

    private struct Claims: Encodable {
        let aud = "appstoreconnect-v1"
        let iss: String?
        let sub: String?
        let iat: Int
        let exp: Int
        let scope: [String]?
    }

    private let key: P256.Signing.PrivateKey
    private let header: String
    private let issuer: String?
    private let lifetime: Int
    private let scope: [String]?
    private var cached: (value: String, issued: Int, refreshAt: Int)?

    /// - Parameters:
    ///   - keyID: Key ID from App Store Connect.
    ///   - kind: For a team key, supply its issuer ID. An individual key uses the subject "user".
    ///   - privateKeyPEM: Contents of the downloaded .p8 file.
    ///   - lifetime: Requested lifetime in seconds, between 1 and 1,200.
    ///   - scope: Optional nonempty array of read restrictions, e.g. `["GET /v1/apps"]`.
    ///     Omit for operations permitted by the key, including writes.
    public init(keyID: String, kind: Kind, privateKeyPEM: String, lifetime: Int = 600,
                scope: [String]? = nil) throws {
        guard !keyID.isEmpty, keyID.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ConfigurationError.invalidKeyID
        }
        switch kind {
        case .team(let id):
            guard !id.isEmpty, id.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw ConfigurationError.invalidIssuerID
            }
            issuer = id
        case .individual:
            issuer = nil
        }
        guard (1...1_200).contains(lifetime) else { throw ConfigurationError.invalidLifetime }
        if let scope {
            guard !scope.isEmpty, scope.allSatisfy(Self.isReadScope) else {
                throw ConfigurationError.invalidScope
            }
        }
        do {
            key = try P256.Signing.PrivateKey(pemRepresentation: privateKeyPEM)
        } catch {
            throw ConfigurationError.invalidPrivateKey
        }
        header = try JSONEncoder().encode(["alg": "ES256", "kid": keyID, "typ": "JWT"]).base64URL
        self.lifetime = lifetime
        self.scope = scope
    }

    private static func isReadScope(_ entry: String) -> Bool {
        guard entry.hasPrefix("GET /") else { return false }
        let path = entry.dropFirst(4)
        return path.count > 1 && !path.hasPrefix("//") && !path.contains("#")
            && path.utf8.allSatisfy { (33...126).contains($0) }
    }

    /// Returns the raw bearer token, refreshing it shortly before expiration.
    public func token() throws -> String {
        try token(at: Int(Date().timeIntervalSince1970))
    }

    /// Discard only the token that failed. A late 401 cannot evict a newer token.
    public func invalidate(_ rejectedToken: String) {
        if cached?.value == rejectedToken { cached = nil }
    }

    // Keep signing and cache updates in a single actor turn, including on concurrent misses.
    func token(at now: Int) throws -> String {
        if let cached, now >= cached.issued, now < cached.refreshAt {
            return cached.value
        }
        let claims = Claims(iss: issuer, sub: issuer == nil ? "user" : nil,
                            iat: now, exp: now + lifetime, scope: scope)
        let payload = try JSONEncoder().encode(claims).base64URL
        let input = header + "." + payload
        let signature = try key.signature(for: Data(input.utf8))
        // JWS ES256 uses the 64-byte r || s representation.
        let value = input + "." + signature.rawRepresentation.base64URL
        cached = (value, now, claims.exp - min(30, lifetime / 10))
        return value
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
