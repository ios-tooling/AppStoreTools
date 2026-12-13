# ``AppStoreTools``

Manage an App Store Connect catalog, publish releases, and download reports from Swift.

## Overview

Use the library on iOS 15 or later and macOS 14 or later with Swift 6.2. Start with one
``AppStoreClient`` per account. All requests use Convey. Running a write against an
authorized account changes real App Store Connect data.

Use the catalog APIs for product workflows, or the generated operations for direct access
to Apple's resources. The library targets App Store Connect administration. For customer
purchases and transaction verification, use StoreKit and the App Store Server API.

## Topics

### Start here

- <doc:Connect>
- <doc:Requests>
- ``AppStoreClient``
- ``AppStoreTokenProvider``
- ``StoreRead``
- ``ReadAccess``

### Configure purchases and subscriptions

- <doc:Products>
- <doc:Subscriptions>
- ``PurchaseCatalog``
- ``PurchaseDraft``
- ``PurchaseProduct``
- ``PurchaseLocalization``
- ``PurchaseReviewScreenshot``
- ``SubscriptionCatalog``
- ``SubscriptionGroupHandle``
- ``SubscriptionProduct``

### Compare and apply catalog files

- <doc:BatchChanges>
- ``PurchaseRecord``
- ``PurchaseFile``
- ``PurchaseExport``
- ``PurchaseBatch``
- ``PurchaseProgress``

### Publish, test and report

- <doc:Publishing>
- <doc:Reports>
- ``App``
- ``Build``
- ``Release``
- ``Localization``
- ``Platform``

### Use the generated API

- <doc:Operations>
- ``InAppPurchases``
- ``InAppPurchases/Typed``
- ``StoreManagement``
- ``StoreManagement/Typed``
- ``PurchaseModels``
- ``IAPDocument``
- ``IAPValue``
- ``IAPNullable``

### Handle errors

- ``AppStoreError``
- ``APIProblem``
- ``AppStoreRetryPolicy``
- ``AppStoreRateLimit``
- ``PurchaseBatchError``
- ``PurchaseWorkflowError``
- ``PurchasePricingError``
- ``SubscriptionCatalogError``
