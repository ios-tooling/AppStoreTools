# Handle failures and rate limits

Use the client’s retry policy and reconcile ambiguous writes safely.

## Overview

Each request uses a private Convey server with task recording, cookies, credential storage and caching disabled. Signed uploads use their reservation headers without the client's JWT. Pagination stays on the original HTTPS endpoint. Convey declines redirects before contacting their destination. Catch `AppStoreError.http(status:problems:retryAfter:)` for Apple errors.

By default GET requests retry at most twice for transient URL errors and HTTP 408, 429, 500, 502, 503 and 504. Backoff includes jitter. Retry-After can specify seconds or an HTTP date. A wait over 30 seconds returns the error immediately. Copies of the same client share a 429 cooldown and the latest rolling quota from `await client.latestRateLimit`. A write during that cooldown fails before transmission. The built-in signer invalidates rejected tokens and can repeat a GET once on 401 within its retry budget. Mutations and uploads are never automatically replayed. Configure `retryPolicy: .disabled` or `.init(maxRetries: 1, maximumDelay: 5)` on the client.

## Decide whether to retry

```swift
do {
    let apps = try await client.apps()
    print(apps.count)
} catch AppStoreError.http(let status, let problems, let delay) {
    print(status, problems.map(\.code), delay ?? "no retry hint")
}
```

A 409 can mean the resource changed or its current state prevents an edit. Reload the record
and compare the intended values. After a timeout during creation, search by the permanent
product ID before sending another POST. If a batch stopped, create a fresh preview.

Keep credentials, signed URLs, customer records and unfiltered error details out of logs.
A response may omit rate headers. Use `await client.latestRateLimit` as a hint when scheduling reads.
