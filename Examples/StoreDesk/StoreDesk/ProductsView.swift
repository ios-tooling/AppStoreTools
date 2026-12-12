import AppStoreTools
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct ProductsView: View {
    let client: AppStoreClient
    let app: AppStoreTools.App

    var body: some View {
        PurchaseList(client: client, app: app)
            .id(app.id)
            .tint(.teal)
    }
}

private typealias ProductTranslation = IAPResource<InAppPurchaseLocalizationAttributes>

private func displayState(_ state: String?) -> String {
    (state ?? "Unknown").replacingOccurrences(of: "_", with: " ").lowercased().capitalized
}

private extension PurchaseProduct {
    var title: String { attributes.name ?? attributes.productId ?? id }
    var status: String { displayState(attributes.state) }
    var ready: Bool { attributes.state == "READY_TO_SUBMIT" }
    var symbol: String {
        switch attributes.inAppPurchaseType {
        case "CONSUMABLE": "shippingbox"
        case "NON_CONSUMABLE": "lock.open"
        default: "calendar"
        }
    }
}

private struct PurchaseList: View {
    let client: AppStoreClient
    let app: AppStoreTools.App
    @State private var items = [PurchaseProduct]()
    @State private var selection: String?
    @State private var query = ""
    @State private var loading = true
    @State private var creating = false
    @State private var issue: String?

    private var results: [PurchaseProduct] {
        items.filter { item in
            query.isEmpty || [item.title, item.attributes.productId ?? "", item.status]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        List {
            if let issue {
                Section { Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            if items.isEmpty && !loading && issue == nil {
                ContentUnavailableView {
                    Label("No purchases", systemImage: "shippingbox")
                } description: {
                    Text("Create a product for \(app.name) to start configuring its storefronts.")
                } actions: {
                    Button("New purchase") { creating = true }.buttonStyle(.borderedProminent)
                }
            } else if !items.isEmpty {
                Section {
                    if results.isEmpty { ContentUnavailableView.search(text: query) }
                    ForEach(results) { item in
                        Button { selection = item.id } label: {
                            HStack(spacing: 12) {
                                Image(systemName: item.symbol)
                                    .font(.title3).foregroundStyle(.teal)
                                    .frame(width: 38, height: 38)
                                    .background(.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).font(.headline)
                                    Text(item.attributes.productId ?? item.id)
                                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                                    Text(item.status).font(.caption.weight(.medium))
                                        .foregroundStyle(item.ready ? Color.teal : Color.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("\(items.count) products · \(items.filter(\.ready).count) ready for review")
                }
            }
        }
        #if os(macOS)
            // macOS can reuse the empty list’s cached row height and clip product details.
            .id(items.isEmpty)
        #endif
        .overlay { if loading { ProgressView("Loading purchases…") } }
        .navigationTitle("Purchases")
        .searchable(text: $query, prompt: "Name, product ID or status")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await reload() } }
                    .disabled(loading)
                Button("New purchase", systemImage: "plus") { creating = true }
                    .disabled(loading)
            }
        }
        .navigationDestination(item: $selection) { id in
            if let item = items.first(where: { $0.id == id }) {
                PurchaseInspector(client: client, app: app, item: item) { updated in
                    if let index = items.firstIndex(where: { $0.id == updated.id }) {
                        items[index] = updated
                    }
                }
                .id(id)
            }
        }
        .sheet(isPresented: $creating) {
            NewPurchase(client: client, app: app) { item in
                items.insert(item, at: 0)
                query = ""
                creating = false
                selection = item.id
            }
        }
        .task { if selection == nil { await reload() } }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do {
            let catalog = try await client.purchases.list(for: app)
            try Task.checkCancellation()
            items = catalog.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            issue = nil
        } catch {
            if !Task.isCancelled { issue = StoreIssue.message(error) }
        }
    }
}

private struct NewPurchase: View {
    let client: AppStoreClient
    let app: AppStoreTools.App
    let onCreate: (PurchaseProduct) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var productID = ""
    @State private var type = InAppPurchaseType.consumable
    @State private var confirming = false
    @State private var busy = false
    @State private var issue: String?

    private var validID: Bool {
        !productID.isEmpty && productID.utf8.count <= 100 && productID.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0))
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("App", value: app.name)
                    TextField("Reference name", text: $name)
                    TextField("Product ID", text: $productID)
                        .autocorrectionDisabled()
                    Picker("Type", selection: $type) {
                        Text("Consumable").tag(InAppPurchaseType.consumable)
                        Text("Non-consumable").tag(InAppPurchaseType.nonConsumable)
                        Text("Non-renewing subscription").tag(InAppPurchaseType.nonRenewingSubscription)
                    }
                } footer: {
                    Text("The product ID and type are permanent. Use letters, numbers, periods, hyphens or underscores for the ID.")
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .disabled(busy)
            .navigationTitle("New purchase")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() }
                    else {
                        Button("Create…") { confirming = true }
                            .disabled(!validID || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .confirmationDialog("Create \(name) for \(app.name)?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Create purchase") { Task { await create() } }
            } message: {
                Text("\(productID) · \(displayState(type.rawValue))\nThis creates a product in App Store Connect. You can add pricing and localizations next.")
            }
        }
        .interactiveDismissDisabled(busy)
        .frame(minWidth: 300, idealWidth: 500, minHeight: 350, idealHeight: 430)
    }

