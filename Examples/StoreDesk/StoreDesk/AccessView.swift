import AppStoreTools
import SwiftUI

struct AccessView: View {
    let client: AppStoreClient
    let app: AppStoreTools.App
    let identity: String
    @State private var access = [StoreRead: ReadAccess]()
    @State private var issue: String?
    @State private var running = false

    var body: some View {
        Form {
            Section("Connection") {
                Text(identity).textSelection(.enabled)
                Text(app.bundleID)
                Text(identity == "Session JWT" ? "Reconnect when the JWT expires." : "Automatic token renewal enabled.")
                if let issue { Text(issue).foregroundStyle(.orange) }
            }
            Section {
                ForEach(StoreRead.allCases, id: \.self) { read in
                    LabeledContent(read.rawValue, value: access[read]?.rawValue ?? "Unchecked")
                }
                if running { ProgressView() }
                Button("Check again") { Task { await check() } }.disabled(running)
            } header: { Text("Read permissions") }
              footer: { Text("Each check reads up to one record. Apple evaluates write access separately.") }
        }
        .formStyle(.grouped)
        .navigationTitle("Permissions")
        .task { await check() }
    }

    private func check() async {
        guard !running else { return }
        running = true
        defer { running = false }
        issue = nil
        access = [:]
        do {
            for read in StoreRead.allCases {
                try Task.checkCancellation()
                let result = try await client.checkReadAccess(read, appID: app.id)
                access[read] = result
                if result == .unauthorized { issue = "Reconnect to check permissions."; break }
            }
        } catch { issue = StoreIssue.message(error) }
    }
}
