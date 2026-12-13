import Foundation

public struct PurchaseProgress: Sendable {
    public let completed: Int
    public let total: Int
    public let productID: String
}

public typealias PurchaseProgressHandler = @Sendable (PurchaseProgress) async -> Void

private struct Snapshot: Equatable, Sendable {
    let id: String
    let record: PurchaseRecord
    let complex: Bool
}

private extension PurchaseProduct {
    func snapshot() async throws -> Snapshot {
        guard let key = attributes.productId, let name = attributes.name,
              let raw = attributes.inAppPurchaseType, let type = InAppPurchaseType(rawValue: raw)
        else { throw AppStoreError.invalidResponse }
        let locales = try await localizations().map { row -> PurchaseLocalization in
            guard let locale = row.attributes?.locale, let title = row.attributes?.name else { throw AppStoreError.invalidResponse }
            return .init(locale: locale, name: title, description: row.attributes?.description)
        }.sorted { $0.locale < $1.locale }
        let price = try await PurchaseBasePrice.load(api.typed, id: id)
        let availability = try await PurchaseStorefronts.load(api.typed, id: id)
        let amount = Decimal(string: price.amount, locale: Locale(identifier: "en_US_POSIX"))
        if !price.territory.isEmpty && amount == nil { throw AppStoreError.invalidResponse }
        let row = PurchaseRecord(productID: key, name: name, type: type,
            price: price.amount.isEmpty ? nil : amount, baseTerritory: price.territory.isEmpty ? nil : price.territory,
            territories: availability.codes.isEmpty ? nil : availability.codes.sorted(),
            availableInNewTerritories: availability.codes.isEmpty ? nil : availability.includeFuture,
            localizations: locales)
        return Snapshot(id: id, record: row, complex: price.complex)
    }
}

public struct PurchaseExport: Sendable {
    public let records: [PurchaseRecord]
    /// Price fields were deliberately left blank for these IDs.
    public let complexSchedules: [String]
}

extension PurchaseCatalog {
    public func export(for app: App, progress: PurchaseProgressHandler = { _ in }) async throws -> PurchaseExport {
        let products = try await list(for: app)
        var rows = [PurchaseRecord](), complex = [String]()
        for product in products {
            try Task.checkCancellation()
            let snapshot = try await product.snapshot()
            rows.append(snapshot.record)
            if snapshot.complex { complex.append(snapshot.record.productID) }
            await progress(.init(completed: rows.count, total: products.count, productID: snapshot.record.productID))
        }
        try PurchaseRecord.validate(rows)
        return PurchaseExport(records: rows.sorted { $0.productID < $1.productID }, complexSchedules: complex)
    }

    /// Read-only comparison. Only imported product IDs participate. Missing locales are preserved.
    public func preview(_ records: [PurchaseRecord], for app: App,
                        progress: PurchaseProgressHandler = { _ in }) async throws -> PurchaseBatch {
        try PurchaseRecord.validate(records)
        var changes = [PurchaseBatch.Change]()
        for (index, row) in records.enumerated() {
            try Task.checkCancellation()
            let existing = try await matching(row, app: app)
            let snapshot = try await existing?.snapshot()
            if let old = snapshot, row.price != nil,
               old.complex || (old.record.baseTerritory != nil && old.record.baseTerritory != row.baseTerritory) {
                throw PurchaseBatchError.unsupportedSchedule(row.productID)
            }
            let change = PurchaseBatch.Change(desired: row, before: snapshot)
            if !change.details.isEmpty { changes.append(change) }
            await progress(.init(completed: index + 1, total: records.count, productID: row.productID))
        }
        return PurchaseBatch(changes: changes, catalog: self, app: app)
    }

    fileprivate func matching(_ row: PurchaseRecord, app: App) async throws -> PurchaseProduct? {
        let matches = try await list(for: app, productID: row.productID)
        guard matches.count <= 1, matches.first.map({ $0.attributes.inAppPurchaseType == row.type.rawValue }) ?? true
        else { throw PurchaseBatchError.invalidProduct(row.productID) }
        return matches.first
    }
}

public struct PurchaseBatch: Sendable {
    public struct Change: Identifiable, Sendable {
        public var id: String { desired.productID }
        public let desired: PurchaseRecord
        fileprivate let before: Snapshot?
        public var current: PurchaseRecord? { before?.record }
        fileprivate var translations: [PurchaseLocalization] {
            (desired.localizations ?? []).filter { item in
                let old = current?.localizations?.first { $0.locale == item.locale }
                return old?.name != item.name || (item.description != nil && old?.description != item.description)
            }
        }
        fileprivate var pricing: Bool { desired.price != nil && desired.price != current?.price }
        fileprivate var availability: Bool {
            desired.territories != nil && (desired.territories?.sorted() != current?.territories?.sorted()
                || desired.availableInNewTerritories != current?.availableInNewTerritories)
        }

        public var details: [String] {
            var lines = [String]()
            if let current {
                if current.name != desired.name { lines.append("Rename \(current.name) → \(desired.name)") }
            } else { lines.append("Create \(desired.name) (\(desired.type.rawValue))") }
            if pricing, let price = desired.price, let code = desired.baseTerritory {
                lines.append("\(code) price  \(current?.price?.description ?? "unset") → \(price)")
            }
            if availability {
                let old = Set(current?.territories ?? []), new = Set(desired.territories ?? [])
                let add = new.subtracting(old), remove = old.subtracting(new)
                if !add.isEmpty { lines.append("Add " + add.sorted().joined(separator: ", ")) }
                if !remove.isEmpty { lines.append("Remove " + remove.sorted().joined(separator: ", ")) }
                lines.append(desired.availableInNewTerritories == true ? "Include future territories" : "Exclude future territories")
            }
            for item in translations {
                let old = current?.localizations?.first { $0.locale == item.locale }
                lines.append("\(item.locale)  \(old?.name ?? "new") → \(item.name)")
                if let text = item.description { lines.append("\(old?.description ?? "No description") → \(text)") }
            }
            return lines
        }
    }

    public let changes: [Change]
    fileprivate let catalog: PurchaseCatalog
    public let app: App

    /// Process one product at a time. To resume after interruption, preview the same input again.
    /// No write is automatically retried. A concurrent edit invalidates the preview.
    public func apply(progress: PurchaseProgressHandler = { _ in }) async throws {
        for (index, change) in changes.enumerated() {
            try Task.checkCancellation()
            let row = change.desired
            await progress(.init(completed: index, total: changes.count, productID: change.id))
            let existing = try await catalog.matching(row, app: app)
            guard try await existing?.snapshot() == change.before else { throw PurchaseBatchError.stale(change.id) }
            let product: PurchaseProduct
            if let existing {
                product = existing
                if row.name != change.current?.name {
                    _ = try await catalog.api.inAppPurchasesV2UpdateInstance(id: product.id, body: .init(data:
                        .init(id: product.id, attributes: .init(name: .value(row.name)))))
                }
            } else {
                product = try await catalog.create(app: app, name: row.name, productID: row.productID, type: row.type)
            }
            if !change.translations.isEmpty { try await product.applyLocalizations(change.translations) }
            if change.pricing, let amount = row.price, let code = row.baseTerritory {
                try await product.setPrice(amount, territory: code)
            }
            if change.availability, let codes = row.territories, let future = row.availableInNewTerritories {
                try await product.setAvailability(territories: codes, availableInNewTerritories: future)
            }
            await progress(.init(completed: index + 1, total: changes.count, productID: change.id))
        }
    }
}
