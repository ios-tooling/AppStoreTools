import AppStoreTools
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

@main
struct StoreDeskApp: SwiftUI.App {
    var body: some Scene {
        WindowGroup {
            WorkspaceView()
                .tint(.teal)
                #if os(macOS)
                .frame(minWidth: 760, minHeight: 560)
                #endif
        }
    }
}

enum StoreIssue {
    // Avoid presenting private token material, signed URLs or raw response bodies.
    static func message(_ error: Error) -> String {
        if error is AppStoreTokenProvider.ConfigurationError {
            return "Check the key file, key ID and account type."
        }
        if let failure = error as? AppStoreError {
            switch failure {
            case .http(let status, _, let retryAfter):
                switch status {
                case 401: return "The credentials were rejected or expired. Connect again with a valid key or token."
                case 403: return "This account does not have permission for that action."
                case 404: return "This item is unavailable. Refresh the catalog."
                case 409: return "The change conflicts with the current App Store Connect record. Refresh and check its status."
                case 429:
                    if let seconds = retryAfter.flatMap(Int.init) {
                        return "Too many requests. Wait \(seconds) seconds before trying again."
                    }
                    return "Apple’s request limit was reached. Try again later."
                default: return "Apple returned HTTP \(status). Check the record and try again."
                }
            case .invalidToken: return "Enter a raw JWT without the Bearer prefix."
            case .invalidInput: return "Check your entries and try again."
            default: return "App Store Connect returned an unexpected response."
            }
        }
        if let failure = error as? PurchasePricingError {
            switch failure {
            case .priceUnavailable: return "Apple doesn’t offer that price in the selected storefront."
            case .ambiguousPrice: return "Multiple price points match. Select one in App Store Connect."
            case .complexSchedule: return "Edit regional or scheduled prices directly in App Store Connect."
            }
        }
        if let failure = error as? PurchaseWorkflowError {
            switch failure {
            case .conflictingReviewScreenshot: return "A different screenshot already exists. Review it in App Store Connect."
            case .cannotSubmit: return "This purchase is no longer ready to submit. Refresh to check its status."
            default: return "This product conflicts with the current catalog. Refresh before making changes."
            }
        }
        if error is SubscriptionCatalogError {
            return "Check for duplicate records and verify the price point for this storefront and plan."
        }
        if error is URLError { return "The connection failed. Check your network and refresh." }
        return "The request could not be completed. Check App Store Connect for the latest status."
    }
}

private struct Account: Identifiable {
    let id: UUID
    let name: String
    let client: AppStoreClient
    var apps: [AppStoreTools.App]
    var identity = "Session JWT"
    var issue: String?

    init(id: UUID = UUID(), name: String, client: AppStoreClient) async throws {
        self.id = id
        self.name = name
        self.client = client
        apps = try await client.apps().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    init(session: SavedSession) throws {
        id = session.id
        name = session.name
        identity = session.issuerID.map { "Team " + $0 } ?? "Individual key"
        client = AppStoreClient(tokenProvider: try session.makeProvider())
        apps = []
    }
}

// Keep account selection stable during inline writes.
@MainActor @Observable final class CatalogActivity {
    var savingChanges = false
}

private struct WorkspaceView: View {
    @State private var activity = CatalogActivity()
    @State private var accounts = [Account]()
    @State private var accountID: UUID?
    @State private var appID: String?
    @State private var query = ""
    @State private var adding = false
    @State private var refreshing = false
    @State private var problem: String?
    @State private var restoring = true
    @AppStorage("activeKeyAccount") private var lastID = ""

    private var account: Account? {
        accounts.first { $0.id == accountID }
    }

