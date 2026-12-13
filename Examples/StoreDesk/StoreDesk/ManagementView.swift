import AppStoreTools
import SwiftUI
import UniformTypeIdentifiers

struct StoreFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var bytes: Data
    init(_ data: Data) { bytes = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw AppStoreError.invalidInput }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

enum StoreArea: String {
    case metadata = "App information", names = "Localized names", versions = "Versions and releases"
    case notes = "Version localizations", groups = "TestFlight groups", testers = "Beta testers"
    case reviews = "Customer reviews", requests = "Analytics requests", reports = "Analytics reports"
    case instances = "Report instances", segments = "Report files", builds = "Builds"

    func fetch(_ api: StoreManagement, _ id: String) async throws -> IAPDocument {
        switch self {
        case .metadata: try await api.appsAppInfosGetToManyRelated(id: id)
        case .names: try await api.appInfosAppInfoLocalizationsGetToManyRelated(id: id)
        case .versions: try await api.appsAppStoreVersionsGetToManyRelated(id: id)
        case .notes: try await api.appStoreVersionsAppStoreVersionLocalizationsGetToManyRelated(id: id)
        case .groups: try await api.appsBetaGroupsGetToManyRelated(id: id)
        case .testers: try await api.betaGroupsBetaTestersGetToManyRelated(id: id)
        case .reviews: try await api.appsCustomerReviewsGetToManyRelated(id: id, include: ["response"])
        case .requests: try await api.appsAnalyticsReportRequestsGetToManyRelated(id: id)
        case .reports: try await api.analyticsReportRequestsReportsGetToManyRelated(id: id)
        case .instances: try await api.analyticsReportsInstancesGetToManyRelated(id: id)
        case .segments: try await api.analyticsReportInstancesSegmentsGetToManyRelated(id: id)
        case .builds: try await api.appsBuildsGetToManyRelated(id: id)
        }
    }
}

private typealias Entry = IAPResource<IAPValue>
private extension IAPResource where Attributes == IAPValue {
    func field(_ key: String) -> String {
        switch attributes?[key] {
        case .string(let text): text
        case .number(let number): "\(number)"
        default: ""
        }
    }
    var title: String {
        let keys = ["locale","versionString","platform","version","processingState","state","appVersionState",
                    "name","email","title","accessType","category","processingDate","granularity"]
        let label = keys.map(field).filter { !$0.isEmpty }.joined(separator: " · ")
        return label.isEmpty ? id : label
    }
}

struct ManagementView: View {
    let api: StoreManagement
    let area: StoreArea
    let id: String
    let context: String
    @Environment(CatalogActivity.self) private var activity
    @State private var items = [Entry]()
    @State private var responses = [String: String]()
    @State private var page: IAPDocument?
    @State private var busy = false
    @State private var status = ""
    @State private var file: StoreFile?
    @State private var exporting = false
    @State private var filename = "Report.gz"

