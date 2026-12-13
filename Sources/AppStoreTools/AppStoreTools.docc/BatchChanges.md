# Compare and apply purchase files

Review a read-only plan and resume interrupted catalog changes.

## Overview

Use **Bulk purchases** in StoreDesk to export the selected app, edit a file, import it and compare. Comparison performs reads only. Review additions and removals before confirming. The batch handles consumables, non-consumables and non-renewing subscriptions. Auto-renewable subscriptions have their own group and plan APIs.

## Edit directly in StoreDesk

1. Choose **Load current catalog for editing** or import a file.
2. Open **Edit selected products**, select the affected IDs and fill in the pricing, availability or language sections. **Stage edits** changes only the working copy. Repeat for other groups of products.
3. Choose **Save working copy** to keep a resumable file before leaving the screen. Loading another catalog or file replaces the working copy.
4. Compare with Apple, check every proposed change and confirm only when ready. **Stop** cancels the remaining work. A request already sent may still finish.

## File format

JSON files contain an array. Each product ID appears once. The example below sets one price, replaces availability with two storefronts and adds or updates English text.

```json
[
  {
    "productID": "com.example.gold",
    "name": "Gold pack",
    "type": "CONSUMABLE",
    "price": 9.99,
    "baseTerritory": "USA",
    "territories": ["CAN", "USA"],
    "availableInNewTerritories": false,
    "localizations": [{"locale":"en-US","name":"Gold","description":"A bag of gold"}]
  }
]
```

CSV uses UTF-8 with this exact header. The territories cell contains space-separated Apple territory codes. The last cell contains a quoted JSON array with doubled quotes.

```csv
productID,name,type,price,baseTerritory,territories,availableInNewTerritories,localizations
com.example.gold,Gold pack,CONSUMABLE,9.99,USA,CAN USA,false,"[{""locale"":""en-US"",""name"":""Gold""}]"
```

- Product ID, reference name and type are required. Use `CONSUMABLE`, `NON_CONSUMABLE` or `NON_RENEWING_SUBSCRIPTION`. Creating a new product reserves its ID. Existing product types cannot change.
- Omit both price fields to keep pricing. An amount must match an Apple price point in the base territory. Complex schedules export with blank price fields. Use the schedule API to change a base territory or regional overrides.
- **Providing territories replaces the full list.** Supply a nonempty list and the future-territory flag together. Omit both to preserve availability.
- Omitted locales and descriptions are preserved. Omitted products are untouched. The workflow never submits products for review.
- Keep the source file for recovery. Wait for Apple to reflect prior writes after a timeout. Reimport and compare again to resume. Completed edits drop out of the plan. Changes across products are not atomic and stopping does not undo prior writes.

## Swift

```swift
let export = try await client.purchases.export(for: app)
let bytes = try PurchaseFile.csv.encode(export.records)
// After editing the file, decode its new contents.
let records = try PurchaseFile.csv.decode(editedBytes)
let batch = try await client.purchases.preview(records, for: app)
for item in batch.changes {
    print(item.id, item.details)
}
// Run only after reviewing the changes and confirming the target app.
try await batch.apply { progress in
    print(progress.completed, progress.total, progress.productID)
}
```

The batch retains its original client and app. Before each product is changed it rereads the product snapshot. An intervening edit stops the batch. Apple can still reject a request after comparison, including a price point unavailable in a particular storefront. Always check the resulting state before retrying.
