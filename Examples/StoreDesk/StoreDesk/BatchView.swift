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
                Button("Export current catalog") { export() }
                Button("Import JSON or CSV") { choosing = true }
                if !input.isEmpty {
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

    private func export() {
        let monitor = status
        status.run {
            let result = try await catalog.export(for: app) { await monitor.update($0) }
            file = StoreFile(try format.encode(result.records))
            if !result.complexSchedules.isEmpty {
                status.message = "Complex pricing omitted for " + result.complexSchedules.joined(separator: ", ")
            }
            exporting = true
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
