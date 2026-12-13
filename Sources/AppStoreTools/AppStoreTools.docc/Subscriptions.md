# Manage auto-renewable subscriptions

Create a group, configure a renewal period and choose a price for a plan.

## Overview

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

## Update an existing subscription

Find the group by its Apple resource ID, then match its product by StoreKit product ID.
Require a unique match before writing. Inspect the available price points for the chosen plan
and territory with `pricePoints(territory:plan:)`. A price change can affect existing subscribers.
Decide explicitly whether to preserve their prices. Availability replaces the entire territory
set for that plan.

Group metadata and individual subscriptions have separate review submissions. Refresh state after
each change. Apple may require a first submission with an app version. If submission times out,
inspect the current state before attempting another submission.