    private func create() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let product = try await client.purchases.create(app: app, name: name, productID: productID, type: type)
            onCreate(product)
        } catch {
            issue = StoreIssue.message(error) + " Refresh the catalog before retrying if the outcome is unclear."
        }
    }
}

// Snapshot the full storefront set before offering any replacement.
private struct Storefronts: Equatable {
    var codes = Set<String>()
    var includeFuture = false

    static func load(_ api: InAppPurchases.Typed, id: String) async throws -> Self {
        let resource: PurchaseModels.InAppPurchaseAvailability?
        do {
            resource = try await api.inAppPurchasesV2InAppPurchaseAvailabilityGetToOneRelated(id: id).data
        } catch AppStoreError.http(status: 404, problems: _, retryAfter: _) {
            return Self()
        }
        guard let resource else { return Self() }
        guard let future = resource.attributes?.availableInNewTerritories else { throw AppStoreError.invalidResponse }
        var result = Self(includeFuture: future)
        var page: PurchaseModels.InAppPurchaseAvailabilityAvailableTerritoriesLinkagesResponse? =
            try await api.inAppPurchaseAvailabilitiesAvailableTerritoriesGetToManyRelationship(id: resource.id, limit: 200)
        while let current = page {
            for link in current.data {
                guard link.type == "territories", TerritoryCode(rawValue: link.id) != nil else {
                    throw AppStoreError.invalidResponse
                }
                result.codes.insert(link.id)
            }
            page = try await api.nextPage(after: current)
        }
        return result
    }
}

private struct BasePrice: Equatable {
    var territory = ""
    var amount = ""
    var complex = false

    static func load(_ api: InAppPurchases.Typed, id: String) async throws -> Self {
        let schedule: PurchaseModels.InAppPurchasePriceSchedule?
        do {
            schedule = try await api.inAppPurchasesV2IapPriceScheduleGetToOneRelated(id: id, include: ["baseTerritory"]).data
        } catch AppStoreError.http(status: 404, problems: _, retryAfter: _) {
            return Self()
        }
        guard let schedule else { return Self() }
        let prices = try await api.inAppPurchasePriceSchedulesManualPricesGetToManyRelated(
            id: schedule.id, limit: 2, include: ["inAppPurchasePricePoint", "territory"]
        )
        guard let territory = schedule.relationships?.baseTerritory?.data?.id,
              prices.data.count == 1, prices.links?.next == nil, let current = prices.data.first,
              current.attributes?.startDate == nil, current.attributes?.endDate == nil,
              current.relationships?.territory?.data?.id == territory,
              let pointID = current.relationships?.inAppPurchasePricePoint?.data?.id else {
            return Self(complex: true)
        }
        for related in prices.included {
            if case .inAppPurchasePricePoint(let point) = related, point.id == pointID,
               let price = point.attributes?.customerPrice {
                return Self(territory: territory, amount: price)
            }
        }
        throw AppStoreError.invalidResponse
    }
}

private enum PurchaseEdit: Identifiable {
    case metadata
    case translation(ProductTranslation?)
    case price(BasePrice)
    case availability(Storefronts)
    case screenshot
    case submit

    var id: String {
        switch self {
        case .metadata: "Edit metadata"
        case .translation(let item): item == nil ? "Add localization" : "Edit localization"
        case .price: "Set base price"
        case .availability: "Edit availability"
        case .screenshot: "Upload screenshot"
        case .submit: "Submit for review"
        }
    }
}

private struct PurchaseInspector: View {
    let client: AppStoreClient
    let app: AppStoreTools.App
    @State var item: PurchaseProduct
    let onRefresh: (PurchaseProduct) -> Void
    @State private var translations: [ProductTranslation]?
    @State private var storefronts: Storefronts?
    @State private var price: BasePrice?
    @State private var screenshot: String?
    @State private var edit: PurchaseEdit?
    @State private var loading = false
    @State private var issue: String?
    @State private var saved: String?

