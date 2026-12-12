import AppStoreTools
import Foundation
import Observation
import SwiftUI

struct SubscriptionsView: View {
    let client: AppStoreClient
    let app: AppStoreTools.App

    var body: some View {
        SubscriptionGroupsScreen(client: client, app: app)
            .id(app.id)
            .tint(.teal)
    }
}

private struct SubscriptionGroupsScreen: View {
    let client: AppStoreClient
    let app: AppStoreTools.App
    @State private var groups = [SubscriptionGroupHandle]()
    @State private var name = ""

    var body: some View {
        SubscriptionForm(load: { groups = try await client.subscriptions.groups(for: app) }) { activity in
            Section(app.name) {
                if groups.isEmpty { Text("No subscription groups").foregroundStyle(.secondary) }
                ForEach(groups) { group in
                    NavigationLink {
                        SubscriptionGroupScreen(api: client.inAppPurchases, group: group)
                    } label: {
                        Label(group.referenceName ?? group.id, systemImage: "rectangle.3.group")
                    }
                }
            }
            Section("New group") {
                TextField("Reference name", text: $name)
                ChangeButton(activity: activity, title: "Create group", message: "Add “\(name)” to \(app.bundleID)?") {
                    let group = try await client.subscriptions.createGroup(for: app, referenceName: name)
                    groups.append(group)
                    name = ""
                }
                .disabled(name.trimmedForStore.isEmpty)
            }
        }
        .navigationTitle("Subscriptions")
    }
}

private struct SubscriptionGroupScreen: View {
    let api: InAppPurchases
    let group: SubscriptionGroupHandle
    @State private var products = [SubscriptionProduct]()
    @State private var name = ""
    @State private var productID = ""
    @State private var period = SubscriptionCreateRequest.Data.Attributes.SubscriptionPeriod.oneMonth

    private var title: String { group.referenceName ?? group.id }