    var body: some View {
        List {
            Section {
                Text(context).foregroundStyle(.secondary)
                if !status.isEmpty { Text(status) }
                if busy { ProgressView() }
                creation
            }
            if items.isEmpty && !busy && status.isEmpty { Text("No records found.") }
            ForEach(items) { item in
                Section {
                    Text(item.title).font(.headline).textSelection(.enabled)
                    actions(item)
                }
            }
            if page != nil { Button("Load more") { Task { await load(more: true) } } }
        }
        .disabled(busy || activity.savingChanges)
        .navigationTitle(area.rawValue)
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }.disabled(busy || activity.savingChanges)
        }
        .task { await load() }
        .fileExporter(isPresented: $exporting, document: file, contentType: .data, defaultFilename: filename) { result in
            if case .failure = result { status = "Couldn’t save the file." }
            file = nil
        }
    }

    private func load(more: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        status = ""
        do {
            let next: IAPDocument
            if more, let page {
                guard let result = try await api.nextPage(after: page) else { self.page = nil; return }
                next = result
            } else {
                next = try await area.fetch(api, id)
                items = []
                responses = [:]
            }
            items += try next.decoded(IAPValue.self)
            for value in next.included {
                if case .string(let key) = value["id"], case .string(let text) = value["attributes"]?["responseBody"] {
                    responses[key] = text
                }
            }
            if case .string = next.raw["links"]?["next"] { page = next } else { page = nil }
        } catch { status = StoreIssue.message(error) }
    }

    private func link(_ target: StoreArea, _ item: Entry) -> some View {
        NavigationLink(target.rawValue) {
            ManagementView(api: api, area: target, id: item.id, context: context + " · " + item.title)
        }
    }

    @ViewBuilder private var creation: some View {
        switch area {
        case .names:
            StoreAction("Add language", fields: ["Locale, e.g. fr-FR", "Localized name"], context: context) { values in
                _ = try await api.appInfoLocalizationsCreateInstance(body: .init(data: .init(
                    attributes: .init(locale: values[0], name: values[1]),
                    relationships: .init(appInfo: .init(data: .init(id: id))))))
                await load()
            }
        case .notes:
            StoreAction("Add version language", fields: ["Locale, e.g. fr-FR", "Description"], context: context) { values in
                _ = try await api.appStoreVersionLocalizationsCreateInstance(body: .init(data: .init(
                    attributes: .init(description: .value(values[1]), locale: values[0]),
                    relationships: .init(appStoreVersion: .init(data: .init(id: id))))))
                await load()
            }
        case .versions:
            StoreAction("Create version", fields: ["Version", "Platform (IOS or MAC_OS)"], context: context) { values in
                guard let platform = Platform(rawValue: values[1].uppercased()) else { throw AppStoreError.invalidInput }
                _ = try await api.appStoreVersionsCreateInstance(body: .init(data: .init(
                    attributes: .init(platform: platform, versionString: values[0]),
                    relationships: .init(app: .init(data: .init(id: id))))))
                await load()
            }
        case .groups:
            StoreAction("Create beta group", fields: ["Group name"], context: context) { values in
                _ = try await api.betaGroupsCreateInstance(body: .init(data: .init(attributes: .init(name: values[0]),
                    relationships: .init(app: .init(data: .init(id: id))))))
                await load()
            }
        case .testers:
            StoreAction("Invite tester", fields: ["Email"], context: context) { values in
                _ = try await api.betaTestersCreateInstance(body: .init(data: .init(attributes: .init(email: values[0]),
                    relationships: .init(betaGroups: .init(data: [.init(id: id)])))))
                await load()
            }
        case .requests:
            StoreAction("Request one-time snapshot", context: context) { _ in
                _ = try await api.analyticsReportRequestsCreateInstance(body: .init(data: .init(
                    attributes: .init(accessType: .oneTimeSnapshot), relationships: .init(app: .init(data: .init(id: id))))))
                await load()
            }
        default: EmptyView()
        }
    }

    @ViewBuilder private func actions(_ item: Entry) -> some View {
        let target = context + " · " + item.title
        switch area {
        case .metadata: link(.names, item)
        case .names:
            Text(item.field("subtitle"))
            StoreAction("Update name", fields: ["Localized name"], context: target) { values in
                _ = try await api.appInfoLocalizationsUpdateInstance(id: item.id, body: .init(data:
                    .init(id: item.id, attributes: .init(name: .value(values[0])))))
                await load()
            }
            StoreAction("Update subtitle", fields: ["Localized subtitle"], context: target) { values in
                _ = try await api.appInfoLocalizationsUpdateInstance(id: item.id, body: .init(data:
                    .init(id: item.id, attributes: .init(subtitle: .value(values[0])))))
                await load()
            }
        case .versions:
            link(.notes, item)
            StoreAction("Assign build", fields: ["Build resource ID"], context: target) { values in
                try await api.appStoreVersionsBuildUpdateToOneRelationship(id: item.id, body: .init(data: .init(id: values[0])))
                await load()
            }
            if item.field("appVersionState") == "PENDING_DEVELOPER_RELEASE" || item.field("appStoreState") == "PENDING_DEVELOPER_RELEASE" {
                StoreAction("Release approved version", context: target) { _ in
                    _ = try await api.appStoreVersionReleaseRequestsCreateInstance(body: .init(data: .init(
                        relationships: .init(appStoreVersion: .init(data: .init(id: item.id))))))
                    await load()
                }
            }
        case .builds: LabeledContent("Build resource ID", value: item.id).textSelection(.enabled)
        case .notes:
            Text(item.field("description"))
            Text(item.field("whatsNew")).foregroundStyle(.secondary)
            StoreAction("Update description", fields: ["Localized description"], context: target) { values in
                _ = try await api.appStoreVersionLocalizationsUpdateInstance(id: item.id, body: .init(data:
                    .init(id: item.id, attributes: .init(description: .value(values[0])))))
                await load()
            }
            StoreAction("Update release notes", fields: ["What’s new"], context: target) { values in
                _ = try await api.appStoreVersionLocalizationsUpdateInstance(id: item.id, body: .init(data:
                    .init(id: item.id, attributes: .init(whatsNew: .value(values[0])))))
                await load()
            }
        case .groups:
            link(.testers, item)
            StoreAction("Add build to group", fields: ["Build resource ID"], context: target) { values in
                try await api.betaGroupsBuildsCreateToManyRelationship(id: item.id, body: .init(data: [.init(id: values[0])]))
            }
        case .testers:
            StoreAction("Remove from group", context: target) { _ in
                try await api.betaGroupsBetaTestersDeleteToManyRelationship(id: id, body: .init(data: [.init(id: item.id)]))
                await load()
            }
        case .reviews:
            Text("\(item.field("rating")) / 5 · \(item.field("reviewerNickname"))")
            Text(item.field("body"))
            if case .string(let key) = item.relationships?["response"]?["data"]?["id"] {
                Text(responses[key] ?? "Response pending").foregroundStyle(.secondary)
                StoreAction("Delete response", context: target) { _ in
                    try await api.customerReviewResponsesDeleteInstance(id: key)
                    await load()
                }
            }
            StoreAction("Publish response", fields: ["Public reply"], context: target) { values in
                _ = try await api.customerReviewResponsesCreateInstance(body: .init(data: .init(
                    attributes: .init(responseBody: values[0]), relationships: .init(review: .init(data: .init(id: item.id))))))
                await load()
            }
        case .requests: link(.reports, item)
        case .reports: link(.instances, item)
        case .instances: link(.segments, item)
        case .segments:
            Button("Download segment") {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        file = StoreFile(try await api.downloadAnalyticsSegment(id: item.id))
                        filename = "Analytics-\(item.id).gz"
                        exporting = true
                    } catch { status = StoreIssue.message(error) }
                }
            }
        }
    }
}

