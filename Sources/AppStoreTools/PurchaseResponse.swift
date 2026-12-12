import Foundation

/// Response resources generated from the App Store Connect schema.
/// Sparse fields are optional and string-valued states preserve new Apple values.
public enum PurchaseModels {
    public struct Links: Decodable, Sendable {
        public let current: String?
        public let related: String?
        public let first: String?
        public let next: String?

        private enum CodingKeys: String, CodingKey {
            case current = "self"
            case related, first, next
        }
    }

    public struct Meta: Decodable, Sendable {
        public struct Paging: Decodable, Sendable {
            public let total: Int?
            public let limit: Int?
            public let nextCursor: String?
        }

        public let paging: Paging?
    }

    public struct Identifier: Decodable, Sendable, Hashable {
        public let type: String
        public let id: String
    }

    /// A to-one or to-many relationship. Sparse responses can contain only links.
    public struct Relationship<References: Decodable & Sendable>: Decodable, Sendable {
        public let data: References?
        public let links: Links?
        public let meta: Meta?
    }

    public struct RelatedLinks: Decodable, Sendable {
        public let links: Links?
    }

    public protocol Schema: Sendable {
        associatedtype Attributes: Decodable & Sendable
        associatedtype Relationships: Decodable & Sendable
        static var resourceType: String { get }
    }

    /// A resource whose schema has no attributes or no relationships uses this empty type.
    public struct Empty: Decodable, Sendable {}

    public struct Resource<Model: Schema>: Decodable, Sendable, Identifiable {
        public let type: String
        public let id: String
        public let attributes: Model.Attributes?
        public let relationships: Model.Relationships?
        public let links: Links?

        private enum CodingKeys: CodingKey {
            case type, id, attributes, relationships, links
        }

        public init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            type = try fields.decode(String.self, forKey: .type)
            guard type == Model.resourceType else {
                throw DecodingError.dataCorruptedError(
                    forKey: .type, in: fields, debugDescription: "Expected resource type \(Model.resourceType)"
                )
            }
            id = try fields.decode(String.self, forKey: .id)
            attributes = try fields.decodeIfPresent(Model.Attributes.self, forKey: .attributes)
            relationships = try fields.decodeIfPresent(Model.Relationships.self, forKey: .relationships)
            links = try fields.decodeIfPresent(Links.self, forKey: .links)
        }
    }

    struct Discriminator: Decodable { let type: String }

    /// A typed view of a JSON:API document. The original document retains unrecognized fields.
    public struct Response<Primary: Decodable & Sendable, Included: Decodable & Sendable>: Sendable {
        public let document: IAPDocument
        public let data: Primary
        public let included: [Included]
        public let links: Links?
        public let meta: Meta?

        public init(document: IAPDocument) throws {
            guard let primary = document.raw["data"] else { throw AppStoreError.invalidResponse }
            self.document = document
            data = try primary.decode(Primary.self)
            included = try document.included.map { try $0.decode(Included.self) }
            links = try document.raw["links"]?.decode(Links?.self)
            meta = try document.raw["meta"]?.decode(Meta?.self)
        }
    }
}

extension InAppPurchases {
    /// A typed alternative for JSON operations. Both APIs use the same request implementation.
    public var typed: Typed { Typed(api: self) }

    public struct Typed: Sendable {
        let api: InAppPurchases

        public func nextPage<Primary, Included>(
            after page: PurchaseModels.Response<Primary, Included>
        ) async throws -> PurchaseModels.Response<Primary, Included>? {
            guard let next = try await api.nextPage(after: page.document) else { return nil }
            return try PurchaseModels.Response(document: next)
        }
    }
}
