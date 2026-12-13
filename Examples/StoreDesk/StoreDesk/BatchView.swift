import AppStoreTools
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable private final class BatchStatus {
    var progress: PurchaseProgress?
    var message = ""
    var job: Task<Void, Never>?
    var busy: Bool { job != nil }

    func update(_ value: PurchaseProgress) { progress = value }

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        message = ""
        progress = nil
        job = Task {
            defer { job = nil }
            do { try await work() }
            catch {
                let id = progress?.productID ?? ""
                if Task.isCancelled { message = "Stopped. Compare again to resume after checking server state." }
                else if let failure = error as? PurchaseBatchError {
                    switch failure {
                    case .stale(let key): message = "\(key) changed on the server. Compare again."
                    case .invalidProduct(let key): message = "Check the product type, duplicate IDs, locales and storefronts for \(key)."
                    case .invalidFile: message = "Invalid file. Check the exported column names and field formats."
                    case .unsupportedSchedule(let key): message = "Leave pricing blank for \(key). It has a different base or a complex schedule."
                    }
                } else if error is DecodingError { message = "Check the JSON fields and product types." }
                else { message = id + " " + StoreIssue.message(error) + " Check server state and compare again before retrying." }
            }
        }
    }
}

struct BatchView: View {
    let catalog: PurchaseCatalog
    let app: AppStoreTools.App
    let account: String
    @Environment(CatalogActivity.self) private var activity
    @State private var status = BatchStatus()
    @State private var input = [PurchaseRecord]()
    @State private var preview: PurchaseBatch?
    @State private var choosing = false
    @State private var editing = false
    @State private var confirming = false
    @State private var exporting = false
    @State private var file: StoreFile?
    @State private var format = PurchaseFile.json

    var body: some View {
        List {
            Section {
                Text(account + " · " + app.bundleID).font(.headline)
                Picker("Export format", selection: $format) {
                    Text("JSON").tag(PurchaseFile.json)
                    Text("CSV").tag(PurchaseFile.csv)
                }
                Button("Export current catalog") { fetchCatalog(export: true) }
                Button("Load current catalog for editing") { fetchCatalog(export: false) }
                Button("Import JSON or CSV") { choosing = true }
                if !input.isEmpty {
                    Button("Edit selected products…") { editing = true }
                    Button("Save working copy") {
                        status.run {
                            file = StoreFile(try format.encode(input))
                            exporting = true
                        }
                    }
                    Button("Compare \(input.count) products with Apple") { compare() }
                }
            } footer: {
                Text("Edit an export and import it to preview changes. Blank price and availability fields keep existing settings. Omitted products and languages are preserved.")
            }
            .disabled(status.busy)
            if let progress = status.progress {
                Section {
                    ProgressView(value: Double(progress.completed), total: Double(progress.total))
                    Text("\(progress.completed) of \(progress.total) · \(progress.productID)").font(.caption)
                }
            }
            if status.busy {
                ProgressView()
                Button("Stop", role: .cancel) { status.job?.cancel() }
            }
            if !status.message.isEmpty { Text(status.message) }
            if let preview, !preview.changes.isEmpty {
                Section("Pending changes") {
                    ForEach(preview.changes) { change in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(change.id).font(.headline)
                            ForEach(Array(change.details.enumerated()), id: \.offset) { line in
                                Text(line.element).font(.callout)
                            }
                        }
                    }
                    Button("Apply changes…") { confirming = true }
                        .disabled(status.busy)
                        .confirmationDialog("Apply changes to \(preview.changes.count) products?", isPresented: $confirming,
                                            titleVisibility: .visible) {
                            Button("Apply to \(app.bundleID)", role: .destructive) { apply(preview) }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Account \(account). This changes live records. Removed territories lose availability. Earlier changes remain if a later request fails.")
                        }
                }
            }
        }
        .navigationTitle("Bulk purchases")
        .onDisappear { status.job?.cancel() }
        .sheet(isPresented: $editing) {
            BulkEditor(rows: input) { updated in
                input = updated
                preview = nil
                status.message = "Local changes staged. Compare before applying."
                editing = false
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.json, .commaSeparatedText]) { result in
            guard case .success(let url) = result else { return }
            input = []
            preview = nil
            status.run {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let kind = PurchaseFile(rawValue: url.pathExtension.lowercased()) else { throw PurchaseBatchError.invalidFile }
                input = try kind.decode(Data(contentsOf: url))
                status.message = "Loaded \(input.count) products. Compare before applying."
            }
        }
        .fileExporter(isPresented: $exporting, document: file,
                      contentType: format == .json ? .json : .commaSeparatedText,
                      defaultFilename: app.bundleID + "." + format.rawValue) { result in
            file = nil
            if case .failure = result { status.message = "Couldn’t save the file." }
        }
    }

    private func fetchCatalog(export: Bool) {
        let monitor = status
        status.run {
            let result = try await catalog.export(for: app) { await monitor.update($0) }
            if export {
                file = StoreFile(try format.encode(result.records))
                exporting = true
            } else {
                input = result.records
                preview = nil
                status.message = "Loaded \(input.count) products."
            }
            if !result.complexSchedules.isEmpty {
                status.message = "Complex pricing omitted for " + result.complexSchedules.joined(separator: ", ")
            }
        }
    }

    private func compare() {
        preview = nil
        let monitor = status
        status.run {
            let plan = try await catalog.preview(input, for: app) { await monitor.update($0) }
            preview = plan
            status.message = plan.changes.isEmpty ? "Everything matches." : "\(plan.changes.count) products would change."
        }
    }

    private func apply(_ plan: PurchaseBatch) {
        guard !activity.savingChanges, !status.busy else { return }
        let lock = activity
        let monitor = status
        lock.savingChanges = true
        preview = nil
        status.run {
            defer { lock.savingChanges = false }
            try await plan.apply { await monitor.update($0) }
            status.message = "Completed. Compare again to check the latest Apple records."
        }
    }
}