private struct StoreAction: View {
    let title: String
    let fields: [String]
    let context: String
    let action: @MainActor ([String]) async throws -> Void
    @State private var values: [String]
    @State private var confirm = false
    @State private var result = ""
    @Environment(CatalogActivity.self) private var activity

    init(_ title: String, fields: [String] = [], context: String,
         action: @escaping @MainActor ([String]) async throws -> Void) {
        self.title = title
        self.fields = fields
        self.context = context
        self.action = action
        _values = State(initialValue: fields.map { _ in "" })
    }

    var body: some View {
        ForEach(fields.indices, id: \.self) { index in
            TextField(fields[index], text: $values[index], axis: .vertical).autocorrectionDisabled()
        }
        Button(title) { confirm = true }
            .disabled(values.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            .confirmationDialog(title, isPresented: $confirm, titleVisibility: .visible) {
                Button(title) {
                    let lock = activity
                    guard !lock.savingChanges else { return }
                    lock.savingChanges = true
                    result = "Saving…"
                    Task {
                        defer { lock.savingChanges = false }
                        do {
                            try await action(values)
                            values = fields.map { _ in "" }
                            result = "Change accepted."
                        } catch { result = StoreIssue.message(error) + " Refresh before retrying." }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text(([context] + values).joined(separator: "\n")) }
        if !result.isEmpty { Text(result).font(.caption) }
    }
}

struct VendorReportsView: View {
    let api: StoreManagement
    @State private var vendor = ""
    @State private var finance = false
    @State private var date = ""
    @State private var region = "ZZ"
    @State private var frequency = "DAILY"
    @State private var busy = false
    @State private var errorText = ""
    @State private var file: StoreFile?
    @State private var exporting = false
    var body: some View {
        Form {
            Section("Vendor-wide report") {
                Picker("Report", selection: $finance) {
                    Text("Sales summary").tag(false)
                    Text("Financial").tag(true)
                }.onChange(of: finance) { date = "" }
                TextField("Vendor number", text: $vendor)
                if finance {
                    TextField("Region code", text: $region)
                } else {
                    Picker("Frequency", selection: $frequency) {
                        ForEach(["DAILY","WEEKLY","MONTHLY","YEARLY"], id: \.self) { Text($0) }
                    }
                }
                TextField(finance ? "Fiscal month (YYYY-MM)" : "Report date (optional)", text: $date)
                Text("Reports can cover multiple apps. Keep downloaded files private.").font(.caption)
                Button("Download compressed report") { Task { await download() } }
                    .disabled(vendor.isEmpty || (finance && (region.isEmpty || date.isEmpty)))
                if busy { ProgressView() }
                if !errorText.isEmpty { Text(errorText) }
            }
        }
        .formStyle(.grouped).disabled(busy)
        .navigationTitle("Sales and finance")
        .fileExporter(isPresented: $exporting, document: file, contentType: .data,
                      defaultFilename: finance ? "Financial.gz" : "Sales.gz") { result in
            if case .failure = result { errorText = "Couldn’t save the report." }
            file = nil
        }
    }

    private func download() async {
        busy = true
        defer { busy = false }
        errorText = ""
        do {
            let data: Data
            if finance {
                data = try await api.financeReportsGetCollection(filterVendorNumber: [vendor], filterReportType: ["FINANCIAL"],
                    filterRegionCode: [region], filterReportDate: [date])
            } else {
                data = try await api.salesReportsGetCollection(filterVendorNumber: [vendor], filterReportType: ["SALES"],
                    filterReportSubType: ["SUMMARY"], filterFrequency: [frequency], filterReportDate: date.isEmpty ? nil : [date])
            }
            file = StoreFile(data)
            exporting = true
        } catch { errorText = StoreIssue.message(error) }
    }
}
