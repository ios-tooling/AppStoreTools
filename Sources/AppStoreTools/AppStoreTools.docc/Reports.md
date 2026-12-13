# Download sales, financial and analytics reports

Choose the report scope, preserve compressed data and keep signed URLs private.

## Download vendor reports

Sales and financial reports may cover multiple apps. Use a vendor number from App Store Connect.
Choose a compatible report type, subtype and frequency. Supply a fiscal month in YYYY-MM format
and an Apple region code for financial reports.

```swift
let api = client.management
let sales = try await api.salesReportsGetCollection(
    filterVendorNumber: [vendor], filterReportType: ["SALES"],
    filterReportSubType: ["SUMMARY"], filterFrequency: ["DAILY"]
)
let financial = try await api.financeReportsGetCollection(
    filterVendorNumber: [vendor], filterReportType: ["FINANCIAL"],
    filterRegionCode: [region], filterReportDate: [fiscalMonth]
)
```

Save the returned bytes in protected storage. Decompress gzip before parsing the tabular text.
Validate headers before interpreting column positions. A missing report can indicate that Apple
has not finished processing the period.

## Retrieve analytics segments

List existing requests before creating a one-time snapshot or ongoing request. Processing
is asynchronous. Select the report, instance date and granularity you need.

```swift
let requests = try await api.typed.appsAnalyticsReportRequestsGetToManyRelated(id: app.id)
let reports = try await api.typed.analyticsReportRequestsReportsGetToManyRelated(id: requestID)
let instances = try await api.typed.analyticsReportsInstancesGetToManyRelated(id: reportID)
var page = try await api.typed.analyticsReportInstancesSegmentsGetToManyRelated(id: instanceID)
while true {
    for segment in page.data {
        let bytes = try await api.downloadAnalyticsSegment(id: segment.id)
        try save(segment.id, bytes)
    }
    guard let next = try await api.typed.nextPage(after: page) else { break }
    page = next
}
```

Here `save` is your storage function. Use the segment ID as a checkpoint to prevent double counting.
The helper reads the current segment URL, uses a separate request without the API bearer token
and checks the reported byte count when supplied. Verify checksums if your pipeline requires them.
Follow pagination at every level, including the requests and instances lists.
