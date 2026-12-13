# Connect an account

Choose how to authorize your first read and check access before making changes.

## Install the package

Add the following dependency to your Swift package and link the AppStoreTools product to your target.

```swift
.package(url: "https://github.com/ios-tooling/AppStoreTools.git", from: "1.0.0")
```

In Xcode, use File → Add Package Dependencies and enter the same repository URL.

## Authenticate on a trusted host

Create an App Store Connect API key with the least privileges needed. Keep the downloaded
.p8 file in protected storage. For team keys, obtain the issuer ID and key ID from Users and Access.
For an individual key, use the individual key ID and pass `.individual` as the kind.

```swift
import AppStoreTools

func connect(keyID: String, issuer: String, pem: String) throws -> AppStoreClient {
    let provider = try AppStoreTokenProvider(
        keyID: keyID, kind: .team(issuerID: issuer), privateKeyPEM: pem
    )
    return AppStoreClient(tokenProvider: provider)
}
```

The signing actor creates ES256 JWTs, caches them and refreshes them before expiry.
The default lifetime is 600 seconds. Pass a scope such as `["GET /v1/apps"]` to restrict a signer
to specific reads. Include every path a workflow needs, including related resources.

## Use a short-lived token

Never ship a signing key in your app. For a distributed tool, keep privileged operations
on your server. Where delegation is appropriate, supply a provider that returns a fresh,
raw JWT without the Bearer prefix. Anyone possessing a token can use its permissions.

```swift
func visibleApps(token: @escaping AppStoreClient.TokenProvider) async throws -> [App] {
    let client = AppStoreClient(tokenProvider: token)
    return try await client.apps()
}
```

Use `try await client.checkReadAccess(.purchases, appID: app.id)` for a one-record read probe.
A 401 indicates an authentication problem, a 403 indicates denial and a 404 is inconclusive.
Successful reads cannot establish write privileges or identify a user's role.

## Explore the example

Open Examples/StoreDesk/StoreDesk.xcodeproj with Xcode 26 or later. The example requires iOS 17
or macOS 14. It saves imported signing keys in the local Keychain and keeps pasted tokens
in memory. Disconnect an account to remove its saved key. A pasted token must be replaced
when it expires.
