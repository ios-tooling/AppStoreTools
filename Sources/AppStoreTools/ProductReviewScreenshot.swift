import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public struct PurchaseReviewScreenshot: Sendable {
    public let data: Data
    public let fileName: String

    public init(data: Data, fileName: String) {
        self.data = data
        self.fileName = fileName
    }

    var isValid: Bool {
        !data.isEmpty && !fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !fileName.contains("/") && !fileName.contains(where: \.isNewline)
    }

    // Apple's asset delivery API requires a hexadecimal MD5 sourceFileChecksum.
    var checksum: String { Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

extension PurchaseProduct {
    /// Reserve, transfer and commit one screenshot. Apple's processing continues asynchronously.
    /// Reusing the same file skips a matching committed asset. Never deletes or replaces a different asset.
    public func uploadReviewScreenshot(_ data: Data, fileName: String) async throws {
        try await uploadScreenshot(.init(data: data, fileName: fileName)) { reservation, bytes in
            try await reservation.upload(bytes)
        }
    }

    func uploadScreenshot(
        _ image: PurchaseReviewScreenshot, send: (IAPDocument, Data) async throws -> Void
    ) async throws {
        guard image.isValid else { throw AppStoreError.invalidInput }
        let current: IAPDocument?
        do {
            current = try await api.inAppPurchasesV2AppStoreReviewScreenshotGetToOneRelated(id: id)
        } catch AppStoreError.http(status: 404, problems: _, retryAfter: _) {
            current = nil
        }
        let checksum = image.checksum
        let reservation: IAPDocument
        if let current, current.raw["data"] != .null {
            guard let existing = current.resources.first,
                  case .string(let resourceID) = existing["id"],
                  existing["type"] == .string("inAppPurchaseAppStoreReviewScreenshots"),
                  let fields = existing["attributes"] else { throw AppStoreError.invalidResponse }
            let state = fields["assetDeliveryState"]?["state"]
            if state == .string("UPLOAD_COMPLETE") || state == .string("COMPLETE") {
                guard fields["sourceFileChecksum"] == .string(checksum)
                else { throw PurchaseWorkflowError.conflictingReviewScreenshot(resourceID) }
                return
            }
            guard state == .string("AWAITING_UPLOAD"),
                  fields["fileName"] == .string(image.fileName),
                  fields["fileSize"] == .number(Decimal(image.data.count))
            else { throw PurchaseWorkflowError.conflictingReviewScreenshot(resourceID) }
            reservation = current
        } else {
            let create = InAppPurchaseAppStoreReviewScreenshotCreateRequest(data: .init(
                attributes: .init(fileSize: image.data.count, fileName: image.fileName),
                relationships: .init(inAppPurchaseV2: .init(data: .init(id: id)))
            ))
            reservation = try await api.inAppPurchaseAppStoreReviewScreenshotsCreateInstance(body: create)
        }
        guard reservation.resources.count == 1,
              reservation.resources[0]["type"] == .string("inAppPurchaseAppStoreReviewScreenshots"),
              case .string(let resourceID) = reservation.resources[0]["id"], !resourceID.isEmpty
        else { throw AppStoreError.invalidResponse }
        try await send(reservation, image.data)
        let commit = InAppPurchaseAppStoreReviewScreenshotUpdateRequest(data: .init(
            id: resourceID, attributes: .init(sourceFileChecksum: .value(checksum), uploaded: .value(true))
        ))
        _ = try await api.inAppPurchaseAppStoreReviewScreenshotsUpdateInstance(id: resourceID, body: commit)
    }
}
