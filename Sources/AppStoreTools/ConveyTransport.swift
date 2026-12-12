import Foundation

#if os(iOS) || os(macOS)
import Convey

/// Each task has its own configuration. No headers or credentials are inherited
/// from the host app's default Convey server or a previous request.
@ConveyActor
private final class StoreServer: ConveyServerable {
    var remote: Remote
    var configuration = ServerConfiguration()

    init(url: URL, protocols: [AnyClass]?) {
        remote = Remote(url, name: "AppStoreTools")
        let session = URLSessionConfiguration.ephemeral
        session.httpShouldSetCookies = false
        session.httpCookieStorage = nil
        session.urlCredentialStorage = nil
        session.urlCache = nil
        if let protocols { session.protocolClasses = protocols }
        configuration.urlSessionConfiguration = session
        configuration.followsHTTPRedirects = false
        // The client needs the original Apple error body and Retry-After header.
        configuration.throwingStatusCategories = []
    }
}

@ConveyActor
private struct StoreRequest: DataDownloadingTask, NonEchoingTask {
    var configuration: TaskConfiguration?
    let server: any ConveyServerable
    let method: HTTPMethod
    let url: URL
    // Preserve signed URLs, byte ranges, CSV accepts and DELETE bodies verbatim.
    let request: URLRequest
}

@ConveyActor
enum ConveyTransport {
    static func send(_ request: URLRequest, protocols: [AnyClass]? = nil) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        guard let url = request.url, url.scheme == "https",
              let method = HTTPMethod(rawValue: (request.httpMethod ?? "GET").lowercased())
        else { throw AppStoreError.invalidInput }
        let server = StoreServer(url: url, protocols: protocols)
        let task = StoreRequest(server: server, method: method, url: url, request: request)
        let result = try await task.downloadData()
        guard let response = result.httpResponse, response.url == url else {
            throw AppStoreError.invalidResponse
        }
        return (result.data, response)
    }
}
#else
import FoundationNetworking

// The Linux runner only exercises injected fixtures. Never fall back to another HTTP client.
enum ConveyTransport {
    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.unsupportedURL)
    }
}
#endif
