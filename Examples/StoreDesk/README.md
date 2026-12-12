# StoreDesk

StoreDesk is a SwiftUI client for managing a real App Store Connect catalog. It links the local AppStoreTools package, which uses Convey for all HTTP requests.

## Run the example

1. Open [StoreDesk.xcodeproj](StoreDesk.xcodeproj) in Xcode 26 or later. Keep the project inside the repository so Xcode can find the package.
2. Choose the **StoreDesk** scheme and a Mac running macOS 14+ or an iOS 17+ simulator. To run on an iPhone or iPad, set a development team and a unique bundle identifier under Signing & Capabilities.
3. Run the app, enter an account label and connect using one of the options below. Use credentials with the minimum access needed to list your apps and perform the intended actions.

| Credential | Platforms | What to enter |
| --- | --- | --- |
| Short-lived JWT | iOS, macOS | A raw App Store Connect API token without the Bearer prefix. Reconnect when it expires. |
| Team API key | macOS | Key ID, issuer ID and a user-selected .p8 file. |
| Individual API key | macOS | Key ID and a user-selected .p8 file. |

Use the account menu to connect another account, switch accounts or disconnect. Accounts are separate in each window. Pasted JWTs and private keys stay in memory. Only use a private key on a trusted Mac. Keep keys out of source code and app bundles.

On macOS, a successful .p8 connection saves its generated JWT and account label in the local Keychain, replacing the previous saved connection. New windows and app launches try to reopen that account. The saved JWT expires 10 minutes after signing. A restored account can't renew it, so reconnect with the key when it expires. StoreDesk discards expired or rejected tokens on restore. Disconnecting the saved account removes it from Keychain.

## Explore the catalog

Choose an app by name or bundle ID. Opening a catalog reads its records. **Confirmed edits change data in App Store Connect.** For a read-only walkthrough, use a credential restricted to the needed GET requests.

- **In-app purchases** lets you create a product, edit metadata and localizations, choose a base price, change availability, upload a review screenshot and check review readiness. Apple processes uploads asynchronously. Refresh to see the latest state.
- **Subscriptions** lets you browse or create groups and auto-renewable subscriptions, edit localizations, set prices, change availability and submit for review.

Check the complete storefront list before replacing availability. Omitted territories lose access. Creating a product reserves its product ID. Submission is a separate action, and Apple may require a first submission to accompany an app version. If a write fails, refresh to check the server state before retrying.
