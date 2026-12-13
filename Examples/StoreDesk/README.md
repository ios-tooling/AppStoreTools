# StoreDesk

StoreDesk is a SwiftUI client for managing a real App Store Connect catalog. It links the local AppStoreTools package, which uses Convey for all HTTP requests.

## Run the example

1. Open [StoreDesk.xcodeproj](StoreDesk.xcodeproj) in Xcode 26 or later. Keep the project inside the repository so Xcode can find the package.
2. Choose the **StoreDesk** scheme and a Mac running macOS 14+ or an iOS 17+ simulator. To run on an iPhone or iPad, set a development team and a unique bundle identifier under Signing & Capabilities.
3. Run the app, enter an account label and connect using one of the options below. Use credentials with the minimum access needed to list your apps and perform the intended actions.

| Credential | Platforms | What to enter |
| --- | --- | --- |
| Short-lived JWT | iOS, macOS | A raw App Store Connect API token without the Bearer prefix. Reconnect when it expires. |
| Team API key | iOS, macOS | Key ID, issuer ID and a user-selected .p8 file. |
| Individual API key | iOS, macOS | Key ID and a user-selected .p8 file. |

Use the account menu to switch teams, add a connection or disconnect. Pasted JWTs stay in memory until you disconnect or close the window. They cannot renew themselves. On a trusted device, use a team or individual key for automatic renewal. Never include keys in source code or an app bundle.

After a successful app listing, StoreDesk saves each imported signing key and its account details in a separate, non-synchronizing Keychain entry. Windows restore saved accounts and select the last key account when possible. Earlier macOS signing-key entries are recognized. Old JWT-only entries are ignored. Disconnect deletes the selected key from Keychain. Close other windows if you also want to end their in-memory sessions.

The sidebar reports the last app-list connection result. Refresh after a network failure. If a key is revoked, disconnect and import a replacement. **Connection and permissions** checks seven app-specific reads. A denied read is distinct from an authentication failure. These checks cannot determine a key’s exact role or write permissions.

## Publishing and reporting

- **App information** adds languages and edits localized names and subtitles. **Versions and releases** creates versions, attaches a build by its resource ID, changes descriptions and release notes and requests release of an approved version awaiting developer release.
- **TestFlight groups** creates groups, assigns builds and manages testers. Adding a tester to a group may send a real invitation. **Customer reviews** shows ratings, review text and responses, with controls to publish or delete a response.
- **Analytics requests** creates a snapshot or opens an existing request. Browse reports, instances and segments to download files. Processing is asynchronous. **Sales and finance** downloads compressed vendor-wide reports. These files may contain sensitive information about multiple apps.
- **Bulk purchases** edits pricing, availability and localizations across selected products. Work directly in StoreDesk or import JSON or CSV. Save a working copy, compare with Apple and review each proposed change. See [file format and recovery](../../Bulk.md).

## Explore the catalog

Choose an app by name or bundle ID. Opening a catalog reads its records. **Confirmed edits change data in App Store Connect.** For a read-only walkthrough, use a credential restricted to the needed GET requests.

- **In-app purchases** lets you create a product, edit metadata and localizations, choose a base price, change availability, upload a review screenshot and check review readiness. Apple processes uploads asynchronously. Refresh to see the latest state.
- **Subscriptions** lets you browse or create groups and auto-renewable subscriptions, edit localizations, set prices, change availability and submit for review.

Check the complete storefront list before replacing availability. Omitted territories lose access. Creating a product reserves its product ID. Submission is a separate action, and Apple may require a first submission to accompany an app version. If a write fails, refresh to check the server state before retrying.