    var body: some View {
        Form {
            Section {
                Label(item.title, systemImage: item.symbol).font(.title3.bold()).foregroundStyle(.teal)
                Text(item.attributes.productId ?? item.id).font(.callout.monospaced()).textSelection(.enabled)
                LabeledContent("Type", value: displayState(item.attributes.inAppPurchaseType))
                LabeledContent("Status", value: item.status)
                if let note = item.attributes.reviewNote, !note.isEmpty { Text(note).foregroundStyle(.secondary) }
                Button("Edit metadata") { edit = .metadata }
            }
            if let saved { Label(saved, systemImage: "checkmark.circle.fill").foregroundStyle(.teal) }
            if let issue { Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if loading { ProgressView("Checking App Store Connect…") }
            if let translations {
                Section("Localizations") {
                    ForEach(translations) { row in
                        Button {
                            edit = .translation(row)
                        } label: {
                            LabeledContent(row.attributes?.locale ?? row.id, value: row.attributes?.name ?? "Unnamed")
                        }
                    }
                    Button("Add localization", systemImage: "plus") { edit = .translation(nil) }
                }
            }
            Section("Storefront") {
                if let price {
                    if price.complex {
                        Label("Manage this multi-price or scheduled configuration in App Store Connect.", systemImage: "calendar")
                    } else {
                        LabeledContent("Base price", value: price.amount.isEmpty ? "Not set" : "\(price.amount) · \(price.territory)")
                        Button("Set base price") { edit = .price(price) }
                    }
                }
                if let storefronts {
                    LabeledContent("Available territories", value: "\(storefronts.codes.count)")
                    Button("Edit availability") { edit = .availability(storefronts) }
                }
            }
            Section("App Review") {
                LabeledContent("Screenshot", value: screenshot ?? "Not uploaded")
                Button("Upload screenshot") { edit = .screenshot }
                Text(item.ready ? "Apple reports this product is ready to submit." :
                        "Submission becomes available when Apple reports Ready to Submit.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Submit for review…") { edit = .submit }
                    .buttonStyle(.borderedProminent).disabled(!item.ready || issue != nil)
            }
        }
        .formStyle(.grouped)
        .disabled(loading)
        .navigationTitle(item.title)
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await reload() } }
                .disabled(loading)
        }
        .task { await reload() }
        .sheet(item: $edit) { action in
            PurchaseEditor(client: client, app: app, item: item, edit: action) {
                edit = nil
                saved = "Saved to App Store Connect"
                Task { await reload() }
            }
        }
    }

    private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        issue = nil
        let api = client.inAppPurchases.typed
        do {
            let fresh = try await item.refresh()
            try Task.checkCancellation()
            item = fresh
            onRefresh(fresh)
        } catch {
            if !Task.isCancelled { issue = StoreIssue.message(error) }
            return
        }
        do { translations = try await item.localizations() }
        catch { translations = nil; issue = StoreIssue.message(error) }
        do { price = try await BasePrice.load(api, id: item.id) }
        catch { price = nil; issue = StoreIssue.message(error) }
        do { storefronts = try await Storefronts.load(api, id: item.id) }
        catch { storefronts = nil; issue = StoreIssue.message(error) }
        do {
            let shot = try await api.inAppPurchasesV2AppStoreReviewScreenshotGetToOneRelated(id: item.id).data
            screenshot = shot.map { displayState($0.attributes?.assetDeliveryState?.state) }
        } catch AppStoreError.http(status: 404, problems: _, retryAfter: _) {
            screenshot = nil
        } catch {
            screenshot = "Unknown"
            issue = StoreIssue.message(error)
        }
    }
}

private struct PurchaseEditor: View {
    let client: AppStoreClient
    let app: AppStoreTools.App
    let item: PurchaseProduct
    let edit: PurchaseEdit
    let onSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var note = ""
    @State private var locale = ""
    @State private var territory = ""
    @State private var amount = ""
    @State private var selected = Storefronts()
    @State private var markets = [PurchaseModels.Territory]()
    @State private var filter = ""
    @State private var screenshot: PurchaseReviewScreenshot?
    @State private var importing = false
    @State private var confirming = false
    @State private var busy = false
    @State private var issue: String?

