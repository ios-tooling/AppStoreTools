import Foundation

public enum PurchaseBatchError: Error, Equatable, Sendable {
    case invalidFile
    case invalidProduct(String)
    case stale(String)
    case unsupportedSchedule(String)
}

/// A product configuration. Missing price, availability or translations leave that area unchanged.
public struct PurchaseRecord: Codable, Equatable, Sendable {
    public var productID: String
    public var name: String
    public var type: InAppPurchaseType
    public var price: Decimal?
    public var baseTerritory: String?
    public var territories: [String]?
    public var availableInNewTerritories: Bool?
    public var localizations: [PurchaseLocalization]?

    public init(productID: String, name: String, type: InAppPurchaseType, price: Decimal? = nil,
                baseTerritory: String? = nil, territories: [String]? = nil, availableInNewTerritories: Bool? = nil,
                localizations: [PurchaseLocalization]? = nil) {
        self.productID = productID
        self.name = name
        self.type = type
        self.price = price
        self.baseTerritory = baseTerritory
        self.territories = territories
        self.availableInNewTerritories = availableInNewTerritories
        self.localizations = localizations
    }

    static func validate(_ rows: [Self]) throws {
        var ids = Set<String>()
        for row in rows {
            let codes = row.territories ?? []
            let locales = row.localizations ?? []
            guard row.productID.isValidProductIdentifier, ids.insert(row.productID).inserted,
                  row.name.hasText, (row.price == nil) == (row.baseTerritory == nil),
                  row.price.map({ !$0.isNaN && $0 >= 0 }) ?? true,
                  row.baseTerritory.map({ TerritoryCode(rawValue: $0) != nil }) ?? true,
                  (row.territories == nil) == (row.availableInNewTerritories == nil),
                  row.territories == nil || !codes.isEmpty, Set(codes).count == codes.count,
                  codes.allSatisfy({ TerritoryCode(rawValue: $0) != nil }),
                  Set(locales.map { $0.locale.lowercased() }).count == locales.count,
                  locales.allSatisfy(\.isValid) else { throw PurchaseBatchError.invalidProduct(row.productID) }
        }
    }
}

public enum PurchaseFile: String, CaseIterable, Sendable {
    case json, csv

    private static let headers = ["productID","name","type","price","baseTerritory","territories","availableInNewTerritories","localizations"]

    public func encode(_ records: [PurchaseRecord]) throws -> Data {
        try PurchaseRecord.validate(records)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if self == .json {
            encoder.outputFormatting.insert(.prettyPrinted)
            return try encoder.encode(records)
        }

        var lines = [Self.headers.joined(separator: ",")]
        for row in records {
            let locales = try row.localizations.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
            let fields = [row.productID, row.name, row.type.rawValue, row.price.map { $0.description } ?? "",
                          row.baseTerritory ?? "", row.territories?.joined(separator: " ") ?? "",
                          row.availableInNewTerritories.map { String($0) } ?? "", locales ?? ""]
            lines.append(fields.map(Self.quote).joined(separator: ","))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    // Escape formula prefixes in spreadsheet cells and double the escape itself for round trips.
    private static func quote(_ field: String) -> String {
        let prefix = field.first.map { "=+-@'\t\r\n".contains($0) } == true ? "'" : ""
        return "\"" + prefix + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    public func decode(_ data: Data) throws -> [PurchaseRecord] {
        let decoder = JSONDecoder()
        let result: [PurchaseRecord]
        if self == .json {
            result = try decoder.decode([PurchaseRecord].self, from: data)
        } else {
            guard var text = String(data: data, encoding: .utf8) else { throw PurchaseBatchError.invalidFile }
            if text.first == "\u{FEFF}" { text.removeFirst() }
            let rows = try Self.parse(text)
            guard rows.first == Self.headers else { throw PurchaseBatchError.invalidFile }
            result = try rows.dropFirst().map { fields in
                guard fields.count == Self.headers.count, let type = InAppPurchaseType(rawValue: fields[2]),
                      fields[3].isEmpty || fields[3].range(of: #"^[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
                      ["","true","false"].contains(fields[6]) else { throw PurchaseBatchError.invalidFile }
                let amount = Decimal(string: fields[3], locale: Locale(identifier: "en_US_POSIX"))
                guard fields[3].isEmpty || amount != nil else { throw PurchaseBatchError.invalidFile }
                let locales = fields[7].isEmpty ? nil : try decoder.decode([PurchaseLocalization].self, from: Data(fields[7].utf8))
                return PurchaseRecord(productID: fields[0], name: fields[1], type: type, price: fields[3].isEmpty ? nil : amount,
                    baseTerritory: fields[4].isEmpty ? nil : fields[4],
                    territories: fields[5].isEmpty ? nil : fields[5].split(separator: " ").map(String.init),
                    availableInNewTerritories: Bool(fields[6]), localizations: locales)
            }
        }
        try PurchaseRecord.validate(result)
        return result
    }

    private static func parse(_ text: String) throws -> [[String]] {
        var rows = [[String]](), row = [String](), field = ""
        var quoted = false, closed = false
        func finish() {
            if field.first == "'", let next = field.dropFirst().first, "=+-@'\t\r\n".contains(next) { field.removeFirst() }
            row.append(field)
            field = ""
            closed = false
        }
        for c in text {
            if quoted {
                if c == "\"" { quoted = false; closed = true } else { field.append(c) }
            } else if c == "\"" {
                guard field.isEmpty || closed else { throw PurchaseBatchError.invalidFile }
                if closed { field.append(c) }
                quoted = true
                closed = false
            } else if c == "," {
                finish()
            } else if c == "\n" || c == "\r" || c == "\r\n" {
                finish()
                rows.append(row)
                row = []
            } else {
                guard !closed else { throw PurchaseBatchError.invalidFile }
                field.append(c)
            }
        }
        guard !quoted else { throw PurchaseBatchError.invalidFile }
        if closed || !field.isEmpty || !row.isEmpty { finish(); rows.append(row) }
        return rows
    }
}
