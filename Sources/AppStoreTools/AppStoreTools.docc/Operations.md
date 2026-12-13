# Navigate generated operations

Choose typed or dynamic responses, follow cursors and upload assets.

## Overview

The purchase operation index in Purchases.md maps 296 Apple operations to Swift methods across purchases, subscriptions, promotions, retention, offer codes, territories, the asset library and sandbox testing. This includes all 89 InAppPurchase operations in OpenAPI 4.6.1. Nine legacy operations are marked deprecated. Customer transactions, receipt validation and StoreKit purchases use separate APIs.

Use `client.inAppPurchases.typed` for the 261 JSON methods. Response data, relationships, links, metadata and included resources have generated Swift types. Sparse fields are optional. The original JSON is available through `document`. Use Apple's resource type and ID to match a relationship to an included object.

```swift
func productIDs(client: AppStoreClient, appID: String) async throws -> [String] {
    let api = client.inAppPurchases.typed
    let first = try await api.appsInAppPurchasesV2GetToManyRelated(
        id: appID, limit: 50, include: ["inAppPurchaseLocalizations"]
    )
    var ids = first.data.compactMap { $0.attributes?.productId }
    var page = try await api.nextPage(after: first)
    while let current = page {
        ids += current.data.compactMap { $0.attributes?.productId }
        page = try await api.nextPage(after: current)
    }
    return ids
}
```

`client.inAppPurchases` exposes the same JSON operations with dynamic documents, plus 33 empty-response methods and seven CSV methods returning Data. The StoreKit product ID differs from the resource ID used in paths. Query arrays are comma-separated. Treat downloaded offer codes as secrets.

On updates, pass matching path and body IDs. Omit untouched attributes. For nullable fields use `.value(...)` to set and `.null` to clear. For example, `InAppPurchaseV2UpdateRequest(data: .init(id: id, attributes: .init(reviewNote: .null)))` clears only the review note. Explicit deletion, submission, pricing and sandbox-history methods act immediately when authorized. Reconcile timeouts by reading server state before repeating a write.

### Upload an image

For a versioned product image, reserve with `inAppPurchaseImagesV2CreateInstance(body:)` using the exact file size, name and purchase version ID. Call `try await reservation.upload(bytes)` on the returned document. It checks contiguous byte ranges before transmission, performs the signed operations in order, and uses a separate session without the client JWT. Then call `inAppPurchaseImagesV2UpdateInstance(id:body:)` with the reservation ID and `uploaded: .value(true)`. Check the processing state with the corresponding GET. Review screenshots and subscription images have separate reservation and commit methods. The upload helper buffers the input in memory. It does not commit or poll automatically.

## Choose a namespace

Use `client.management.typed` for publishing, TestFlight, customer reviews and analytics.
Its JSON operations use the same response envelopes and pagination semantics as
`client.inAppPurchases.typed`. Access original resources with `response.document`.
For empty responses and file downloads use the untyped namespace directly.

Search DocC for the camel-case Swift operation name. The method summary identifies the HTTP
verb and path. The repository's Management.md and Purchases.md map Apple's operation IDs
to these methods. A missing optional attribute can reflect a sparse field set. Only treat
a missing relationship as empty when its linkage is present and explicitly empty.