    private var price: Decimal? {
        let normalized = amount.replacingOccurrences(of: ",", with: ".")
        guard normalized.range(of: #"^[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }

    private var canSave: Bool {
        switch edit {
        case .metadata:
            return !name.trimmedProductText.isEmpty && (item.attributes.name != name || (item.attributes.reviewNote ?? "") != note)
        case .translation(let row):
            return !locale.trimmedProductText.isEmpty && !name.trimmedProductText.isEmpty &&
                (row?.attributes?.name != name || (row?.attributes?.description ?? "") != note)
        case .price(let old):
            return price != nil && !territory.isEmpty && (old.amount != amount || old.territory != territory)
        case .availability(let old):
            return !markets.isEmpty && !selected.codes.isEmpty && selected != old
        case .screenshot:
            return screenshot != nil
        case .submit:
            return item.ready
        }
    }

    private var change: String {
        switch edit {
        case .metadata:
            return "Save the reference name “\(name)” and review notes."
        case .translation:
            return "Save “\(name)” for \(locale)."
        case .price:
            return "Set the immediate base price to \(amount) in \(territory). Apple calculates equivalent prices for other storefronts."
        case .availability(let old):
            let added = selected.codes.subtracting(old.codes).count
            let removed = old.codes.subtracting(selected.codes).count
            return "Replace availability with \(selected.codes.count) storefronts. Add \(added) and remove \(removed). New territories will be \(selected.includeFuture ? "included" : "excluded")."
        case .screenshot:
            return "Upload \(screenshot?.fileName ?? "screenshot") for App Review."
        case .submit:
            return "Send this purchase to Apple for review now."
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("App", value: app.name)
                    LabeledContent("Product", value: item.attributes.productId ?? item.id)
                }
                fields
                if let issue { Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .disabled(busy)
            .navigationTitle(edit.id)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() }
                    else {
                        Button("Review…") { confirming = true }.disabled(!canSave)
                    }
                }
            }
            .confirmationDialog("\(edit.id) for \(item.title)?", isPresented: $confirming, titleVisibility: .visible) {
                Button(edit.id) { Task { await save() } }
            } message: {
                Text("\(app.name) · \(item.attributes.productId ?? item.id)\n\(change)")
            }
        }
        .interactiveDismissDisabled(busy)
        .frame(minWidth: 300, idealWidth: 520, minHeight: 400, idealHeight: 550)
        .task { await populate() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png, .jpeg]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                guard !bytes.isEmpty else { throw AppStoreError.invalidInput }
                screenshot = PurchaseReviewScreenshot(data: bytes, fileName: url.lastPathComponent)
                issue = nil
            } catch {
                screenshot = nil
                issue = StoreIssue.message(error)
            }
        }
    }

    @ViewBuilder private var fields: some View {
        switch edit {
        case .metadata:
            Section("Internal details") {
                TextField("Reference name", text: $name)
                TextField("Review notes", text: $note, axis: .vertical).lineLimit(3...8)
            }
        case .translation(let row):
            Section("Store listing") {
                TextField("Locale, e.g. en-US", text: $locale).autocorrectionDisabled().disabled(row != nil)
                TextField("Display name", text: $name)
                TextField("Description", text: $note, axis: .vertical).lineLimit(2...5)
            }
        case .price(let old):
            Section {
                if old.territory.isEmpty {
                    Picker("Base storefront", selection: $territory) {
                        Text("Choose…").tag("")
                        ForEach(markets) { market in
                            Text("\(market.id) · \(market.attributes?.currency ?? "")").tag(market.id)
                        }
                    }
                } else {
                    LabeledContent("Base storefront", value: old.territory)
                }
                TextField("Customer price", text: $amount)
            } footer: {
                Text("Enter the storefront price without separators for thousands. Only exact matches to Apple price points are accepted.")
            }
        case .availability(let old):
            Section {
                Toggle("Include future territories", isOn: $selected.includeFuture)
                LabeledContent("Selected", value: "\(selected.codes.count) of \(markets.count)")
                let removed = old.codes.subtracting(selected.codes)
                if !removed.isEmpty {
                    Text("Removing " + removed.sorted().joined(separator: ", ")).foregroundStyle(.orange)
                }
            } footer: {
                Text("This replaces the full list. Unchecked storefronts lose availability.")
            }
            Section("Territories") {
                TextField("Filter by territory or currency", text: $filter)
                ForEach(markets.filter { market in
                    filter.isEmpty || market.id.localizedCaseInsensitiveContains(filter) ||
                        (market.attributes?.currency ?? "").localizedCaseInsensitiveContains(filter)
                }) { market in
                    Toggle("\(market.id) · \(market.attributes?.currency ?? "")", isOn: Binding(
                        get: { selected.codes.contains(market.id) },
                        set: { enabled in
                            if enabled { selected.codes.insert(market.id) }
                            else { selected.codes.remove(market.id) }
                        }
                    ))
                }
            }
        case .screenshot:
            Section {
                Button("Choose screenshot…", systemImage: "photo") { importing = true }
                if let screenshot {
                    LabeledContent(screenshot.fileName, value: screenshot.data.count.formatted(.byteCount(style: .file)))
                }
            } footer: {
                Text("Choose a PNG or JPEG. A different existing screenshot must be removed separately in App Store Connect.")
            }
        case .submit:
            Section("Review submission") {
                Label("Ready to submit", systemImage: "checkmark.circle.fill").foregroundStyle(.teal)
                Text("App Store Connect will recheck availability for submission. The first purchase may need to accompany a new app version.")
            }
        }
    }

    private func populate() async {
        switch edit {
        case .metadata:
            name = item.attributes.name ?? ""
            note = item.attributes.reviewNote ?? ""
            return
        case .translation(let row):
            locale = row?.attributes?.locale ?? ""
            name = row?.attributes?.name ?? ""
            note = row?.attributes?.description ?? ""
            return
        case .price(let old):
            territory = old.territory
            amount = old.amount
            if !territory.isEmpty { return }
        case .availability(let old):
            selected = old
        default:
            return
        }
        busy = true
        defer { busy = false }
        do {
            let api = client.inAppPurchases.typed
            var page: PurchaseModels.TerritoriesResponse? = try await api.territoriesGetCollection(limit: 200)
            var rows = [PurchaseModels.Territory]()
            while let next = page {
                rows += next.data
                page = try await api.nextPage(after: next)
            }
            guard selected.codes.isSubset(of: Set(rows.map(\.id))) else { throw AppStoreError.invalidResponse }
            markets = rows.sorted { $0.id < $1.id }
        } catch { issue = StoreIssue.message(error) }
    }

    private func save() async {
        guard !busy, canSave else { return }
        busy = true
        defer { busy = false }
        issue = nil
        let stale = "This purchase changed in App Store Connect. Close the editor, refresh and review the latest values."
        do {
            switch edit {
            case .metadata:
                let latest = try await item.refresh().attributes
                guard latest.name == item.attributes.name, latest.reviewNote == item.attributes.reviewNote
                else { issue = stale; return }
                let attributes = InAppPurchaseV2UpdateRequest.Data.Attributes(
                    name: name == latest.name ? nil : .value(name),
                    reviewNote: note == (latest.reviewNote ?? "") ? nil : (note.isEmpty ? .null : .value(note))
                )
                _ = try await client.inAppPurchases.inAppPurchasesV2UpdateInstance(
                    id: item.id, body: .init(data: .init(id: item.id, attributes: attributes))
                )
            case .translation(let original):
                let matches = try await item.localizations().filter { $0.attributes?.locale == locale }
                guard matches.count == (original == nil ? 0 : 1), matches.first?.id == original?.id,
                      matches.first?.attributes?.name == original?.attributes?.name,
                      matches.first?.attributes?.description == original?.attributes?.description
                else { issue = stale; return }
                if let original, note.isEmpty, original.attributes?.description != nil {
                    let attributes = InAppPurchaseLocalizationUpdateRequest.Data.Attributes(
                        name: name == original.attributes?.name ? nil : .value(name), description: .null
                    )
                    _ = try await client.inAppPurchases.inAppPurchaseLocalizationsUpdateInstance(
                        id: original.id, body: .init(data: .init(id: original.id, attributes: attributes))
                    )
                } else {
                    try await item.localize(locale, name: name, description: note.isEmpty ? nil : note)
                }
            case .price(let old):
                guard let price else { return }
                guard try await BasePrice.load(client.inAppPurchases.typed, id: item.id) == old
                else { issue = stale; return }
                try await item.setPrice(price, territory: territory)
            case .availability(let old):
                guard try await Storefronts.load(client.inAppPurchases.typed, id: item.id) == old
                else { issue = stale; return }
                try await item.setAvailability(territories: selected.codes.sorted(), availableInNewTerritories: selected.includeFuture)
            case .screenshot:
                guard let screenshot else { return }
                try await item.uploadReviewScreenshot(screenshot.data, fileName: screenshot.fileName)
            case .submit:
                try await item.submitForReview()
            }
            onSave()
        } catch { issue = StoreIssue.message(error) }
    }
}

private extension String {
    var trimmedProductText: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
