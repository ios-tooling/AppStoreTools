#if os(iOS) || os(macOS)
import Foundation
import Testing
import AppStoreTools

/// Opt-in smoke test. Performs at most two distinct GET operations and never writes.
@Test(.enabled(if: ProcessInfo.processInfo.environment["APPSTORETOOLS_LIVE"] == "1"))
func liveInAppPurchaseReads() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let appID = env["ASC_APP_ID"], !appID.isEmpty, appID.utf8.allSatisfy({ (48...57).contains($0) }) else {
        Issue.record("Set ASC_APP_ID to the numeric App Store Connect app ID.")
        return
    }

    func client(scopedTo path: String) throws -> AppStoreClient {
        if let token = env["ASC_TOKEN"] {
            return AppStoreClient(tokenProvider: { token })
        }
        guard let keyID = env["ASC_KEY_ID"], let keyPath = env["ASC_KEY_PATH"] else {
            Issue.record("Set ASC_TOKEN or supply ASC_KEY_ID and ASC_KEY_PATH.")
            throw AppStoreError.invalidInput
        }
        let kind: AppStoreTokenProvider.Kind = env["ASC_ISSUER_ID"].map { .team(issuerID: $0) } ?? .individual
        let provider = try AppStoreTokenProvider(
            keyID: keyID, kind: kind, privateKeyPEM: String(contentsOfFile: keyPath, encoding: .utf8),
            lifetime: 120, scope: ["GET " + path]
        )
        return AppStoreClient(tokenProvider: provider)
    }

    let page = try await client(scopedTo: "/v1/apps/\(appID)/inAppPurchasesV2").inAppPurchases.typed
        .appsInAppPurchasesV2GetToManyRelated(id: appID, limit: 1)
    #expect(page.data.count <= 1)
    if let product = page.data.first {
        let detail = try await client(scopedTo: "/v2/inAppPurchases/\(product.id)").inAppPurchases.typed
            .inAppPurchasesV2GetInstance(id: product.id)
        #expect(detail.data.id == product.id)
    }
}
#endif
