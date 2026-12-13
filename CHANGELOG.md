# Changelog

This project follows [Semantic Versioning 2.0.0](https://semver.org/).

## 1.0.0 — 2026-12-13

First stable Swift package release for iOS 15+ and macOS 14+ with Swift 6.2.

- Authenticate with team or individual API keys, or inject a short-lived JWT provider. All HTTP traffic uses Convey. GET requests support bounded retries and shared rate limits.
- Manage purchases and subscriptions with typed operations, catalog workflows, uploads and separate review submissions.
- Compare JSON and CSV purchase files, preview differences and apply resumable changes.
- Manage app metadata, releases, TestFlight, customer reviews and reports.
- Explore StoreDesk on iOS 17+ and macOS 14+, with local Keychain storage for signing keys.
- Browse eight DocC guides, public Swift symbols and the complete Apple OpenAPI 4.6.1 inventory.

### Scope and verification

The SDK binds 658 of 1,342 Apple operations, with 569 typed JSON methods. See [the coverage audit](API/README.md) for the breakdown. The package does not perform StoreKit transactions or receipt verification. Tests use offline fixtures. Live account behavior, Keychain restoration on devices and interactive UI workflows remain unverified.
