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

Use the account menu to connect another account, switch accounts or disconnect. Accounts are separate in each window. Pasted JWTs stay in memory and leave any saved connection unchanged. Only use a private key on a trusted Mac. Keep keys out of source code and app bundles.

On macOS, after StoreDesk successfully lists your apps, it saves the .p8 private key, key ID, team issuer ID (if applicable) and account label in this Mac’s Keychain. Each successful key connection replaces the previous saved connection. New windows and app launches try to reopen that account. StoreDesk signs fresh JWTs as needed, even after the original token expires.

**Upgrading from a version that saved only a JWT?** Connect once with your .p8 file to enable automatic sign-in. StoreDesk discards old JWT-only entries on launch.

Disconnecting the saved account removes its key from Keychain. StoreDesk also removes invalid or rejected credentials during restore, but keeps the saved connection if a network error interrupts sign-in.

## Explore the catalog

Choose an app by name or bundle ID. Opening a catalog reads its records. **Confirmed edits change data in App Store Connect.** For a read-only walkthrough, use a credential restricted to the needed GET requests.

- **In-app purchases** lets you create a product, edit metadata and localizations, choose a base price, change availability, upload a review screenshot and check review readiness. Apple processes uploads asynchronously. Refresh to see the latest state.
- **Subscriptions** lets you browse or create groups and auto-renewable subscriptions, edit localizations, set prices, change availability and submit for review.

Check the complete storefront list before replacing availability. Omitted territories lose access. Creating a product reserves its product ID. Submission is a separate action, and Apple may require a first submission to accompany an app version. If a write fails, refresh to check the server state before retrying.
