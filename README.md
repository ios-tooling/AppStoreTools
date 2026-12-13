# AppStoreTools

Manage App Store Connect from Swift on iOS 15+ and macOS 14+. Requires Swift 6.2.

## Installation

In Xcode, add `https://github.com/ios-tooling/AppStoreTools.git` as a package dependency. In a SwiftPM manifest, add the package and link its library product to your target.

```swift
.package(url: "https://github.com/ios-tooling/AppStoreTools.git", from: "1.0.0")
// In your target dependencies
.product(name: "AppStoreTools", package: "AppStoreTools")
```

[Release notes](CHANGELOG.md) · [DocC guides](Sources/AppStoreTools/AppStoreTools.docc/AppStoreTools.md) · [Coverage audit](API/README.md) · [Versioning and specification checks](RELEASING.md)

Build the public API reference with **Product → Build Documentation** in Xcode or `Scripts/documentation.sh` from the package root. Open `.build/AppStoreTools.doccarchive` in Xcode.

[StoreDesk](Examples/StoreDesk/README.md) is a SwiftUI example for macOS 14+ and iOS 17+. Open `Examples/StoreDesk/StoreDesk.xcodeproj` in Xcode 26 or later to browse apps, manage purchases and subscriptions, and prepare products for review. Confirmed changes affect your App Store Connect account.

## Connect

