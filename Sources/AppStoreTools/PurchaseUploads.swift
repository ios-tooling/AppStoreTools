import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct UploadPart: Decodable {
    struct Header: Decodable {
        let name: String
        let value: String
    }
    let url: URL
    let method: String
    let offset: Int
    let length: Int
    let requestHeaders: [Header]?
}

extension IAPDocument {
    /// Sends the bytes specified by an asset reservation. Commit with the matching PATCH afterwards.
    /// Signed URLs use a separate session without the App Store Connect bearer token.
    public func upload(_ bytes: Data) async throws {
        try await upload(bytes) { request in
            let (_, response) = try await ConveyTransport.send(request)
            return response.statusCode
        }
    }

    func upload(_ bytes: Data, send: (URLRequest) async throws -> Int) async throws {
        guard resources.count == 1, let operations = resources[0]["attributes"]?["uploadOperations"]
        else { throw AppStoreError.invalidResponse }
        let parts = try operations.decode([UploadPart].self).sorted { $0.offset < $1.offset }
        var offset = 0
        let requests = try parts.map { part in
            guard part.url.scheme == "https", part.url.host != nil, part.url.user == nil,
                  part.url.password == nil, ["PUT", "POST"].contains(part.method),
                  part.offset == offset, part.length > 0, part.length <= bytes.count - offset
            else { throw AppStoreError.invalidInput }
            var request = URLRequest(url: part.url)
            request.httpMethod = part.method
            for header in part.requestHeaders ?? [] {
                guard !header.name.contains(where: \.isNewline), !header.value.contains(where: \.isNewline)
                else { throw AppStoreError.invalidResponse }
                request.setValue(header.value, forHTTPHeaderField: header.name)
            }
            offset += part.length
            return request
        }
        guard !requests.isEmpty, offset == bytes.count else { throw AppStoreError.invalidInput }
        for (part, var request) in zip(parts, requests) {
            try Task.checkCancellation()
            let start = bytes.startIndex + part.offset
            request.httpBody = bytes.subdata(in: start..<(start + part.length))
            let status = try await send(request)
            guard (200..<300).contains(status) else {
                throw AppStoreError.http(status: status, problems: [], retryAfter: nil)
            }
        }
    }
}