    var body: some View {
        Group {
            if let account, !restoring {
                NavigationSplitView {
                    let filtered = account.apps.filter {
                        query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                            || $0.bundleID.localizedCaseInsensitiveContains(query)
                    }
                    List(selection: $appID) {
                        Section {
                            Menu {
                                ForEach(accounts) { item in
                                    Button {
                                        select(item)
                                    } label: {
                                        Label(item.name, systemImage: item.id == account.id ? "checkmark" : "person")
                                    }
                                }
                                Divider()
                                Button("Add account", systemImage: "plus") { adding = true }
                                Button("Disconnect", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                                    accounts.removeAll { $0.id == account.id }
                                    select(accounts.first)
                                    Task { await forget(account.id) }
                                }
                            } label: {
                                Label(account.name, systemImage: "person.crop.circle.fill")
                                    .font(.headline).lineLimit(1)
                            }
                            .disabled(refreshing)
                        }
                        Section("Apps · \(account.apps.count)") {
                            Text(account.identity).font(.caption).textSelection(.enabled)
                            Label(account.issue == nil ? "Connected" : "Connection failed",
                                  systemImage: account.issue == nil ? "checkmark.circle" : "exclamationmark.circle")
                                .font(.caption)
                            if let problem = problem ?? account.issue {
                                Text(problem).foregroundStyle(.orange)
                            }
                            if account.apps.isEmpty {
                                Text("No accessible apps. Check the account’s permissions.").foregroundStyle(.secondary)
                            } else if filtered.isEmpty {
                                ContentUnavailableView.search(text: query)
                            }
                            ForEach(filtered) { app in
                                NavigationLink(value: app.id) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(app.name).font(.headline)
                                        Text(app.bundleID).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                    .navigationTitle("StoreDesk")
                    #if os(macOS)
                        .searchable(text: $query, placement: .sidebar, prompt: "App or bundle ID")
                    #else
                        .searchable(text: $query, prompt: "App or bundle ID")
                    #endif
                    .toolbar {
                        Button("Refresh apps", systemImage: "arrow.clockwise") {
                            Task { await refresh(account) }
                        }
                        .disabled(refreshing)
                    }
                    .disabled(activity.savingChanges)
                } detail: {
                    if let app = account.apps.first(where: { $0.id == appID }) {
                        NavigationStack {
                            CatalogView(account: account, app: app)
                        }
                        .id(account.id.uuidString + app.id)
                    } else {
                        ContentUnavailableView("Choose an app", systemImage: "square.grid.2x2",
                                               description: Text("Select an app to manage its catalog."))
                    }
                }
                .environment(activity)
            } else {
                if restoring {
                    ProgressView("Checking for a saved connection…")
                        .task { await restore() }
                } else {
                    ConnectView(onConnect: add, restoreProblem: problem)
                }
            }
        }
        .sheet(isPresented: $adding) {
            ConnectView(onConnect: add, cancel: { adding = false }, existingNames: accounts.map(\.name))
                #if os(macOS)
                .frame(width: 500, height: 610)
                #endif
        }
    }

    private func restore() async {
        defer { restoring = false }
        do {
            let sessions = try await SessionKeychain.shared.load()
            for session in sessions {
                var record = try Account(session: session)
                do {
                    record.apps = try await record.client.apps().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                } catch { record.issue = StoreIssue.message(error) }
                accounts.append(record)
            }
            select(accounts.first { $0.id.uuidString == lastID } ?? accounts.first)
        } catch {
            problem = "Couldn’t restore all connections. Check Keychain access and the saved keys."
        }
    }

    private func forget(_ id: UUID) async {
        do {
            try await SessionKeychain.shared.remove(id: id)
        } catch {
            problem = "Couldn’t remove the saved key from Keychain. StoreDesk may reconnect automatically."
        }
    }

    private func add(_ account: Account, _ warning: String?) {
        accounts.append(account)
        select(account)
        problem = warning
        adding = false
    }

    private func select(_ account: Account?) {
        query = ""
        problem = nil
        accountID = account?.id
        if let account, account.identity != "Session JWT" { lastID = account.id.uuidString }
        #if os(macOS)
        appID = account?.apps.first?.id
        #else
        appID = nil
        #endif
    }

    private func refresh(_ account: Account) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let apps = try await account.client.apps().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
            accounts[index].apps = apps
            accounts[index].issue = nil
            if !apps.contains(where: { $0.id == appID }) { appID = nil }
            problem = nil
        } catch {
            if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                accounts[index].issue = StoreIssue.message(error)
            }
            problem = StoreIssue.message(error)
        }
    }
}

private struct CatalogView: View {
    let account: Account
    let app: AppStoreTools.App

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    Image(systemName: "shippingbox.fill")
                        .font(.largeTitle).foregroundStyle(.teal)
                        .frame(width: 62, height: 62)
                        .background(.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(app.name).font(.title2.bold())
                        Text(app.bundleID).font(.callout.monospaced()).textSelection(.enabled)
                        Text(account.name).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 12)
            }
            Section("Account") {
                NavigationLink {
                    AccessView(client: account.client, app: app, identity: account.identity)
                } label: { Label("Connection and permissions", systemImage: "person.badge.key") }
            }
            Section("Publishing") {
                management(.metadata, "text.book.closed")
                management(.versions, "shippingbox")
                management(.builds, "hammer")
                management(.groups, "person.3")
                management(.reviews, "star.bubble")
            }
            Section("Reports") {
                management(.requests, "chart.bar")
                NavigationLink {
                    VendorReportsView(api: account.client.management)
                } label: { Label("Sales and finance", systemImage: "banknote") }
            }
            Section("Catalog") {
                NavigationLink {
                    BatchView(catalog: account.client.purchases, app: app, account: account.name)
                } label: {
                    row("Bulk purchases", "Import, compare and export JSON or CSV", "square.and.arrow.down")
                }
                NavigationLink {
                    ProductsView(client: account.client, app: app)
                } label: {
                    row("Purchases", "Products, localizations, prices and review", "bag.fill")
                }
                NavigationLink {
                    SubscriptionsView(client: account.client, app: app)
                } label: {
                    row("Subscriptions", "Groups, renewal plans and availability", "calendar.badge.clock")
                }
            }
            Section {
                LabeledContent("Apple ID", value: app.id).textSelection(.enabled)
            } footer: {
                Text("Connected to App Store Connect. Confirmed changes apply to this live account.")
            }
        }
        .navigationTitle("Catalog")
    }

    private func management(_ area: StoreArea, _ icon: String) -> some View {
        NavigationLink {
            ManagementView(api: account.client.management, area: area, id: app.id,
                           context: account.name + " · " + app.bundleID)
        } label: { Label(area.rawValue, systemImage: icon) }
    }

    private func row(_ title: String, _ detail: String, _ symbol: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.teal).frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 9)
    }
}