private struct BulkEditor: View {
    let rows: [PurchaseRecord]
    let save: ([PurchaseRecord]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<String>()
    @State private var amount = ""
    @State private var base = ""
    @State private var territories = ""
    @State private var future = false
    @State private var locale = ""
    @State private var title = ""
    @State private var detail = ""
    @State private var invalid = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Products · \(selected.count) selected") {
                    Button(selected.count == rows.count ? "Clear selection" : "Select all") {
                        selected = selected.count == rows.count ? [] : Set(rows.map(\.productID))
                    }
                    ForEach(rows, id: \.productID) { row in
                        Toggle(row.productID, isOn: Binding(get: { selected.contains(row.productID) }, set: { value in
                            if value { selected.insert(row.productID) } else { selected.remove(row.productID) }
                        }))
                    }
                }
                Section("Base price") {
                    TextField("Amount, e.g. 9.99", text: $amount)
                    TextField("Base territory, e.g. USA", text: $base)
                }
                Section("Replace availability") {
                    TextField("Complete list, e.g. USA, CAN", text: $territories, axis: .vertical)
                    Toggle("Include future territories", isOn: $future).disabled(territories.isEmpty)
                }
                Section("Add or update a language") {
                    TextField("Locale, e.g. en-US", text: $locale)
                    TextField("Display name", text: $title)
                    TextField("Description (optional)", text: $detail, axis: .vertical)
                }
                Text("Empty sections keep the working copy unchanged. Staging is local. Review the comparison before sending anything to Apple.")
                if invalid { Text("Check the amount and territory, complete storefront codes, or locale and name.").foregroundStyle(.orange) }
            }
            .formStyle(.grouped)
            .navigationTitle("Edit purchases")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Stage edits") { stage() }
                        .disabled(selected.isEmpty || [amount,base,territories,locale,title,detail].allSatisfy(\.isEmpty))
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 540)
        #endif
    }

    private func stage() {
        var updated = rows
        for i in updated.indices where selected.contains(updated[i].productID) {
            if !amount.isEmpty || !base.isEmpty {
                guard amount.range(of: #"^[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
                      let price = Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")) else {
                    invalid = true
                    return
                }
                updated[i].price = price
                updated[i].baseTerritory = base.uppercased()
            }
            if !territories.isEmpty {
                updated[i].territories = territories.uppercased().split { $0 == "," || $0.isWhitespace }.map(String.init)
                updated[i].availableInNewTerritories = future
            }
            if !locale.isEmpty || !title.isEmpty || !detail.isEmpty {
                var languages = updated[i].localizations ?? []
                let old = languages.first { $0.locale == locale }
                languages.removeAll { $0.locale == locale }
                languages.append(.init(locale: locale, name: title, description: detail.isEmpty ? old?.description : detail))
                updated[i].localizations = languages
            }
        }
        do {
            _ = try PurchaseFile.json.encode(updated)
            save(updated)
        } catch { invalid = true }
    }
}
