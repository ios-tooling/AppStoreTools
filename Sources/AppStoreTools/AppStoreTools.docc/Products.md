# Prepare an in-app purchase

Reconcile metadata, pricing, availability and a screenshot before review.

## Overview

Use `client.purchases` for consumables, non-consumables and non-renewing subscriptions. This example writes an unsubmitted product. Double-check the permanent product ID and storefront list before calling it. **Setting availability replaces the full territory set.** Omitted storefronts lose availability.

```swift
func preparePremium(client: AppStoreClient, bundleID: String, screenshot: Data) async throws -> PurchaseProduct {
    let apps = try await client.apps(bundleID: bundleID)
    guard let app = apps.first else { throw AppStoreError.appNotFound }
    guard apps.count == 1 else { throw AppStoreError.ambiguousApp }
    let draft = PurchaseDraft(
        name: "Premium", productID: bundleID + ".premium", type: .nonConsumable,
        localizations: [
            .init(locale: "en-US", name: "Premium", description: "Unlock all export formats")
        ],
        price: 9.99, baseTerritory: "USA", territories: ["USA", "CAN"],
        reviewScreenshot: .init(data: screenshot, fileName: "review.png")
    )
    return try await client.purchases.prepare(app: app, draft: draft)
}
```

Run one preparation at a time per product. The workflow reads all result pages, creates a missing product, reconciles requested locales, chooses a unique exact Apple price point in the base currency, sets availability and optionally transfers and commits the review screenshot. It returns a refreshed snapshot. Apple processes images asynchronously.

If a write times out, check server state and allow changes to become visible before repeating the same draft. Preparation skips matching values and stops on conflicting identities, complex price schedules or a different committed screenshot. Matching drafts must be in MISSING_METADATA or READY_TO_SUBMIT. Each change is a separate Apple request. Earlier successful writes remain in effect if a later step fails.

For individual changes, use the product handle. These calls write immediately. `create` always attempts a new product. Prefer `prepare` for reruns.

```swift
func configure(client: AppStoreClient, app: App) async throws -> PurchaseProduct {
    let product = try await client.purchases.create(
        app: app, name: "Gold", productID: "com.example.gold", type: .consumable
    )
    try await product.localize(.english, name: "Gold", description: "A bag of gold")
    try await product.setPrice(9.99, territory: .usa)
    try await product.setAvailability(territories: ["USA"], availableInNewTerritories: false)
    return try await product.refresh()
}
```

Use `client.purchases.list(for: app)` for all pages or `client.purchases.get(id:)` with Apple's resource ID. Review submission is separate. Only call `try await product.submitForReview()` when ready. The method checks current state first. Apple may require the first purchase to be submitted with an app version.