    var body: some View {
        SubscriptionForm(load: { products = try await group.products() }) { activity in
            Section("Auto-renewable subscriptions") {
                if products.isEmpty { Text("No subscriptions").foregroundStyle(.secondary) }
                ForEach(products) { product in
                    NavigationLink {
                        SubscriptionScreen(api: api, product: product)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(product.name ?? product.id).font(.headline)
                            Text(product.productID ?? product.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("New subscription") {
                TextField("Reference name", text: $name)
                TextField("Product ID", text: $productID).autocorrectionDisabled()
                Picker("Duration", selection: $period) {
                    ForEach(Self.periods, id: \.self) { Text($0.rawValue.storeLabel) }
                }
                ChangeButton(activity: activity, title: "Create subscription",
                             message: "Add \(name) (\(period.rawValue.storeLabel)) to \(title)? The product ID \(productID) is permanent.") {
                    let created = try await group.create(name: name, productID: productID, period: period)
                    products.append(created)
                    name = ""
                    productID = ""
                }
                .disabled(name.trimmedForStore.isEmpty || productID.trimmedForStore.isEmpty)
            }
            Section("Group metadata") {
                NavigationLink("Group localizations") {
                    SubscriptionTranslations(api: api, group: group, product: nil)
                }
                ChangeButton(activity: activity, title: "Submit group for review",
                             message: "Send group metadata for \(title) to App Review? Each subscription has its own submission.") {
                    _ = try await group.submitForReview()
                }
            }
        }
        .navigationTitle(title)
    }

    private static let periods: [SubscriptionCreateRequest.Data.Attributes.SubscriptionPeriod] = [
        .oneWeek, .oneMonth, .twoMonths, .threeMonths, .sixMonths, .oneYear
    ]
}

private struct SubscriptionScreen: View {
    let api: InAppPurchases
    let product: SubscriptionProduct

    var body: some View {
        SubscriptionForm { activity in
            Section("Subscription") {
                LabeledContent("Product ID", value: product.productID ?? product.id).textSelection(.enabled)
                LabeledContent("Status", value: product.state?.storeLabel ?? "Unknown")
                LabeledContent("Duration", value: product.resource.attributes?.subscriptionPeriod?.storeLabel ?? "Unknown")
                NavigationLink("Localizations") {
                    SubscriptionTranslations(api: api, group: nil, product: product)
                }
            }
            Section("Prices and availability") {
                ForEach([SubscriptionPlanType.upfront, .monthly], id: \.self) { plan in
                    NavigationLink {
                        SubscriptionPlanScreen(api: api, product: product, plan: plan)
                    } label: {
                        Label(plan.rawValue.storeLabel, systemImage: "globe")
                    }
                }
            }
            Section("App Review") {
                ChangeButton(activity: activity, title: "Submit subscription for review",
                             message: "Send \(product.productID ?? product.id) to App Review now?") {
                    _ = try await product.submitForReview()
                }
            }
        }
        .navigationTitle(product.name ?? product.id)
    }
}

private struct SubscriptionTranslations: View {
    let api: InAppPurchases
    let group: SubscriptionGroupHandle?
    let product: SubscriptionProduct?

    private struct Translation: Identifiable {
        let id: String
        let name: String
        let detail: String
    }

    @State private var translations = [Translation]()
    @State private var locale = ""
    @State private var name = ""
    @State private var detail = ""

    var body: some View {
        SubscriptionForm(load: load) { activity in
            Section("Choose a localization to edit") {
                ForEach(translations) { entry in
                    Button {
                        locale = entry.id
                        name = entry.name
                        detail = entry.detail
                    } label: {
                        LabeledContent(entry.name, value: entry.id)
                    }
                }
                Button("New localization", systemImage: "plus") { locale = ""; name = ""; detail = "" }
            }
            Section("Display information") {
                TextField("Locale, e.g. en-US", text: $locale).autocorrectionDisabled()
                TextField("Display name", text: $name)
                if product != nil { TextField("Description", text: $detail, axis: .vertical) }
                ChangeButton(activity: activity, title: "Save localization", message: confirmation) {
                    let entry = Translation(id: locale.trimmedForStore, name: name, detail: detail)
                    if let product {
                        try await product.localize(entry.id, name: name, description: detail)
                    } else if let group {
                        try await group.localize(entry.id, name: name)
                    }
                    translations.removeAll { $0.id == entry.id }
                    translations.append(entry)
                }
                .disabled(locale.trimmedForStore.isEmpty || name.trimmedForStore.isEmpty ||
                          (product != nil && detail.trimmedForStore.isEmpty))
            }
        }
        .navigationTitle("Localizations")
    }

    private var confirmation: String {
        let target = product?.productID ?? product?.id ?? group?.referenceName ?? group?.id ?? ""
        return "Save \(locale) for \(target)?\n\n\(name)\n\(detail)"
    }

    private func load() async throws {
        if let product {
            let page = try await api.subscriptionsSubscriptionLocalizationsGetToManyRelated(id: product.id)
            let items = try await api.subscriptionPages(page, as: SubscriptionLocalizationAttributes.self)
            translations = try items.map {
                guard let locale = $0.attributes?.locale else { throw AppStoreError.invalidResponse }
                return Translation(id: locale, name: $0.attributes?.name ?? "", detail: $0.attributes?.description ?? "")
            }
        } else if let group {
            let page = try await api.subscriptionGroupsSubscriptionGroupLocalizationsGetToManyRelated(id: group.id)
            let items = try await api.subscriptionPages(page, as: SubscriptionGroupLocalizationAttributes.self)
            translations = try items.map {
                guard let locale = $0.attributes?.locale else { throw AppStoreError.invalidResponse }
                return Translation(id: locale, name: $0.attributes?.name ?? "", detail: "")
            }
        }
    }
}

private struct StaleAvailability: Error {}

private struct SubscriptionPlanScreen: View {
    private struct Availability: Equatable {
        let territories: Set<String>
        let future: Bool
    }

    let api: InAppPurchases
    let product: SubscriptionProduct
    let plan: SubscriptionPlanType
    @State private var territory = ""
    @State private var price = ""
    @State private var preserve = true
    @State private var storefronts = ""
    @State private var original: Availability?
    @State private var future = false

    private var code: String { territory.trimmedForStore.uppercased() }
    private var amount: Decimal? {
        guard price.range(of: #"^[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let amount = Decimal(string: price, locale: Locale(identifier: "en_US_POSIX")), amount > 0 else { return nil }
        return amount
    }
    private var codes: [String] {
        storefronts.uppercased().split { $0 == "," || $0.isWhitespace }.map(String.init)
    }
    private var target: String { "\(product.productID ?? product.id) · \(plan.rawValue.storeLabel)" }
    private var priceMessage: String {
        let policy = preserve ? "Keep current subscribers’ prices." : "The change can affect current subscribers."
        return "\(target)\n\nSet \(price) in the local currency of \(code)? \(policy)"
    }
    private var availabilityMessage: String {
        let removed = (original?.territories ?? []).subtracting(codes).sorted()
        let removal = removed.isEmpty ? "No removals." : "Remove \(removed.joined(separator: ", ")) from sale."
        return "\(target)\n\nReplace all storefronts with \(codes.joined(separator: ", "))? \(removal) New territories will be \(future ? "included" : "excluded")."
    }

    var body: some View {
        SubscriptionForm(load: load) { activity in
            Section {
                TextField("Territory, e.g. USA", text: $territory).autocorrectionDisabled()
                TextField("Local price, e.g. 9.99", text: $price)
                Toggle("Preserve current subscribers’ prices", isOn: $preserve)
                ChangeButton(activity: activity, title: "Set price", message: priceMessage) {
                    guard let amount else { throw AppStoreError.invalidInput }
                    _ = try await product.setPrice(amount, territory: code, plan: plan, preserveCurrentPrice: preserve)
                    price = ""
                }
                .disabled(TerritoryCode(rawValue: code) == nil || amount == nil)
            } header: {
                Text("Price in one storefront")
            } footer: {
                Text("Apple must offer a matching price point in the selected territory.")
            }
            Section {
                TextField("Territory codes, e.g. USA, CAN", text: $storefronts, axis: .vertical)
                    .autocorrectionDisabled()
                Toggle("Automatically include new territories", isOn: $future)
                ChangeButton(activity: activity, title: "Replace availability", message: availabilityMessage) {
                    guard let original, try await currentAvailability() == original else {
                        throw StaleAvailability()
                    }
                    try await product.setAvailability(territories: codes, availableInNewTerritories: future, plan: plan)
                    self.original = Availability(territories: Set(codes), future: future)
                }
                .disabled(original == nil || codes.isEmpty || codes.count != Set(codes).count ||
                          !codes.allSatisfy { TerritoryCode(rawValue: $0) != nil })
            } header: {
                Text("Availability · \(codes.count) storefronts")
            } footer: {
                Text("This replaces the complete list for this plan. Removing a code stops new sales there.")
            }
        }
        .navigationTitle(plan.rawValue.storeLabel)
    }

    private func load() async throws {
        original = nil
        let state = try await currentAvailability()
        storefronts = state.territories.sorted().joined(separator: ", ")
        future = state.future
        original = state
    }

    private func currentAvailability() async throws -> Availability {
        let page = try await api.subscriptionsPlanAvailabilitiesGetToManyRelated(id: product.id)
        let plans = try await api.subscriptionPages(page, as: SubscriptionPlanAvailabilityAttributes.self)
        let matching = plans.filter { $0.attributes?.planType == plan.rawValue }
        guard matching.count <= 1, plans.allSatisfy({ $0.attributes?.planType != nil }) else {
            throw AppStoreError.invalidResponse
        }
        var current = Set<String>()
        if let match = matching.first {
            let page = try await api.subscriptionPlanAvailabilitiesAvailableTerritoriesGetToManyRelationship(id: match.id)
            let items = try await api.subscriptionPages(page, as: TerritoryAttributes.self)
            current = Set(items.map(\.id))
        }
        return Availability(territories: current, future: matching.first?.attributes?.availableInNewTerritories ?? false)
    }
}

private extension InAppPurchases {
    func subscriptionPages<T: Decodable & Sendable>(_ first: IAPDocument, as type: T.Type) async throws -> [IAPResource<T>] {
        var result = [IAPResource<T>]()
        var page: IAPDocument? = first
        while let current = page {
            guard case .array = current.raw["data"] else { throw AppStoreError.invalidResponse }
            result += try current.decoded(type)
            page = try await nextPage(after: current)
        }
        return result
    }
}

@MainActor @Observable private final class SubscriptionActivity {
    var busy = false
    var problem: String?
    var saved = false

    func run(write: Bool = false, _ work: @MainActor () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            try await work()
            saved = write
        } catch is CancellationError {
        } catch is StaleAvailability {
            problem = "Availability changed in App Store Connect. Refresh and review the latest storefronts before saving."
        } catch {
            if !Task.isCancelled {
                problem = StoreIssue.message(error) + (write ? " Check the latest state before trying again." : "")
            }
        }
    }
}

private struct SubscriptionForm<Content: View>: View {
    var load: (@MainActor () async throws -> Void)? = nil
    @ViewBuilder let content: @MainActor (SubscriptionActivity) -> Content
    @State private var activity = SubscriptionActivity()

    var body: some View {
        Form { content(activity) }
            .formStyle(.grouped)
            .disabled(activity.busy)
            .overlay { if activity.busy { ProgressView().controlSize(.large) } }
            .toolbar {
                if let load {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await activity.run(load) } }
                            .disabled(activity.busy)
                    }
                }
            }
            .task { if let load { await activity.run(load) } }
            .alert("Change saved", isPresented: $activity.saved) { Button("OK") {} }
            .alert("Couldn’t complete the request", isPresented: Binding(
                get: { activity.problem != nil }, set: { if !$0 { activity.problem = nil } }
            )) { Button("OK") {} } message: { Text(activity.problem ?? "") }
    }
}

private struct ChangeButton: View {
    @Environment(CatalogActivity.self) private var catalog
    let activity: SubscriptionActivity
    let title: String
    let message: String
    let action: @MainActor () async throws -> Void
    @State private var confirming = false

    var body: some View {
        Button(title) { confirming = true }
            .confirmationDialog(title, isPresented: $confirming, titleVisibility: .visible) {
                Button(title) {
                    guard !catalog.savingSubscription else { return }
                    let window = catalog
                    window.savingSubscription = true
                    Task {
                        defer { window.savingSubscription = false }
                        await activity.run(write: true, action)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text(message) }
    }
}

private extension String {
    var trimmedForStore: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var storeLabel: String { replacingOccurrences(of: "_", with: " ").capitalized }
}