private struct ConnectView: View {
    let onConnect: (Account, String?) -> Void
    var restoreProblem: String? = nil
    var cancel: (() -> Void)? = nil
    var existingNames: [String] = []

    private enum Credential { case token, team, individual }

    @State private var credential = Credential.token
    @State private var name = ""
    @State private var token = ""
    @State private var keyID = ""
    @State private var issuer = ""
    @State private var keyPEM = ""
    @State private var choosingKey = false
    @State private var keyDropTargeted = false
    @State private var problem: String?
    @State private var busy = false

    private var duplicateName: Bool {
        existingNames.contains { $0.localizedCaseInsensitiveCompare(name.trimmed) == .orderedSame }
    }

    private var canConnect: Bool {
        guard !busy, !name.trimmed.isEmpty, !duplicateName else { return false }
        switch credential {
        case .token: return !token.trimmed.isEmpty
        case .individual: return !keyID.trimmed.isEmpty && !keyPEM.isEmpty
        case .team: return !keyID.trimmed.isEmpty && !issuer.trimmed.isEmpty && !keyPEM.isEmpty
        }
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [.teal.opacity(0.13), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 34)).foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(.teal.gradient, in: RoundedRectangle(cornerRadius: 16))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("StoreDesk").font(.largeTitle.bold())
                        Text("Manage purchases and subscriptions in App Store Connect.").foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Connect an account").font(.headline)
                        TextField("Account label", text: $name)
                        if duplicateName {
                            Text("Choose a different label or disconnect the existing account first.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        Picker("Sign in with", selection: $credential) {
                            Text("JWT").tag(Credential.token)
                            Text("Team key").tag(Credential.team)
                            Text("Individual key").tag(Credential.individual)
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        if credential == .token {
                            SecureField("Short-lived JWT", text: $token)
                                .autocorrectionDisabled()
                            Text("Enter a raw token without the Bearer prefix. Reconnect when it expires.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            TextField("Key ID", text: $keyID)
                            if credential == .team { TextField("Issuer ID", text: $issuer) }
                            Button(keyPEM.isEmpty ? "Choose .p8 file…" : "Replace .p8 file…",
                                   systemImage: keyPEM.isEmpty ? "key" : "checkmark.circle") { choosingKey = true }
                                .overlay {
                                    if keyDropTargeted {
                                        Capsule().stroke(.teal, lineWidth: 2).allowsHitTesting(false)
                                    }
                                }
                                .dropDestination(for: URL.self) { files, _ in
                                    guard !busy else { return false }
                                    return importKey(files.count == 1 ? files.first : nil)
                                } isTargeted: { keyDropTargeted = $0 }
                        }
                        if let problem = problem ?? restoreProblem {
                            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                .font(.callout)
                        }
                        Button {
                            Task { await connect() }
                        } label: {
                            Text(busy ? "Connecting…" : "Connect")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canConnect)
                        if let cancel { Button("Cancel", action: cancel) }
                    }
                    .controlSize(.large)
                    .textFieldStyle(.roundedBorder)
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                    .disabled(busy)
                    Label(credential == .token ? "Pasted tokens stay in memory for this session."
                          : "StoreDesk saves your .p8 private key and account details in this device’s Keychain to reconnect automatically.",
                          systemImage: "lock")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 410)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center)
        }
        .interactiveDismissDisabled(busy)
        .fileImporter(isPresented: $choosingKey, allowedContentTypes: [.data]) { result in
            _ = importKey(try? result.get())
        }
    }

    private func importKey(_ file: URL?) -> Bool {
        do {
            guard let file, file.isFileURL, file.pathExtension.lowercased() == "p8" else { throw AppStoreError.invalidInput }
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size <= 16384 else { throw AppStoreError.invalidInput }
            keyPEM = try String(contentsOf: file, encoding: .utf8)
            problem = nil
            return true
        } catch {
            keyPEM = ""
            problem = "Choose a readable .p8 key from App Store Connect."
            return false
        }
    }

    private func connect() async {
        guard canConnect else { return }
        busy = true
        defer { busy = false }
        do {
            if credential != .token {
                let session = SavedSession(id: UUID(), name: name.trimmed, keyID: keyID.trimmed,
                                           issuerID: credential == .team ? issuer.trimmed : nil, privateKeyPEM: keyPEM)
                var account = try Account(session: session)
                account.apps = try await account.client.apps().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                token = ""
                keyPEM = ""
                var warning: String?
                do {
                    try await SessionKeychain.shared.save(session)
                } catch {
                    warning = "Connected, but couldn’t save this private key in Keychain."
                }
                onConnect(account, warning)
                return
            }
            let jwt = token.trimmed
            let account = try await Account(name: name.trimmed, client: AppStoreClient(tokenProvider: { jwt }))
            token = ""
            keyPEM = ""
            onConnect(account, nil)
        } catch {
            problem = StoreIssue.message(error)
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
