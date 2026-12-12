import Foundation

extension AppStoreClient {
    /// Apple’s purchase and subscription management endpoints.
    public var inAppPurchases: InAppPurchases { InAppPurchases(client: self) }
}

/// An omitted property leaves a value alone. Pass .null to explicitly clear a nullable property.
public enum IAPNullable<Value: Encodable & Sendable>: Encodable, Sendable {
    case null
    case value(Value)

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .value(let value): try container.encode(value)
        }
    }
}

/// Preserves JSON:API attributes, relationships, metadata and unknown values.
public enum IAPValue: Codable, Sendable, Equatable {
    case null, string(String), number(Decimal), bool(Bool), array([Self]), object([String: Self])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode(String.self) { self = .string(value) }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Decimal.self) { self = .number(value) }
        else if let value = try? c.decode([Self].self) { self = .array(value) }
        else { self = .object(try c.decode([String: Self].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public subscript(key: String) -> Self? {
        guard case .object(let fields) = self else { return nil }
        return fields[key]
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }
}

public struct IAPDocument: Sendable {
    public let raw: IAPValue
    public let resources: [IAPValue]
    public let included: [IAPValue]
    fileprivate let next: URL?

    fileprivate let visited: Set<URL>

    init(data: Data, url: URL, paginate: Bool, visited: Set<URL> = []) throws {
        self.visited = visited.union([url])
        let json = try JSONDecoder().decode(IAPValue.self, from: data)
        raw = json
        switch json["data"] {
        case .array(let items): resources = items
        case .object(let item): resources = [.object(item)]
        case .null: resources = []
        default: throw AppStoreError.invalidResponse
        }
        if case .array(let items) = json["included"] { included = items } else { included = [] }
        if paginate, case .string(let link) = json["links"]?["next"] {
            let target = try AppStoreClient.nextURL(link, after: url)
            guard !self.visited.contains(target) else { throw AppStoreError.invalidPagination }
            next = target
        } else { next = nil }
    }
}

public struct InAppPurchases: Sendable {
    let client: AppStoreClient

    /// Follow a server-provided cursor. Returns nil after the last page.
    public func nextPage(after page: IAPDocument) async throws -> IAPDocument? {
        guard let url = page.next else { return nil }
        return try await IAPDocument(data: client.send(url: url), url: url, paginate: true, visited: page.visited)
    }

    func endpoint(_ path: String, id: String?, query: [String: String?]) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.appstoreconnect.apple.com"
        var route = path
        if let id {
            guard !id.isEmpty, id != ".", id != "..",
                  let encoded = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))
            else { throw AppStoreError.invalidInput }
            route = path.replacingOccurrences(of: "{id}", with: encoded)
        }
        parts.percentEncodedPath = route
        let items = query.compactMapValues { $0 }.sorted { $0.key < $1.key }
        guard items.allSatisfy({ !$0.value.isEmpty }) else { throw AppStoreError.invalidInput }
        if !items.isEmpty {
            parts.queryItems = items.map { URLQueryItem(name: $0.key, value: $0.value) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url else { throw AppStoreError.invalidInput }
        return url
    }
}

public struct IAPResource<Attributes: Decodable & Sendable>: Decodable, Sendable, Identifiable {
    public let id: String
    public let type: String
    public let attributes: Attributes?
    public let relationships: IAPValue?
}

extension IAPDocument {
    /// Decode the primary resources using a generated or custom attributes type.
    public func decoded<T: Decodable & Sendable>(_ type: T.Type) throws -> [IAPResource<T>] {
        try resources.map { try $0.decode(IAPResource<T>.self) }
    }
}