All HTTP requests, including CSV downloads and signed uploads, go through [Convey](https://github.com/ios-tooling/Convey). Use one client per credential.

For a trusted tool, load the contents of your .p8 file at runtime. Keep private keys out of source control and distributed apps. A team key uses the issuer ID. Pass `.individual` for a user key. The provider signs ES256 tokens with CryptoKit, caches them in an actor and refreshes before expiry. The default lifetime is ten minutes. To restrict access, pass a nonempty array of GET scopes such as `scope: ["GET /v1/apps"]`. See [Apple’s scope rules](https://developer.apple.com/documentation/appstoreconnectapi/generating-tokens-for-api-requests).

```swift
import AppStoreTools
import Foundation

func connect(keyID: String, issuer: String, pem: String) throws -> AppStoreClient {
    let signer = try AppStoreTokenProvider(
        keyID: keyID, kind: .team(issuerID: issuer), privateKeyPEM: pem
    )
    return AppStoreClient(tokenProvider: signer)
}
```

You can also inject an async provider returning a short-lived raw JWT without the Bearer prefix. For public apps, keep privileged operations on your backend. Anyone with the token can use its permissions outside the library.

## Publishing, TestFlight, reviews and reports

[Management.md](Management.md) lists 362 operations generated from Apple OpenAPI 4.6.1. Use `client.management` for JSON documents, writes and downloads or `client.management.typed` for the 308 typed JSON operations. Follow cursors using `nextPage(after:)` on the same API.

```swift
let api = client.management
let versions = try await api.typed.appsAppStoreVersionsGetToManyRelated(id: app.id)
let groups = try await api.typed.appsBetaGroupsGetToManyRelated(id: app.id)
let reviews = try await api.typed.appsCustomerReviewsGetToManyRelated(id: app.id, include: ["response"])
let access = try await client.checkReadAccess(.analytics, appID: app.id)
```

Sales and finance operations return the original report bytes. Use `api.downloadAnalyticsSegment(id:)` to fetch a signed segment through Convey without sending an API token to the file URL. [StoreDesk](Examples/StoreDesk/README.md) shows management workflows and Keychain-backed signing on iOS and macOS.

## Bulk purchases

[Import and export JSON or CSV](Bulk.md), compare the file against Apple and apply a reviewed plan. You can resume by comparing the same file again.

## Prepare a purchase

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

## Auto-renewable subscriptions

`client.subscriptions.groups(for: app)` and `group.products()` read all pages. Create groups and products once. The example below changes a plan's price and replaces its territory set. Check Apple’s current state before repeating an uncertain write. Group and product submissions each require a separate call to `submitForReview()`.

```swift
func configureMonthly(client: AppStoreClient, app: App) async throws -> SubscriptionProduct {
    let group = try await client.subscriptions.createGroup(for: app, referenceName: "Pro")
    try await group.localize("en-US", name: "Pro")
    let monthly = try await group.create(name: "Monthly", productID: "com.example.monthly", period: .oneMonth)
    try await monthly.localize("en-US", name: "Monthly", description: "One month of Pro")
    try await monthly.setPrice(9.99, territory: "USA", plan: .upfront, preserveCurrentPrice: true)
    try await monthly.setAvailability(territories: ["USA"], availableInNewTerritories: false, plan: .upfront)
    return monthly
}
```

## Generated API

The [operation index](Purchases.md) maps 296 Apple operations to Swift methods across purchases, subscriptions, promotions, retention, offer codes, territories, the asset library and sandbox testing. This includes all 89 InAppPurchase operations in OpenAPI 4.6.1. Nine legacy operations are marked deprecated. Customer transactions, receipt validation and StoreKit purchases use separate APIs.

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

## Inspect a release

```swift
import AppStoreTools

func inspect(tokenProvider: @escaping AppStoreClient.TokenProvider) async throws -> Release {
    let client = AppStoreClient(tokenProvider: tokenProvider)
    return try await client.release(
        bundleID: "com.example.myapp",
        platform: .iOS,
        version: "2.1"
    )
}
```

Use `try await client.apps()` for all visible apps or `client.apps(bundleID:)` to filter. The client follows pagination and expects a unique app and version for release inspection. A release can have no build or no notes. Status strings preserve new Apple values.

## Network behavior

Each request uses a private Convey server with task recording, cookies, credential storage and caching disabled. Signed uploads use their reservation headers without the client's JWT. Pagination stays on the original HTTPS endpoint. Convey declines redirects before contacting their destination. Catch `AppStoreError.http(status:problems:retryAfter:)` for Apple errors.

By default GET requests retry at most twice for transient URL errors and HTTP 408, 429, 500, 502, 503 and 504. Backoff includes jitter. Retry-After can specify seconds or an HTTP date. A wait over 30 seconds returns the error immediately. Copies of the same client share a 429 cooldown and the latest rolling quota from `await client.latestRateLimit`. A write during that cooldown fails before transmission. The built-in signer invalidates rejected tokens and can repeat a GET once on 401 within its retry budget. Mutations and uploads are never automatically replayed. Configure `retryPolicy: .disabled` or `.init(maxRetries: 1, maximumDelay: 5)` on the client.

## Verification

- Run `swift test` and `swift test -c release` for offline tests. The generated route tests cover methods, paths, query keys, authorization, body presence and response format. All 569 JSON methods decode typed fixtures generated from 384 Apple response schemas. Tests of deprecated methods intentionally emit warnings.
- Run `Scripts/test-apple.sh` with Xcode 26 or newer and an installed iPhone runtime to test macOS and iOS Simulator, including the Convey adapter. Use `Scripts/test-apple.sh macos` or `Scripts/test-apple.sh ios` for a single platform. Set `IOS_SIMULATOR_UDID` to choose a particular simulator. Linux runs offline fixtures using Swift Crypto for signing tests. Live transport is Apple-only.
- For the opt-in read-only smoke test on a trusted Mac, supply `ASC_APP_ID` (numeric Apple ID) and either `ASC_TOKEN` or both `ASC_KEY_ID` and `ASC_KEY_PATH` through your environment. Supply `ASC_ISSUER_ID` only for team keys. Run `APPSTORETOOLS_LIVE=1 swift test --filter liveInAppPurchaseReads`. This requests at most one purchase and reads that product's details if present. It never submits or changes products. See [Live testing](LiveTesting.md) for the manual GitHub Actions option.

## Development

SwiftPM resolves [Convey 3.4.7](https://github.com/ios-tooling/Convey/tree/3.4.7) or a compatible 3.x version directly from GitHub. AppStoreTools disables redirects on its own servers. Other Convey clients keep their existing redirect policy.

To reproduce the inventory, Swift sources, coverage index and route tests, extract [Apple’s OpenAPI archive](https://developer.apple.com/sample-code/app-store-connect/app-store-connect-openapi-specification.zip) and run the following commands from the package root.

```sh
python3 Scripts/inventory.py openapi.oas.json > inventory.csv
python3 Scripts/purchases.py openapi.oas.json
swift test
```

The 4.6.1 baseline JSON has SHA-256 `ba2ab338aa3ecb68948aefa5514d56d22df933422b9d8b5b25f17569e0d3e259`. Inspect the full inventory for new endpoint families when updating the path selection in the generator. Review changes to required fields and deprecated operations before shipping an update.
