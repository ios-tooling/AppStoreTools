# Publish a version and manage feedback

Work with localized metadata, TestFlight testers, releases and reviews for a single app.

## Find the right version

Look up the bundle ID, platform and version together. The convenience lookup follows pages
and fails on ambiguous matches. A version can exist before a build is attached.

```swift
let release = try await client.release(bundleID: "com.example.app", platform: .iOS, version: "2.1")
let api = client.management
let groups = try await api.typed.appsBetaGroupsGetToManyRelated(id: release.app.id)
let reviews = try await api.typed.appsCustomerReviewsGetToManyRelated(
    id: release.app.id, include: ["response"]
)
```

Use `appsAppInfosGetToManyRelated` for app-level information and
`appInfosAppInfoLocalizationsGetToManyRelated` for its names and subtitles.
Descriptions, keywords and release notes belong to version localizations.
Select a specific locale before updating. Use the resource ID in both the URL and request body.

```swift
if let english = release.localizations.first(where: { $0.locale == "en-US" }) {
    _ = try await api.appStoreVersionLocalizationsUpdateInstance(
        id: english.id,
        body: .init(data: .init(id: english.id, attributes: .init(whatsNew: .value(notes))))
    )
}
```

## Manage beta distribution

List builds for the app and check processing status. Use Apple's build resource ID when
assigning a build to a beta group or a version. Listing testers and then removing a single
group linkage preserves their other group memberships. Creating a tester or assigning a build
can trigger invitations or notifications. Confirm the group and audience before writing.

## Submit and release

The review submission, approval and release are separate events. Check the current version
state and release mode. For an approved version pending developer release, the following call
requests publication. Run it only after the release owner has confirmed the version.

```swift
_ = try await api.appStoreVersionReleaseRequestsCreateInstance(
    body: .init(data: .init(relationships: .init(
        appStoreVersion: .init(data: .init(id: release.id))
    )))
)
```

## Respond to a review

Match each review's response relationship to the included resource by type and ID.
Use `customerReviewResponsesCreateInstance` with the review ID and public response text.
For deletion, supply the response ID to `customerReviewResponsesDeleteInstance`.
Review replies are public. Keep personal and support account details out of them.
